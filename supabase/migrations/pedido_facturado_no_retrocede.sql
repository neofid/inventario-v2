-- Un pedido facturado (tiene su venta) no puede volver a una etapa anterior a la factura cambiando solo el estado.
-- Pasaba así: pedido #38 se facturó, se le cambió el estado a «Aprobado», se volvió a preparar y quedó «Preparado» con la venta ya hecha:
-- el botón Facturar decía «ya está facturado» y no había cómo avanzarlo. Para regresarlo hay que usar «Deshacer facturado» (devolución),
-- que quita la venta y el pedido a la vez (ahí invoiced_at queda vacío y la regla no se activa).
CREATE OR REPLACE FUNCTION public.pedidos_invoice_guard()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
BEGIN
  IF NEW.status IS DISTINCT FROM OLD.status AND NEW.status IN ('listo_despacho', 'en_ruta', 'entregado')
     AND NEW.invoiced_at IS NULL AND NEW.sale_number IS NULL THEN
    RAISE EXCEPTION 'El pedido #% todavía no está facturado: factúralo primero (botón Facturar) y luego pasa a %.', NEW.id,
      CASE NEW.status WHEN 'listo_despacho' THEN 'Facturado' WHEN 'en_ruta' THEN 'En ruta' ELSE 'Entregado' END;
  END IF;
  IF NEW.status IS DISTINCT FROM OLD.status AND NEW.status IN ('nuevo', 'aprobado', 'preparando', 'preparado')
     AND (NEW.invoiced_at IS NOT NULL OR NEW.sale_number IS NOT NULL) THEN
    RAISE EXCEPTION 'El pedido #% ya está facturado (venta #%): para regresarlo usa «Deshacer facturado / devolver».', NEW.id, COALESCE(NEW.sale_number::text, '?');
  END IF;
  RETURN NEW;
END $function$;
