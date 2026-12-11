-- Corrige DE DÓNDE salió un pago de importación y permite dividirlo en varias partes (p. ej. una parte en pesos y otra en dólares,
-- o parte de caja chica y parte de una cuenta). Anula el pago original y registra las partes nuevas en UNA sola operación:
-- si algo falla (saldo insuficiente, etc.) no cambia nada. Los comprobantes pasan a la primera parte y queda anotado en el historial.
-- p_parts: [{"account_id": null|<id de cuenta>, "currency": "USD"|"COP"|"VES", "amount": n, "rate": n|null}, ...]  (account_id nulo = caja chica)
CREATE OR REPLACE FUNCTION public.redo_import_payment(p_id bigint, p_parts jsonb, p_date date, p_note text)
 RETURNS bigint[]
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare ctx record; pp record; part jsonb; v_new bigint; v_ids bigint[] := '{}'; v_note text; v_what text; v_old_usd numeric; v_new_usd numeric := 0; v_detail jsonb := '[]'::jsonb;
        v_acc int; v_cur text; v_amt numeric; v_rate numeric;
begin
  select ra.role, ra.target_user_id into ctx from role_ctx ra where ra.account_id = auth.uid() and ra.active;
  if ctx is null then raise exception 'No autorizado'; end if;
  if not (ctx.role in ('oficina', 'admin') or can_access_owner(ctx.target_user_id, array['compras']::text[])) then raise exception 'No autorizado'; end if;
  if p_parts is null or jsonb_typeof(p_parts) <> 'array' or jsonb_array_length(p_parts) = 0 then raise exception 'Indica al menos una parte del pago'; end if;
  select p.* into pp from import_payments p join imports i on i.id = p.import_id where p.id = p_id and i.user_id = ctx.target_user_id and not p.voided for update of p;
  if not found then raise exception 'Pago no encontrado'; end if;
  if pp.credit_from is not null then raise exception 'Un pago hecho con saldo a favor no se edita: anúlalo y regístralo de nuevo'; end if;
  v_old_usd := pp.amount_usd;
  v_note := coalesce(nullif(btrim(coalesce(p_note, '')), ''), pp.note);

  perform void_import_payment(p_id);

  for part in select * from jsonb_array_elements(p_parts) loop
    v_acc := nullif(part->>'account_id', '')::int;
    v_cur := part->>'currency';
    v_amt := (part->>'amount')::numeric;
    v_rate := nullif(part->>'rate', '')::numeric;
    if v_amt is null or v_amt <= 0 then raise exception 'Cada parte necesita un monto'; end if;
    if v_acc is null then
      v_new := pay_import_caja(pp.import_id, pp.expense_id, v_cur, v_amt, v_rate, p_date, v_note);
    else
      v_new := pay_import(pp.import_id, pp.expense_id, v_acc, v_cur, v_amt, v_rate, p_date, v_note);
    end if;
    v_ids := v_ids || v_new;
    v_detail := v_detail || jsonb_build_object('payment', v_new, 'account_id', v_acc, 'currency', v_cur, 'amount', v_amt, 'rate', v_rate);
  end loop;

  select coalesce(sum(amount_usd), 0) into v_new_usd from import_payments where id = any(v_ids);
  update import_payments set receipts = pp.receipts where id = v_ids[1];
  select case when pp.expense_id is null then 'Abono a la factura' else 'Pago de ' || coalesce((select type_name from import_expenses where id = pp.expense_id), 'gasto') end into v_what;
  insert into import_log (import_id, kind, detail, by_name)
  values (pp.import_id, 'payment_edit', jsonb_build_object('what', v_what || ' (dividido / origen corregido)', 'currency', pp.currency, 'old_amount', pp.amount, 'new_amount', v_new_usd,
          'old_rate', pp.rate, 'new_rate', null, 'old_date', pp.paid_at, 'new_date', coalesce(p_date, current_date), 'old_note', pp.note, 'new_note', v_note,
          'old_payment', pp.id, 'new_payment', v_ids[1], 'parts', v_detail, 'old_usd', v_old_usd, 'new_usd', v_new_usd), actor_name());
  return v_ids;
end $function$;
GRANT EXECUTE ON FUNCTION public.redo_import_payment(bigint, jsonb, date, text) TO authenticated;
