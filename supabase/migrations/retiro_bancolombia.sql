-- Retiro/gasto pagado en COP desde la cuenta de Bancolombia: sale del banco (igual que ya existía para Bs desde una
-- cuenta), no de la caja en efectivo. Mismo patrón que get_bs_accounts/register_bs_gasto, pero para la cuenta
-- Bancolombia (pm.base = 'bancolombia'), sin comisión (no se pidió) y guardando el mismo 'account' que ya usa
-- Bancolombia para sus demás movimientos (ver cuenta_seguir_cobrando.sql).

-- Cuentas de Bancolombia con su saldo confirmado, y la última tasa usada (para proponerla).
CREATE OR REPLACE FUNCTION public.get_bancolombia_accounts()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; v_accounts jsonb; v_rate numeric;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR NOT (ctx.role IN ('admin', 'oficina') OR can_access_owner(ctx.target_user_id, ARRAY['cajachica']::text[])) THEN
    RETURN jsonb_build_object('accounts', '[]'::jsonb, 'last_rate', NULL);
  END IF;
  SELECT COALESCE(jsonb_agg(jsonb_build_object('id', pa.id, 'label', pa.label,
           'balance', COALESCE((SELECT sum(CASE WHEN bm.type = 'ingreso' THEN bm.amount ELSE -bm.amount END)
                                  FROM bank_movements bm WHERE bm.payment_account_id = pa.id AND bm.currency = 'COP' AND bm.status = 'confirmado'), 0))
           ORDER BY pa.sort, pa.id), '[]'::jsonb)
    INTO v_accounts
    FROM payment_accounts pa JOIN payment_methods pm ON pm.id = pa.method_id
   WHERE pa.user_id = ctx.target_user_id AND pa.active AND pm.base = 'bancolombia';
  SELECT bm.rate INTO v_rate FROM bank_movements bm
   WHERE bm.user_id = ctx.target_user_id AND bm.account = 'bancolombia' AND bm.rate IS NOT NULL ORDER BY bm.created_at DESC LIMIT 1;
  RETURN jsonb_build_object('accounts', v_accounts, 'last_rate', v_rate);
END; $function$;
GRANT EXECUTE ON FUNCTION public.get_bancolombia_accounts() TO authenticated;

