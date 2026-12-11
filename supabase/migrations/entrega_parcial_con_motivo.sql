-- Antes, el despachador solo podía guardar la cantidad entregada de un artículo si era EXACTAMENTE la cantidad
-- esperada (cualquier otra cosa daba error). Eso no cubre el caso real: el cliente rechaza parte del pedido (o
-- todo), o la vendedora tomó mal el pedido. Ahora se puede entregar menos (o cero), pero hay que escribir el
-- motivo. Luego la oficina o un administrador pueden procesar la devolución de lo que faltó (con el código OTP
-- que ya existe para devoluciones), viendo el motivo que escribió el despachador.

ALTER TABLE public.pedido_items ADD COLUMN IF NOT EXISTS no_entrega_reason text;
-- Marca que el despachador ya resolvió esta línea (entregó todo, parte, o nada, siempre con motivo si no fue
-- todo). Reemplaza al criterio de "delivered_qty = esperado" para decidir si el pedido puede marcarse entregado.
ALTER TABLE public.pedido_items ADD COLUMN IF NOT EXISTS delivery_confirmed boolean NOT NULL DEFAULT false;

-- Permite guardar menos de lo esperado (o 0), pidiendo el motivo cuando no se entrega completo.
DROP FUNCTION IF EXISTS public.set_role_delivery_item_qty(integer, integer, integer);
CREATE OR REPLACE FUNCTION public.set_role_delivery_item_qty(p_pedido_id integer, p_item_id integer, p_qty integer, p_reason text DEFAULT NULL::text)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; ped record; item record; expected integer;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('despachador', 'admin') THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF pedido_scan_required(ctx.target_user_id) THEN RAISE EXCEPTION 'El escaneo está activo: escanea los artículos'; END IF;
  SELECT * INTO ped FROM pedidos WHERE id = p_pedido_id AND user_id = ctx.target_user_id;
  IF ped IS NULL OR ped.status <> 'en_ruta' THEN RAISE EXCEPTION 'Pedido no disponible para entregar'; END IF;
  SELECT * INTO item FROM pedido_items WHERE id = p_item_id AND pedido_id = p_pedido_id;
  IF item IS NULL THEN RAISE EXCEPTION 'Artículo no encontrado'; END IF;
  expected := CASE WHEN ped.prep_changes THEN item.scanned_qty ELSE item.quantity END;
  IF p_qty IS NULL OR p_qty < 0 OR p_qty > expected THEN
    RAISE EXCEPTION 'Cantidad no válida (de 0 a % unidad(es))', expected;
  END IF;
  IF p_qty < expected AND (p_reason IS NULL OR btrim(p_reason) = '') THEN
    RAISE EXCEPTION 'Escribe el motivo por el que no se entrega completo';
  END IF;
  UPDATE pedido_items SET delivered_qty = p_qty, delivery_confirmed = true,
         no_entrega_reason = CASE WHEN p_qty < expected THEN btrim(p_reason) ELSE NULL END
   WHERE id = p_item_id;
  RETURN p_qty;
END $function$;

-- Expone si cada artículo ya quedó confirmado (completo, parcial o cero) y el motivo de lo que faltó.
DROP FUNCTION IF EXISTS public.get_role_delivery_items(integer);
CREATE OR REPLACE FUNCTION public.get_role_delivery_items(p_pedido_id integer)
 RETURNS TABLE(id integer, product_name text, product_sku text, quantity integer, delivered_qty integer, barcode text, confirmed boolean, no_entrega_reason text)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; ped record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx
  FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('despachador', 'admin') THEN RETURN; END IF;

  SELECT * INTO ped FROM pedidos WHERE pedidos.id = p_pedido_id AND pedidos.user_id = ctx.target_user_id;
  IF ped IS NULL OR ped.status NOT IN ('listo_despacho', 'en_ruta') THEN RETURN; END IF;

  RETURN QUERY
  SELECT pi.id, pi.product_name, pi.product_sku, CASE WHEN ped.prep_changes THEN pi.scanned_qty ELSE pi.quantity END, pi.delivered_qty, p.barcode,
         pi.delivery_confirmed, pi.no_entrega_reason
  FROM pedido_items pi
  LEFT JOIN products p ON p.id = pi.product_id
  WHERE pi.pedido_id = p_pedido_id AND (NOT ped.prep_changes OR pi.scanned_qty > 0)
  ORDER BY pi.id;
END;
$function$;

-- Ya no exige que CADA artículo llegue a la cantidad esperada: exige que el despachador haya confirmado
-- (resuelto) cada uno, lo haya entregado completo, parcial o nada (con motivo).
CREATE OR REPLACE FUNCTION public.deliver_role_pedido(p_pedido_id integer, p_photo_url text, p_reference text, p_signature_url text DEFAULT NULL::text, p_received_by text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  ctx record; ped record; pending_count integer;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx
  FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('despachador', 'admin') THEN RAISE EXCEPTION 'No autorizado'; END IF;

  IF p_signature_url IS NULL OR btrim(p_signature_url) = '' THEN RAISE EXCEPTION 'Falta la firma del cliente: la entrega se confirma con su firma'; END IF;

  SELECT * INTO ped FROM pedidos WHERE pedidos.id = p_pedido_id AND pedidos.user_id = ctx.target_user_id;
  IF ped IS NULL OR ped.status != 'en_ruta' THEN
    RAISE EXCEPTION 'El pedido debe estar "En ruta" para marcarlo entregado';
  END IF;

  SELECT count(*) INTO pending_count
  FROM pedido_items WHERE pedido_id = p_pedido_id AND NOT delivery_confirmed;
  IF pending_count > 0 THEN
    RAISE EXCEPTION 'Faltan % artículo(s) por confirmar antes de entregar', pending_count;
  END IF;

  UPDATE pedidos SET
    status = 'entregado',
    delivered_at = now(),
    delivery_photo_url = p_photo_url,
    delivery_reference = p_reference,
    delivery_signature_url = p_signature_url,
    delivery_received_by = NULLIF(btrim(p_received_by), '')
  WHERE id = p_pedido_id;
END;
$function$;
