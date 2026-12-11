-- Préstamos y cuentas por cobrar NO comerciales (socios, personal, consumo interno, anticipos de clientes).
-- Quedan fuera de la cartera de clientes: no entran en las tarjetas de Por cobrar, saldos de vendedores, mora ni reglas de crédito.

create table if not exists cxc_internas (
  id bigserial primary key,
  user_id uuid not null,
  kind text not null check (kind in ('prestamo_socio', 'prestamo_empleado', 'consumo_interno', 'anticipo_cliente')),
  person text not null,
  doc_number integer,
  issue_date date not null,
  description text,
  amount numeric(14, 2) not null,
  paid_amount numeric(14, 2) not null default 0,
  status text not null default 'abierta' check (status in ('abierta', 'parcial', 'cerrada', 'gasto')),
  expense_account_code text,
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  unique (user_id, kind, person, doc_number)
);

create table if not exists cxc_internas_mov (
  id bigserial primary key,
  cuenta_id bigint not null references cxc_internas (id) on delete cascade,
  kind text not null check (kind in ('pago', 'cruce_capital', 'descuento_nomina', 'gasto', 'ajuste')),
  amount numeric(14, 2) not null,
  mov_date date not null default current_date,
  notes text,
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now()
);

alter table cxc_internas enable row level security;
alter table cxc_internas_mov enable row level security;

create or replace function get_cxc_internas() returns jsonb
language plpgsql security definer set search_path = public as $$
declare u uuid; clientes numeric;
begin
  u := acct_ctx();
  select coalesce(sum(total_amount - paid_amount), 0) into clientes from cuentas_por_cobrar x where x.user_id = u and x.status <> 'pagado';
  return jsonb_build_object(
    'clientes_pendiente', clientes,
    'rows', coalesce((select jsonb_agg(to_jsonb(r) order by r.person, r.issue_date, r.id) from cxc_internas r where r.user_id = u), '[]'::jsonb),
    'movs', coalesce((select jsonb_agg(to_jsonb(m) order by m.mov_date, m.id) from cxc_internas_mov m join cxc_internas r on r.id = m.cuenta_id where r.user_id = u), '[]'::jsonb));
end $$;

create or replace function cxc_interna_save(p_kind text, p_person text, p_doc integer, p_date date, p_desc text, p_amount numeric, p_account text default null) returns bigint
language plpgsql security definer set search_path = public as $$
declare u uuid; v_id bigint;
begin
  u := acct_ctx();
  if p_amount is null or p_amount <= 0 then raise exception 'El monto debe ser mayor a cero'; end if;
  if coalesce(trim(p_person), '') = '' then raise exception 'Falta la persona o cuenta'; end if;
  insert into cxc_internas (user_id, kind, person, doc_number, issue_date, description, amount, expense_account_code)
  values (u, p_kind, trim(p_person), p_doc, coalesce(p_date, current_date), p_desc, p_amount, p_account) returning id into v_id;
  return v_id;
end $$;

create or replace function cxc_interna_mov(p_id bigint, p_kind text, p_amount numeric, p_date date, p_notes text) returns void
language plpgsql security definer set search_path = public as $$
declare u uuid; r cxc_internas; v_paid numeric;
begin
  u := acct_ctx();
  select * into r from cxc_internas where id = p_id and user_id = u for update;
  if not found then raise exception 'Cuenta no encontrada'; end if;
  if p_amount is null or p_amount <= 0 then raise exception 'El monto debe ser mayor a cero'; end if;
  if p_kind <> 'ajuste' and p_amount > r.amount - r.paid_amount + 0.005 then raise exception 'El monto supera el saldo pendiente'; end if;
  insert into cxc_internas_mov (cuenta_id, kind, amount, mov_date, notes) values (p_id, p_kind, p_amount, coalesce(p_date, current_date), p_notes);
  select coalesce(sum(amount), 0) into v_paid from cxc_internas_mov where cuenta_id = p_id;
  update cxc_internas set paid_amount = v_paid,
    status = case when v_paid >= amount - 0.005 then (case when p_kind = 'gasto' then 'gasto' else 'cerrada' end) when v_paid > 0 then 'parcial' else 'abierta' end
  where id = p_id;
end $$;

grant execute on function get_cxc_internas() to authenticated;
grant execute on function cxc_interna_save(text, text, integer, date, text, numeric, text) to authenticated;
grant execute on function cxc_interna_mov(bigint, text, numeric, date, text) to authenticated;
