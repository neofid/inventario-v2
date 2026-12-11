-- Cobro de préstamos por caja o banco (crea su ingreso real) y cruce de fin de año con el capital del socio.
alter table cxc_internas_mov add column if not exists petty_cash_id bigint;
alter table cxc_internas_mov add column if not exists bank_movement_id bigint;

-- cuenta de patrimonio para el cruce: capital suscrito por cobrar a los socios
insert into acct_accounts (user_id, code, name, type, nature, parent_id, postable)
select a.user_id, '3.1.03', 'Capital suscrito por cobrar a socios', 'patrimonio', 'D', a.id, true
  from acct_accounts a where a.code = '3.1' and not exists (select 1 from acct_accounts b where b.user_id = a.user_id and b.code = '3.1.03');

-- concepto de caja chica para el cobro de préstamos (ligado a la cuenta de préstamos)
insert into petty_cash_concepts (user_id, name, sort, kind, account_id)
select c.user_id, 'Cobro de préstamos a socios y personal', 60, 'ingreso', c.account_id
  from petty_cash_concepts c where c.name = 'Préstamos socios y tipo de personal' and c.kind = 'retiro'
   and not exists (select 1 from petty_cash_concepts d where d.user_id = c.user_id and d.name = 'Cobro de préstamos a socios y personal');

drop function if exists cxc_interna_mov(bigint, text, numeric, date, text);

create or replace function cxc_interna_mov(p_id bigint, p_kind text, p_amount numeric, p_date date, p_notes text,
                                           p_dest_kind text default null, p_currency text default 'USD', p_src_amount numeric default null, p_rate numeric default null,
                                           p_account_key text default null, p_payment_account_id integer default null, p_received_by text default null, p_words text default null, p_ref text default null) returns void
language plpgsql security definer set search_path = public as $$
declare u uuid; r cxc_internas; v_paid numeric; v_cur text := coalesce(nullif(p_currency, ''), 'USD'); v_amt numeric; v_concept text; v_petty bigint; v_bank bigint; v_receipt integer;
begin
  u := acct_ctx();
  select * into r from cxc_internas where id = p_id and user_id = u for update;
  if not found then raise exception 'Cuenta no encontrada'; end if;
  if p_amount is null or p_amount <= 0 then raise exception 'El monto debe ser mayor a cero'; end if;
  if p_kind <> 'ajuste' and p_amount > r.amount - r.paid_amount + 0.005 then raise exception 'El monto supera el saldo pendiente'; end if;
  -- un cobro por caja o banco crea el ingreso real (con la tasa si entró en otra moneda)
  if p_kind = 'pago' and p_dest_kind in ('caja', 'banco') then
    if v_cur <> 'USD' and (p_rate is null or p_rate <= 0 or p_src_amount is null or p_src_amount <= 0) then raise exception 'Falta el monto en % y la tasa', v_cur; end if;
    v_amt := case when v_cur = 'USD' then p_amount else p_src_amount end;
    v_concept := 'Cobro de préstamos a socios y personal · ' || r.person ||
                 case when v_cur <> 'USD' then ' · ' || p_src_amount::text || ' ' || v_cur || ' (tasa ' || p_rate::text || ' = $' || to_char(p_amount, 'FM999999990.00') || ')' else '' end;
    if p_dest_kind = 'caja' then
      if coalesce(trim(p_received_by), '') = '' then raise exception 'Indica quién recibe el dinero en la caja chica'; end if;
      insert into petty_cash_receipt_counters (user_id, last_number) values (u, 1)
        on conflict (user_id) do update set last_number = petty_cash_receipt_counters.last_number + 1 returning last_number into v_receipt;
      insert into petty_cash_movements (user_id, type, currency, amount, amount_in_words, concept, delivered_by, received_by, exchange_rate, receipt_number, movement_date, receipts)
      values (u, 'ingreso', v_cur, v_amt, p_words, v_concept, r.person, trim(p_received_by), case when v_cur = 'USD' then null else p_rate end, v_receipt, coalesce(p_date, current_date), '{}') returning id into v_petty;
    else
      if p_account_key is null then raise exception 'Falta la cuenta del banco'; end if;
      insert into bank_movements (user_id, account, type, currency, amount, rate, amount_usd, concept, movement_date, created_by, reference, status, payment_account_id, receipts)
      values (u, p_account_key, 'ingreso', v_cur, v_amt, case when v_cur = 'USD' then 1 else p_rate end, p_amount, v_concept, coalesce(p_date, current_date), auth.uid(), nullif(trim(coalesce(p_ref, '')), ''), 'confirmado', p_payment_account_id, '{}') returning id into v_bank;
    end if;
  end if;
  insert into cxc_internas_mov (cuenta_id, kind, amount, mov_date, notes, petty_cash_id, bank_movement_id) values (p_id, p_kind, p_amount, coalesce(p_date, current_date), p_notes, v_petty, v_bank);
  select coalesce(sum(amount), 0) into v_paid from cxc_internas_mov where cuenta_id = p_id;
  update cxc_internas set paid_amount = v_paid,
    status = case when v_paid >= amount - 0.005 then (case when p_kind = 'gasto' then 'gasto' else 'cerrada' end) when v_paid > 0 then 'parcial' else 'abierta' end
  where id = p_id;
end $$;

-- Cruce de fin de año: aplica un monto a los préstamos abiertos de un socio, del más antiguo al más nuevo.
create or replace function cxc_interna_cruce(p_person text, p_amount numeric, p_date date, p_notes text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare u uuid; r record; v_left numeric := p_amount; v_take numeric; v_total numeric := 0; v_open numeric;
begin
  u := acct_ctx();
  if p_amount is null or p_amount <= 0 then raise exception 'El monto debe ser mayor a cero'; end if;
  select coalesce(sum(amount - paid_amount), 0) into v_open from cxc_internas where user_id = u and kind = 'prestamo_socio' and person = p_person and status in ('abierta', 'parcial');
  if p_amount > v_open + 0.005 then raise exception 'El cruce (%) supera lo que debe el socio (%)', p_amount, v_open; end if;
  for r in select * from cxc_internas where user_id = u and kind = 'prestamo_socio' and person = p_person and status in ('abierta', 'parcial') order by issue_date, id loop
    exit when v_left <= 0.004;
    v_take := round(least(v_left, r.amount - r.paid_amount), 2);
    insert into cxc_internas_mov (cuenta_id, kind, amount, mov_date, notes) values (r.id, 'cruce_capital', v_take, coalesce(p_date, current_date), coalesce(nullif(trim(coalesce(p_notes, '')), ''), 'Cruce con el capital del socio'));
    update cxc_internas set paid_amount = paid_amount + v_take, status = case when paid_amount + v_take >= amount - 0.005 then 'cerrada' else 'parcial' end where id = r.id;
    v_left := v_left - v_take; v_total := v_total + v_take;
  end loop;
  return jsonb_build_object('aplicado', v_total, 'pendiente_socio', v_open - v_total,
    'asiento_sugerido', jsonb_build_array(
      jsonb_build_object('cuenta', '3.1.03 Capital suscrito por cobrar a socios', 'debe', v_total, 'haber', 0),
      jsonb_build_object('cuenta', '1.1.03.02 Préstamos a socios y personal', 'debe', 0, 'haber', v_total)));
end $$;

grant execute on function cxc_interna_mov(bigint, text, numeric, date, text, text, text, numeric, numeric, text, integer, text, text, text) to authenticated;
grant execute on function cxc_interna_cruce(text, numeric, date, text) to authenticated;