-- Registra el gasto como egreso de la cuenta de Bancolombia (en COP, con su tasa).
CREATE OR REPLACE FUNCTION public.register_bancolombia_gasto(p_account_id integer, p_amount numeric, p_rate numeric, p_concept text,
    p_truck_id bigint DEFAULT NULL, p_expense_type text DEFAULT NULL, p_reference text DEFAULT NULL, p_notes text DEFAULT NULL, p_date date DEFAULT NULL)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; v_bal numeric; v_date date := COALESCE(p_date, (now() AT TIME ZONE 'America/Caracas')::date); v_id bigint; v_label text;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR NOT (ctx.role IN ('admin', 'oficina') OR can_access_owner(ctx.target_user_id, ARRAY['cajachica']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF p_amount IS NULL OR p_amount <= 0 THEN RAISE EXCEPTION 'El monto debe ser mayor que cero'; END IF;
  IF p_rate IS NULL OR p_rate <= 0 THEN RAISE EXCEPTION 'Indica la tasa (COP por dólar)'; END IF;
  IF COALESCE(btrim(p_concept), '') = '' THEN RAISE EXCEPTION 'Indica el concepto'; END IF;
  SELECT pa.label INTO v_label FROM payment_accounts pa JOIN payment_methods pm ON pm.id = pa.method_id
   WHERE pa.id = p_account_id AND pa.user_id = ctx.target_user_id AND pa.active AND pm.base = 'bancolombia';
  IF v_label IS NULL THEN RAISE EXCEPTION 'Esa cuenta no es una cuenta de Bancolombia'; END IF;
  IF p_truck_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM trucks t WHERE t.id = p_truck_id AND t.user_id = ctx.target_user_id) THEN RAISE EXCEPTION 'Camión no válido'; END IF;
  SELECT COALESCE(sum(CASE WHEN type = 'ingreso' THEN amount ELSE -amount END), 0) INTO v_bal
    FROM bank_movements WHERE payment_account_id = p_account_id AND currency = 'COP' AND status = 'confirmado';
  IF p_amount > v_bal + 0.004 THEN
    RAISE EXCEPTION 'El gasto (COP %) supera el saldo de % (COP %)', to_char(p_amount, 'FM999G999G999D00'), v_label, to_char(v_bal, 'FM999G999G999D00');
  END IF;

  INSERT INTO bank_movements (user_id, account, type, currency, amount, rate, amount_usd, concept, payment_account_id, movement_date, created_by, status, reference, truck_id, expense_type, notes)
  VALUES (ctx.target_user_id, 'bancolombia', 'egreso', 'COP', p_amount, p_rate, round(p_amount / p_rate, 2), btrim(p_concept), p_account_id, v_date, auth.uid(), 'confirmado',
          NULLIF(btrim(COALESCE(p_reference, '')), ''), p_truck_id, p_expense_type, NULLIF(btrim(COALESCE(p_notes, '')), ''))
  RETURNING id INTO v_id;
  RETURN jsonb_build_object('gasto_id', v_id, 'cuenta', v_label);
END; $function$;
GRANT EXECUTE ON FUNCTION public.register_bancolombia_gasto(integer, numeric, numeric, text, bigint, text, text, text, date) TO authenticated;

-- Los gastos pagados desde Bancolombia también cuentan en los gastos de flota (igual que ya pasaba con los de Bs).
CREATE OR REPLACE FUNCTION public.get_fleet_expenses(p_from date DEFAULT NULL::date, p_to date DEFAULT NULL::date, p_truck bigint DEFAULT NULL::bigint, p_type text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare ctx record;
begin
  select ra.role, ra.target_user_id into ctx from role_ctx ra where ra.account_id = auth.uid() and ra.active;
  if ctx is null or ctx.role not in ('admin', 'oficina') then raise exception 'No autorizado'; end if;
  return coalesce((select jsonb_agg(to_jsonb(x) order by x.fecha desc, x.id) from (
    select 'Caja chica'::text as origen, p.id, p.movement_date as fecha, p.truck_id, t.name::text as camion, coalesce(p.expense_type, 'Sin tipo')::text as tipo, coalesce(p.concept, '')::text as detalle,
           round(case p.currency when 'USD' then p.amount else p.amount / nullif(p.exchange_rate, 0) end, 2) as monto_usd, coalesce(p.receipt_number::text, '')::text as ref
      from petty_cash_movements p left join trucks t on t.id = p.truck_id
     where p.user_id = ctx.target_user_id and p.type = 'retiro' and p.truck_id is not null
       and (p_from is null or p.movement_date >= p_from) and (p_to is null or p.movement_date <= p_to)
       and (p_truck is null or p.truck_id = p_truck) and (p_type is null or p.expense_type = p_type)
    union all
    select 'Banco (Bs)'::text, b.id, b.movement_date, b.truck_id, t.name::text, coalesce(b.expense_type, 'Sin tipo')::text, coalesce(b.concept, '')::text,
           coalesce(b.amount_usd, 0)::numeric, coalesce(b.reference, '')::text
      from bank_movements b left join trucks t on t.id = b.truck_id
     where b.user_id = ctx.target_user_id and b.type = 'egreso' and b.truck_id is not null and b.status = 'confirmado' and b.account = 'bs'
       and (p_from is null or b.movement_date >= p_from) and (p_to is null or b.movement_date <= p_to)
       and (p_truck is null or b.truck_id = p_truck) and (p_type is null or b.expense_type = p_type)
    union all
    select 'Banco (Bancolombia)'::text, b.id, b.movement_date, b.truck_id, t.name::text, coalesce(b.expense_type, 'Sin tipo')::text, coalesce(b.concept, '')::text,
           coalesce(b.amount_usd, 0)::numeric, coalesce(b.reference, '')::text
      from bank_movements b left join trucks t on t.id = b.truck_id
     where b.user_id = ctx.target_user_id and b.type = 'egreso' and b.truck_id is not null and b.status = 'confirmado' and b.account = 'bancolombia'
       and (p_from is null or b.movement_date >= p_from) and (p_to is null or b.movement_date <= p_to)
       and (p_truck is null or b.truck_id = p_truck) and (p_type is null or b.expense_type = p_type)
    union all
    select 'Inventario'::text, a.id, (a.created_at at time zone 'America/Caracas')::date, a.truck_id, t.name::text, coalesce(a.expense_type, 'Aceite y filtros')::text,
           ('Consumo de inventario N° ' || lpad(a.adj_number::text, 4, '0') || coalesce(' · ' || a.reason_text, ''))::text,
           round(coalesce(-(select sum(l.qty_change * l.unit_cost) from inventory_adjustment_lines l where l.adj_id = a.id), 0)::numeric, 2), lpad(a.adj_number::text, 4, '0')::text
      from inventory_adjustments a left join trucks t on t.id = a.truck_id
     where a.user_id = ctx.target_user_id and a.truck_id is not null
       and (p_from is null or (a.created_at at time zone 'America/Caracas')::date >= p_from) and (p_to is null or (a.created_at at time zone 'America/Caracas')::date <= p_to)
       and (p_truck is null or a.truck_id = p_truck) and (p_type is null or coalesce(a.expense_type, 'Aceite y filtros') = p_type)
  ) x), '[]'::jsonb);
end $function$
;
