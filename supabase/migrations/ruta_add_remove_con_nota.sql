-- Permite a Oficina añadir un pedido (que todavía no está en ninguna ruta) a una ruta ya
-- planificada, incluso si ya salió a reparto -- se le avisa al chofer con una nota.
-- Permite tambien retirar una parada en cualquier momento (antes solo se podia antes de salir),
-- con una nota explicando el motivo: la parada ya no cuenta en el total ni en el peso, pero sigue
-- apareciendo en la lista del chofer (en gris, "Retirado") para que no se pierda el historial.

ALTER TABLE public.pedidos ADD COLUMN IF NOT EXISTS ruta_removed_at timestamptz;
ALTER TABLE public.pedidos ADD COLUMN IF NOT EXISTS ruta_removed_reason text;
ALTER TABLE public.pedidos ADD COLUMN IF NOT EXISTS ruta_added_note text;

CREATE OR REPLACE FUNCTION public.add_role_ruta_stop(p_pedido_id integer, p_ruta_id integer, p_note text DEFAULT NULL) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE ctx record; ped record; dest record; t record; v_weight numeric; v_next int;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('oficina', 'admin') THEN RAISE EXCEPTION 'No autorizado'; END IF;
  SELECT * INTO ped FROM pedidos WHERE id = p_pedido_id AND user_id = ctx.target_user_id;
  IF ped IS NULL THEN RAISE EXCEPTION 'Pedido no encontrado'; END IF;
  IF ped.ruta_id IS NOT NULL THEN RAISE EXCEPTION 'Ese pedido ya está en una ruta'; END IF;
  IF ped.status <> 'listo_despacho' THEN RAISE EXCEPTION 'Solo se puede añadir un pedido que ya esté listo para despacho'; END IF;
  SELECT * INTO dest FROM rutas WHERE id = p_ruta_id AND user_id = ctx.target_user_id;
  IF dest IS NULL THEN RAISE EXCEPTION 'Ruta no encontrada'; END IF;
  IF EXISTS (SELECT 1 FROM pedidos WHERE ruta_id = p_ruta_id AND ruta_removed_at IS NULL)
     AND NOT EXISTS (SELECT 1 FROM pedidos WHERE ruta_id = p_ruta_id AND ruta_removed_at IS NULL AND status <> 'entregado') THEN
    RAISE EXCEPTION 'Esa ruta ya entregó todas sus paradas, no se le pueden agregar clientes';
  END IF;
  IF dest.truck_id IS NOT NULL THEN
    SELECT * INTO t FROM trucks WHERE id = dest.truck_id;
    IF FOUND THEN
      SELECT COALESCE(sum(pedido_weight_kg(p.id)), 0) + pedido_weight_kg(p_pedido_id) INTO v_weight
      FROM pedidos p WHERE p.ruta_id = p_ruta_id AND p.ruta_removed_at IS NULL;
      IF v_weight > t.capacity_kg THEN
        RAISE EXCEPTION 'Se superó la capacidad del camión (% kg de % kg)', round(v_weight, 2), round(t.capacity_kg, 2);
      END IF;
    END IF;
  END IF;
  SELECT COALESCE(max(stop_number), 0) + 1 INTO v_next FROM pedidos WHERE ruta_id = p_ruta_id;
  UPDATE pedidos SET ruta_id = p_ruta_id, driver_id = dest.driver_id, stop_number = v_next,
    ruta_added_note = NULLIF(btrim(COALESCE(p_note, '')), ''), ruta_removed_at = NULL, ruta_removed_reason = NULL
  WHERE id = p_pedido_id;
  UPDATE rutas SET route_info = NULL WHERE id = p_ruta_id;
  PERFORM notify_ruta_driver(dest.driver_id, '📦 Pedido agregado a tu ruta',
    'Pedido #' || ped.id || ' · ' || COALESCE(ped.client_name, '') || COALESCE(' — ' || NULLIF(btrim(COALESCE(p_note, '')), ''), ''),
    'ruta_add_' || p_ruta_id || '_' || ped.id);
