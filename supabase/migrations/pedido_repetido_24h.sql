-- Pedido exactamente igual (mismo vendedor, cliente, forma de pago y productos) ya enviado en las últimas 24 horas:
--  · si fue hace menos de 3 minutos es un doble toque: se devuelve el mismo pedido, sin avisar;
--  · si fue hace más: NO se crea otro; se avisa al vendedor (error con la etiqueta [PEDIDO_REPETIDO|número|estado|fecha]) y,
--    si confirma que quiere enviarlo de nuevo, la app repite el envío con p_confirm_duplicate = true.
-- Un pedido cancelado no cuenta como repetido.
DROP FUNCTION IF EXISTS public.create_role_pedido(bigint, text, text, text, text, jsonb, text, integer, uuid);
CREATE OR REPLACE FUNCTION public.create_role_pedido(p_client_id bigint, p_client_name text, p_client_rif text, p_client_phone text, p_notes text, p_items jsonb, p_payment_type text DEFAULT 'credito'::text, p_credit_days integer DEFAULT 30, p_client_ref uuid DEFAULT NULL::uuid, p_confirm_duplicate boolean DEFAULT false)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  ctx record;
  new_id integer;
  total_calc numeric := 0;
  item jsonb;
  existing integer;
  dup record;
  v_fp text;
  v_mins integer;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.seller_id INTO ctx
  FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('vendedor', 'admin') THEN
    RAISE EXCEPTION 'No autorizado';
  END IF;

  -- candado: dos envíos al mismo tiempo del mismo vendedor para el mismo cliente se atienden uno después del otro
  PERFORM pg_advisory_xact_lock(hashtext('pedido:' || ctx.target_user_id::text || ':' || COALESCE(ctx.seller_id::text, '0') || ':' || COALESCE(p_client_id::text, '0')));

  IF p_client_ref IS NOT NULL THEN
    SELECT id INTO existing FROM pedidos WHERE user_id = ctx.target_user_id AND client_ref = p_client_ref;
    IF existing IS NOT NULL THEN RETURN existing; END IF;
  END IF;

  IF p_client_id IS NULL THEN RAISE EXCEPTION 'Elige un cliente de tu lista'; END IF;
  IF p_payment_type <> 'contado' AND COALESCE(p_credit_days, 30) > 30 AND ctx.role <> 'admin' THEN RAISE EXCEPTION 'Solo hasta 30 días de crédito. Un administrador puede ampliarlo.'; END IF;
  IF p_payment_type <> 'contado' AND (COALESCE(p_credit_days, 30) < 1 OR COALESCE(p_credit_days, 30) > 365) THEN
    RAISE EXCEPTION 'Los días de crédito deben ser de 1 a 30';
  END IF;
  PERFORM 1 FROM clients c WHERE c.id = p_client_id AND c.user_id = ctx.target_user_id
    AND c.status = 'aprobado' AND c.active AND (ctx.role = 'admin' OR c.seller_id = ctx.seller_id);
  IF NOT FOUND THEN RAISE EXCEPTION 'Ese cliente no está aprobado o no es tuyo'; END IF;

  -- ¿ya se envió un pedido exactamente igual en las últimas 24 horas?
  SELECT string_agg((i->>'product_id') || 'x' || (i->>'quantity') || 'x' || (i->>'unit_price')::numeric::text, ',' ORDER BY (i->>'product_id'), (i->>'quantity'))
    INTO v_fp FROM jsonb_array_elements(p_items) i;
  SELECT p.id, p.status, p.created_at INTO dup FROM pedidos p
   WHERE p.user_id = ctx.target_user_id AND p.client_id = p_client_id AND p.seller_id IS NOT DISTINCT FROM ctx.seller_id
     AND p.status <> 'cancelado' AND p.created_at > now() - interval '24 hours'
     AND COALESCE(p.payment_type, '') = CASE WHEN p_payment_type = 'contado' THEN 'contado' ELSE 'credito' END
     AND (SELECT string_agg(pi.product_id::text || 'x' || pi.quantity::text || 'x' || pi.unit_price::numeric::text, ',' ORDER BY pi.product_id::text, pi.quantity::text)
            FROM pedido_items pi WHERE pi.pedido_id = p.id) = v_fp
   ORDER BY p.id DESC LIMIT 1;
  IF dup.id IS NOT NULL THEN
    IF dup.created_at > now() - interval '3 minutes' THEN
      RETURN dup.id; -- doble toque: es el mismo envío
    ELSIF NOT COALESCE(p_confirm_duplicate, false) THEN
      v_mins := GREATEST(round(extract(epoch FROM (now() - dup.created_at)) / 60)::integer, 1);
      RAISE EXCEPTION 'Ya se envió un pedido exactamente igual (#%) hace %. [PEDIDO_REPETIDO|%|%|%]',
        dup.id, CASE WHEN v_mins < 60 THEN v_mins || ' minutos' ELSE round(v_mins / 60.0, 1) || ' horas' END, dup.id, dup.status, dup.created_at;
    END IF;
  END IF;

  SELECT COALESCE(sum((i->>'quantity')::numeric * (i->>'unit_price')::numeric), 0)
  INTO total_calc FROM jsonb_array_elements(p_items) i;

  INSERT INTO pedidos (user_id, client_id, client_name, client_rif, client_phone, seller_id, status, total, notes, payment_type, credit_days, client_ref)
  VALUES (ctx.target_user_id, p_client_id, p_client_name, p_client_rif, p_client_phone, ctx.seller_id, 'nuevo', total_calc, p_notes,
    CASE WHEN p_payment_type = 'contado' THEN 'contado' ELSE 'credito' END,
    CASE WHEN p_payment_type = 'contado' THEN NULL ELSE COALESCE(p_credit_days, 30) END, p_client_ref)
  RETURNING id INTO new_id;

  FOR item IN SELECT * FROM jsonb_array_elements(p_items) LOOP
    INSERT INTO pedido_items (pedido_id, product_id, product_name, product_sku, quantity, unit_price)
    VALUES (
      new_id,
      (item->>'product_id')::bigint,
      item->>'product_name',
      item->>'product_sku',
      (item->>'quantity')::integer,
      (item->>'unit_price')::numeric
    );
  END LOOP;

  RETURN new_id;
END;
$function$;

-- permisos como la función anterior: solo cuentas con sesión
REVOKE ALL ON FUNCTION public.create_role_pedido(bigint, text, text, text, text, jsonb, text, integer, uuid, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_role_pedido(bigint, text, text, text, text, jsonb, text, integer, uuid, boolean) TO authenticated, service_role;
