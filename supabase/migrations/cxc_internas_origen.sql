-- Origen del dinero de cada préstamo (caja chica, banco, Binance, Zelle, bolívares, efectivo...).
alter table cxc_internas add column if not exists source_method text;
alter table cxc_internas add column if not exists source_ref text;

drop function if exists cxc_interna_save(text, text, integer, date, text, numeric, text);

create or replace function cxc_interna_save(p_kind text, p_person text, p_doc integer, p_date date, p_desc text, p_amount numeric, p_account text default null, p_source text default null, p_ref text default null) returns bigint
language plpgsql security definer set search_path = public as $$
declare u uuid; v_id bigint;
begin
  u := acct_ctx();
  if p_amount is null or p_amount <= 0 then raise exception 'El monto debe ser mayor a cero'; end if;
  if coalesce(trim(p_person), '') = '' then raise exception 'Falta la persona o cuenta'; end if;
  insert into cxc_internas (user_id, kind, person, doc_number, issue_date, description, amount, expense_account_code, source_method, source_ref)
  values (u, p_kind, trim(p_person), p_doc, coalesce(p_date, current_date), p_desc, p_amount, p_account, nullif(trim(coalesce(p_source, '')), ''), nullif(trim(coalesce(p_ref, '')), '')) returning id into v_id;
  return v_id;
end $$;

create or replace function cxc_interna_source(p_id bigint, p_source text, p_ref text) returns void
language plpgsql security definer set search_path = public as $$
declare u uuid;
begin
  u := acct_ctx();
  update cxc_internas set source_method = nullif(trim(coalesce(p_source, '')), ''), source_ref = nullif(trim(coalesce(p_ref, '')), '') where id = p_id and user_id = u;
  if not found then raise exception 'Cuenta no encontrada'; end if;
end $$;

grant execute on function cxc_interna_save(text, text, integer, date, text, numeric, text, text, text) to authenticated;
grant execute on function cxc_interna_source(bigint, text, text) to authenticated;
