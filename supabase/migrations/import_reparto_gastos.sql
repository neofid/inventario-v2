-- El reparto de los gastos de una importación se ELIGE al cargar la factura (igual por unidad o proporcional al valor) y se aplica de verdad al recibirla.
--  · igual: cada unidad suma gastos ÷ unidades (lo de siempre; es el valor por omisión).
--  · proporcional: cada producto suma el mismo porcentaje de su costo (gastos ÷ valor de la factura).
-- Se puede cambiar mientras la importación no esté recibida ni cancelada.
CREATE OR REPLACE FUNCTION public.set_import_reparto(p_id bigint, p_reparto text)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE ctx record; im record;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.display_name INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF NOT (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['compras']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF p_reparto NOT IN ('igual', 'proporcional') THEN RAISE EXCEPTION 'Reparto no válido'; END IF;
  SELECT * INTO im FROM imports WHERE id = p_id AND user_id = ctx.target_user_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Importación no encontrada'; END IF;
  IF im.status IN ('recibida', 'cancelada') THEN RAISE EXCEPTION 'Ya no se puede cambiar el reparto de los gastos'; END IF;
  IF im.reparto IS DISTINCT FROM p_reparto THEN
    UPDATE imports SET reparto = p_reparto WHERE id = p_id;
    INSERT INTO import_log (import_id, kind, detail, by_name) VALUES (p_id, 'reparto', jsonb_build_object('reparto', p_reparto), COALESCE(ctx.display_name, 'Usuario'));
  END IF;
END $$;
REVOKE ALL ON FUNCTION public.set_import_reparto(bigint, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_import_reparto(bigint, text) TO authenticated;

CREATE OR REPLACE FUNCTION public.receive_import(p_id bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
       DECLARE ctx record; im record; it record; v_units bigint; v_exp numeric; v_extra numeric; v_landed numeric; v_oq integer; v_oc double precision; v_nc double precision; v_inv numeric;
       BEGIN
         SELECT ra.role, ra.target_user_id, ra.display_name INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
         IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
         IF NOT (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['compras']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;
         SELECT * INTO im FROM imports WHERE id = p_id AND user_id = ctx.target_user_id FOR UPDATE;
         IF NOT FOUND THEN RAISE EXCEPTION 'Importación no encontrada'; END IF;
         IF im.status NOT IN ('facturada', 'en_transito') THEN RAISE EXCEPTION 'Para recibirla debe estar facturada'; END IF;
         SELECT COALESCE(sum(quantity), 0) INTO v_units FROM import_items WHERE import_id = p_id;
         IF v_units <= 0 THEN RAISE EXCEPTION 'No tiene productos'; END IF;
         SELECT COALESCE(sum(import_expense_usd(id)), 0) INTO v_exp FROM import_expenses WHERE import_id = p_id;
         v_extra := v_exp / v_units;
         SELECT COALESCE(sum(quantity * unit_cost), 0) INTO v_inv FROM import_items WHERE import_id = p_id;
         FOR it IN SELECT * FROM import_items WHERE import_id = p_id LOOP
           v_landed := CASE WHEN im.reparto = 'proporcional' AND v_inv > 0 THEN it.unit_cost * (1 + v_exp / v_inv) ELSE it.unit_cost + v_extra END;
           SELECT quantity, COALESCE(average_cost, 0) INTO v_oq, v_oc FROM products WHERE id = it.product_id AND user_id = ctx.target_user_id FOR UPDATE;
           IF NOT FOUND THEN RAISE EXCEPTION 'Producto % no encontrado', it.product_name; END IF;
           v_nc := CASE WHEN v_oq <= 0 THEN v_landed ELSE (v_oq * v_oc + it.quantity * v_landed) / (v_oq + it.quantity) END;
           UPDATE products SET quantity = quantity + it.quantity, average_cost = v_nc, updated_at = now() WHERE id = it.product_id;
           INSERT INTO stock_movements (user_id, product_id, quantity_change, type, notes, timestamp, supplier_id, unit_price, purchase_id, invoice_number)
           VALUES (ctx.target_user_id, it.product_id, it.quantity, 'Entrada', 'Importación N°' || p_id || ' (gastos repartidos: ' || round(v_landed - it.unit_cost, 4) || ' por unidad, reparto ' || im.reparto || ')', now(), im.supplier_id, v_landed, 'imp-' || p_id, im.invoice_number);
           UPDATE import_items SET landed_unit_cost = v_landed WHERE id = it.id;
         END LOOP;
         UPDATE imports SET status = 'recibida', received_at = now(), extra_per_unit = v_extra WHERE id = p_id;
         INSERT INTO import_log (import_id, kind, detail, by_name) VALUES (p_id, 'status', jsonb_build_object('status', 'recibida', 'reparto', im.reparto, 'extra_per_unit', v_extra, 'units', v_units, 'expenses', v_exp), COALESCE(ctx.display_name, 'Oficina'));
         RETURN jsonb_build_object('units', v_units, 'expenses', v_exp, 'extra_per_unit', v_extra);
       END; $function$
;
