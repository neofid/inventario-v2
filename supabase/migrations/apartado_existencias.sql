-- Apartado de existencias (ver respaldo antes_apartado_existencias para restaurar)

-- Existencia apartada: lo que piden los pedidos que todavía no se facturan (nuevo, aprobado, preparando, preparado), en unidades.
-- La existencia real no cambia: baja al facturar, como siempre.
CREATE OR REPLACE FUNCTION public.product_reserved_units(p_owner uuid, p_product bigint, p_exclude integer DEFAULT NULL)
 RETURNS integer
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT COALESCE(sum(pi.quantity * GREATEST(COALESCE(pr.units_per_box, 1), 1)), 0)::integer
    FROM pedido_items pi
    JOIN pedidos p ON p.id = pi.pedido_id
    JOIN products pr ON pr.id = pi.product_id
   WHERE p.user_id = p_owner AND pi.product_id = p_product
     AND p.status IN ('nuevo', 'aprobado', 'preparando', 'preparado')
     AND (p_exclude IS NULL OR p.id <> p_exclude)
$function$;

-- Apartado por producto, para Oficina, administradores y Almacén (tabla de Inventario)
CREATE OR REPLACE FUNCTION public.get_products_reserved()
 RETURNS TABLE(product_id bigint, reserved integer, pedidos integer)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('oficina', 'admin', 'almacen') THEN RETURN; END IF;
  RETURN QUERY
  SELECT pi.product_id::bigint, sum(pi.quantity * GREATEST(COALESCE(pr.units_per_box, 1), 1))::integer, count(DISTINCT p.id)::integer
    FROM pedido_items pi JOIN pedidos p ON p.id = pi.pedido_id JOIN products pr ON pr.id = pi.product_id
   WHERE p.user_id = ctx.target_user_id AND p.status IN ('nuevo', 'aprobado', 'preparando', 'preparado') AND pi.product_id IS NOT NULL
   GROUP BY pi.product_id;
END $function$;
GRANT EXECUTE ON FUNCTION public.get_products_reserved() TO authenticated;

-- Qué pedidos tienen apartado un producto (quién, cuánto y en qué estado)
CREATE OR REPLACE FUNCTION public.get_product_reservations(p_product bigint)
 RETURNS TABLE(pedido_id integer, status text, client_name text, seller_name text, qty integer, units_per_box integer, created_at timestamptz)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('oficina', 'admin', 'almacen') THEN RETURN; END IF;
  RETURN QUERY
  SELECT p.id, p.status, p.client_name, s.name, pi.quantity, GREATEST(COALESCE(pr.units_per_box, 1), 1), p.created_at
    FROM pedido_items pi JOIN pedidos p ON p.id = pi.pedido_id JOIN products pr ON pr.id = pi.product_id LEFT JOIN sellers s ON s.id = p.seller_id
   WHERE p.user_id = ctx.target_user_id AND pi.product_id = p_product AND p.status IN ('nuevo', 'aprobado', 'preparando', 'preparado')
   ORDER BY p.created_at;
END $function$;
GRANT EXECUTE ON FUNCTION public.get_product_reservations(bigint) TO authenticated;

