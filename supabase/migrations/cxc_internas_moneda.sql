-- Préstamos que salen en otra moneda (pesos colombianos): se guarda el monto original, la tasa y el equivalente en USD,
-- y el movimiento de caja chica que lo originó.
alter table cxc_internas add column if not exists source_currency text;
alter table cxc_internas add column if not exists source_amount numeric(16, 2);
alter table cxc_internas add column if not exists source_rate numeric(14, 4);
alter table cxc_internas add column if not exists petty_cash_id bigint;

drop function if exists cxc_interna_save(text, text, integer, date, text, numeric, text, text, text);

create or replace function cxc_interna_save(p_kind text, p_person text, p_doc integer, p_date date, p_desc text, p_amount numeric, p_account text default null, p_source text default null, p_ref text default null,
                                            p_cur text default null, p_src_amount numeric default null, p_rate numeric default null, p_petty bigint default null) returns bigint
language plpgsql security definer set search_path = public as $$
declare u uuid; v_id bigint;
begin
  u := acct_ctx();
  if p_amount is null or p_amount <= 0 then raise exception 'El monto debe ser mayor a cero'; end if;
  if coalesce(trim(p_person), '') = '' then raise exception 'Falta la persona o cuenta'; end if;
  if coalesce(p_cur, 'USD') <> 'USD' and (p_rate is null or p_rate <= 0 or p_src_amount is null or p_src_amount <= 0) then raise exception 'Falta el monto en % y la tasa', p_cur; end if;
  insert into cxc_internas (user_id, kind, person, doc_number, issue_date, description, amount, expense_account_code, source_method, source_ref, source_currency, source_amount, source_rate, petty_cash_id)
  values (u, p_kind, trim(p_person), p_doc, coalesce(p_date, current_date), p_desc, p_amount, p_account, nullif(trim(coalesce(p_source, '')), ''), nullif(trim(coalesce(p_ref, '')), ''),
          nullif(p_cur, 'USD'), p_src_amount, p_rate, p_petty) returning id into v_id;
  return v_id;
end $$;

grant execute on function cxc_interna_save(text, text, integer, date, text, numeric, text, text, text, text, numeric, numeric, bigint) to authenticated;
