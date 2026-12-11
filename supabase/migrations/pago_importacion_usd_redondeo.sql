-- Pago en dólares a un gasto en pesos: si lo que sobra o falta es menos de un centavo de dólar (redondeo), el gasto queda pagado exacto.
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
           v_exp_amt := CASE WHEN p_currency = ex.currency THEN p_amount WHEN ex.currency = 'USD' THEN v_usd ELSE round(v_usd * COALESCE(NULLIF(CASE WHEN p_currency = 'USD' THEN p_rate END, 0), ex.rate), 2) END;
 IF p_currency = 'USD' AND ex.currency <> 'USD' AND ABS(v_pending - v_exp_amt) <= COALESCE(NULLIF(p_rate, 0), ex.rate) * 0.01 THEN v_exp_amt := v_pending; END IF;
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
    v_exp_amt := case when p_currency = ex.currency then p_amount when ex.currency = 'USD' then v_usd else round(v_usd * COALESCE(NULLIF(CASE WHEN p_currency = 'USD' THEN p_rate END, 0), ex.rate), 2) end;
 IF p_currency = 'USD' AND ex.currency <> 'USD' AND ABS(v_pending - v_exp_amt) <= COALESCE(NULLIF(p_rate, 0), ex.rate) * 0.01 THEN v_exp_amt := v_pending; END IF;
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
