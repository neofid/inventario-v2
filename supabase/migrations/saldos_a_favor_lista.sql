-- Saldos a favor de clientes, listados aparte (separados de lo que deben).
create or replace function get_client_credits_list() returns table (client_id bigint, client_name text, seller_name text, balance numeric)
language plpgsql security definer set search_path = public as $$
declare ctx record; manage boolean;
begin
  select ra.role, ra.target_user_id, ra.seller_id into ctx from role_ctx ra where ra.account_id = auth.uid() and ra.active;
  if ctx is null then return; end if;
  manage := ctx.role in ('oficina', 'admin') or can_access_owner(ctx.target_user_id, array['cxc']::text[]);
  if not manage and ctx.role <> 'vendedor' then return; end if;
  return query
  select cc.client_id::bigint, c.name::text, s.name::text, sum(cc.amount_usd)::numeric
    from client_credits cc join clients c on c.id = cc.client_id left join sellers s on s.id = c.seller_id
   where cc.user_id = ctx.target_user_id and (manage or c.seller_id = ctx.seller_id)
   group by cc.client_id, c.name, s.name
  having sum(cc.amount_usd) > 0.004
   order by sum(cc.amount_usd) desc;
end $$;

grant execute on function get_client_credits_list() to authenticated;

create or replace function get_cxc_internas() returns jsonb
language plpgsql security definer set search_path = public as $$
declare u uuid; clientes numeric; adel numeric;
begin
  u := acct_ctx();
  select coalesce(sum(total_amount - paid_amount), 0) into clientes from cuentas_por_cobrar x where x.user_id = u and x.status <> 'pagado';
  select coalesce(sum(amount_usd), 0) into adel from client_credits where user_id = u and kind = 'exceso' and note like 'Adelanto N%';
  return jsonb_build_object(
    'clientes_pendiente', clientes,
    'adelantos', adel,
    'rows', coalesce((select jsonb_agg(to_jsonb(r) order by r.person, r.issue_date, r.id) from cxc_internas r where r.user_id = u), '[]'::jsonb),
    'movs', coalesce((select jsonb_agg(to_jsonb(m) order by m.mov_date, m.id) from cxc_internas_mov m join cxc_internas r on r.id = m.cuenta_id where r.user_id = u), '[]'::jsonb));
end $$;
