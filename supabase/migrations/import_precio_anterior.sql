-- «Precio mayor 1» del cálculo de costos = el precio con que llegó la factura anterior de ese producto; si no hay factura anterior, el precio actual.
-- Al recibir una importación se guarda, en cada línea, el precio de venta del producto en ese momento (price_at_receipt).
ALTER TABLE public.import_items ADD COLUMN IF NOT EXISTS price_at_receipt numeric;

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
           UPDATE import_items SET landed_unit_cost = v_landed, price_at_receipt = (SELECT pr.price FROM products pr WHERE pr.id = it.product_id) WHERE id = it.id;
         END LOOP;
         UPDATE imports SET status = 'recibida', received_at = now(), extra_per_unit = v_extra WHERE id = p_id;
         INSERT INTO import_log (import_id, kind, detail, by_name) VALUES (p_id, 'status', jsonb_build_object('status', 'recibida', 'reparto', im.reparto, 'extra_per_unit', v_extra, 'units', v_units, 'expenses', v_exp), COALESCE(ctx.display_name, 'Oficina'));
         RETURN jsonb_build_object('units', v_units, 'expenses', v_exp, 'extra_per_unit', v_extra);
       END; $function$;

CREATE OR REPLACE FUNCTION public.get_import(p_id bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
       DECLARE ctx record; im record;
       BEGIN
         SELECT ra.role, ra.target_user_id, ra.display_name INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
         IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
         IF NOT (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['compras']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;
         SELECT * INTO im FROM imports WHERE id = p_id AND user_id = ctx.target_user_id;
         IF NOT FOUND THEN RETURN NULL; END IF;
         RETURN jsonb_build_object(
           'import', to_jsonb(im) - 'user_id',
           'items', COALESCE((SELECT jsonb_agg(to_jsonb(t) || jsonb_build_object('marca', pr.marca, 'price', pr.price, 'units_per_box', pr.units_per_box, 'average_cost', pr.average_cost, 'prev_price', (SELECT ii.price_at_receipt FROM import_items ii JOIN imports pi ON pi.id = ii.import_id WHERE ii.product_id = t.product_id AND pi.user_id = ctx.target_user_id AND pi.id < p_id AND pi.status = 'recibida' AND ii.price_at_receipt IS NOT NULL ORDER BY pi.id DESC LIMIT 1)) ORDER BY t.id) FROM import_items t LEFT JOIN products pr ON pr.id = t.product_id WHERE t.import_id = p_id), '[]'::jsonb),
           'expenses', COALESCE((SELECT jsonb_agg(to_jsonb(e) || jsonb_build_object('paid', (SELECT COALESCE(sum(amount_usd), 0) FROM import_payments WHERE expense_id = e.id AND NOT voided), 'paid_native', (SELECT COALESCE(sum(exp_amount), 0) FROM import_payments WHERE expense_id = e.id AND NOT voided), 'usd_value', import_expense_usd(e.id)) ORDER BY e.id)
                                   FROM import_expenses e WHERE e.import_id = p_id), '[]'::jsonb),
           'payments', COALESCE((SELECT jsonb_agg(to_jsonb(pp) || jsonb_build_object('expense_name', ex.type_name) ORDER BY pp.id DESC)
                                   FROM import_payments pp LEFT JOIN import_expenses ex ON ex.id = pp.expense_id WHERE pp.import_id = p_id), '[]'::jsonb),
           'credit_available', import_credit_available(p_id),
           'credit_sources', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', s.id, 'invoice_number', s.invoice_number, 'available', import_credit_available(s.id)) ORDER BY s.id)
                                         FROM imports s WHERE s.user_id = ctx.target_user_id AND s.supplier_id = im.supplier_id AND s.id <> p_id AND s.status <> 'cancelada' AND import_credit_available(s.id) > 0.004), '[]'::jsonb),
           'analysis_versions', COALESCE((SELECT jsonb_agg(to_jsonb(v) - 'user_id' ORDER BY v.id DESC) FROM (SELECT * FROM import_price_versions WHERE import_id = p_id ORDER BY id DESC LIMIT 40) v), '[]'::jsonb),
           'prev_cop', (SELECT jsonb_build_object('id', p.id, 'invoice_number', p.invoice_number, 'supplier_name', p.supplier_name, 'rate', p.cop_rate, 'created_at', p.created_at)
                          FROM imports p WHERE p.user_id = ctx.target_user_id AND p.id < im.id AND p.cop_rate IS NOT NULL AND p.status <> 'cancelada' ORDER BY p.id DESC LIMIT 1),
           'log', COALESCE((SELECT jsonb_agg(to_jsonb(l) ORDER BY l.id) FROM import_log l WHERE l.import_id = p_id), '[]'::jsonb));
       END; $function$;
