-- El despachador dejó de recibir un push por cada pedido que llega a "listo para despacho" (eso generaba
-- demasiados avisos). Ahora solo se le avisa, y solo al despachador puntual de esa ruta (no a todo el rol):
--   1) se le crea una ruta nueva (create_role_ruta)
--   2) se le agrega un pedido a una ruta que ya es suya (move_role_ruta_stop)
--   3) se le retira un pedido de su ruta (remove_role_ruta_stop, o un move que lo saca hacia otra ruta)
-- El recorte del aviso viejo (listo_despacho -> rol despachador) se hizo en el código de la función
-- (supabase/functions/push-pedido-status/index.ts), que hay que desplegar junto con este SQL.
--
-- De paso: antes no se podía agregar un pedido a una ruta que ya hubiese salido (bastaba con que UNA parada
-- estuviera en camino o entregada). Ahora solo se bloquea cuando la ruta ya entregó TODAS sus paradas.

-- El trigger de pedidos ya no necesita llamar al push por "listo_despacho" (ese aviso ahora lo mandan
-- directamente las funciones de rutas, al despachador puntual de la ruta).
CREATE OR REPLACE FUNCTION public.notify_pedido_push() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'extensions'
    AS $function$
BEGIN
  IF NEW.status IN ('nuevo', 'aprobado', 'preparado')
     AND (TG_OP = 'INSERT' OR OLD.status IS DISTINCT FROM NEW.status) THEN
    BEGIN
      PERFORM net.http_post(
        url := 'https://buivmfbeycazvxwbiwuy.supabase.co/functions/v1/push-pedido-status',
        headers := jsonb_build_object('Content-Type', 'application/json', 'Authorization',
          'Bearer eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImJ1aXZtZmJleWNhenZ4d2Jpd3V5Iiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTIyNTAzODgsImV4cCI6MjEwNzgyNjM4OH0.-PNCXYHsvQ4onvdh0JjxSwvUklIsWKo-MK0O7edrKIE'),
        body := jsonb_build_object('pedidoId', NEW.id),
        timeout_milliseconds := 15000);
    EXCEPTION WHEN OTHERS THEN
      NULL;
    END;
  END IF;
  RETURN NEW;
END $function$;

CREATE OR REPLACE FUNCTION public.notify_ruta_driver(p_driver uuid, p_title text, p_body text, p_tag text)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER
AS $function$
BEGIN
  IF p_driver IS NULL THEN RETURN; END IF;
  BEGIN
    PERFORM net.http_post(
      url := 'https://buivmfbeycazvxwbiwuy.supabase.co/functions/v1/push-pedido-status',
      headers := jsonb_build_object('Content-Type', 'application/json', 'Authorization',
        'Bearer eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImJ1aXZtZmJleWNhenZ4d2Jpd3V5Iiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTIyNTAzODgsImV4cCI6MjEwNzgyNjM4OH0.-PNCXYHsvQ4onvdh0JjxSwvUklIsWKo-MK0O7edrKIE'),
      body := jsonb_build_object('driverId', p_driver, 'title', p_title, 'body', p_body, 'tag', p_tag),
      timeout_milliseconds := 15000);
  EXCEPTION WHEN OTHERS THEN
    NULL;
  END;
END $function$;

