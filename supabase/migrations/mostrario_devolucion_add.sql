-- Una venta facturada desde el Mostrario detallados (mostrario_sale) descuenta de mostrario_stock, no de
-- products.quantity. Su devolución debe reingresar ahí mismo -- al mostrario general (seller_id NULL),
-- igual que cuando se factura sin indicar un vendedor de origen -- y no al Almacén Principal, que es una
-- existencia aparte. Deja también su propio movimiento (warehouse='mostrario') para que quede en el
-- historial de esa cuenta, igual que una transferencia.
CREATE OR REPLACE FUNCTION public.mostrario_devolucion_add(p_product bigint, p_units integer, p_note text DEFAULT NULL::text)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE v_owner uuid; v_note text;
BEGIN
  SELECT ra.target_user_id INTO v_owner FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active AND ra.role IN ('oficina', 'admin');
  IF v_owner IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF p_units IS NULL OR p_units <= 0 THEN RAISE EXCEPTION 'Cantidad no válida'; END IF;
  IF NOT EXISTS (SELECT 1 FROM products WHERE id = p_product AND user_id = v_owner) THEN RAISE EXCEPTION 'Producto no encontrado'; END IF;
  v_note := COALESCE(NULLIF(btrim(COALESCE(p_note, '')), ''), 'Devolución al mostrario detallados');

  INSERT INTO mostrario_stock (product_id, user_id, quantity, seller_id) VALUES (p_product, v_owner, 0, NULL)
    ON CONFLICT (product_id) WHERE seller_id IS NULL DO NOTHING;
  UPDATE mostrario_stock SET quantity = quantity + p_units WHERE product_id = p_product AND seller_id IS NULL;

  INSERT INTO stock_movements (product_id, quantity_change, type, notes, user_id, warehouse)
  VALUES (p_product, p_units, 'Entrada', v_note, v_owner, 'mostrario');
END $$;
GRANT EXECUTE ON FUNCTION public.mostrario_devolucion_add(bigint, integer, text) TO authenticated;
