-- Caja mayor: movimientos propios y traspasos con la Caja principal (el retiro de una es el ingreso de la otra; todo queda reflejado).
alter table caja_mayor_movements add column if not exists petty_cash_id bigint;      -- movimiento de la Caja principal que es la otra cara del traspaso
alter table caja_mayor_movements add column if not exists person text;               -- quien entrega o recibe
alter table caja_mayor_movements add column if not exists created_by_name text;
create unique index if not exists caja_mayor_petty_uq on caja_mayor_movements (petty_cash_id) where petty_cash_id is not null;

-- al borrar el movimiento de la Caja principal, se borra su otra cara en la Caja mayor
create or replace function trg_petty_delete_mayor() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  delete from caja_mayor_movements where petty_cash_id = OLD.id;
  return OLD;
end $$;
drop trigger if exists trg_petty_delete_mayor on petty_cash_movements;
create trigger trg_petty_delete_mayor after delete on petty_cash_movements for each row execute function trg_petty_delete_mayor();

create or replace function get_caja_mayor() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare ctx record;
begin
  select ra.role, ra.target_user_id into ctx from role_ctx ra where ra.account_id = auth.uid() and ra.active;
  if ctx is null then raise exception 'No autorizado'; end if;
  if not (ctx.role in ('oficina', 'admin') or can_access_owner(ctx.target_user_id, array['cajachica']::text[])) then raise exception 'No autorizado'; end if;
  return jsonb_build_object(
    'usd', cambio_available(ctx.target_user_id, 'caja_mayor', null, 'USD'),
    'cop', cambio_available(ctx.target_user_id, 'caja_mayor', null, 'COP'),
    'movements', coalesce((select jsonb_agg(to_jsonb(m) order by m.movement_date desc, m.id desc)
                             from (select * from caja_mayor_movements where user_id = ctx.target_user_id order by movement_date desc, id desc limit 500) m), '[]'::jsonb));
end $$;

-- movimiento de la Caja mayor. p_principal = true: es un traspaso con la Caja principal (se crea la otra cara allá).
create or replace function caja_mayor_add(p_type text, p_currency text, p_amount numeric, p_rate numeric, p_concept text, p_person text, p_date date, p_principal boolean) returns bigint
language plpgsql security definer set search_path = public as $$
declare ctx record; v_id bigint; v_pc bigint; v_num int; v_name text := actor_name(); v_date date := coalesce(p_date, current_date); v_concept text := nullif(btrim(coalesce(p_concept, '')), '');
begin
  select ra.role, ra.target_user_id into ctx from role_ctx ra where ra.account_id = auth.uid() and ra.active;
  if ctx is null then raise exception 'No autorizado'; end if;
  if not (ctx.role in ('oficina', 'admin') or can_access_owner(ctx.target_user_id, array['cajachica']::text[])) then raise exception 'No autorizado'; end if;
  if p_type not in ('ingreso', 'retiro') then raise exception 'Tipo inválido'; end if;
  if p_currency not in ('USD', 'COP') then raise exception 'La Caja mayor solo maneja dólares y pesos'; end if;
  if p_amount is null or p_amount <= 0 then raise exception 'Escribe el monto'; end if;
  if p_currency = 'COP' and (p_rate is null or p_rate <= 0) then raise exception 'Escribe la tasa de los pesos'; end if;
  if p_type = 'retiro' and cambio_available(ctx.target_user_id, 'caja_mayor', null, p_currency) < p_amount - 0.005 then
    raise exception 'No hay suficiente en la Caja mayor: tienes %', cambio_available(ctx.target_user_id, 'caja_mayor', null, p_currency);
  end if;
  if p_principal then
    -- la otra cara en la Caja principal: lo que sale de la mayor entra a la principal y al revés
    if p_type = 'ingreso' and cambio_available(ctx.target_user_id, 'caja', null, p_currency) < p_amount - 0.005 then
      raise exception 'No hay suficiente en la Caja principal: tienes %', cambio_available(ctx.target_user_id, 'caja', null, p_currency);
    end if;
    insert into petty_cash_receipt_counters (user_id, last_number) values (ctx.target_user_id, 1)
      on conflict (user_id) do update set last_number = petty_cash_receipt_counters.last_number + 1 returning last_number into v_num;
    insert into petty_cash_movements (user_id, type, currency, amount, concept, delivered_by, received_by, exchange_rate, movement_date, receipt_number)
    values (ctx.target_user_id, case p_type when 'ingreso' then 'retiro' else 'ingreso' end, p_currency, p_amount,
            coalesce(v_concept, 'Traspaso ' || case p_type when 'ingreso' then 'a la Caja mayor' else 'desde la Caja mayor' end),
            case p_type when 'ingreso' then v_name else 'Caja mayor' end, case p_type when 'ingreso' then 'Caja mayor' else v_name end,
            case when p_currency = 'COP' then p_rate end, v_date, v_num) returning id into v_pc;
  end if;
  insert into caja_mayor_movements (user_id, type, currency, amount, concept, delivered_by, received_by, person, exchange_rate, movement_date, petty_cash_id, created_by_name)
  values (ctx.target_user_id, p_type, p_currency, p_amount, coalesce(v_concept, case when p_principal then 'Traspaso ' || case p_type when 'ingreso' then 'desde la Caja principal' else 'a la Caja principal' end end),
          case p_type when 'ingreso' then coalesce(nullif(btrim(coalesce(p_person, '')), ''), case when p_principal then 'Caja principal' end) else v_name end,
          case p_type when 'retiro' then coalesce(nullif(btrim(coalesce(p_person, '')), ''), case when p_principal then 'Caja principal' end) else v_name end,
          nullif(btrim(coalesce(p_person, '')), ''), case when p_currency = 'COP' then p_rate end, v_date, v_pc, v_name) returning id into v_id;
  return v_id;
