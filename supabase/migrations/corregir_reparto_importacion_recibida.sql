-- Corregir el reparto de gastos (igual por unidad / proporcional al valor) de una importación YA RECIBIDA. Solo el administrador.
-- Recalcula el costo con gastos de cada producto de la importación, el costo promedio del inventario y el movimiento de entrada,
-- conservando los gastos tal como estaban al recibir (cambia solo la forma de repartirlos).
-- Si algún producto tuvo otra entrada después de esta importación, no se corrige solo (el promedio ya mezcla compras).
CREATE OR REPLACE FUNCTION public.set_received_import_reparto(p_id bigint, p_reparto text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; im record; it record; v_units bigint; v_exp numeric; v_inv numeric; v_old numeric; v_new numeric; v_q integer; v_oq numeric; v_avg double precision; v_navg double precision; v_ent record; v_after numeric;
        v_val_before numeric := 0; v_val_after numeric := 0; v_n integer := 0;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.display_name INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role <> 'admin' THEN RAISE EXCEPTION 'Solo el administrador puede corregir el reparto de una importación recibida'; END IF;
  IF p_reparto NOT IN ('igual', 'proporcional') THEN RAISE EXCEPTION 'Reparto no válido'; END IF;
  SELECT * INTO im FROM imports WHERE id = p_id AND user_id = ctx.target_user_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Importación no encontrada'; END IF;
  IF im.status <> 'recibida' THEN RAISE EXCEPTION 'Esta importación todavía no está recibida: cambia el reparto desde el formulario'; END IF;
  IF im.reparto = p_reparto THEN RETURN jsonb_build_object('cambios', 0, 'mensaje', 'Ya tenía ese reparto'); END IF;
  SELECT COALESCE(sum(quantity), 0), COALESCE(sum(quantity * unit_cost), 0) INTO v_units, v_inv FROM import_items WHERE import_id = p_id;
  IF v_units <= 0 OR im.extra_per_unit IS NULL THEN RAISE EXCEPTION 'La importación no tiene los datos de la recepción'; END IF;
  v_exp := im.extra_per_unit * v_units; -- gastos tal como estaban al recibir

  FOR it IN SELECT * FROM import_items WHERE import_id = p_id ORDER BY id LOOP
    v_old := COALESCE(it.landed_unit_cost, 0);
    v_new := CASE WHEN p_reparto = 'proporcional' AND v_inv > 0 THEN it.unit_cost * (1 + v_exp / v_inv) ELSE it.unit_cost + im.extra_per_unit END;
    SELECT s.* INTO v_ent FROM stock_movements s WHERE s.purchase_id = 'imp-' || p_id AND s.product_id = it.product_id AND s.type = 'Entrada' ORDER BY s.id LIMIT 1;
    IF NOT FOUND THEN RAISE EXCEPTION 'No encuentro la entrada al inventario de %', it.product_name; END IF;
    IF EXISTS (SELECT 1 FROM stock_movements s WHERE s.product_id = it.product_id AND s.type = 'Entrada' AND s.id > v_ent.id) THEN
      RAISE EXCEPTION 'El producto % tuvo otra entrada de inventario después de esta importación: no se puede corregir automáticamente', it.product_name;
    END IF;
    SELECT quantity, COALESCE(average_cost, 0) INTO v_q, v_avg FROM products WHERE id = it.product_id AND user_id = ctx.target_user_id FOR UPDATE;
    -- existencia que había justo antes de recibir: la de hoy menos lo que entró y menos los movimientos posteriores
    v_oq := v_q - it.quantity - COALESCE((SELECT sum(s.quantity_change) FROM stock_movements s WHERE s.product_id = it.product_id AND s.id > v_ent.id), 0);
    v_after := GREATEST(v_oq, 0) + it.quantity;  -- existencia justo después de recibir
    v_navg := CASE WHEN v_oq <= 0 THEN v_new ELSE v_avg + it.quantity * (v_new - v_old) / v_after END;
    v_val_before := v_val_before + v_q * v_avg;
    v_val_after := v_val_after + v_q * v_navg;
    UPDATE products SET average_cost = v_navg, updated_at = now() WHERE id = it.product_id;
    UPDATE stock_movements SET unit_price = v_new, notes = 'Importación N°' || p_id || ' (gastos repartidos: ' || round(v_new - it.unit_cost, 4) || ' por unidad, reparto ' || p_reparto || ')' WHERE id = v_ent.id;
    UPDATE import_items SET landed_unit_cost = v_new WHERE id = it.id;
    v_n := v_n + 1;
  END LOOP;
  UPDATE imports SET reparto = p_reparto WHERE id = p_id;
  INSERT INTO import_log (import_id, kind, detail, by_name)
  VALUES (p_id, 'reparto', jsonb_build_object('reparto', p_reparto, 'corregido_despues_de_recibir', true, 'productos', v_n, 'valor_inventario_antes', round(v_val_before, 2), 'valor_inventario_despues', round(v_val_after, 2)), COALESCE(ctx.display_name, 'Administrador'));
  RETURN jsonb_build_object('cambios', v_n, 'reparto', p_reparto, 'valor_inventario_antes', round(v_val_before, 2), 'valor_inventario_despues', round(v_val_after, 2));
END $function$;
REVOKE ALL ON FUNCTION public.set_received_import_reparto(bigint, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_received_import_reparto(bigint, text) TO authenticated;
