-- Gastos de importación pagados a proveedores: cuenta por pagar por gasto, tipo de proveedor (comercial/organismo)
ALTER TABLE suppliers ADD COLUMN IF NOT EXISTS kind text NOT NULL DEFAULT 'comercial';
DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'suppliers_kind_check') THEN
    ALTER TABLE suppliers ADD CONSTRAINT suppliers_kind_check CHECK (kind IN ('comercial', 'organismo'));
  END IF;
END $$;
ALTER TABLE import_expenses ADD COLUMN IF NOT EXISTS payee_supplier_id bigint REFERENCES suppliers(id) ON DELETE SET NULL;
ALTER TABLE cpp_abonos ADD COLUMN IF NOT EXISTS import_payment_id bigint;

-- el proveedor del gasto se deduce del nombre elegido en «A quién se paga»
CREATE OR REPLACE FUNCTION import_expense_set_supplier() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $f$
BEGIN
  IF NEW.payee IS NULL OR btrim(NEW.payee) = '' THEN NEW.payee_supplier_id := NULL;
  ELSE
    SELECT s.id INTO NEW.payee_supplier_id FROM suppliers s JOIN imports i ON i.id = NEW.import_id
     WHERE s.user_id = i.user_id AND lower(btrim(s.name)) = lower(btrim(NEW.payee)) ORDER BY s.id LIMIT 1;
  END IF;
  RETURN NEW;
END $f$;
DROP TRIGGER IF EXISTS trg_import_expense_supplier ON import_expenses;
CREATE TRIGGER trg_import_expense_supplier BEFORE INSERT OR UPDATE OF payee ON import_expenses FOR EACH ROW EXECUTE FUNCTION import_expense_set_supplier()
;
-- Cada gasto de importación pagado a un proveedor tiene su propia cuenta por pagar (estado de cuenta del proveedor)
CREATE OR REPLACE FUNCTION import_sync_expense_cpp(p_import bigint) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $f$
DECLARE im record; e record; v_tot numeric; v_cpp bigint; v_paid numeric; v_name text;
BEGIN
  SELECT * INTO im FROM imports WHERE id = p_import;
  IF NOT FOUND THEN RETURN; END IF;
  FOR e IN SELECT * FROM import_expenses WHERE import_id = p_import LOOP
    SELECT id INTO v_cpp FROM cuentas_por_pagar WHERE user_id = im.user_id AND purchase_id = 'impexp-' || e.id;
    v_tot := CASE WHEN e.payee_supplier_id IS NULL THEN 0 ELSE import_expense_usd(e.id) END;
    IF v_tot <= 0 THEN
      IF v_cpp IS NOT NULL AND NOT EXISTS (SELECT 1 FROM cpp_abonos WHERE cuenta_id = v_cpp) THEN DELETE FROM cuentas_por_pagar WHERE id = v_cpp; END IF;
      CONTINUE;
    END IF;
    SELECT name INTO v_name FROM suppliers WHERE id = e.payee_supplier_id;
    IF v_cpp IS NULL THEN
      INSERT INTO cuentas_por_pagar (user_id, purchase_id, invoice_number, supplier_id, supplier_name, total_amount, paid_amount, credit_days, issue_date, due_date, status)
      VALUES (im.user_id, 'impexp-' || e.id, 'Importación N°' || p_import || ' · ' || e.type_name, e.payee_supplier_id, v_name, v_tot, 0, 0, im.created_at, NULL, 'pendiente')
      RETURNING id INTO v_cpp;
    END IF;
    SELECT COALESCE(sum(amount), 0) INTO v_paid FROM cpp_abonos WHERE cuenta_id = v_cpp;
    UPDATE cuentas_por_pagar SET total_amount = v_tot, paid_amount = v_paid, supplier_id = e.payee_supplier_id, supplier_name = v_name,
           invoice_number = 'Importación N°' || p_import || ' · ' || e.type_name,
           status = CASE WHEN v_paid >= v_tot AND v_tot > 0 THEN 'pagado' WHEN v_paid > 0 THEN 'parcial' ELSE 'pendiente' END
     WHERE id = v_cpp;
  END LOOP;
  -- cuentas de gastos que ya no existen
  DELETE FROM cuentas_por_pagar c WHERE c.user_id = im.user_id AND c.purchase_id LIKE 'impexp-%'
     AND NOT EXISTS (SELECT 1 FROM import_expenses x WHERE 'impexp-' || x.id = c.purchase_id)
     AND NOT EXISTS (SELECT 1 FROM cpp_abonos a WHERE a.cuenta_id = c.id);