end $$;

-- el retiro/ingreso se hizo en la Caja principal y la otra parte es la Caja mayor: se crea su otra cara aquí
create or replace function caja_mayor_link(p_petty_id bigint) returns bigint
language plpgsql security definer set search_path = public as $$
declare ctx record; pm record; v_id bigint;
begin
  select ra.role, ra.target_user_id into ctx from role_ctx ra where ra.account_id = auth.uid() and ra.active;
  if ctx is null then raise exception 'No autorizado'; end if;
  select * into pm from petty_cash_movements where id = p_petty_id and user_id = ctx.target_user_id;
  if not found then raise exception 'Movimiento no encontrado'; end if;
  if exists (select 1 from caja_mayor_movements where petty_cash_id = p_petty_id) then return null; end if;
  insert into caja_mayor_movements (user_id, type, currency, amount, concept, delivered_by, received_by, exchange_rate, movement_date, petty_cash_id, created_by_name, person)
  values (pm.user_id, case pm.type when 'retiro' then 'ingreso' else 'retiro' end, pm.currency, pm.amount,
          coalesce(pm.concept, 'Traspaso ' || case pm.type when 'retiro' then 'desde la Caja principal' else 'a la Caja principal' end) || ' · recibo N° ' || coalesce(pm.receipt_number::text, pm.id::text),
          case pm.type when 'retiro' then pm.delivered_by else 'Caja mayor' end, case pm.type when 'retiro' then 'Caja mayor' else pm.received_by end,
          pm.exchange_rate, pm.movement_date, pm.id, actor_name(), 'Caja principal') returning id into v_id;
  return v_id;
end $$;

-- borrar un movimiento de la Caja mayor (si era un traspaso, también su otra cara en la Caja principal)
create or replace function caja_mayor_delete(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare ctx record; m record;
begin
  select ra.role, ra.target_user_id into ctx from role_ctx ra where ra.account_id = auth.uid() and ra.active;
  if ctx is null or ctx.role not in ('oficina', 'admin') then raise exception 'No autorizado'; end if;
  select * into m from caja_mayor_movements where id = p_id and user_id = ctx.target_user_id;
  if not found then raise exception 'Movimiento no encontrado'; end if;
  if m.cambio_id is not null then raise exception 'Ese movimiento viene de un cambio: anula el cambio'; end if;
  delete from caja_mayor_movements where id = p_id;
  if m.petty_cash_id is not null then delete from petty_cash_movements where id = m.petty_cash_id and user_id = ctx.target_user_id; end if;
end $$;

grant execute on function get_caja_mayor() to authenticated;
grant execute on function caja_mayor_add(text, text, numeric, numeric, text, text, date, boolean) to authenticated;
grant execute on function caja_mayor_link(bigint) to authenticated;
grant execute on function caja_mayor_delete(bigint) to authenticated;
