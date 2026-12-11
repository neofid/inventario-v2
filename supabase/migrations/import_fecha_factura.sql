-- Fecha de la factura de origen (la que trae el proveedor). La fecha de carga en el sistema es created_at.
ALTER TABLE public.imports ADD COLUMN IF NOT EXISTS invoice_date date;
DROP FUNCTION IF EXISTS public.save_import(bigint, bigint, text, text, text, text, date, text, jsonb, jsonb);
CREATE OR REPLACE FUNCTION public.save_import(p_id bigint, p_supplier_id bigint, p_invoice_number text, p_tracking_number text, p_tracking_carrier text, p_tracking_url text, p_expected_date date, p_notes text, p_items jsonb, p_expenses jsonb, p_invoice_date date DEFAULT NULL::date)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
       DECLARE ctx record; im record; v_id bigint; v_sname text; el jsonb; v_old numeric; v_new numeric; v_keep bigint[] := '{}'; v_eid bigint; v_tname text; v_exp_old numeric; v_exp_new numeric; v_edit boolean := true;
       BEGIN
         SELECT ra.role, ra.target_user_id, ra.display_name INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
         IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
         IF NOT (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['compras']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;
         SELECT name INTO v_sname FROM suppliers WHERE id = p_supplier_id AND user_id = ctx.target_user_id;
         IF p_supplier_id IS NOT NULL AND v_sname IS NULL THEN RAISE EXCEPTION 'Proveedor no encontrado'; END IF;
         IF p_id IS NULL THEN
           IF p_supplier_id IS NULL THEN RAISE EXCEPTION 'Elige el proveedor'; END IF;
           INSERT INTO imports (user_id, supplier_id, supplier_name, invoice_number, tracking_number, tracking_carrier, tracking_url, expected_date, notes, invoice_date, created_by, created_by_name)
           VALUES (ctx.target_user_id, p_supplier_id, v_sname, NULLIF(btrim(COALESCE(p_invoice_number, '')), ''), NULLIF(btrim(COALESCE(p_tracking_number, '')), ''),
                   NULLIF(btrim(COALESCE(p_tracking_carrier, '')), ''), NULLIF(btrim(COALESCE(p_tracking_url, '')), ''), p_expected_date, NULLIF(btrim(COALESCE(p_notes, '')), ''), p_invoice_date,
                   auth.uid(), COALESCE(ctx.display_name, 'Oficina')) RETURNING id INTO v_id;
           INSERT INTO import_log (import_id, kind, detail, by_name) VALUES (v_id, 'status', jsonb_build_object('status', 'prefactura'), COALESCE(ctx.display_name, 'Oficina'));
           v_old := 0; v_exp_old := 0;
         ELSE
           SELECT * INTO im FROM imports WHERE id = p_id AND user_id = ctx.target_user_id FOR UPDATE;
           IF NOT FOUND THEN RAISE EXCEPTION 'Importación no encontrada'; END IF;
           IF im.status IN ('recibida', 'cancelada') THEN RAISE EXCEPTION 'Esta importación ya está cerrada'; END IF;
           v_id := p_id;
           v_edit := (im.status = 'prefactura');
           SELECT COALESCE(sum(quantity * unit_cost), 0) INTO v_old FROM import_items WHERE import_id = v_id;
           SELECT COALESCE(sum(import_expense_usd(id)), 0) INTO v_exp_old FROM import_expenses WHERE import_id = v_id;
           UPDATE imports SET supplier_id = COALESCE(p_supplier_id, supplier_id), supplier_name = COALESCE(v_sname, supplier_name),
                  invoice_number = NULLIF(btrim(COALESCE(p_invoice_number, '')), ''), tracking_number = NULLIF(btrim(COALESCE(p_tracking_number, '')), ''),
                  tracking_carrier = NULLIF(btrim(COALESCE(p_tracking_carrier, '')), ''), tracking_url = NULLIF(btrim(COALESCE(p_tracking_url, '')), ''),
                  expected_date = p_expected_date, notes = NULLIF(btrim(COALESCE(p_notes, '')), ''), invoice_date = COALESCE(p_invoice_date, invoice_date)
            WHERE id = v_id;
         END IF;
         -- productos: solo se editan mientras es prefactura
         IF p_items IS NOT NULL AND v_edit THEN
           DELETE FROM import_items WHERE import_id = v_id;
           FOR el IN SELECT * FROM jsonb_array_elements(p_items) LOOP
             IF NOT EXISTS (SELECT 1 FROM products WHERE id = (el->>'product_id')::bigint AND user_id = ctx.target_user_id) THEN RAISE EXCEPTION 'Producto no encontrado'; END IF;
             INSERT INTO import_items (import_id, product_id, product_name, sku, quantity, unit_cost)
             SELECT v_id, pr.id, pr.name, pr.sku, (el->>'quantity')::int, (el->>'unit_cost')::numeric FROM products pr WHERE pr.id = (el->>'product_id')::bigint;
           END LOOP;
         END IF;
         -- gastos: se editan hasta que llegue
         IF p_expenses IS NOT NULL THEN
           FOR el IN SELECT * FROM jsonb_array_elements(p_expenses) LOOP
             SELECT name INTO v_tname FROM import_expense_types WHERE id = NULLIF(el->>'type_id', '')::int AND user_id = ctx.target_user_id;
             IF v_tname IS NULL THEN RAISE EXCEPTION 'Tipo de gasto no encontrado'; END IF;
             IF COALESCE(NULLIF(el->>'currency', ''), 'USD') NOT IN ('USD', 'COP', 'VES') THEN RAISE EXCEPTION 'Moneda del gasto no válida'; END IF;
             IF COALESCE(NULLIF(el->>'currency', ''), 'USD') <> 'USD' AND COALESCE(NULLIF(el->>'rate', '')::numeric, 0) <= 0 THEN RAISE EXCEPTION 'Escribe la tasa estimada del gasto % (para saber cuánto es en dólares)', v_tname; END IF;
             IF NULLIF(el->>'id', '') IS NOT NULL THEN
               UPDATE import_expenses SET type_id = (el->>'type_id')::int, type_name = v_tname, amount = (el->>'amount')::numeric,
                      currency = COALESCE(NULLIF(el->>'currency', ''), 'USD'), rate = CASE WHEN COALESCE(NULLIF(el->>'currency', ''), 'USD') = 'USD' THEN NULL ELSE NULLIF(el->>'rate', '')::numeric END,
                      payee = NULLIF(btrim(COALESCE(el->>'payee', '')), ''), note = NULLIF(btrim(COALESCE(el->>'note', '')), '')
                WHERE id = (el->>'id')::bigint AND import_id = v_id RETURNING id INTO v_eid;
             ELSE
               INSERT INTO import_expenses (import_id, type_id, type_name, amount, currency, rate, payee, note)
               VALUES (v_id, (el->>'type_id')::int, v_tname, (el->>'amount')::numeric, COALESCE(NULLIF(el->>'currency', ''), 'USD'),
                       CASE WHEN COALESCE(NULLIF(el->>'currency', ''), 'USD') = 'USD' THEN NULL ELSE NULLIF(el->>'rate', '')::numeric END,
                       NULLIF(btrim(COALESCE(el->>'payee', '')), ''), NULLIF(btrim(COALESCE(el->>'note', '')), ''))
               RETURNING id INTO v_eid;
             END IF;
             v_keep := v_keep || v_eid;
           END LOOP;
           IF EXISTS (SELECT 1 FROM import_expenses e WHERE e.import_id = v_id AND NOT (e.id = ANY (v_keep)) AND EXISTS (SELECT 1 FROM import_payments pp WHERE pp.expense_id = e.id AND NOT pp.voided)) THEN
             RAISE EXCEPTION 'Un gasto con pagos no se puede quitar: anula primero sus pagos';
           END IF;
           DELETE FROM import_payments WHERE expense_id IN (SELECT id FROM import_expenses WHERE import_id = v_id AND NOT (id = ANY (v_keep))) AND voided;
           DELETE FROM import_expenses WHERE import_id = v_id AND NOT (id = ANY (v_keep));
         END IF;
         -- los gastos fijos van en TODA importación: si falta alguno (o lo quitaron) se vuelve a poner
         INSERT INTO import_expenses (import_id, type_id, type_name, amount, currency)
         SELECT v_id, t.id, t.name, 0, 'USD' FROM import_expense_types t
          WHERE t.user_id = ctx.target_user_id AND t.required AND t.active AND NOT EXISTS (SELECT 1 FROM import_expenses e WHERE e.import_id = v_id AND e.type_id = t.id);
         SELECT COALESCE(sum(quantity * unit_cost), 0) INTO v_new FROM import_items WHERE import_id = v_id;
         SELECT COALESCE(sum(import_expense_usd(id)), 0) INTO v_exp_new FROM import_expenses WHERE import_id = v_id;
         IF p_id IS NOT NULL AND (abs(v_new - v_old) > 0.004 OR abs(v_exp_new - v_exp_old) > 0.004) THEN
           INSERT INTO import_log (import_id, kind, detail, by_name)
           VALUES (v_id, 'edit', jsonb_build_object('old_total', v_old, 'new_total', v_new, 'old_expenses', v_exp_old, 'new_expenses', v_exp_new), COALESCE(ctx.display_name, 'Oficina'));
         END IF;
         PERFORM import_credit_check(v_id);
         PERFORM import_sync_cpp(v_id);
         RETURN v_id;
       END; $function$;

REVOKE ALL ON FUNCTION public.save_import(bigint, bigint, text, text, text, text, date, text, jsonb, jsonb, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.save_import(bigint, bigint, text, text, text, text, date, text, jsonb, jsonb, date) TO authenticated;