CREATE OR REPLACE FUNCTION public.create_role_ruta(p_driver_account_id uuid, p_fecha date, p_pedido_ids integer[], p_warehouse_id bigint DEFAULT NULL::bigint, p_auto_order boolean DEFAULT true, p_route_info jsonb DEFAULT NULL::jsonb, p_truck_id bigint DEFAULT NULL::bigint)
 RETURNS integer
 LANGUAGE plpgsql SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
       DECLARE ctx record; new_ruta_id integer; pid integer; i integer := 1; ids integer[] := p_pedido_ids;
               t record; v_driver uuid := p_driver_account_id; v_weight numeric;
       BEGIN
         SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
         IF ctx IS NULL OR ctx.role NOT IN ('oficina', 'admin') THEN RAISE EXCEPTION 'No autorizado'; END IF;
         IF p_warehouse_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM warehouses WHERE id = p_warehouse_id AND user_id = ctx.target_user_id) THEN
           RAISE EXCEPTION 'Almacen no encontrado'; END IF;
         IF p_truck_id IS NOT NULL THEN
           SELECT * INTO t FROM trucks WHERE id = p_truck_id AND user_id = ctx.target_user_id;
           IF t IS NULL OR NOT t.active THEN RAISE EXCEPTION 'Camion no disponible'; END IF;
           IF t.driver_account_id IS NULL THEN RAISE EXCEPTION 'El camion no tiene despachador asignado'; END IF;
           v_driver := t.driver_account_id;
           SELECT COALESCE(sum(pedido_weight_kg(p.id)), 0) INTO v_weight FROM pedidos p WHERE p.id = ANY(p_pedido_ids) AND p.user_id = ctx.target_user_id;
           IF v_weight > t.capacity_kg THEN
             RAISE EXCEPTION 'Se supero la capacidad del camion (% kg de % kg)', round(v_weight, 2), round(t.capacity_kg, 2); END IF;
         END IF;
         IF v_driver IS NULL THEN RAISE EXCEPTION 'Elige un camion con despachador'; END IF;
         IF EXISTS (SELECT 1 FROM pedidos WHERE id = ANY(p_pedido_ids) AND user_id = ctx.target_user_id AND status <> 'listo_despacho') THEN
           RAISE EXCEPTION 'Hay pedidos sin facturar: factura primero los pedidos que van en la ruta'; END IF;
         IF p_warehouse_id IS NOT NULL AND p_auto_order THEN ids := order_pedidos_by_distance(ctx.target_user_id, p_pedido_ids, p_warehouse_id); END IF;
         INSERT INTO rutas (user_id, driver_id, fecha, warehouse_id, route_info, truck_id)
         VALUES (ctx.target_user_id, v_driver, p_fecha, p_warehouse_id, p_route_info, p_truck_id) RETURNING id INTO new_ruta_id;
         FOREACH pid IN ARRAY ids LOOP
           UPDATE pedidos SET ruta_id = new_ruta_id, driver_id = v_driver, stop_number = i
           WHERE id = pid AND user_id = ctx.target_user_id AND status = 'listo_despacho';
           i := i + 1;
         END LOOP;
         PERFORM notify_ruta_driver(v_driver, '🚚 Nueva ruta asignada', cardinality(ids) || ' paradas para el ' || to_char(p_fecha, 'DD/MM'), 'ruta_nueva_' || new_ruta_id);
         RETURN new_ruta_id;
       END; $function$;

