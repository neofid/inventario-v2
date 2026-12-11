-- Corrige la jerarquía del mostrario: un vendedor NUNCA intercambia directo
-- con el Almacén Principal. El flujo real es en cadena:
--   Almacén Principal  <->  Mostrario detallados (general)  <->  Vendedor
-- Solo el primer tramo (Principal <-> Mostrario detallados) exige cajas
-- completas (múltiplos de las unidades por caja), en los dos sentidos.
-- El segundo tramo (Mostrario detallados <-> Vendedor) es libre, cualquier
-- cantidad: los dos lados ya son unidades sueltas.

CREATE OR REPLACE FUNCTION public.mostrario_transfer(p_product bigint, p_units integer, p_dir text, p_note text DEFAULT NULL::text, p_seller_id bigint DEFAULT NULL::bigint)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE v_owner uuid; v_main integer; v_gen integer; v_seller_qty integer; v_note text; v_box integer; v_seller_name text;
BEGIN
  SELECT ra.target_user_id INTO v_owner FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active AND ra.role IN ('oficina', 'admin');
  IF v_owner IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF p_units IS NULL OR p_units <= 0 THEN RAISE EXCEPTION 'Escribe cuántas unidades'; END IF;
  IF p_dir NOT IN ('to_mostrario', 'to_principal') THEN RAISE EXCEPTION 'Dirección no válida'; END IF;
  IF p_seller_id IS NOT NULL THEN
    SELECT name INTO v_seller_name FROM sellers WHERE id = p_seller_id AND user_id = v_owner;
    IF v_seller_name IS NULL THEN RAISE EXCEPTION 'Vendedor no encontrado'; END IF;
  END IF;

  -- asegura que existan las filas de stock (general y, si aplica, la del vendedor)
  INSERT INTO mostrario_stock (product_id, user_id, quantity, seller_id) VALUES (p_product, v_owner, 0, NULL)
    ON CONFLICT (product_id) WHERE seller_id IS NULL DO NOTHING;
  IF p_seller_id IS NOT NULL THEN
    INSERT INTO mostrario_stock (product_id, user_id, quantity, seller_id) VALUES (p_product, v_owner, 0, p_seller_id)
      ON CONFLICT (product_id, seller_id) WHERE seller_id IS NOT NULL DO NOTHING;
  END IF;

  SELECT quantity INTO v_main FROM products WHERE id = p_product AND user_id = v_owner FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Producto no encontrado'; END IF;
  SELECT quantity INTO v_gen FROM mostrario_stock WHERE product_id = p_product AND seller_id IS NULL FOR UPDATE;
  IF p_seller_id IS NOT NULL THEN
    SELECT quantity INTO v_seller_qty FROM mostrario_stock WHERE product_id = p_product AND seller_id = p_seller_id FOR UPDATE;
  END IF;

  IF p_seller_id IS NULL THEN
    -- Tramo 1: Almacén Principal <-> Mostrario detallados (general). Solo cajas completas, en los dos sentidos.
    SELECT GREATEST(COALESCE(units_per_box, 1), 1) INTO v_box FROM products WHERE id = p_product AND user_id = v_owner;
    IF v_box > 1 AND p_units % v_box <> 0 THEN
      RAISE EXCEPTION 'Solo se pasan cajas completas: múltiplos de % unidades', v_box;
    END IF;
    v_note := COALESCE(NULLIF(btrim(COALESCE(p_note, '')), ''),
      CASE WHEN p_dir = 'to_mostrario' THEN 'Transferencia del almacén principal al mostrario detallados'
           ELSE 'Transferencia del mostrario detallados al almacén principal' END);
    IF p_dir = 'to_mostrario' THEN
      IF v_main < p_units THEN RAISE EXCEPTION 'En el almacén principal solo hay % unidades', v_main; END IF;
      UPDATE products SET quantity = quantity - p_units, updated_at = now() WHERE id = p_product;
      UPDATE mostrario_stock SET quantity = quantity + p_units WHERE product_id = p_product AND seller_id IS NULL;
      INSERT INTO stock_movements (product_id, quantity_change, type, notes, user_id) VALUES (p_product, -p_units, 'Ajuste', v_note, v_owner);
      INSERT INTO stock_movements (product_id, quantity_change, type, notes, user_id, warehouse) VALUES (p_product, p_units, 'Ajuste', v_note, v_owner, 'mostrario');
    ELSE
      IF COALESCE(v_gen, 0) < p_units THEN RAISE EXCEPTION 'En el mostrario detallados solo hay % unidades', COALESCE(v_gen, 0); END IF;
      UPDATE mostrario_stock SET quantity = quantity - p_units WHERE product_id = p_product AND seller_id IS NULL;
      UPDATE products SET quantity = quantity + p_units, updated_at = now() WHERE id = p_product;
      INSERT INTO stock_movements (product_id, quantity_change, type, notes, user_id, warehouse) VALUES (p_product, -p_units, 'Ajuste', v_note, v_owner, 'mostrario');
      INSERT INTO stock_movements (product_id, quantity_change, type, notes, user_id) VALUES (p_product, p_units, 'Ajuste', v_note, v_owner);
    END IF;
  ELSE
    -- Tramo 2: Mostrario detallados (general) <-> vendedor. Cualquier cantidad (ya son unidades sueltas de los dos lados).
    v_note := COALESCE(NULLIF(btrim(COALESCE(p_note, '')), ''),
      CASE WHEN p_dir = 'to_mostrario' THEN 'Entrega de muestras del mostrario detallados a ' || v_seller_name
           ELSE v_seller_name || ' devuelve muestras al mostrario detallados' END);
    IF p_dir = 'to_mostrario' THEN
      IF COALESCE(v_gen, 0) < p_units THEN RAISE EXCEPTION 'En el mostrario detallados solo hay % unidades', COALESCE(v_gen, 0); END IF;
      UPDATE mostrario_stock SET quantity = quantity - p_units WHERE product_id = p_product AND seller_id IS NULL;
      UPDATE mostrario_stock SET quantity = quantity + p_units WHERE product_id = p_product AND seller_id = p_seller_id;
      INSERT INTO stock_movements (product_id, quantity_change, type, notes, user_id, warehouse) VALUES (p_product, -p_units, 'Ajuste', v_note, v_owner, 'mostrario');
      INSERT INTO stock_movements (product_id, quantity_change, type, notes, user_id, warehouse, seller_id) VALUES (p_product, p_units, 'Ajuste', v_note, v_owner, 'mostrario', p_seller_id);
    ELSE
      IF COALESCE(v_seller_qty, 0) < p_units THEN RAISE EXCEPTION 'Ese vendedor solo tiene % unidades', COALESCE(v_seller_qty, 0); END IF;
      UPDATE mostrario_stock SET quantity = quantity - p_units WHERE product_id = p_product AND seller_id = p_seller_id;
      UPDATE mostrario_stock SET quantity = quantity + p_units WHERE product_id = p_product AND seller_id IS NULL;
      INSERT INTO stock_movements (product_id, quantity_change, type, notes, user_id, warehouse, seller_id) VALUES (p_product, -p_units, 'Ajuste', v_note, v_owner, 'mostrario', p_seller_id);
      INSERT INTO stock_movements (product_id, quantity_change, type, notes, user_id, warehouse) VALUES (p_product, p_units, 'Ajuste', v_note, v_owner, 'mostrario');
    END IF;
  END IF;
