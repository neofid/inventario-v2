-- Permite clasificar en el catálogo de "quien entrega/recibe" de Caja chica también
-- como Cliente u Otro (antes solo Socio o Empleado), para no dejar esos nombres como
-- texto libre sin guardar (causa de los duplicados por distinta grafía).
alter table cash_people drop constraint if exists cash_people_kind_check;
alter table cash_people add constraint cash_people_kind_check check (kind in ('socio', 'empleado', 'cliente', 'otro'));

create or replace function save_cash_person(p_id bigint, p_name text, p_kind text, p_active boolean default true) returns bigint
language plpgsql security definer set search_path = public as $$
declare ctx record; v_id bigint;
begin
  select ra.role, ra.target_user_id into ctx from role_ctx ra where ra.account_id = auth.uid() and ra.active;
  if ctx is null or ctx.role not in ('admin', 'oficina') then raise exception 'No autorizado'; end if;
  if coalesce(trim(p_name), '') = '' then raise exception 'Falta el nombre'; end if;
  if p_kind not in ('socio', 'empleado', 'cliente', 'otro') then raise exception 'Tipo inválido'; end if;
  if p_id is null then
    insert into cash_people (user_id, name, kind, active) values (ctx.target_user_id, trim(p_name), p_kind, coalesce(p_active, true))
      on conflict (user_id, lower(name)) do update set kind = excluded.kind, active = excluded.active returning id into v_id;
  else
    update cash_people set name = trim(p_name), kind = p_kind, active = coalesce(p_active, true) where id = p_id and user_id = ctx.target_user_id returning id into v_id;
  end if;
  return v_id;
end $$;

-- Limpieza de los duplicados históricos que confirmaste (misma persona/empresa escrita distinto):
-- Daniel Urbina / Daniel Urbina Gonzalez · Queruvin Mendoza / Queruvin Mendoza Acosta ·
-- Rhomer/Rhommer/Rohmer Castillo · Wilmara / Wilmara Labrador · Lisbeth Martinez / Lisbeth Martinez Villamizar ·
-- Ital Caucho Service, C.A. / Ital Cauchos. Se deja un solo nombre por persona en los movimientos ya
-- registrados, y se agrega al catálogo (como "Otro", lo puedes reclasificar en Administrar personas) para
-- que de ahora en adelante se elija de la lista en vez de escribirse de nuevo.
do $$
declare v_user uuid; grp record;
begin
  for v_user in select distinct user_id from petty_cash_movements loop
    for grp in select * from (values
      ('Daniel Urbina Gonzalez', array['DANIEL URBINA', 'DANIEL URBINA GONZALEZ']),
      ('Queruvin Mendoza Acosta', array['QUERUVIN MENDOZA', 'QUERUVIN MENDOZA ACOSTA']),
      ('Rhomer Castillo', array['RHOMER CASTILLO', 'RHOMMER CASTILLO', 'ROHMER CASTILLO']),
      ('Wilmara Labrador', array['WILMARA', 'WILMARA LABRADOR']),
      ('Lisbeth Martinez Villamizar', array['LISBETH MARTINEZ', 'LISBETH MARTINEZ VILLAMIZAR']),
      ('Ital Caucho Service, C.A.', array['ITAL CAUCHO SERVICE, C.A.', 'ITAL CAUCHOS'])
    ) as t(canonical, variants) loop
      update petty_cash_movements set delivered_by = grp.canonical
        where user_id = v_user and delivered_by is not null and upper(trim(delivered_by)) = any(grp.variants);
      update petty_cash_movements set received_by = grp.canonical
        where user_id = v_user and received_by is not null and upper(trim(received_by)) = any(grp.variants);
      insert into cash_people (user_id, name, kind)
        values (v_user, grp.canonical, 'otro')
        on conflict (user_id, lower(name)) do nothing;
    end loop;
  end loop;
end $$;