END $$;
REVOKE ALL ON FUNCTION public.add_role_ruta_stop(integer, integer, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.add_role_ruta_stop(integer, integer, text) TO authenticated;

CREATE OR REPLACE FUNCTION public.remove_role_ruta_stop(p_ruta_id integer, p_pedido_id integer, p_reason text DEFAULT NULL) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE ctx record; ped record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx
  FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('oficina', 'admin') THEN RAISE EXCEPTION 'No autorizado'; END IF;

  SELECT * INTO ped FROM pedidos WHERE id = p_pedido_id AND user_id = ctx.target_user_id AND ruta_id = p_ruta_id;
  IF ped IS NULL THEN RAISE EXCEPTION 'Pedido no encontrado en esa ruta'; END IF;
  IF ped.ruta_removed_at IS NOT NULL THEN RAISE EXCEPTION 'Esa parada ya estaba retirada'; END IF;
  IF ped.status = 'entregado' THEN RAISE EXCEPTION 'No se puede retirar un pedido ya entregado'; END IF;

  UPDATE pedidos SET ruta_removed_at = now(), ruta_removed_reason = NULLIF(btrim(COALESCE(p_reason, '')), '') WHERE id = p_pedido_id;
  PERFORM notify_ruta_driver(ped.driver_id, '📦 Pedido retirado de tu ruta',
    'Pedido #' || ped.id || ' · ' || COALESCE(ped.client_name, '') || COALESCE(' — ' || NULLIF(btrim(COALESCE(p_reason, '')), ''), ''),
    'ruta_rm_' || p_ruta_id || '_' || ped.id);
END;
$$;

CREATE OR REPLACE FUNCTION public.get_role_ruta_stops(p_ruta_id integer) RETURNS TABLE(pedido_id integer, stop_number integer, status text, client_name text, client_address text, client_lat double precision, client_lng double precision, total numeric, removed_at timestamptz, removed_reason text, added_note text)
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE ctx record; ruta record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx
  FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('despachador', 'admin') THEN RETURN; END IF;

  SELECT * INTO ruta FROM rutas WHERE rutas.id = p_ruta_id AND rutas.user_id = ctx.target_user_id AND (rutas.driver_id = auth.uid() OR ctx.role = 'admin');
  IF ruta IS NULL THEN RETURN; END IF;

  RETURN QUERY
  SELECT p.id, p.stop_number, p.status, p.client_name, COALESCE(c.delivery_address, c.address), c.lat, c.lng, p.total, p.ruta_removed_at, p.ruta_removed_reason, p.ruta_added_note
  FROM pedidos p
  LEFT JOIN clients c ON c.id = p.client_id
  WHERE p.ruta_id = p_ruta_id
  ORDER BY p.stop_number NULLS LAST, p.id;
END;
$$;

CREATE OR REPLACE FUNCTION public.get_role_ruta_stops_oficina(p_ruta_id integer) RETURNS TABLE(pedido_id integer, stop_number integer, status text, client_name text, client_address text, client_lat double precision, client_lng double precision, total numeric, delivered_at timestamp with time zone, delivery_photo_url text, delivery_reference text, client_phone text, driver_name text, delivery_signature_url text, delivery_received_by text, removed_at timestamptz, removed_reason text, added_note text)
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE ctx record; ruta record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx
  FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('oficina', 'admin') THEN RETURN; END IF;

  SELECT * INTO ruta FROM rutas WHERE rutas.id = p_ruta_id AND rutas.user_id = ctx.target_user_id;
  IF ruta IS NULL THEN RETURN; END IF;

  RETURN QUERY
  SELECT p.id, p.stop_number, p.status, p.client_name, COALESCE(c.delivery_address, c.address), c.lat, c.lng, p.total, p.delivered_at, p.delivery_photo_url, p.delivery_reference, COALESCE(p.client_phone, c.phone),
         (SELECT ra.display_name FROM role_accounts ra WHERE ra.account_id = p.driver_id), p.delivery_signature_url, p.delivery_received_by, p.ruta_removed_at, p.ruta_removed_reason, p.ruta_added_note
  FROM pedidos p
  LEFT JOIN clients c ON c.id = p.client_id
  WHERE p.ruta_id = p_ruta_id
  ORDER BY p.stop_number NULLS LAST, p.id;
END;
$$;

CREATE OR REPLACE FUNCTION public.get_role_rutas() RETURNS TABLE(id integer, fecha date, status text, total_paradas bigint, paradas_entregadas bigint, zonas text, paradas_en_ruta bigint)
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('despachador', 'admin') THEN RETURN; END IF;
  RETURN QUERY
  SELECT r.id, r.fecha, r.status, count(p.id), count(p.id) FILTER (WHERE p.status = 'entregado'), (SELECT string_agg(DISTINCT z.name, ', ' ORDER BY z.name)
            FROM pedidos pz JOIN clients cz ON cz.id = pz.client_id JOIN zones z ON z.id = cz.zone_id
            WHERE pz.ruta_id = r.id AND pz.ruta_removed_at IS NULL), count(p.id) FILTER (WHERE p.status = 'en_ruta')
  FROM rutas r JOIN pedidos p ON p.ruta_id = r.id AND p.ruta_removed_at IS NULL
  WHERE r.user_id = ctx.target_user_id AND (r.driver_id = auth.uid() OR ctx.role = 'admin')
  GROUP BY r.id, r.fecha, r.status
  ORDER BY r.fecha DESC;
END; $$;

CREATE OR REPLACE FUNCTION public.get_role_rutas_all() RETURNS TABLE(id integer, fecha date, status text, driver_name text, total_paradas bigint, paradas_entregadas bigint, zonas text, truck_name text, truck_plate text, weight_kg numeric, capacity_kg numeric, truck_id bigint, driver_id uuid, paradas_en_ruta bigint)
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
       DECLARE ctx record;
       BEGIN
         SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
         IF ctx IS NULL OR ctx.role NOT IN ('oficina', 'admin') THEN RETURN; END IF;
         RETURN QUERY
         SELECT r.id, r.fecha, r.status, d.display_name, count(p.id), count(p.id) FILTER (WHERE p.status = 'entregado'),
                (SELECT string_agg(DISTINCT z.name, ', ' ORDER BY z.name) FROM pedidos pz JOIN clients cz ON cz.id = pz.client_id JOIN zones z ON z.id = cz.zone_id WHERE pz.ruta_id = r.id AND pz.ruta_removed_at IS NULL),
                tk.name, tk.plate, COALESCE(sum(pedido_weight_kg(p.id)), 0), tk.capacity_kg, r.truck_id, r.driver_id, count(p.id) FILTER (WHERE p.status = 'en_ruta')
         FROM rutas r
         LEFT JOIN role_accounts d ON d.account_id = r.driver_id
         LEFT JOIN trucks tk ON tk.id = r.truck_id
         LEFT JOIN pedidos p ON p.ruta_id = r.id AND p.ruta_removed_at IS NULL
         WHERE r.user_id = ctx.target_user_id
         GROUP BY r.id, r.fecha, r.status, d.display_name, tk.name, tk.plate, tk.capacity_kg
         ORDER BY r.fecha DESC, r.id DESC;
       END; $$;
