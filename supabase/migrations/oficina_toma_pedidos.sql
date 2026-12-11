-- Oficina toma pedidos (con o sin vendedor), puede mandarlos directo a Almacén y reasignar el vendedor.

CREATE TABLE IF NOT EXISTS public.pedido_seller_log (
  id bigserial PRIMARY KEY,
  user_id uuid NOT NULL,
  pedido_id integer NOT NULL,
  from_seller_id bigint,
  to_seller_id bigint,
  changed_by uuid,
  changed_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE public.pedido_seller_log ENABLE ROW LEVEL SECURITY;

-- Pedido tomado por Oficina. p_seller_id puede ir vacío (pedido sin vendedor). Si p_send, pasa directo a Almacén: se aprueba con la misma
-- revisión de crédito de siempre (si el cliente está bloqueado falla, salvo excepción con nota de quien puede darla) y no se crea nada.
CREATE OR REPLACE FUNCTION public.create_oficina_pedido(
  p_client_id bigint, p_seller_id bigint, p_notes text, p_items jsonb,
  p_payment_type text DEFAULT 'credito', p_credit_days integer DEFAULT 30, p_client_ref uuid DEFAULT NULL,
  p_send boolean DEFAULT false, p_override boolean DEFAULT false, p_override_note text DEFAULT NULL)
RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE
  ctx record; cl record; new_id integer; total_calc numeric := 0; item jsonb; existing integer;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('oficina', 'admin') THEN RAISE EXCEPTION 'No autorizado'; END IF;

  IF p_client_ref IS NOT NULL THEN
    SELECT id INTO existing FROM pedidos WHERE user_id = ctx.target_user_id AND client_ref = p_client_ref;
    IF existing IS NOT NULL THEN RETURN existing; END IF;
  END IF;

  IF p_client_id IS NULL THEN RAISE EXCEPTION 'Elige un cliente'; END IF;
  IF p_items IS NULL OR jsonb_array_length(p_items) = 0 THEN RAISE EXCEPTION 'El pedido no tiene productos'; END IF;
  IF p_payment_type <> 'contado' AND (COALESCE(p_credit_days, 30) < 1 OR COALESCE(p_credit_days, 30) > 30) THEN
    RAISE EXCEPTION 'Los días de crédito deben ser de 1 a 30';
  END IF;
  SELECT * INTO cl FROM clients c WHERE c.id = p_client_id AND c.user_id = ctx.target_user_id AND c.status = 'aprobado' AND c.active;
  IF cl IS NULL THEN RAISE EXCEPTION 'Ese cliente no está aprobado'; END IF;
  IF p_seller_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM sellers s WHERE s.id = p_seller_id AND s.user_id = ctx.target_user_id AND s.active) THEN
    RAISE EXCEPTION 'Ese vendedor no existe o está inactivo';
  END IF;

  SELECT COALESCE(sum((i->>'quantity')::numeric * (i->>'unit_price')::numeric), 0) INTO total_calc FROM jsonb_array_elements(p_items) i;

  INSERT INTO pedidos (user_id, client_id, client_name, client_rif, client_phone, seller_id, status, total, notes, payment_type, credit_days, client_ref)
  VALUES (ctx.target_user_id, cl.id, cl.name, cl.rif, cl.phone, p_seller_id, 'nuevo', total_calc, p_notes,
    CASE WHEN p_payment_type = 'contado' THEN 'contado' ELSE 'credito' END,
    CASE WHEN p_payment_type = 'contado' THEN NULL ELSE COALESCE(p_credit_days, 30) END, p_client_ref)
  RETURNING id INTO new_id;

  FOR item IN SELECT * FROM jsonb_array_elements(p_items) LOOP
    INSERT INTO pedido_items (pedido_id, product_id, product_name, product_sku, quantity, unit_price)
    VALUES (new_id, (item->>'product_id')::bigint, item->>'product_name', item->>'product_sku', (item->>'quantity')::integer, (item->>'unit_price')::numeric);
  END LOOP;

  -- el cliente queda a nombre del vendedor elegido
  IF p_seller_id IS NOT NULL AND cl.seller_id IS DISTINCT FROM p_seller_id THEN
    UPDATE clients SET seller_id = p_seller_id WHERE id = cl.id AND user_id = ctx.target_user_id;
  END IF;

  IF p_send THEN
    PERFORM approve_role_pedido(new_id, cl.id, cl.name, cl.rif, cl.phone, cl.address, cl.credit_limit, p_override, p_override_note);
  END IF;
  RETURN new_id;