CREATE OR REPLACE FUNCTION public.move_role_ruta_stop(p_pedido_id integer, p_to_ruta_id integer, p_position integer)
 RETURNS void
 LANGUAGE plpgsql SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
       DECLARE ctx record; ped record; dest record; t record; v_weight numeric; src_ids integer[]; dst_ids integer[]; pid integer; i integer;
       BEGIN
         SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
         IF ctx IS NULL OR ctx.role NOT IN ('oficina', 'admin') THEN RAISE EXCEPTION 'No autorizado'; END IF;
         SELECT * INTO ped FROM pedidos WHERE id = p_pedido_id AND user_id = ctx.target_user_id AND ruta_id IS NOT NULL;
         IF ped IS NULL THEN RAISE EXCEPTION 'Pedido no encontrado en una ruta'; END IF;
         IF ped.status <> 'listo_despacho' THEN RAISE EXCEPTION 'Solo se puede mover un pedido que aun no ha salido a ruta'; END IF;
         SELECT * INTO dest FROM rutas WHERE id = p_to_ruta_id AND user_id = ctx.target_user_id;
         IF dest IS NULL THEN RAISE EXCEPTION 'Ruta de destino no encontrada'; END IF;
         -- antes se bloqueaba con que UNA parada estuviera en camino o entregada; ahora solo si la ruta
         -- ya entrego TODAS sus paradas (ya no tiene sentido seguir agregandole clientes).
         IF EXISTS (SELECT 1 FROM pedidos WHERE ruta_id = p_to_ruta_id)
            AND NOT EXISTS (SELECT 1 FROM pedidos WHERE ruta_id = p_to_ruta_id AND status <> 'entregado') THEN
           RAISE EXCEPTION 'Esa ruta ya entrego todas sus paradas, no se le pueden agregar clientes'; END IF;
         IF ped.ruta_id <> p_to_ruta_id AND dest.truck_id IS NOT NULL THEN
           SELECT * INTO t FROM trucks WHERE id = dest.truck_id;
           IF FOUND THEN
           SELECT COALESCE(sum(pedido_weight_kg(p.id)), 0) INTO v_weight FROM pedidos p WHERE p.ruta_id = p_to_ruta_id OR p.id = p_pedido_id;
           IF v_weight > t.capacity_kg THEN
             RAISE EXCEPTION 'Se supero la capacidad del camion de destino (% kg de % kg)', round(v_weight, 2), round(t.capacity_kg, 2); END IF;
           END IF;
         END IF;
         SELECT COALESCE(array_agg(id ORDER BY stop_number NULLS LAST, id), '{}') INTO src_ids FROM pedidos WHERE ruta_id = ped.ruta_id AND id <> p_pedido_id;
         IF ped.ruta_id = p_to_ruta_id THEN
           dst_ids := src_ids;
         ELSE
           SELECT COALESCE(array_agg(id ORDER BY stop_number NULLS LAST, id), '{}') INTO dst_ids FROM pedidos WHERE ruta_id = p_to_ruta_id;
         END IF;
         p_position := GREATEST(0, LEAST(COALESCE(p_position, cardinality(dst_ids)), cardinality(dst_ids)));
         dst_ids := dst_ids[1:p_position] || p_pedido_id || dst_ids[p_position + 1:cardinality(dst_ids)];
         IF ped.ruta_id <> p_to_ruta_id THEN
           PERFORM notify_ruta_driver(dest.driver_id, '📦 Pedido agregado a tu ruta', 'Pedido #' || ped.id || ' · ' || COALESCE(ped.client_name, ''), 'ruta_add_' || p_to_ruta_id || '_' || ped.id);
           PERFORM notify_ruta_driver(ped.driver_id, '📦 Pedido retirado de tu ruta', 'Pedido #' || ped.id || ' · ' || COALESCE(ped.client_name, '') || ' se movió a otra ruta', 'ruta_rm_' || ped.ruta_id || '_' || ped.id);
         END IF;
         UPDATE pedidos SET ruta_id = p_to_ruta_id, driver_id = dest.driver_id WHERE id = p_pedido_id;
         i := 1;
         FOREACH pid IN ARRAY dst_ids LOOP UPDATE pedidos SET stop_number = i WHERE id = pid; i := i + 1; END LOOP;
         IF ped.ruta_id <> p_to_ruta_id THEN
           i := 1;
           FOREACH pid IN ARRAY src_ids LOOP UPDATE pedidos SET stop_number = i WHERE id = pid; i := i + 1; END LOOP;
           UPDATE rutas SET route_info = NULL WHERE id = ped.ruta_id;
         END IF;
         UPDATE rutas SET route_info = NULL WHERE id = p_to_ruta_id;
       END; $function$;

CREATE OR REPLACE FUNCTION public.remove_role_ruta_stop(p_ruta_id integer, p_pedido_id integer)
 RETURNS void
 LANGUAGE plpgsql SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; ped record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx
  FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('oficina', 'admin') THEN RAISE EXCEPTION 'No autorizado'; END IF;

  SELECT * INTO ped FROM pedidos WHERE id = p_pedido_id AND user_id = ctx.target_user_id AND ruta_id = p_ruta_id;
  IF ped IS NULL THEN RAISE EXCEPTION 'Pedido no encontrado en esa ruta'; END IF;
  IF ped.status NOT IN ('listo_despacho') THEN
    RAISE EXCEPTION 'Solo se puede quitar un pedido que aun no ha salido a ruta';
  END IF;

  UPDATE pedidos SET ruta_id = NULL, stop_number = NULL, driver_id = NULL WHERE id = p_pedido_id;
  PERFORM notify_ruta_driver(ped.driver_id, '📦 Pedido retirado de tu ruta', 'Pedido #' || ped.id || ' · ' || COALESCE(ped.client_name, ''), 'ruta_rm_' || p_ruta_id || '_' || ped.id);
END;
$function$;