-- Catálogo de pedidos: el vendedor ve solo lo DISPONIBLE (existencia - apartado) en 'quantity'; Oficina y administradores ven la existencia
-- real en 'quantity' y lo apartado en 'reserved'.
DROP FUNCTION IF EXISTS public.get_role_products();
CREATE OR REPLACE FUNCTION public.get_role_products()
 RETURNS TABLE(id bigint, name text, sku text, price double precision, quantity integer, category text, marca text, min_stock integer, units_per_box integer, image_url text, image_url_2 text, image_url_3 text, weight_kg numeric, reserved integer)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('vendedor', 'oficina', 'admin') THEN RETURN; END IF;
  RETURN QUERY
  SELECT p.id, p.name, p.sku, p.price,
         CASE WHEN ctx.role = 'vendedor' THEN GREATEST(p.quantity - COALESCE(rs.r, 0), 0)::integer ELSE p.quantity END,
         p.category, p.marca, COALESCE(p.min_stock, 0), COALESCE(p.units_per_box, 1),
         p.image_url, p.image_url_2, p.image_url_3, p.weight_kg,
         CASE WHEN ctx.role = 'vendedor' THEN 0 ELSE COALESCE(rs.r, 0)::integer END
  FROM products p
  LEFT JOIN (SELECT pi.product_id, sum(pi.quantity * GREATEST(COALESCE(pr.units_per_box, 1), 1)) AS r
               FROM pedido_items pi JOIN pedidos pd ON pd.id = pi.pedido_id JOIN products pr ON pr.id = pi.product_id
              WHERE pd.user_id = ctx.target_user_id AND pd.status IN ('nuevo', 'aprobado', 'preparando', 'preparado')
              GROUP BY pi.product_id) rs ON rs.product_id = p.id
  WHERE p.user_id = ctx.target_user_id AND p.active = true
  ORDER BY p.sort_order NULLS LAST, p.name;
END; $function$;
GRANT EXECUTE ON FUNCTION public.get_role_products() TO authenticated;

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
  pr record;
  v_box integer;
  v_disp integer;
  v_q integer;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.seller_id INTO ctx
  FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('vendedor', 'admin') THEN
    RAISE EXCEPTION 'No autorizado';
  END IF;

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

  -- Existencia apartada: el producto se bloquea mientras se revisa, así el primer pedido que llega se queda con la existencia
  -- y a los demás se les avisa al momento cuánto queda disponible. Los administradores no tienen este límite.
  IF ctx.role = 'vendedor' THEN
    FOR item IN SELECT e.value FROM jsonb_array_elements(p_items) e ORDER BY (e.value->>'product_id')::bigint LOOP
      SELECT * INTO pr FROM products WHERE id = (item->>'product_id')::bigint AND user_id = ctx.target_user_id FOR UPDATE;
      IF FOUND THEN
        v_box := GREATEST(COALESCE(pr.units_per_box, 1), 1);
        v_q := (item->>'quantity')::integer;
        v_disp := pr.quantity - product_reserved_units(ctx.target_user_id, pr.id, NULL);
        IF v_q * v_box > v_disp THEN
          RAISE EXCEPTION 'Solo % disponible% de "%" (el resto está apartado en otros pedidos). Ajusta la cantidad.',
            CASE WHEN v_box > 1 THEN GREATEST(v_disp, 0) / v_box || ' caja' || CASE WHEN GREATEST(v_disp, 0) / v_box = 1 THEN '' ELSE 's' END
                 ELSE GREATEST(v_disp, 0) || ' unidad' || CASE WHEN GREATEST(v_disp, 0) = 1 THEN '' ELSE 'es' END END,
            CASE WHEN GREATEST(v_disp, 0) / v_box = 1 AND v_box > 1 THEN '' WHEN v_box = 1 AND GREATEST(v_disp, 0) = 1 THEN '' ELSE 's' END,
            COALESCE(pr.name, item->>'product_name');
        END IF;
      END IF;
    END LOOP;
  END IF;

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
$function$
;

CREATE OR REPLACE FUNCTION public.get_role_pedido_demand(p_exclude integer DEFAULT NULL::integer)
 RETURNS TABLE(product_id bigint, qty bigint, pedidos bigint)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx
  FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('oficina', 'admin') THEN RETURN; END IF;
  RETURN QUERY
  SELECT pi.product_id::bigint, sum(pi.quantity)::bigint, count(DISTINCT p.id)::bigint
  FROM pedido_items pi JOIN pedidos p ON p.id = pi.pedido_id
  WHERE p.user_id = ctx.target_user_id AND p.status IN ('nuevo', 'aprobado', 'preparando', 'preparado')
    AND (p_exclude IS NULL OR p.id <> p_exclude) AND pi.product_id IS NOT NULL
  GROUP BY pi.product_id;
END; $function$
;
