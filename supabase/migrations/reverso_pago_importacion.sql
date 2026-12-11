-- Al anular o modificar un pago de importación hecho desde caja chica, el dinero VUELVE A LA CAJA como un ingreso visible
-- («Reverso de pago…» / «Modificación de pago…») con el motivo/observación, en vez de borrar el retiro original sin dejar rastro.
-- El retiro original se conserva; el ingreso de reverso lo compensa. (Los pagos hechos desde una cuenta de Bancos siguen como antes.)
DROP FUNCTION IF EXISTS public.void_import_payment(bigint);

CREATE OR REPLACE FUNCTION public.void_import_payment(p_id bigint, p_kind text DEFAULT 'Reverso', p_reason text DEFAULT NULL)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare ctx record; pp record; im record; pc record; v_paid numeric; v_num int; v_kind text := case when p_kind = 'Modificación' then 'Modificación' else 'Reverso' end;
        v_reason text := nullif(btrim(coalesce(p_reason, '')), ''); v_what text;
begin
  select ra.role, ra.target_user_id, ra.display_name into ctx from role_ctx ra where ra.account_id = auth.uid() and ra.active;
  if ctx is null then raise exception 'No autorizado'; end if;
  if not (ctx.role in ('oficina', 'admin') or can_access_owner(ctx.target_user_id, array['compras']::text[])) then raise exception 'No autorizado'; end if;
  select p.* into pp from import_payments p join imports i on i.id = p.import_id where p.id = p_id and i.user_id = ctx.target_user_id and not p.voided for update of p;
  if not found then raise exception 'Pago no encontrado'; end if;
  select * into im from imports where id = pp.import_id;
  delete from bank_movements where id = pp.bank_movement_id and user_id = ctx.target_user_id;
  if pp.petty_cash_id is not null then
    select * into pc from petty_cash_movements where id = pp.petty_cash_id and user_id = ctx.target_user_id;
    if found then
      insert into petty_cash_receipt_counters (user_id, last_number) values (ctx.target_user_id, 1)
        on conflict (user_id) do update set last_number = petty_cash_receipt_counters.last_number + 1 returning last_number into v_num;
      insert into petty_cash_movements (user_id, type, currency, amount, concept, notes, delivered_by, received_by, exchange_rate, movement_date, receipt_number)
      values (ctx.target_user_id, 'ingreso', pc.currency, pc.amount,
              v_kind || ' de pago · ' || coalesce(pc.concept, 'Pago de importación') || coalesce(' (recibo N° ' || pc.receipt_number || ')', ''),
              v_reason, pc.received_by, actor_name(), pc.exchange_rate, (now() at time zone 'America/Caracas')::date, v_num);
    end if;
  end if;
  if pp.abono_id is not null then
    delete from cpp_abonos where id = pp.abono_id;
    select coalesce(sum(amount), 0) into v_paid from cpp_abonos where cuenta_id = im.cpp_id;
    update cuentas_por_pagar set paid_amount = v_paid, status = case when v_paid >= total_amount and total_amount > 0 then 'pagado' when v_paid > 0 then 'parcial' else 'pendiente' end where id = im.cpp_id;
  end if;
  delete from cpp_abonos where import_payment_id = p_id;
  update import_payments set voided = true where id = p_id;
  if pp.expense_id is not null then perform import_sync_expense_cpp(pp.import_id); end if;
  perform import_credit_check(pp.import_id);
  if v_kind = 'Reverso' then
    select case when pp.expense_id is null then 'Abono a la factura' else 'Pago de ' || coalesce((select type_name from import_expenses where id = pp.expense_id), 'gasto') end into v_what;
    insert into import_log (import_id, kind, detail, by_name)
    values (pp.import_id, 'payment_void', jsonb_build_object('what', v_what, 'currency', pp.currency, 'amount', pp.amount, 'amount_usd', pp.amount_usd, 'payment', pp.id, 'reason', v_reason), actor_name());
  end if;
end $function$;

-- Edición de un pago (monto, tasa, fecha, nota) con motivo del cambio
DROP FUNCTION IF EXISTS public.edit_import_payment(bigint, numeric, numeric, date, text);
CREATE OR REPLACE FUNCTION public.edit_import_payment(p_id bigint, p_amount numeric, p_rate numeric, p_date date, p_note text, p_reason text DEFAULT NULL)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare ctx record; pp record; v_new bigint; v_note text; v_what text;
begin
  select ra.role, ra.target_user_id into ctx from role_ctx ra where ra.account_id = auth.uid() and ra.active;
  if ctx is null then raise exception 'No autorizado'; end if;
  if not (ctx.role in ('oficina', 'admin') or can_access_owner(ctx.target_user_id, array['compras']::text[])) then raise exception 'No autorizado'; end if;
  select p.* into pp from import_payments p join imports i on i.id = p.import_id where p.id = p_id and i.user_id = ctx.target_user_id and not p.voided for update of p;
  if not found then raise exception 'Pago no encontrado'; end if;
  if pp.credit_from is not null then raise exception 'Un pago hecho con saldo a favor no se edita: anúlalo y regístralo de nuevo'; end if;
  perform void_import_payment(p_id, 'Modificación', p_reason);
  v_note := nullif(btrim(coalesce(p_note, '')), '');
  if pp.petty_cash_id is not null then
    v_new := pay_import_caja(pp.import_id, pp.expense_id, pp.currency, p_amount, coalesce(p_rate, pp.rate), p_date, v_note);
    -- el dinero salió de la caja HOY (junto al reverso): el movimiento de caja lleva la fecha de hoy aunque el pago conserve su fecha
    update petty_cash_movements set movement_date = (now() at time zone 'America/Caracas')::date where id = (select petty_cash_id from import_payments where id = v_new);
  else
    v_new := pay_import(pp.import_id, pp.expense_id, pp.account_id, pp.currency, p_amount, coalesce(p_rate, pp.rate), p_date, v_note);
  end if;
  update import_payments set receipts = pp.receipts where id = v_new;
  select case when pp.expense_id is null then 'Abono a la factura' else 'Pago de ' || coalesce((select type_name from import_expenses where id = pp.expense_id), 'gasto') end || case when pp.petty_cash_id is not null then ' (caja chica)' else '' end into v_what;
  insert into import_log (import_id, kind, detail, by_name)
  values (pp.import_id, 'payment_edit', jsonb_build_object('what', v_what, 'currency', pp.currency, 'old_amount', pp.amount, 'new_amount', p_amount,
          'old_rate', pp.rate, 'new_rate', coalesce(p_rate, pp.rate), 'old_date', pp.paid_at, 'new_date', coalesce(p_date, current_date),
          'old_note', pp.note, 'new_note', v_note, 'old_payment', pp.id, 'new_payment', v_new, 'reason', nullif(btrim(coalesce(p_reason, '')), '')), actor_name());
  return v_new;
