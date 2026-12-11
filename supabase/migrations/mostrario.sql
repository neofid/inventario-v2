-- Mostrario: segundo almacén que solo guarda unidades sueltas (detallados). Se alimenta con transferencias desde el almacén principal.
-- Solo oficina y administrador lo ven y lo mueven (todo pasa por funciones: la tabla no tiene acceso directo).
CREATE TABLE IF NOT EXISTS mostrario_stock (
  product_id bigint PRIMARY KEY REFERENCES products(id) ON DELETE CASCADE,
  user_id uuid NOT NULL,
  quantity integer NOT NULL DEFAULT 0 CHECK (quantity >= 0)
);
ALTER TABLE mostrario_stock ENABLE ROW LEVEL SECURITY;
ALTER TABLE stock_movements ADD COLUMN IF NOT EXISTS warehouse text;

CREATE OR REPLACE FUNCTION can_mostrario() RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
  SELECT EXISTS (SELECT 1 FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active AND ra.role IN ('oficina', 'admin'))
$$;

CREATE OR REPLACE FUNCTION get_mostrario() RETURNS TABLE(product_id bigint, sku text, name text, marca text, units_per_box integer, price numeric, average_cost numeric, active boolean, principal integer, mostrario integer)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE v_owner uuid;
BEGIN
  SELECT ra.target_user_id INTO v_owner FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active AND ra.role IN ('oficina', 'admin');
  IF v_owner IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
  RETURN QUERY SELECT p.id::bigint, p.sku, p.name, p.marca, COALESCE(p.units_per_box, 1), p.price::numeric, p.average_cost::numeric, p.active, p.quantity::integer, COALESCE(m.quantity, 0)
    FROM products p LEFT JOIN mostrario_stock m ON m.product_id = p.id WHERE p.user_id = v_owner ORDER BY p.sku;
END $$;

-- Mueve unidades entre el almacén principal y el mostrario (p_dir: 'to_mostrario' | 'to_principal'). El costo no cambia.
CREATE OR REPLACE FUNCTION mostrario_transfer(p_product bigint, p_units integer, p_dir text, p_note text DEFAULT NULL) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE v_owner uuid; v_main integer; v_mos integer; v_note text;
BEGIN
  SELECT ra.target_user_id INTO v_owner FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active AND ra.role IN ('oficina', 'admin');
  IF v_owner IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF p_units IS NULL OR p_units <= 0 THEN RAISE EXCEPTION 'Escribe cuántas unidades'; END IF;
  IF p_dir NOT IN ('to_mostrario', 'to_principal') THEN RAISE EXCEPTION 'Dirección no válida'; END IF;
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
END $$;
GRANT EXECUTE ON FUNCTION can_mostrario() TO authenticated;
GRANT EXECUTE ON FUNCTION get_mostrario() TO authenticated;
GRANT EXECUTE ON FUNCTION mostrario_transfer(bigint, integer, text, text) TO authenticated;