END $f$;

-- abono a la cuenta del gasto cuando se paga ese gasto (no toca import_payments.abono_id: la contabilidad lo trata como gasto de importación)
CREATE OR REPLACE FUNCTION import_expense_abono(p_expense bigint, p_payment bigint, p_usd numeric, p_notes text, p_date date) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $f$
DECLARE v_imp bigint; v_cpp bigint; v_paid numeric;
BEGIN
  IF p_expense IS NULL THEN RETURN; END IF;
  SELECT import_id INTO v_imp FROM import_expenses WHERE id = p_expense;
  IF v_imp IS NULL THEN RETURN; END IF;
  PERFORM import_sync_expense_cpp(v_imp);
  SELECT id INTO v_cpp FROM cuentas_por_pagar WHERE purchase_id = 'impexp-' || p_expense;
  IF v_cpp IS NULL THEN RETURN; END IF;
  INSERT INTO cpp_abonos (cuenta_id, amount, notes, payment_date, import_payment_id) VALUES (v_cpp, p_usd, p_notes, COALESCE(p_date, current_date)::timestamptz, p_payment);
  PERFORM import_sync_expense_cpp(v_imp);
END $f$
;
CREATE OR REPLACE FUNCTION public.pay_import(p_import bigint, p_expense bigint, p_account integer, p_currency text, p_amount numeric, p_rate numeric, p_date date, p_note text)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
       DECLARE ctx record; im record; ex record; v_key text; v_cur text[]; v_usd numeric; v_label text; v_pending numeric; v_concept text; v_bm bigint; v_pid bigint; v_ab bigint; v_total numeric; v_paid numeric; v_exp_amt numeric;
       BEGIN
         SELECT ra.role, ra.target_user_id, ra.display_name INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
         IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
         IF NOT (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['compras']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;
         SELECT * INTO im FROM imports WHERE id = p_import AND user_id = ctx.target_user_id FOR UPDATE;
         IF NOT FOUND THEN RAISE EXCEPTION 'Importación no encontrada'; END IF;
         IF im.status = 'cancelada' THEN RAISE EXCEPTION 'La importación está cancelada'; END IF;
         IF p_amount IS NULL OR p_amount <= 0 THEN RAISE EXCEPTION 'Escribe el monto'; END IF;
         SELECT COALESCE(pm.bank_key, CASE pm.base WHEN 'zelle' THEN 'zelle' WHEN 'binance_pay' THEN 'binance_pay' WHEN 'transferencia_ves' THEN 'bs' WHEN 'bancolombia' THEN 'bancolombia' ELSE 'otro' END), pm.currencies, pm.label || ' · ' || pa.label
           INTO v_key, v_cur, v_label
           FROM payment_accounts pa JOIN payment_methods pm ON pm.id = pa.method_id WHERE pa.id = p_account AND pa.user_id = ctx.target_user_id;
         IF v_key IS NULL THEN RAISE EXCEPTION 'Elige la cuenta de Bancos de donde sale el pago'; END IF;
         IF NOT (p_currency = ANY (v_cur)) THEN RAISE EXCEPTION 'Esa cuenta no maneja %', p_currency; END IF;
         IF p_currency <> 'USD' AND (p_rate IS NULL OR p_rate <= 0) THEN RAISE EXCEPTION 'Escribe la tasa de cambio'; END IF;
         v_usd := CASE WHEN p_currency = 'USD' THEN p_amount ELSE round(p_amount / p_rate, 2) END;
         IF cambio_available(ctx.target_user_id, 'bank', p_account, p_currency) < p_amount - 0.005 THEN
           RAISE EXCEPTION 'No hay suficiente disponible en esa cuenta: tienes %', cambio_available(ctx.target_user_id, 'bank', p_account, p_currency);
         END IF;
         IF p_expense IS NULL THEN
           SELECT COALESCE(sum(quantity * unit_cost), 0) INTO v_total FROM import_items WHERE import_id = p_import;
           SELECT COALESCE(sum(amount_usd), 0) INTO v_paid FROM import_payments WHERE import_id = p_import AND expense_id IS NULL AND NOT voided;
           v_pending := v_total - v_paid;
           v_concept := 'Importación N°' || p_import || ' · Factura' || COALESCE(' ' || im.invoice_number, '') || ' · ' || im.supplier_name;
         ELSE
           SELECT * INTO ex FROM import_expenses WHERE id = p_expense AND import_id = p_import;
           IF NOT FOUND THEN RAISE EXCEPTION 'Gasto no encontrado'; END IF;
           SELECT ex.amount - COALESCE(sum(exp_amount), 0) INTO v_pending FROM import_payments WHERE expense_id = p_expense AND NOT voided;
           v_exp_amt := CASE WHEN p_currency = ex.currency THEN p_amount WHEN ex.currency = 'USD' THEN v_usd ELSE round(v_usd * ex.rate, 2) END;
           v_concept := 'Importación N°' || p_import || ' · ' || ex.type_name || COALESCE(' · ' || ex.payee, '');
         END IF;
         IF p_expense IS NULL THEN
           IF v_usd > v_pending + 0.01 THEN RAISE EXCEPTION 'El pago pasa de lo que falta por pagar (%)', round(v_pending, 2); END IF;
         ELSIF v_exp_amt > v_pending + 0.01 THEN
           RAISE EXCEPTION 'El pago pasa de lo que falta por pagar de ese gasto (% %)', round(v_pending, 2), ex.currency;
         END IF;
         INSERT INTO bank_movements (user_id, account, type, currency, amount, rate, amount_usd, concept, movement_date, created_by, status, payment_account_id, import_id)
         VALUES (ctx.target_user_id, v_key, 'egreso', p_currency, p_amount, CASE WHEN p_currency = 'USD' THEN NULL ELSE p_rate END, v_usd, v_concept, COALESCE(p_date, current_date), auth.uid(), 'confirmado', p_account, p_import)
         RETURNING id INTO v_bm;
         IF p_expense IS NULL AND im.cpp_id IS NOT NULL THEN
           INSERT INTO cpp_abonos (cuenta_id, amount, notes, payment_date) VALUES (im.cpp_id, v_usd, 'Pago desde Bancos · ' || v_label, COALESCE(p_date, current_date)::timestamptz) RETURNING id INTO v_ab;
           SELECT COALESCE(sum(amount), 0) INTO v_paid FROM cpp_abonos WHERE cuenta_id = im.cpp_id;
           UPDATE cuentas_por_pagar SET paid_amount = v_paid, status = CASE WHEN v_paid >= total_amount AND total_amount > 0 THEN 'pagado' WHEN v_paid > 0 THEN 'parcial' ELSE 'pendiente' END WHERE id = im.cpp_id;
         END IF;
         INSERT INTO import_payments (import_id, expense_id, account_id, label, currency, amount, rate, amount_usd, paid_at, note, bank_movement_id, abono_id, exp_amount, created_by_name)
         VALUES (p_import, p_expense, p_account, v_label, p_currency, p_amount, CASE WHEN p_currency = 'USD' THEN NULL ELSE p_rate END, v_usd, COALESCE(p_date, current_date),
                 NULLIF(btrim(COALESCE(p_note, '')), ''), v_bm, v_ab, v_exp_amt, COALESCE(ctx.display_name, 'Oficina')) RETURNING id INTO v_pid;
         UPDATE bank_movements SET import_payment_id = v_pid WHERE id = v_bm;
         PERFORM import_expense_abono(p_expense, v_pid, v_usd, 'Pago desde Bancos · ' || v_label, p_date);
         RETURN v_pid;
       END; $function$
;
CREATE OR REPLACE FUNCTION public.pay_import_caja(p_import bigint, p_expense bigint, p_currency text, p_amount numeric, p_rate numeric, p_date date, p_note text)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare ctx record; im record; ex record; v_usd numeric; v_pending numeric; v_concept text; v_pc bigint; v_pid bigint; v_ab bigint; v_total numeric; v_paid numeric; v_exp_amt numeric; v_num int; v_payee text;
begin
  select ra.role, ra.target_user_id, ra.display_name into ctx from role_ctx ra where ra.account_id = auth.uid() and ra.active;
  if ctx is null then raise exception 'No autorizado'; end if;
  if not (ctx.role in ('oficina', 'admin') or can_access_owner(ctx.target_user_id, array['compras']::text[])) then raise exception 'No autorizado'; end if;
  select * into im from imports where id = p_import and user_id = ctx.target_user_id for update;
  if not found then raise exception 'Importación no encontrada'; end if;
  if im.status = 'cancelada' then raise exception 'La importación está cancelada'; end if;
  if p_amount is null or p_amount <= 0 then raise exception 'Escribe el monto'; end if;
  if p_currency not in ('USD', 'COP') then raise exception 'Caja chica solo maneja dólares y pesos'; end if;
  if p_currency <> 'USD' and (p_rate is null or p_rate <= 0) then raise exception 'Escribe la tasa de cambio'; end if;
  v_usd := case when p_currency = 'USD' then p_amount else round(p_amount / p_rate, 2) end;
  if cambio_available(ctx.target_user_id, 'caja', null, p_currency) < p_amount - 0.005 then
    raise exception 'No hay suficiente en caja chica: tienes %', cambio_available(ctx.target_user_id, 'caja', null, p_currency);
  end if;
  if p_expense is null then
    select coalesce(sum(quantity * unit_cost), 0) into v_total from import_items where import_id = p_import;
    select coalesce(sum(amount_usd), 0) into v_paid from import_payments where import_id = p_import and expense_id is null and not voided;
    v_pending := v_total - v_paid;
    v_concept := 'Importación N°' || p_import || ' · Factura' || coalesce(' ' || im.invoice_number, '');
    v_payee := im.supplier_name;
    if v_usd > v_pending + 0.01 then raise exception 'El pago pasa de lo que falta por pagar (%)', round(v_pending, 2); end if;
  else
    select * into ex from import_expenses where id = p_expense and import_id = p_import;
    if not found then raise exception 'Gasto no encontrado'; end if;
    select ex.amount - coalesce(sum(exp_amount), 0) into v_pending from import_payments where expense_id = p_expense and not voided;
    v_exp_amt := case when p_currency = ex.currency then p_amount when ex.currency = 'USD' then v_usd else round(v_usd * ex.rate, 2) end;
    v_concept := 'Importación N°' || p_import || ' · ' || ex.type_name;
    v_payee := ex.payee;
    if v_exp_amt > v_pending + 0.01 then raise exception 'El pago pasa de lo que falta por pagar de ese gasto (% %)', round(v_pending, 2), ex.currency; end if;
  end if;
  insert into petty_cash_receipt_counters (user_id, last_number) values (ctx.target_user_id, 1)
    on conflict (user_id) do update set last_number = petty_cash_receipt_counters.last_number + 1 returning last_number into v_num;
  insert into petty_cash_movements (user_id, type, currency, amount, concept, delivered_by, received_by, exchange_rate, movement_date, receipt_number)
  values (ctx.target_user_id, 'retiro', p_currency, p_amount, v_concept, actor_name(), nullif(btrim(coalesce(v_payee, '')), ''), case when p_currency = 'USD' then null else p_rate end, coalesce(p_date, current_date), v_num)
  returning id into v_pc;
  if p_expense is null and im.cpp_id is not null then
    insert into cpp_abonos (cuenta_id, amount, notes, payment_date) values (im.cpp_id, v_usd, 'Pago desde caja chica N° ' || v_num, coalesce(p_date, current_date)::timestamptz) returning id into v_ab;
    select coalesce(sum(amount), 0) into v_paid from cpp_abonos where cuenta_id = im.cpp_id;
    update cuentas_por_pagar set paid_amount = v_paid, status = case when v_paid >= total_amount and total_amount > 0 then 'pagado' when v_paid > 0 then 'parcial' else 'pendiente' end where id = im.cpp_id;
  end if;
  insert into import_payments (import_id, expense_id, account_id, label, currency, amount, rate, amount_usd, paid_at, note, bank_movement_id, abono_id, exp_amount, created_by_name, petty_cash_id)
  values (p_import, p_expense, null, 'Caja chica · recibo N° ' || v_num, p_currency, p_amount, case when p_currency = 'USD' then null else p_rate end, v_usd, coalesce(p_date, current_date),
          nullif(btrim(coalesce(p_note, '')), ''), null, v_ab, v_exp_amt, actor_name(), v_pc) returning id into v_pid;
  perform import_expense_abono(p_expense, v_pid, v_usd, 'Pago desde caja chica N° ' || v_num, p_date);
  return v_pid;
end $function$
;
CREATE OR REPLACE FUNCTION public.void_import_payment(p_id bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare ctx record; pp record; im record; v_paid numeric;
begin
  select ra.role, ra.target_user_id, ra.display_name into ctx from role_ctx ra where ra.account_id = auth.uid() and ra.active;
  if ctx is null then raise exception 'No autorizado'; end if;
  if not (ctx.role in ('oficina', 'admin') or can_access_owner(ctx.target_user_id, array['compras']::text[])) then raise exception 'No autorizado'; end if;
  select p.* into pp from import_payments p join imports i on i.id = p.import_id where p.id = p_id and i.user_id = ctx.target_user_id and not p.voided for update of p;
  if not found then raise exception 'Pago no encontrado'; end if;
  select * into im from imports where id = pp.import_id;
  delete from bank_movements where id = pp.bank_movement_id and user_id = ctx.target_user_id;
  delete from petty_cash_movements where id = pp.petty_cash_id and user_id = ctx.target_user_id;
  if pp.abono_id is not null then
    delete from cpp_abonos where id = pp.abono_id;
    select coalesce(sum(amount), 0) into v_paid from cpp_abonos where cuenta_id = im.cpp_id;
    update cuentas_por_pagar set paid_amount = v_paid, status = case when v_paid >= total_amount and total_amount > 0 then 'pagado' when v_paid > 0 then 'parcial' else 'pendiente' end where id = im.cpp_id;
  end if;
  delete from cpp_abonos where import_payment_id = p_id;
  update import_payments set voided = true where id = p_id;
  if pp.expense_id is not null then perform import_sync_expense_cpp(pp.import_id); end if;
  perform import_credit_check(pp.import_id);
end $function$
;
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
         PERFORM import_sync_expense_cpp(v_id);
         RETURN v_id;
       END; $function$
;
CREATE OR REPLACE FUNCTION public.cpp_apply_supplier_credit()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE src record; ab record; v_need numeric; v_credit numeric; v_take numeric; v_new bigint; v_paid numeric; v_imp bigint; v_left numeric;
BEGIN
  IF NEW.supplier_id IS NULL OR COALESCE(NEW.total_amount, 0) <= 0 OR NEW.purchase_id LIKE 'impexp-%' THEN RETURN NEW; END IF;
  v_need := NEW.total_amount - COALESCE(NEW.paid_amount, 0);
  IF v_need <= 0.005 THEN RETURN NEW; END IF;
  IF NEW.purchase_id LIKE 'imp-%' THEN v_imp := substring(NEW.purchase_id from 5)::bigint; END IF;
  FOR src IN SELECT * FROM cuentas_por_pagar WHERE user_id = NEW.user_id AND supplier_id = NEW.supplier_id AND id <> NEW.id AND paid_amount - total_amount > 0.005 ORDER BY id LOOP
    EXIT WHEN v_need <= 0.005;
    v_credit := src.paid_amount - src.total_amount;
    FOR ab IN SELECT * FROM cpp_abonos WHERE cuenta_id = src.id ORDER BY payment_date, id LOOP
      EXIT WHEN v_need <= 0.005 OR v_credit <= 0.005;
      v_take := least(ab.amount, v_need, v_credit);
      IF v_take >= ab.amount - 0.005 THEN
        UPDATE cpp_abonos SET cuenta_id = NEW.id WHERE id = ab.id; v_new := ab.id;
      ELSE
        UPDATE cpp_abonos SET amount = amount - v_take WHERE id = ab.id;
        INSERT INTO cpp_abonos (cuenta_id, amount, notes, payment_date) VALUES (NEW.id, v_take, ab.notes, ab.payment_date) RETURNING id INTO v_new;
      END IF;
      v_need := v_need - v_take; v_credit := v_credit - v_take;
      IF v_imp IS NOT NULL THEN
        INSERT INTO import_payments (import_id, expense_id, account_id, label, currency, amount, rate, amount_usd, paid_at, note, abono_id, created_by_name)
        VALUES (v_imp, NULL, NULL, 'Saldo a favor · ' || COALESCE(ab.notes, 'abono'), 'USD', v_take, NULL, v_take, COALESCE(ab.payment_date::date, current_date), NULL, v_new, 'Saldo a favor del proveedor');
      END IF;
    END LOOP;
    SELECT COALESCE(sum(amount), 0) INTO v_paid FROM cpp_abonos WHERE cuenta_id = src.id;
    IF v_paid <= 0.005 AND src.total_amount = 0 THEN
      DELETE FROM cuentas_por_pagar WHERE id = src.id;
    ELSE
      UPDATE cuentas_por_pagar SET paid_amount = v_paid, status = CASE WHEN v_paid >= total_amount AND total_amount > 0 THEN 'pagado' WHEN v_paid > 0 THEN 'parcial' ELSE 'pendiente' END WHERE id = src.id;
    END IF;
  END LOOP;
  SELECT COALESCE(sum(amount), 0) INTO v_paid FROM cpp_abonos WHERE cuenta_id = NEW.id;
  UPDATE cuentas_por_pagar SET paid_amount = v_paid, status = CASE WHEN v_paid >= total_amount AND total_amount > 0 THEN 'pagado' WHEN v_paid > 0 THEN 'parcial' ELSE 'pendiente' END WHERE id = NEW.id;
  RETURN NULL;
END $function$;
