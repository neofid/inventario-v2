-- Cotizaciones para el Vendedor: hasta ahora Cotizaciones solo existía en el panel de Oficina/Administrador
-- (SupabaseService.getPresupuestos/insertPresupuesto, acceso directo a la tabla con el user_id del dueño).
-- Para que el Vendedor arme sus propias cotizaciones, les dé seguimiento (el cliente las aprueba o no, por
-- fuera del sistema) y, si el cliente aprueba, las convierta en un pedido real hacia Oficina, se agregan:
--   - seller_id / status / pedido_id en "presupuestos" (no tocan lo que ya usa Oficina).
--   - create_role_presupuesto / get_role_presupuestos / set_presupuesto_status / link_presupuesto_pedido,
--     con el mismo patrón de role_ctx (vendedor ve solo las suyas; Oficina/Admin ven todas).
-- La conversión a pedido reutiliza create_role_pedido ya existente (desde la app); link_presupuesto_pedido
-- solo deja la marca de qué pedido salió de qué cotización.

ALTER TABLE public.presupuestos ADD COLUMN IF NOT EXISTS seller_id bigint;
ALTER TABLE public.presupuestos ADD COLUMN IF NOT EXISTS status text NOT NULL DEFAULT 'pendiente';
ALTER TABLE public.presupuestos ADD COLUMN IF NOT EXISTS pedido_id integer;
ALTER TABLE public.presupuestos DROP CONSTRAINT IF EXISTS presupuestos_status_check;
ALTER TABLE public.presupuestos ADD CONSTRAINT presupuestos_status_check CHECK (status IN ('pendiente', 'aprobada', 'rechazada'));

CREATE OR REPLACE FUNCTION public.get_role_presupuestos()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.seller_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('vendedor', 'oficina', 'admin') THEN RAISE EXCEPTION 'No autorizado'; END IF;

  RETURN COALESCE((
    SELECT jsonb_agg(jsonb_build_object(
      'id', p.id,
      'presupuesto_number', p.presupuesto_number,
      'client_id', p.client_id,
      'client_name', p.client_name,
      'client_rif', p.client_rif,
      'seller_id', p.seller_id,
      'seller_name', s.name,
      'status', p.status,
      'pedido_id', p.pedido_id,
      'timestamp', p.timestamp,
      'items', COALESCE((
        SELECT jsonb_agg(jsonb_build_object(
          'id', pi.id, 'product_id', pi.product_id, 'product_name', pi.product_name, 'product_sku', pr.sku,
          'quantity', pi.quantity, 'unit_price', pi.unit_price, 'item_discount', pi.item_discount
        ) ORDER BY pi.id)
        FROM presupuesto_items pi LEFT JOIN products pr ON pr.id = pi.product_id
        WHERE pi.presupuesto_id = p.id
      ), '[]'::jsonb)
    ) ORDER BY p.presupuesto_number DESC)
    FROM presupuestos p LEFT JOIN sellers s ON s.id = p.seller_id
    WHERE p.user_id = ctx.target_user_id
      AND (ctx.role IN ('oficina', 'admin') OR p.seller_id = ctx.seller_id)
  ), '[]'::jsonb);
END $function$;
GRANT EXECUTE ON FUNCTION public.get_role_presupuestos() TO authenticated;

CREATE OR REPLACE FUNCTION public.create_role_presupuesto(p_client_id bigint, p_client_name text, p_client_rif text, p_items jsonb)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; new_id integer; next_num integer; item jsonb;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.seller_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('vendedor', 'oficina', 'admin') THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF p_client_id IS NULL THEN RAISE EXCEPTION 'Elige un cliente'; END IF;
  IF p_items IS NULL OR jsonb_array_length(p_items) = 0 THEN RAISE EXCEPTION 'Agrega al menos un producto'; END IF;

  SELECT COALESCE(MAX(presupuesto_number), 0) + 1 INTO next_num FROM presupuestos WHERE user_id = ctx.target_user_id;

  INSERT INTO presupuestos (user_id, presupuesto_number, client_id, client_name, client_rif, seller_id, status, "timestamp")
  VALUES (ctx.target_user_id, next_num, p_client_id, p_client_name, p_client_rif, ctx.seller_id, 'pendiente', now())
  RETURNING id INTO new_id;

  FOR item IN SELECT * FROM jsonb_array_elements(p_items) LOOP
    INSERT INTO presupuesto_items (presupuesto_id, product_id, product_name, quantity, unit_price, item_discount)
    VALUES (new_id, (item->>'product_id')::bigint, item->>'product_name', (item->>'quantity')::integer,
            (item->>'unit_price')::numeric, COALESCE((item->>'item_discount')::numeric, 0));
  END LOOP;

  RETURN new_id;
END $function$;
GRANT EXECUTE ON FUNCTION public.create_role_presupuesto(bigint, text, text, jsonb) TO authenticated;

-- p_status: 'aprobada' o 'rechazada' (lo que respondió el cliente), o 'pendiente' para deshacerlo.
CREATE OR REPLACE FUNCTION public.set_presupuesto_status(p_id integer, p_status text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; row record;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.seller_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('vendedor', 'oficina', 'admin') THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF p_status NOT IN ('aprobada', 'rechazada', 'pendiente') THEN RAISE EXCEPTION 'Estado no válido'; END IF;

  SELECT * INTO row FROM presupuestos WHERE id = p_id AND user_id = ctx.target_user_id;
  IF row IS NULL THEN RAISE EXCEPTION 'Cotización no encontrada'; END IF;
  IF ctx.role = 'vendedor' AND row.seller_id IS DISTINCT FROM ctx.seller_id THEN RAISE EXCEPTION 'Esa cotización no es tuya'; END IF;
  IF row.pedido_id IS NOT NULL THEN RAISE EXCEPTION 'Esta cotización ya se convirtió en pedido'; END IF;

  UPDATE presupuestos SET status = p_status WHERE id = p_id;
END $function$;
GRANT EXECUTE ON FUNCTION public.set_presupuesto_status(integer, text) TO authenticated;

-- Deja la marca de qué pedido salió de esta cotización (el pedido en sí se crea aparte, con create_role_pedido).
CREATE OR REPLACE FUNCTION public.link_presupuesto_pedido(p_presupuesto_id integer, p_pedido_id integer)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; row record;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.seller_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('vendedor', 'oficina', 'admin') THEN RAISE EXCEPTION 'No autorizado'; END IF;

  SELECT * INTO row FROM presupuestos WHERE id = p_presupuesto_id AND user_id = ctx.target_user_id;
  IF row IS NULL THEN RAISE EXCEPTION 'Cotización no encontrada'; END IF;
  IF ctx.role = 'vendedor' AND row.seller_id IS DISTINCT FROM ctx.seller_id THEN RAISE EXCEPTION 'Esa cotización no es tuya'; END IF;
  IF row.status <> 'aprobada' THEN RAISE EXCEPTION 'Solo se puede convertir una cotización aprobada por el cliente'; END IF;
  IF row.pedido_id IS NOT NULL THEN RAISE EXCEPTION 'Esta cotización ya se convirtió en pedido'; END IF;
  IF NOT EXISTS (SELECT 1 FROM pedidos WHERE id = p_pedido_id AND user_id = ctx.target_user_id) THEN
    RAISE EXCEPTION 'Pedido no encontrado';
  END IF;

  UPDATE presupuestos SET pedido_id = p_pedido_id WHERE id = p_presupuesto_id;
END $function$;
GRANT EXECUTE ON FUNCTION public.link_presupuesto_pedido(integer, integer) TO authenticated;
