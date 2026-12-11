-- El descuento en $ que Oficina aplica a un pedido nunca quedaba guardado como tal: update_role_pedido
-- solo lo restaba una vez del total y lo descartaba, así que cada vez que se reabría el pedido el campo
-- volvía a $0 -- y si se guardaba de nuevo (aunque fuera sin querer), el descuento anterior se perdía.
-- Ahora se guarda en su propia columna (para recargarlo al reabrir) y también como discount_percent
-- (la columna que ya usa Ventas al facturar un pedido), para que el descuento sobreviva hasta la factura.

ALTER TABLE pedidos ADD COLUMN IF NOT EXISTS discount_amount numeric NOT NULL DEFAULT 0;

DROP FUNCTION IF EXISTS public.get_role_pedido_terms(integer);
CREATE OR REPLACE FUNCTION public.get_role_pedido_terms(p_pedido_id integer)
 RETURNS TABLE(payment_type text, credit_days integer, payment_method text, payment_receipt_url text, discount_amount numeric)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.seller_id INTO ctx
  FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('vendedor', 'oficina', 'admin') THEN RETURN; END IF;
  RETURN QUERY
  SELECT p.payment_type, p.credit_days, p.payment_method, p.payment_receipt_url, p.discount_amount
  FROM pedidos p
  WHERE p.id = p_pedido_id AND p.user_id = ctx.target_user_id
    AND (ctx.role <> 'vendedor' OR p.seller_id = ctx.seller_id);
END; $function$;
GRANT EXECUTE ON FUNCTION public.get_role_pedido_terms(integer) TO authenticated;

CREATE OR REPLACE FUNCTION public.update_role_pedido(p_pedido_id integer, p_client_id integer, p_client_name text, p_client_rif text, p_client_phone text, p_discount numeric, p_items jsonb, p_payment_type text DEFAULT NULL::text, p_credit_days integer DEFAULT NULL::integer, p_payment_method text DEFAULT NULL::text, p_receipt_url text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  ctx record; ped record; item jsonb;
  subtotal numeric := 0;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx
  FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('oficina', 'admin') THEN RAISE EXCEPTION 'No autorizado'; END IF;

  SELECT * INTO ped FROM pedidos WHERE id = p_pedido_id AND user_id = ctx.target_user_id;
  IF ped IS NULL THEN RAISE EXCEPTION 'Pedido no encontrado';
  IF p_payment_type IS DISTINCT FROM 'contado' AND p_credit_days IS NOT NULL AND p_credit_days > 30 AND p_credit_days IS DISTINCT FROM ped.credit_days AND ctx.role <> 'admin' THEN RAISE EXCEPTION 'Solo hasta 30 días de crédito. Un administrador puede ampliarlo.'; END IF; END IF;
  IF ped.status NOT IN ('nuevo', 'aprobado', 'listo_despacho') THEN
    RAISE EXCEPTION 'Este pedido ya salio a ruta, no se puede editar';
  END IF;

  DELETE FROM pedido_items WHERE pedido_id = p_pedido_id;

  SELECT COALESCE(sum((i->>'quantity')::numeric * (i->>'unit_price')::numeric), 0)
  INTO subtotal FROM jsonb_array_elements(p_items) i;

  FOR item IN SELECT * FROM jsonb_array_elements(p_items) LOOP
    INSERT INTO pedido_items (pedido_id, product_id, product_name, product_sku, quantity, unit_price)
    VALUES (
      p_pedido_id,
      (item->>'product_id')::integer,
      item->>'product_name',
      item->>'product_sku',
      (item->>'quantity')::integer,
      (item->>'unit_price')::numeric
    );
  END LOOP;

  UPDATE pedidos SET
    client_id = p_client_id,
    client_name = p_client_name,
    client_rif = p_client_rif,
    client_phone = p_client_phone,
    total = GREATEST(subtotal - COALESCE(p_discount, 0), 0),
    discount_amount = COALESCE(p_discount, 0),
    discount_percent = CASE WHEN subtotal > 0 THEN LEAST(COALESCE(p_discount, 0) / subtotal * 100, 100) ELSE 0 END,
    payment_type = COALESCE(p_payment_type, payment_type),
    credit_days = CASE WHEN p_payment_type = 'contado' THEN NULL ELSE COALESCE(p_credit_days, credit_days) END,
    payment_method = CASE WHEN p_payment_type = 'credito' THEN NULL ELSE COALESCE(p_payment_method, payment_method) END,
    payment_receipt_url = CASE WHEN p_payment_type = 'credito' THEN NULL ELSE COALESCE(p_receipt_url, payment_receipt_url) END
  WHERE id = p_pedido_id;
END;
$function$
;