END;
$function$;

-- Asigna o cambia el vendedor de un pedido (o lo deja sin vendedor con NULL): se actualizan la cuenta por cobrar, sus cobranzas y el cliente.
CREATE OR REPLACE FUNCTION public.assign_pedido_seller(p_pedido_id integer, p_seller_id bigint)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE
  ctx record; cur record; v_cxc bigint;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('oficina', 'admin') THEN RAISE EXCEPTION 'No autorizado'; END IF;
  SELECT * INTO cur FROM pedidos WHERE id = p_pedido_id AND user_id = ctx.target_user_id;
  IF cur IS NULL THEN RAISE EXCEPTION 'Pedido no encontrado'; END IF;
  IF p_seller_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM sellers s WHERE s.id = p_seller_id AND s.user_id = ctx.target_user_id AND s.active) THEN
    RAISE EXCEPTION 'Ese vendedor no existe o está inactivo';
  END IF;
  IF cur.seller_id IS NOT DISTINCT FROM p_seller_id THEN RETURN; END IF;

  SELECT x.id INTO v_cxc FROM cuentas_por_cobrar x
   WHERE x.user_id = ctx.target_user_id AND cur.sale_purchase_id IS NOT NULL AND x.purchase_id = cur.sale_purchase_id LIMIT 1;

  -- el efectivo que el vendedor actual cobró y todavía no entregó es suyo: no se le quita
  IF v_cxc IS NOT NULL AND EXISTS (
       SELECT 1 FROM cobranzas c JOIN cobranza_pagos pg ON pg.cobranza_id = c.id
        WHERE c.cuenta_id = v_cxc AND c.seller_id IS NOT NULL AND pg.method = 'efectivo' AND pg.status = 'en_transito') THEN
    RAISE EXCEPTION 'Este pedido tiene efectivo cobrado por el vendedor actual que aún no ha entregado a caja. Primero hay que entregarlo.';
  END IF;

  UPDATE pedidos SET seller_id = p_seller_id WHERE id = p_pedido_id;
  IF v_cxc IS NOT NULL THEN
    UPDATE cuentas_por_cobrar SET seller_id = p_seller_id WHERE id = v_cxc;
    UPDATE bank_movements bm SET seller_id = p_seller_id
      WHERE bm.pago_id IN (SELECT pg.id FROM cobranza_pagos pg JOIN cobranzas c ON c.id = pg.cobranza_id WHERE c.cuenta_id = v_cxc);
    UPDATE cobranzas SET seller_id = p_seller_id WHERE cuenta_id = v_cxc;
  END IF;
  IF p_seller_id IS NOT NULL AND cur.client_id IS NOT NULL THEN
    UPDATE clients SET seller_id = p_seller_id WHERE id = cur.client_id AND user_id = ctx.target_user_id;
  END IF;
  INSERT INTO pedido_seller_log (user_id, pedido_id, from_seller_id, to_seller_id, changed_by)
  VALUES (ctx.target_user_id, p_pedido_id, cur.seller_id, p_seller_id, auth.uid());
END;
$function$;

GRANT EXECUTE ON FUNCTION public.create_oficina_pedido(bigint, bigint, text, jsonb, text, integer, uuid, boolean, boolean, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.assign_pedido_seller(integer, bigint) TO authenticated;
