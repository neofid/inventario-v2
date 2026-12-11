-- Pagar un gasto de importación con el saldo a favor del proveedor al que se le paga ("A quién se paga").
-- No mueve bancos ni caja chica: el dinero ya salió cuando se abonó. El saldo a favor baja y el gasto queda pagado.

CREATE OR REPLACE FUNCTION public.supplier_credit_available(p_supplier bigint)
 RETURNS numeric
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; v numeric := 0; src record; c numeric;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RETURN 0; END IF;
  IF NOT (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['compras']::text[])) THEN RETURN 0; END IF;
  FOR src IN SELECT * FROM cuentas_por_pagar WHERE user_id = ctx.target_user_id AND supplier_id = p_supplier AND COALESCE(purchase_id, '') NOT LIKE 'gasto-%' LOOP
    SELECT COALESCE(sum(a.amount), 0) INTO c FROM cpp_abonos a WHERE a.cuenta_id = src.id AND a.kind = 'factura';
    c := LEAST(c, src.paid_amount - src.total_amount);
    IF c > 0.005 THEN v := v + c; END IF;
  END LOOP;
  RETURN round(v, 2);
END $function$;

CREATE OR REPLACE FUNCTION public.pay_import_expense_with_credit(p_import bigint, p_expense bigint, p_amount numeric, p_date date DEFAULT NULL, p_note text DEFAULT NULL)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; e record; cu record; src record; ab record; v_need numeric; v_credit numeric; v_take numeric; v_left numeric;
        v_rate numeric; v_pid bigint; v_first bigint; v_paid numeric; v_date date;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.display_name INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF NOT (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['compras']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;
  SELECT x.* INTO e FROM import_expenses x JOIN imports i ON i.id = x.import_id
   WHERE x.id = p_expense AND x.import_id = p_import AND i.user_id = ctx.target_user_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Gasto no encontrado'; END IF;
  IF e.payee_supplier_id IS NULL THEN RAISE EXCEPTION 'Este gasto no tiene un proveedor en "A quién se paga": elígelo y guarda la importación'; END IF;
  IF p_amount IS NULL OR p_amount <= 0 THEN RAISE EXCEPTION 'Escribe el monto'; END IF;
  v_date := COALESCE(p_date, current_date);
  PERFORM import_sync_expense_cpp(p_import);
  SELECT * INTO cu FROM cuentas_por_pagar WHERE user_id = ctx.target_user_id AND purchase_id = 'impexp-' || p_expense FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Este gasto todavía no tiene monto por pagar'; END IF;
  v_need := cu.total_amount - cu.paid_amount;
  IF p_amount > v_need + 0.005 THEN RAISE EXCEPTION 'El gasto solo debe % (en dólares)', round(v_need, 2); END IF;
  IF supplier_credit_available(e.payee_supplier_id) + 0.005 < p_amount THEN
    RAISE EXCEPTION 'Ese proveedor solo tiene % de saldo a favor', supplier_credit_available(e.payee_supplier_id);
  END IF;
  v_left := p_amount;
  v_rate := CASE WHEN e.currency = 'USD' THEN 1 ELSE COALESCE(NULLIF(e.rate, 0), 1) END;
  FOR src IN SELECT * FROM cuentas_por_pagar WHERE user_id = ctx.target_user_id AND supplier_id = e.payee_supplier_id AND id <> cu.id AND COALESCE(purchase_id, '') NOT LIKE 'gasto-%' ORDER BY id LOOP
    EXIT WHEN v_left <= 0.005;
    SELECT COALESCE(sum(a.amount), 0) INTO v_credit FROM cpp_abonos a WHERE a.cuenta_id = src.id AND a.kind = 'factura';
    v_credit := LEAST(v_credit, src.paid_amount - src.total_amount);
    IF v_credit <= 0.005 THEN CONTINUE; END IF;
    FOR ab IN SELECT * FROM cpp_abonos WHERE cuenta_id = src.id AND kind = 'factura' ORDER BY payment_date, id LOOP
      EXIT WHEN v_left <= 0.005 OR v_credit <= 0.005;
      v_take := least(ab.amount, v_left, v_credit);
      INSERT INTO import_payments (import_id, expense_id, account_id, label, currency, amount, rate, amount_usd, exp_amount, paid_at, note, created_by_name)
      VALUES (p_import, p_expense, NULL, 'Saldo a favor de ' || COALESCE(src.supplier_name, 'proveedor'), 'USD', v_take, NULL, v_take, round(v_take * v_rate, 2), v_date,
              NULLIF(btrim(COALESCE(p_note, '')), ''), COALESCE(ctx.display_name, 'Usuario'))
      RETURNING id INTO v_pid;
      IF v_first IS NULL THEN v_first := v_pid; END IF;
      UPDATE cpp_abonos SET amount = amount - v_take WHERE id = ab.id;
      INSERT INTO cpp_abonos (cuenta_id, amount, notes, payment_date, kind, import_payment_id)
      VALUES (cu.id, v_take, 'Saldo a favor de ' || COALESCE(src.supplier_name, 'proveedor') || ' · ' || COALESCE(ab.notes, 'abono'), v_date::timestamptz, 'factura', v_pid);
      DELETE FROM cpp_abonos WHERE id = ab.id AND amount <= 0.005;
      v_left := v_left - v_take; v_credit := v_credit - v_take;
    END LOOP;
    SELECT COALESCE(sum(amount), 0) INTO v_paid FROM cpp_abonos WHERE cuenta_id = src.id;
    IF v_paid <= 0.005 AND src.total_amount = 0 THEN
      DELETE FROM cuentas_por_pagar WHERE id = src.id;
    ELSE
      UPDATE cuentas_por_pagar SET paid_amount = v_paid, status = CASE WHEN v_paid >= total_amount AND total_amount > 0 THEN 'pagado' WHEN v_paid > 0 THEN 'parcial' ELSE 'pendiente' END WHERE id = src.id;
    END IF;
  END LOOP;
  SELECT COALESCE(sum(amount), 0) INTO v_paid FROM cpp_abonos WHERE cuenta_id = cu.id;
  UPDATE cuentas_por_pagar SET paid_amount = v_paid, status = CASE WHEN v_paid >= total_amount AND total_amount > 0 THEN 'pagado' WHEN v_paid > 0 THEN 'parcial' ELSE 'pendiente' END WHERE id = cu.id;
  PERFORM import_sync_expense_cpp(p_import);
  RETURN v_first;
END $function$;

GRANT EXECUTE ON FUNCTION public.supplier_credit_available(bigint) TO authenticated;
GRANT EXECUTE ON FUNCTION public.pay_import_expense_with_credit(bigint, bigint, numeric, date, text) TO authenticated;
