-- Saldos de Bancos por cuenta (Zelle, Bs...): la tarjeta de cada método muestra el total y se despliega en sus cuentas.
create or replace function get_bank_balances_by_account()
returns table(account text, payment_account_id integer, label text, currency text, balance numeric, balance_usd numeric, pending_usd numeric)
language sql stable as $$
  select bm.account, bm.payment_account_id, coalesce(pa.label, 'Sin cuenta asignada'), bm.currency,
         coalesce(sum(case when bm.status = 'confirmado' then case when bm.type = 'ingreso' then bm.amount else -bm.amount end end), 0),
         coalesce(sum(case when bm.status = 'confirmado' then case when bm.type = 'ingreso' then coalesce(bm.amount_usd, 0) else -coalesce(bm.amount_usd, 0) end end), 0),
         coalesce(sum(case when bm.status = 'recibido' then coalesce(bm.amount_usd, 0) end), 0)
  from bank_movements bm left join payment_accounts pa on pa.id = bm.payment_account_id
  group by bm.account, bm.payment_account_id, pa.label, bm.currency
$$;
grant execute on function get_bank_balances_by_account() to authenticated;
