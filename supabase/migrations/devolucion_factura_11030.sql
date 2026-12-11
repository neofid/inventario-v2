-- Devolución de la factura 11030 (sistema anterior, IMPORT-00011030), cliente YOHALIZ ZAMBRANO.
-- No incluye R-20W504 (1 ud, se queda facturada). Factura ya pagada -> todo el credito queda como saldo a favor.
-- El reingreso a inventario se hace por "Ajuste" (solo products.quantity), NUNCA toca average_cost ni precios.
DO $$
DECLARE
  v_owner uuid := '0c701c3e-4441-49b9-b127-1358e9cf8435';
  v_dev_id bigint;
  v_dev_num int;
  v_adj_id bigint;
  v_adj_num int;
  v_nc_id bigint;
  v_nc_num int;
  v_cuenta_id bigint := 450;
  v_qty_before int;
  v_qty_after int;
  v_note text;
BEGIN
  -- 1) Registro de la devolución (solo registro/auditoria, no toca inventario por si solo)
  SELECT COALESCE(MAX(devolucion_number),0)+1 INTO v_dev_num FROM devoluciones WHERE user_id = v_owner;

  INSERT INTO devoluciones (user_id, devolucion_number, sale_purchase_id, sale_number, client_id, client_name, client_rif, total_amount, notes)
  VALUES (v_owner, v_dev_num, 'IMPORT-00011030', 11030, 89, 'YOHALIZ ZAMBRANO', 'V-21.417.460-6', 14.58,
          'Devolucion factura 11030 (sistema anterior). No incluye R-20W504 (1 ud, se queda facturada). Saldo a favor: factura ya pagada.')
  RETURNING id INTO v_dev_id;

  INSERT INTO devolucion_items (devolucion_id, product_id, product_name, quantity, unit_price, subtotal) VALUES
    (v_dev_id, 157, 'ACEITE 4T MINERAL 20W50 SL 1L MARCA RASCH CAJA X12', 1, 4.75, 4.75),
    (v_dev_id, 159, 'ACEITE 2T TC MARCA RASCH CAJA 1X12', 1, 4.75, 4.75),
    (v_dev_id, 160, 'ACEITE MARINE 2T AGUA TC W3 MARCA RASCH CAJA X12', 1, 5.08, 5.08);

  -- 2) Ajuste de inventario: solo suma existencia (unidades detalladas). NO toca costo ni precio.
  SELECT COALESCE(MAX(adj_number),0)+1 INTO v_adj_num FROM inventory_adjustments WHERE user_id = v_owner;
  v_note := 'AJUSTE N° ' || lpad(v_adj_num::text,4,'0') || ' - Devolucion factura 11030 (sistema anterior)';

  INSERT INTO inventory_adjustments (user_id, adj_number, kind, reason_code, reason_label, reason_text, created_by_name)
  VALUES (v_owner, v_adj_num, 'ajuste', 'otro', 'Otro motivo', 'Devolucion factura 11030 (sistema anterior), cliente YOHALIZ ZAMBRANO', 'Edwin')
  RETURNING id INTO v_adj_id;

  -- producto 157 (R-20W50)
  SELECT quantity INTO v_qty_before FROM products WHERE id = 157 FOR UPDATE;
  v_qty_after := v_qty_before + 1;
  UPDATE products SET quantity = v_qty_after WHERE id = 157;
  INSERT INTO inventory_adjustment_lines (adj_id, product_id, product_name, product_sku, qty_change, unit_cost, qty_before, qty_after)
  SELECT v_adj_id, 157, name, sku, 1, average_cost, v_qty_before, v_qty_after FROM products WHERE id = 157;
  INSERT INTO stock_movements (product_id, quantity_change, type, notes, unit_price, user_id, purchase_id, sale_number, adjustment_id)
  SELECT 157, 1, 'Ajuste', v_note, average_cost, v_owner, 'IMPORT-00011030', 11030, v_adj_id FROM products WHERE id = 157;

  -- producto 159 (R-2T)
  SELECT quantity INTO v_qty_before FROM products WHERE id = 159 FOR UPDATE;
  v_qty_after := v_qty_before + 1;
  UPDATE products SET quantity = v_qty_after WHERE id = 159;
  INSERT INTO inventory_adjustment_lines (adj_id, product_id, product_name, product_sku, qty_change, unit_cost, qty_before, qty_after)
  SELECT v_adj_id, 159, name, sku, 1, average_cost, v_qty_before, v_qty_after FROM products WHERE id = 159;
  INSERT INTO stock_movements (product_id, quantity_change, type, notes, unit_price, user_id, purchase_id, sale_number, adjustment_id)
  SELECT 159, 1, 'Ajuste', v_note, average_cost, v_owner, 'IMPORT-00011030', 11030, v_adj_id FROM products WHERE id = 159;

  -- producto 160 (R-2T AGU)
  SELECT quantity INTO v_qty_before FROM products WHERE id = 160 FOR UPDATE;
  v_qty_after := v_qty_before + 1;
  UPDATE products SET quantity = v_qty_after WHERE id = 160;
  INSERT INTO inventory_adjustment_lines (adj_id, product_id, product_name, product_sku, qty_change, unit_cost, qty_before, qty_after)
  SELECT v_adj_id, 160, name, sku, 1, average_cost, v_qty_before, v_qty_after FROM products WHERE id = 160;
  INSERT INTO stock_movements (product_id, quantity_change, type, notes, unit_price, user_id, purchase_id, sale_number, adjustment_id)
  SELECT 160, 1, 'Ajuste', v_note, average_cost, v_owner, 'IMPORT-00011030', 11030, v_adj_id FROM products WHERE id = 160;

  -- 3) Nota de credito: factura ya pagada -> todo el monto queda como saldo a favor del cliente
  SELECT COALESCE(MAX(nc_number),0)+1 INTO v_nc_num FROM notas_credito WHERE user_id = v_owner;

  INSERT INTO notas_credito (user_id, nc_number, devolucion_id, sale_purchase_id, sale_number, client_id, client_name, client_rif, total_amount, applied_amount, credit_amount, cuenta_id, notes, created_by_name)
  VALUES (v_owner, v_nc_num, v_dev_id, 'IMPORT-00011030', 11030, 89, 'YOHALIZ ZAMBRANO', 'V-21.417.460-6', 14.58, 0, 14.58, v_cuenta_id,
          'Devolucion factura 11030 (sistema anterior)', 'Edwin')
  RETURNING id INTO v_nc_id;

  INSERT INTO client_credits (user_id, client_id, amount_usd, kind, cuenta_id, note)
  VALUES (v_owner, 89, 14.58, 'exceso', v_cuenta_id, 'Nota de credito NC-' || lpad(v_nc_num::text,4,'0') || ' (devolucion factura 11030)');

  RAISE NOTICE 'Devolucion % (id=%), Ajuste % (id=%), Nota de credito % (id=%)', v_dev_num, v_dev_id, v_adj_num, v_adj_id, v_nc_num, v_nc_id;
END $$;
