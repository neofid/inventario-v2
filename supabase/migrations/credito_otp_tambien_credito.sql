-- Cliente con restricción de crédito: ahora se puede facturar a crédito también (no solo de contado), siempre con el código OTP de un autorizador.
CREATE OR REPLACE FUNCTION public.approve_role_pedido(p_pedido_id integer, p_client_id bigint, p_client_name text, p_client_rif text, p_client_phone text, p_client_address text, p_credit_limit numeric, p_override boolean DEFAULT false, p_override_note text DEFAULT NULL::text, p_code_id uuid DEFAULT NULL::uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  ctx record;
  cur record;
  final_client_id bigint := p_client_id;
  rules record; reasons text[]; v_override boolean := false;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx
  FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
  SELECT * INTO rules FROM credit_rules_for(ctx.target_user_id);
  IF ctx.role NOT IN ('oficina', 'admin') AND NOT (ctx.role = ANY(rules.override_roles)) THEN RAISE EXCEPTION 'No autorizado'; END IF;

  SELECT * INTO cur FROM pedidos WHERE id = p_pedido_id AND user_id = ctx.target_user_id;
  IF cur IS NULL THEN RAISE EXCEPTION 'Pedido no encontrado'; END IF;
  IF cur.status != 'nuevo' THEN RAISE EXCEPTION 'El pedido ya no esta en estado Nuevo'; END IF;

  -- si el RIF ya pertenece a un cliente de esta empresa, se usa ese cliente (no se crea otro: el RIF es único)
  IF final_client_id IS NULL AND norm_rif(p_client_rif) <> '' THEN
    SELECT c.id INTO final_client_id FROM clients c
     WHERE c.user_id = ctx.target_user_id AND norm_rif(c.rif) = norm_rif(p_client_rif)
       AND (c.seller_id IS NOT DISTINCT FROM cur.seller_id OR ctx.role IN ('oficina', 'admin')) LIMIT 1;
  END IF;
  IF final_client_id IS NULL THEN
    INSERT INTO clients (user_id, name, rif, phone, address, delivery_address, credit_limit, seller_id)
    VALUES (ctx.target_user_id, p_client_name, p_client_rif, p_client_phone, p_client_address, p_client_address, p_credit_limit, cur.seller_id)
    RETURNING id INTO final_client_id;
  ELSE
    UPDATE clients SET
      name = COALESCE(p_client_name, name),
      rif = COALESCE(p_client_rif, rif),
      phone = COALESCE(p_client_phone, phone),
      address = COALESCE(p_client_address, address),
      credit_limit = CASE WHEN public.can_edit_client_credit() THEN p_credit_limit ELSE credit_limit END
    WHERE id = final_client_id AND user_id = ctx.target_user_id;
  END IF;

  -- Cliente con restricción de crédito (facturas pendientes de más, vencidas, muy antiguas o sobre su límite):
  --  * a crédito NO se aprueba (no hay excepción);
  --  * de contado SÍ, pero solo con la autorización por código OTP de uno de los autorizadores (Configuración > Seguridad).
  reasons := credit_check_reasons(ctx.target_user_id, final_client_id, cur.total, true);
  -- con restricción de crédito, a crédito o de contado se puede facturar igual, siempre con el código OTP de un autorizador
  IF COALESCE(array_length(reasons, 1), 0) > 0 THEN
    PERFORM public._pedido_use_code(p_code_id, p_pedido_id);
    v_override := true;
    p_override_note := COALESCE(NULLIF(btrim(COALESCE(p_override_note, '')), ''),
      (CASE WHEN COALESCE(cur.payment_type, 'credito') = 'credito' THEN 'Crédito autorizado con código' ELSE 'Contado autorizado con código' END))
      || ' (restricción: ' || array_to_string(reasons, ' · ') || ')';
  END IF;

  UPDATE pedidos SET
    credit_override_by = CASE WHEN v_override THEN auth.uid() ELSE credit_override_by END,
    credit_override_note = CASE WHEN v_override THEN btrim(p_override_note) ELSE credit_override_note END,
    credit_override_at = CASE WHEN v_override THEN now() ELSE credit_override_at END,
    status = 'aprobado',
    client_id = final_client_id,
    client_name = p_client_name,
    client_rif = p_client_rif,
    client_phone = p_client_phone,
    approved_by = auth.uid(),
    approved_at = now()
  WHERE id = p_pedido_id;
END;
$function$
;

CREATE OR REPLACE FUNCTION public.mostrario_sale(p_client_id bigint, p_items jsonb, p_credit boolean, p_credit_days integer DEFAULT 30, p_payment_method text DEFAULT NULL::text, p_seller_id bigint DEFAULT NULL::bigint, p_code_id uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; cl record; el jsonb; pr record; v_qty integer; v_price numeric; v_mos integer; v_num integer; v_pid text; v_total numeric := 0; v_days integer; v_seller bigint; v_office bigint; v_n integer := 0; v_reasons text[];
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active AND ra.role IN ('oficina', 'admin');
  IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
  SELECT * INTO cl FROM clients WHERE id = p_client_id AND user_id = ctx.target_user_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Elige un cliente'; END IF;
  IF p_items IS NULL OR jsonb_array_length(p_items) = 0 THEN RAISE EXCEPTION 'Agrega al menos un producto'; END IF;
  v_days := CASE WHEN p_credit THEN COALESCE(p_credit_days, 30) ELSE 0 END;
  IF p_credit AND (v_days < 1 OR v_days > 365) THEN RAISE EXCEPTION 'Los días de crédito deben estar entre 1 y 365'; END IF;
  IF p_credit AND v_days > 30 AND ctx.role <> 'admin' THEN RAISE EXCEPTION 'Solo hasta 30 días de crédito. Un administrador puede ampliarlo.'; END IF;
  v_seller := COALESCE(p_seller_id, cl.seller_id);
  v_reasons := credit_check_reasons(ctx.target_user_id, p_client_id,
                 (SELECT COALESCE(sum((e.value->>'quantity')::numeric * (e.value->>'unit_price')::numeric), 0) FROM jsonb_array_elements(p_items) e), true);
  IF COALESCE(array_length(v_reasons, 1), 0) > 0 THEN
    PERFORM public._pedido_use_code(p_code_id, p_client_id);
  END IF;
  -- las unidades detalladas del mostrario solo las factura Oficina o un administrador (arriba); el vendedor de la venta puede ser el del cliente
  PERFORM pg_advisory_xact_lock(hashtext('sale_number:' || ctx.target_user_id::text));
  SELECT COALESCE(max(sale_number), 0) + 1 INTO v_num FROM stock_movements WHERE user_id = ctx.target_user_id AND type = 'Salida' AND sale_number IS NOT NULL;
  v_pid := (floor(extract(epoch FROM clock_timestamp()) * 1000))::bigint::text;
  FOR el IN SELECT * FROM jsonb_array_elements(p_items) LOOP
    v_qty := (el->>'quantity')::integer;
    v_price := (el->>'unit_price')::numeric;
    IF v_qty IS NULL OR v_qty <= 0 THEN RAISE EXCEPTION 'Cantidad no válida'; END IF;
    IF v_price IS NULL OR v_price < 0 THEN RAISE EXCEPTION 'Precio no válido'; END IF;
    SELECT * INTO pr FROM products WHERE id = (el->>'product_id')::bigint AND user_id = ctx.target_user_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Producto no encontrado'; END IF;
    SELECT quantity INTO v_mos FROM mostrario_stock WHERE product_id = pr.id FOR UPDATE;
    IF COALESCE(v_mos, 0) < v_qty THEN RAISE EXCEPTION 'En el mostrario solo hay % unidades de %', COALESCE(v_mos, 0), pr.name; END IF;
    UPDATE mostrario_stock SET quantity = quantity - v_qty WHERE product_id = pr.id;
    INSERT INTO stock_movements (product_id, quantity_change, type, notes, timestamp, client_id, unit_price, cost_at_sale, purchase_id, sale_number, payment_method, seller_id, user_id, warehouse)
    VALUES (pr.id, -v_qty, 'Salida', 'Venta|mode:unidad|mostrario', now(), p_client_id, v_price, pr.average_cost, v_pid, v_num, NULLIF(btrim(COALESCE(p_payment_method, '')), ''), v_seller, ctx.target_user_id, 'mostrario');
    v_total := v_total + v_qty * v_price;
    v_n := v_n + 1;
  END LOOP;
  INSERT INTO cuentas_por_cobrar (user_id, purchase_id, sale_number, client_id, client_name, client_rif, total_amount, paid_amount, credit_days, issue_date, due_date, status, seller_id, payment_type)
  VALUES (ctx.target_user_id, v_pid, v_num, p_client_id, cl.name, cl.rif, round(v_total, 2), 0, v_days, now(), now() + make_interval(days => v_days), 'pendiente', v_seller, CASE WHEN p_credit THEN 'credito' ELSE 'contado' END);
  RETURN jsonb_build_object('sale_number', v_num, 'purchase_id', v_pid, 'total', round(v_total, 2), 'lines', v_n);
END $function$
;