END $$;

-- get_mostrario ahora siempre trae también el total del mostrario GENERAL (aparte
-- de "mostrario", que sigue siendo el del vendedor elegido o el general si no hay
-- vendedor): así, al elegir un vendedor, la pantalla puede mostrar "Mostrario
-- detallados: X u" como contraparte real, en vez del Almacén Principal.
DROP FUNCTION IF EXISTS public.get_mostrario(bigint);

CREATE OR REPLACE FUNCTION public.get_mostrario(p_seller_id bigint DEFAULT NULL::bigint) RETURNS TABLE(product_id bigint, sku text, name text, marca text, units_per_box integer, price numeric, average_cost numeric, active boolean, principal integer, mostrario integer, mostrario_general integer)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE v_owner uuid;
BEGIN
  SELECT ra.target_user_id INTO v_owner FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active AND ra.role IN ('oficina', 'admin');
  IF v_owner IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
  RETURN QUERY SELECT p.id::bigint, p.sku, p.name, p.marca, COALESCE(p.units_per_box, 1), p.price::numeric, p.average_cost::numeric, p.active, p.quantity::integer,
    COALESCE(m.quantity, 0), COALESCE(g.quantity, 0)
    FROM products p
    LEFT JOIN mostrario_stock m ON m.product_id = p.id AND m.seller_id IS NOT DISTINCT FROM p_seller_id
    LEFT JOIN mostrario_stock g ON g.product_id = p.id AND g.seller_id IS NULL
    WHERE p.user_id = v_owner ORDER BY p.sku;
END $$;

GRANT EXECUTE ON FUNCTION public.get_mostrario(bigint) TO authenticated;
