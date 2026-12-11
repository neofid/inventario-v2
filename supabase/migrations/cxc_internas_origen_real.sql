-- Los préstamos que salen de caja chica o de un banco crean su movimiento real (retiro de caja chica o egreso del banco),
-- con la tasa cuando sale en otra moneda y el equivalente en USD.
alter table cxc_internas add column if not exists bank_movement_id bigint;

create or replace function cxc_interna_origenes() returns jsonb
language plpgsql security definer set search_path = public as $$
declare u uuid;
begin
  u := acct_ctx();
  return jsonb_build_array(
           jsonb_build_object('label', 'Caja chica (USD)', 'kind', 'caja', 'currency', 'USD'),
           jsonb_build_object('label', 'Caja chica (COP)', 'kind', 'caja', 'currency', 'COP'))
         || coalesce((select jsonb_agg(jsonb_build_object('label', a.label, 'kind', 'banco', 'currency', coalesce(m.currencies[1], 'USD'), 'account_key', coalesce(m.bank_key, case m.base when 'transferencia_ves' then 'bs' else m.base end), 'payment_account_id', a.id) order by a.sort, a.id)
                        from payment_accounts a join payment_methods m on m.id = a.method_id
                       where a.user_id = u and a.active and coalesce(m.bank_key, case m.base when 'transferencia_ves' then 'bs' else m.base end) in ('bs', 'zelle', 'binance_pay', 'bancolombia', 'banco_usd', 'otro')), '[]'::jsonb)
         || jsonb_build_array(jsonb_build_object('label', 'Otro (sin movimiento de caja ni de banco)', 'kind', 'otro', 'currency', 'USD'));
end $$;

create or replace function cxc_interna_prestamo(p_kind text, p_person text, p_date date, p_desc text, p_amount_usd numeric, p_origin_kind text, p_origin_label text,
                                                 p_currency text default 'USD', p_src_amount numeric default null, p_rate numeric default null,
                                                 p_account_key text default null, p_payment_account_id integer default null, p_delivered_by text default null, p_words text default null, p_ref text default null) returns bigint
language plpgsql security definer set search_path = public as $$
declare u uuid; v_cur text := coalesce(nullif(p_currency, ''), 'USD'); v_amt numeric; v_concept text; v_petty bigint; v_bank bigint; v_id bigint; v_receipt integer;
begin
  u := acct_ctx();
  if p_amount_usd is null or p_amount_usd <= 0 then raise exception 'El monto debe ser mayor a cero'; end if;
  if coalesce(trim(p_person), '') = '' then raise exception 'Falta la persona'; end if;
  if v_cur <> 'USD' and (p_rate is null or p_rate <= 0 or p_src_amount is null or p_src_amount <= 0) then raise exception 'Falta el monto en % y la tasa', v_cur; end if;
  v_amt := case when v_cur = 'USD' then p_amount_usd else p_src_amount end;
  v_concept := 'Préstamos socios y tipo de personal · ' || trim(p_person) ||
               case when v_cur <> 'USD' then ' · ' || p_src_amount::text || ' ' || v_cur || ' (tasa ' || p_rate::text || ' = $' || to_char(p_amount_usd, 'FM999999990.00') || ')' else '' end;
  if p_origin_kind = 'caja' then
    if coalesce(trim(p_delivered_by), '') = '' then raise exception 'Indica quién entrega el dinero de la caja chica'; end if;
    insert into petty_cash_receipt_counters (user_id, last_number) values (u, 1)
      on conflict (user_id) do update set last_number = petty_cash_receipt_counters.last_number + 1 returning last_number into v_receipt;
    insert into petty_cash_movements (user_id, type, currency, amount, amount_in_words, concept, delivered_by, received_by, exchange_rate, receipt_number, movement_date, receipts)
    values (u, 'retiro', v_cur, v_amt, p_words, v_concept, trim(p_delivered_by), trim(p_person), case when v_cur = 'USD' then null else p_rate end, v_receipt, coalesce(p_date, current_date), '{}') returning id into v_petty;
  elsif p_origin_kind = 'banco' then
    if p_account_key is null then raise exception 'Falta la cuenta del banco'; end if;
    insert into bank_movements (user_id, account, type, currency, amount, rate, amount_usd, concept, movement_date, created_by, reference, status, payment_account_id, receipts)
    values (u, p_account_key, 'egreso', v_cur, v_amt, case when v_cur = 'USD' then 1 else p_rate end, p_amount_usd, v_concept, coalesce(p_date, current_date), auth.uid(), nullif(trim(coalesce(p_ref, '')), ''), 'confirmado', p_payment_account_id, '{}') returning id into v_bank;
  end if;
  insert into cxc_internas (user_id, kind, person, issue_date, description, amount, source_method, source_ref, source_currency, source_amount, source_rate, petty_cash_id, bank_movement_id)
  values (u, p_kind, trim(p_person), coalesce(p_date, current_date), coalesce(nullif(trim(coalesce(p_desc, '')), ''), 'Préstamo registrado en la app'), p_amount_usd, p_origin_label, nullif(trim(coalesce(p_ref, '')), ''),
          nullif(v_cur, 'USD'), case when v_cur = 'USD' then null else p_src_amount end, case when v_cur = 'USD' then null else p_rate end, v_petty, v_bank) returning id into v_id;
  return v_id;
end $$;

grant execute on function cxc_interna_origenes() to authenticated;
grant execute on function cxc_interna_prestamo(text, text, date, text, numeric, text, text, text, numeric, numeric, text, integer, text, text, text) to authenticated;
