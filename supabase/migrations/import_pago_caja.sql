-- Pagar gastos o abonos de una importación con efectivo de caja chica (USD o COP), además de Bancos.
alter table import_payments add column if not exists petty_cash_id bigint;
alter table import_payments alter column account_id drop not null;

create or replace function pay_import_caja(p_import bigint, p_expense bigint, p_currency text, p_amount numeric, p_rate numeric, p_date date, p_note text) returns bigint
language plpgsql security definer set search_path = public as $$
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
  return v_pid;
end $$;
grant execute on function pay_import_caja(bigint, bigint, text, numeric, numeric, date, text) to authenticated;

-- anular: si salió de caja chica se borra el retiro (el efectivo vuelve a caja)
create or replace function void_import_payment(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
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
  update import_payments set voided = true where id = p_id;
  perform import_credit_check(pp.import_id);
end $$;

-- editar: vuelve a registrar por el mismo origen (Bancos o caja chica)
create or replace function edit_import_payment(p_id bigint, p_amount numeric, p_rate numeric, p_date date, p_note text) returns bigint
language plpgsql security definer set search_path = public as $$
declare ctx record; pp record; v_new bigint; v_note text; v_what text;
begin
  select ra.role, ra.target_user_id into ctx from role_ctx ra where ra.account_id = auth.uid() and ra.active;
  if ctx is null then raise exception 'No autorizado'; end if;
  if not (ctx.role in ('oficina', 'admin') or can_access_owner(ctx.target_user_id, array['compras']::text[])) then raise exception 'No autorizado'; end if;
  select p.* into pp from import_payments p join imports i on i.id = p.import_id where p.id = p_id and i.user_id = ctx.target_user_id and not p.voided for update of p;
  if not found then raise exception 'Pago no encontrado'; end if;
  if pp.credit_from is not null then raise exception 'Un pago hecho con saldo a favor no se edita: anúlalo y regístralo de nuevo'; end if;
  perform void_import_payment(p_id);
  v_note := nullif(btrim(coalesce(p_note, '')), '');
  if pp.petty_cash_id is not null then
    v_new := pay_import_caja(pp.import_id, pp.expense_id, pp.currency, p_amount, coalesce(p_rate, pp.rate), p_date, v_note);
  else
    v_new := pay_import(pp.import_id, pp.expense_id, pp.account_id, pp.currency, p_amount, coalesce(p_rate, pp.rate), p_date, v_note);
  end if;
  update import_payments set receipts = pp.receipts where id = v_new;
  select case when pp.expense_id is null then 'Abono a la factura' else 'Pago de ' || coalesce((select type_name from import_expenses where id = pp.expense_id), 'gasto') end || case when pp.petty_cash_id is not null then ' (caja chica)' else '' end into v_what;
  insert into import_log (import_id, kind, detail, by_name)
  values (pp.import_id, 'payment_edit', jsonb_build_object('what', v_what, 'currency', pp.currency, 'old_amount', pp.amount, 'new_amount', p_amount,
          'old_rate', pp.rate, 'new_rate', coalesce(p_rate, pp.rate), 'old_date', pp.paid_at, 'new_date', coalesce(p_date, current_date),
          'old_note', pp.note, 'new_note', v_note, 'old_payment', pp.id, 'new_payment', v_new), actor_name());
  return v_new;
end $$;
grant execute on function edit_import_payment(bigint, numeric, numeric, date, text) to authenticated;
