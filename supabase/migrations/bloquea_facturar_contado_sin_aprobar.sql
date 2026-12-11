-- Un pedido de contado se facturó (y se mandó a Almacén) con el comprobante del vendedor todavía
-- "pendiente" de aprobar: quedó en Cuentas por Cobrar con el saldo completo debiéndose y sin ningún
-- pago registrado. Ahora no se puede facturar un pedido de contado mientras su comprobante esté
-- pendiente o rechazado. Si nunca se adjuntó comprobante (pago directo de Oficina con método/recibo
-- elegido al momento de facturar), eso sigue permitido igual que antes.
CREATE OR REPLACE FUNCTION public.mark_pedido_invoiced(p_pedido_id integer, p_sale_number integer, p_sale_purchase_id text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; cur record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR NOT (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['sales']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;
  SELECT * INTO cur FROM pedidos WHERE id = p_pedido_id AND user_id = ctx.target_user_id FOR UPDATE;
  IF cur IS NULL THEN RAISE EXCEPTION 'Pedido no encontrado'; END IF;
  IF cur.invoiced_at IS NOT NULL OR cur.sale_number IS NOT NULL THEN
    RAISE EXCEPTION 'El pedido #% ya está facturado (venta #%)', cur.id, COALESCE(cur.sale_number::text, '?');
  END IF;
  IF cur.status NOT IN ('preparado', 'listo_despacho', 'en_ruta', 'entregado') THEN
    RAISE EXCEPTION 'Solo se factura un pedido que ya está preparado';
  END IF;
  IF cur.payment_type = 'contado' AND cur.pay_claim_status IN ('pendiente', 'rechazado') THEN
    RAISE EXCEPTION 'El comprobante de pago de este pedido de contado está % : apruébalo (o recházalo y corrige el pago) antes de facturar', cur.pay_claim_status;
  END IF;
  UPDATE pedidos SET invoiced_at = now(), invoiced_by = auth.uid(), sale_number = p_sale_number, sale_purchase_id = p_sale_purchase_id,
         status = CASE WHEN status = 'preparado' THEN 'listo_despacho' ELSE status END
   WHERE id = p_pedido_id;
END $function$;
REVOKE ALL ON FUNCTION public.mark_pedido_invoiced(integer, integer, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.mark_pedido_invoiced(integer, integer, text) TO authenticated;
