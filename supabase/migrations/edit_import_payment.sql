-- Quien aparece en el historial de una importación es la persona (no el rol): nombre del usuario o, si no tiene, su correo.
create or replace function actor_name() returns text
language plpgsql stable security definer set search_path = public as $$
declare v_dn text; v_n text; v_email text;
begin
  select ra.display_name into v_dn from role_ctx ra where ra.account_id = auth.uid() and ra.active limit 1;
  if v_dn is not null and btrim(v_dn) <> '' and v_dn not in ('Administrador', 'Oficina', 'Usuario') then return v_dn; end if;
  select coalesce(nullif(btrim(u.raw_user_meta_data->>'full_name'), ''), nullif(btrim(u.raw_user_meta_data->>'name'), '')), u.email into v_n, v_email from auth.users u where u.id = auth.uid();
  return coalesce(v_n, v_email, v_dn, 'Usuario');
end $$;

create or replace function trg_import_actor() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is not null then
    if tg_table_name = 'import_log' then NEW.by_name := actor_name();
    else NEW.created_by_name := actor_name(); end if;
  end if;
  return NEW;
end $$;
drop trigger if exists trg_import_log_actor on import_log;
create trigger trg_import_log_actor before insert on import_log for each row execute function trg_import_actor();
drop trigger if exists trg_import_payments_actor on import_payments;
create trigger trg_import_payments_actor before insert on import_payments for each row execute function trg_import_actor();

-- Editar un pago de gasto o abono de una importación que ya se registró (monto, tasa, fecha, nota).
-- Anula el pago anterior (quita el egreso de Bancos y el abono de la cuenta por pagar) y registra el nuevo
-- con los mismos datos de la importación, el gasto y la cuenta; conserva los comprobantes y deja el cambio en el historial.
create or replace function edit_import_payment(p_id bigint, p_amount numeric, p_rate numeric, p_date date, p_note text) returns bigint
language plpgsql security definer set search_path = public as $$
declare ctx record; pp record; v_new bigint; v_note text; v_what text;
begin
  select ra.role, ra.target_user_id into ctx from role_ctx ra where ra.account_id = auth.uid() and ra.active;
  if ctx is null then raise exception 'No autorizado'; end if;
  if not (ctx.role in ('oficina', 'admin') or can_access_owner(ctx.target_user_id, array['compras']::text[])) then raise exception 'No autorizado'; end if;
  select p.* into pp from import_payments p join imports i on i.id = p.import_id where p.id = p_id and i.user_id = ctx.target_user_id and not p.voided for update of p;
  if not found then raise exception 'Pago no encontrado'; end if;
  if pp.credit_from is not null then raise exception 'Un pago hecho con saldo a favor no se edita: anúlalo y regístralo de nuevo'; end if;
  perform void_import_payment(p_id);
  v_note := nullif(btrim(coalesce(p_note, '')), '');
  v_new := pay_import(pp.import_id, pp.expense_id, pp.account_id, pp.currency, p_amount, coalesce(p_rate, pp.rate), p_date, v_note);
  update import_payments set receipts = pp.receipts where id = v_new;
  select case when pp.expense_id is null then 'Abono a la factura' else 'Pago de ' || coalesce((select type_name from import_expenses where id = pp.expense_id), 'gasto') end into v_what;
  insert into import_log (import_id, kind, detail, by_name)
  values (pp.import_id, 'payment_edit', jsonb_build_object('what', v_what, 'currency', pp.currency, 'old_amount', pp.amount, 'new_amount', p_amount,
          'old_rate', pp.rate, 'new_rate', coalesce(p_rate, pp.rate), 'old_date', pp.paid_at, 'new_date', coalesce(p_date, current_date),
          'old_note', pp.note, 'new_note', v_note, 'old_payment', pp.id, 'new_payment', v_new), actor_name());
  return v_new;
end $$;

grant execute on function edit_import_payment(bigint, numeric, numeric, date, text) to authenticated;