end $function$;

-- Cambio de origen / división del pago en varias partes, con motivo
DROP FUNCTION IF EXISTS public.redo_import_payment(bigint, jsonb, date, text);
CREATE OR REPLACE FUNCTION public.redo_import_payment(p_id bigint, p_parts jsonb, p_date date, p_note text, p_reason text DEFAULT NULL)
 RETURNS bigint[]
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare ctx record; pp record; part jsonb; v_new bigint; v_ids bigint[] := '{}'; v_note text; v_what text; v_old_usd numeric; v_new_usd numeric := 0; v_detail jsonb := '[]'::jsonb;
        v_acc int; v_cur text; v_amt numeric; v_rate numeric;
begin
  select ra.role, ra.target_user_id into ctx from role_ctx ra where ra.account_id = auth.uid() and ra.active;
  if ctx is null then raise exception 'No autorizado'; end if;
  if not (ctx.role in ('oficina', 'admin') or can_access_owner(ctx.target_user_id, array['compras']::text[])) then raise exception 'No autorizado'; end if;
  if p_parts is null or jsonb_typeof(p_parts) <> 'array' or jsonb_array_length(p_parts) = 0 then raise exception 'Indica al menos una parte del pago'; end if;
  select p.* into pp from import_payments p join imports i on i.id = p.import_id where p.id = p_id and i.user_id = ctx.target_user_id and not p.voided for update of p;
  if not found then raise exception 'Pago no encontrado'; end if;
  if pp.credit_from is not null then raise exception 'Un pago hecho con saldo a favor no se edita: anúlalo y regístralo de nuevo'; end if;
  v_old_usd := pp.amount_usd;
  v_note := coalesce(nullif(btrim(coalesce(p_note, '')), ''), pp.note);

  perform void_import_payment(p_id, 'Modificación', p_reason);

  for part in select * from jsonb_array_elements(p_parts) loop
    v_acc := nullif(part->>'account_id', '')::int;
    v_cur := part->>'currency';
    v_amt := (part->>'amount')::numeric;
    v_rate := nullif(part->>'rate', '')::numeric;
    if v_amt is null or v_amt <= 0 then raise exception 'Cada parte necesita un monto'; end if;
    if v_acc is null then
      v_new := pay_import_caja(pp.import_id, pp.expense_id, v_cur, v_amt, v_rate, p_date, v_note);
      update petty_cash_movements set movement_date = (now() at time zone 'America/Caracas')::date where id = (select petty_cash_id from import_payments where id = v_new);
    else
      v_new := pay_import(pp.import_id, pp.expense_id, v_acc, v_cur, v_amt, v_rate, p_date, v_note);
    end if;
    v_ids := v_ids || v_new;
    v_detail := v_detail || jsonb_build_object('payment', v_new, 'account_id', v_acc, 'currency', v_cur, 'amount', v_amt, 'rate', v_rate);
  end loop;

  select coalesce(sum(amount_usd), 0) into v_new_usd from import_payments where id = any(v_ids);
  update import_payments set receipts = pp.receipts where id = v_ids[1];
  select case when pp.expense_id is null then 'Abono a la factura' else 'Pago de ' || coalesce((select type_name from import_expenses where id = pp.expense_id), 'gasto') end into v_what;
  insert into import_log (import_id, kind, detail, by_name)
  values (pp.import_id, 'payment_edit', jsonb_build_object('what', v_what || ' (dividido / origen corregido)', 'currency', pp.currency, 'old_amount', pp.amount, 'new_amount', v_new_usd,
          'old_rate', pp.rate, 'new_rate', null, 'old_date', pp.paid_at, 'new_date', coalesce(p_date, current_date), 'old_note', pp.note, 'new_note', v_note,
          'old_payment', pp.id, 'new_payment', v_ids[1], 'parts', v_detail, 'old_usd', v_old_usd, 'new_usd', v_new_usd, 'reason', nullif(btrim(coalesce(p_reason, '')), '')), actor_name());
  return v_ids;
end $function$;
GRANT EXECUTE ON FUNCTION public.redo_import_payment(bigint, jsonb, date, text, text) TO authenticated;
