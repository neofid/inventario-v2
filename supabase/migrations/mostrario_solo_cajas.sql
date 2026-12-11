-- Al mostrario solo se pasan cajas completas (múltiplos de las unidades por caja).
CREATE OR REPLACE FUNCTION public.mostrario_transfer(p_product bigint, p_units integer, p_dir text, p_note text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_owner uuid; v_main integer; v_mos integer; v_note text; v_box integer;
BEGIN
  SELECT ra.target_user_id INTO v_owner FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active AND ra.role IN ('oficina', 'admin');
  IF v_owner IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF p_units IS NULL OR p_units <= 0 THEN RAISE EXCEPTION 'Escribe cuántas unidades'; END IF;
  IF p_dir NOT IN ('to_mostrario', 'to_principal') THEN RAISE EXCEPTION 'Dirección no válida'; END IF;
  -- al mostrario solo se pasan cajas completas, para no descuadrar el inventario de cajas del almacén principal
  IF p_dir = 'to_mostrario' THEN
    SELECT GREATEST(COALESCE(units_per_box, 1), 1) INTO v_box FROM products WHERE id = p_product AND user_id = v_owner;
    IF v_box > 1 AND p_units % v_box <> 0 THEN RAISE EXCEPTION 'Al mostrario solo se pasan cajas completas: múltiplos de % unidades', v_box; END IF;
  END IF;
  SELECT quantity INTO v_main FROM products WHERE id = p_product AND user_id = v_owner FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Producto no encontrado'; END IF;
  INSERT INTO mostrario_stock (product_id, user_id, quantity) VALUES (p_product, v_owner, 0) ON CONFLICT (product_id) DO NOTHING;
  SELECT quantity INTO v_mos FROM mostrario_stock WHERE product_id = p_product FOR UPDATE;
  v_note := COALESCE(NULLIF(btrim(COALESCE(p_note, '')), ''), CASE WHEN p_dir = 'to_mostrario' THEN 'Transferencia del almacén principal al mostrario' ELSE 'Transferencia del mostrario al almacén principal' END);
  IF p_dir = 'to_mostrario' THEN
    IF v_main < p_units THEN RAISE EXCEPTION 'En el almacén principal solo hay % unidades', v_main; END IF;
    UPDATE products SET quantity = quantity - p_units, updated_at = now() WHERE id = p_product;
    UPDATE mostrario_stock SET quantity = quantity + p_units WHERE product_id = p_product;
    INSERT INTO stock_movements (product_id, quantity_change, type, notes, user_id) VALUES (p_product, -p_units, 'Ajuste', v_note, v_owner);
    INSERT INTO stock_movements (product_id, quantity_change, type, notes, user_id, warehouse) VALUES (p_product, p_units, 'Ajuste', v_note, v_owner, 'mostrario');
  ELSE
    IF v_mos < p_units THEN RAISE EXCEPTION 'En el mostrario solo hay % unidades', v_mos; END IF;
    UPDATE mostrario_stock SET quantity = quantity - p_units WHERE product_id = p_product;
    UPDATE products SET quantity = quantity + p_units, updated_at = now() WHERE id = p_product;
    INSERT INTO stock_movements (product_id, quantity_change, type, notes, user_id, warehouse) VALUES (p_product, -p_units, 'Ajuste', v_note, v_owner, 'mostrario');
    INSERT INTO stock_movements (product_id, quantity_change, type, notes, user_id) VALUES (p_product, p_units, 'Ajuste', v_note, v_owner);
  END IF;
END $function$
;
