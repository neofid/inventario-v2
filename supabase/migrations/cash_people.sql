-- Personas que pueden recibir dinero de caja chica además de los vendedores: socios y empleados (configurable).
create table if not exists cash_people (
  id bigserial primary key,
  user_id uuid not null,
  name text not null,
  kind text not null check (kind in ('socio', 'empleado')),
  active boolean not null default true,
  created_at timestamptz not null default now()
);
create unique index if not exists cash_people_user_name_uq on cash_people (user_id, lower(name));
alter table cash_people enable row level security;

create or replace function get_cash_people() returns table (id bigint, name text, kind text, active boolean)
language plpgsql security definer set search_path = public as $$
declare v_uid uuid;
begin
  select ra.target_user_id into v_uid from role_ctx ra where ra.account_id = auth.uid() and ra.active;
  if v_uid is null then return; end if;
  return query select p.id, p.name, p.kind, p.active from cash_people p where p.user_id = v_uid order by p.kind, p.name;
end $$;

create or replace function save_cash_person(p_id bigint, p_name text, p_kind text, p_active boolean default true) returns bigint
language plpgsql security definer set search_path = public as $$
declare ctx record; v_id bigint;
begin
  select ra.role, ra.target_user_id into ctx from role_ctx ra where ra.account_id = auth.uid() and ra.active;
  if ctx is null or ctx.role not in ('admin', 'oficina') then raise exception 'No autorizado'; end if;
  if coalesce(trim(p_name), '') = '' then raise exception 'Falta el nombre'; end if;
  if p_kind not in ('socio', 'empleado') then raise exception 'Tipo inválido'; end if;
  if p_id is null then
    insert into cash_people (user_id, name, kind, active) values (ctx.target_user_id, trim(p_name), p_kind, coalesce(p_active, true))
      on conflict (user_id, lower(name)) do update set kind = excluded.kind, active = excluded.active returning id into v_id;
  else
    update cash_people set name = trim(p_name), kind = p_kind, active = coalesce(p_active, true) where id = p_id and user_id = ctx.target_user_id returning id into v_id;
  end if;
  return v_id;
end $$;

grant execute on function get_cash_people() to authenticated;
grant execute on function save_cash_person(bigint, text, text, boolean) to authenticated;

insert into cash_people (user_id, name, kind)
select s.user_id, v.name, 'socio' from (select distinct user_id from sellers where name = 'Oficina') s cross join (values ('Nelson Villamizar'), ('Atilio Uztaris')) as v(name)
on conflict do nothing;

-- el tipo del préstamo sale de la lista de personas: socio si está como socio; si no, personal
create or replace function trg_cxc_internas_desde_caja() returns trigger
language plpgsql security definer set search_path = public as $$
declare c text := coalesce(NEW.concept, ''); v_person text; v_usd numeric; v_kind text; v_left numeric; v_take numeric; r record;
begin
  if NEW.cambio_id is not null or NEW.currency not in ('USD', 'COP') then return NEW; end if;
  v_usd := case when NEW.currency = 'USD' then NEW.amount else round(NEW.amount / nullif(NEW.exchange_rate, 0), 2) end;
  if v_usd is null or v_usd <= 0 then return NEW; end if;

  if NEW.type = 'retiro' and (c = 'Préstamos socios y tipo de personal' or c like 'Préstamos socios y tipo de personal · %') then
    v_person := nullif(trim(coalesce(NEW.received_by, '')), '');
    if v_person is null and NEW.received_by_seller_id is not null then select name into v_person from sellers where id = NEW.received_by_seller_id; end if;
    v_person := coalesce(v_person, 'Sin nombre');
    v_kind := case when exists (select 1 from cash_people where user_id = NEW.user_id and kind = 'socio' and lower(name) = lower(v_person))
                     or exists (select 1 from cxc_internas where user_id = NEW.user_id and kind = 'prestamo_socio' and lower(person) = lower(v_person))
                   then 'prestamo_socio' else 'prestamo_empleado' end;
    insert into cxc_internas (user_id, kind, person, doc_number, issue_date, description, amount, source_method, source_ref, source_currency, source_amount, source_rate, petty_cash_id)
    values (NEW.user_id, v_kind, v_person, NEW.receipt_number, NEW.movement_date, 'Retiro de caja chica N° ' || coalesce(NEW.receipt_number::text, NEW.id::text) || ' · ' || c, v_usd,
            'Caja chica (' || NEW.currency || ')', NEW.receipt_number::text, case when NEW.currency = 'USD' then null else NEW.currency end,
            case when NEW.currency = 'USD' then null else NEW.amount end, case when NEW.currency = 'USD' then null else NEW.exchange_rate end, NEW.id);
  elsif NEW.type = 'ingreso' and (c = 'Cobro de préstamos a socios y personal' or c like 'Cobro de préstamos a socios y personal · %') then
    v_person := nullif(trim(coalesce(NEW.delivered_by, '')), '');
    if v_person is null then return NEW; end if;
    v_left := v_usd;
    for r in select * from cxc_internas where user_id = NEW.user_id and kind in ('prestamo_socio', 'prestamo_empleado') and lower(person) = lower(v_person) and status in ('abierta', 'parcial') order by issue_date, id loop
      exit when v_left <= 0.004;
      v_take := round(least(v_left, r.amount - r.paid_amount), 2);
      insert into cxc_internas_mov (cuenta_id, kind, amount, mov_date, notes, petty_cash_id) values (r.id, 'pago', v_take, NEW.movement_date, 'Cobro por caja chica N° ' || coalesce(NEW.receipt_number::text, NEW.id::text), NEW.id);
      update cxc_internas set paid_amount = paid_amount + v_take, status = case when paid_amount + v_take >= amount - 0.005 then 'cerrada' else 'parcial' end where id = r.id;
      v_left := v_left - v_take;
    end loop;
  end if;
  return NEW;
end $$;
