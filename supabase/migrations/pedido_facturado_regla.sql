-- «Facturado» es un dato del pedido (invoiced_at / sale_number), no solo un estado.
--  · Desde «Facturado» (listo para despacho) en adelante —en ruta, entregado— el pedido tiene que estar facturado: no se puede avanzar sin factura.
--  · Se puede facturar en cualquier estado desde Preparado (también ya en ruta o entregado): la venta descuenta stock y crea la cuenta por cobrar
--    en ese momento y el estado del pedido no cambia (si estaba Preparado, pasa a Listo para despacho como siempre).
--  · Un pedido ya facturado no se puede facturar otra vez, aunque se retroceda su estado.
--  · Cambiar el estado nunca toca inventario ni cobranza (para deshacer una venta se usa Devolución).

CREATE OR REPLACE FUNCTION public.pedidos_invoice_guard() RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
BEGIN
  IF NEW.status IS DISTINCT FROM OLD.status AND NEW.status IN ('listo_despacho', 'en_ruta', 'entregado')
     AND NEW.invoiced_at IS NULL AND NEW.sale_number IS NULL THEN
    RAISE EXCEPTION 'El pedido #% todavía no está facturado: factúralo primero (botón Facturar) y luego pasa a %.', NEW.id,
      CASE NEW.status WHEN 'listo_despacho' THEN 'Facturado' WHEN 'en_ruta' THEN 'En ruta' ELSE 'Entregado' END;
  END IF;
  RETURN NEW;
END $function$;

DROP TRIGGER IF EXISTS pedidos_invoice_guard_trg ON public.pedidos;
CREATE TRIGGER pedidos_invoice_guard_trg BEFORE UPDATE OF status ON public.pedidos FOR EACH ROW EXECUTE FUNCTION public.pedidos_invoice_guard();

-- Marca el pedido como facturado (la venta ya se registró): en cualquier estado desde Preparado, una sola vez.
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
  UPDATE pedidos SET invoiced_at = now(), invoiced_by = auth.uid(), sale_number = p_sale_number, sale_purchase_id = p_sale_purchase_id,
         status = CASE WHEN status = 'preparado' THEN 'listo_despacho' ELSE status END
   WHERE id = p_pedido_id;
END $function$;
REVOKE ALL ON FUNCTION public.mark_pedido_invoiced(integer, integer, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.mark_pedido_invoiced(integer, integer, text) TO authenticated;
