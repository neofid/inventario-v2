-- Cobrar la deuda de un vendedor (anotada en dólares) en dólares, en pesos a la tasa del día, o mezclando ambos.
DROP FUNCTION IF EXISTS public.settle_seller_cash_debt(bigint, numeric, jsonb, text);
CREATE OR REPLACE FUNCTION public.settle_seller_cash_debt(p_debt_id bigint, p_amount numeric, p_breakdown jsonb, p_note text DEFAULT NULL::text, p_amount_cop numeric DEFAULT NULL::numeric, p_breakdown_cop jsonb DEFAULT NULL::jsonb)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; d record; bsum numeric; v_receipt integer; v_sname text; v_rate numeric; v_usd numeric := COALESCE(p_amount, 0); v_cop numeric := COALESCE(p_amount_cop, 0);
        v_value numeric; v_slack numeric; v_pending numeric; v_paid_now numeric;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.display_name INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF NOT (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['cxc']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;
  SELECT * INTO d FROM seller_cash_debts WHERE id = p_debt_id AND user_id = ctx.target_user_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Deuda no encontrada'; END IF;
  IF d.status <> 'pendiente' THEN RAISE EXCEPTION 'Esa deuda ya está saldada'; END IF;
  v_pending := d.amount - d.paid;
  IF v_usd < 0 OR v_cop < 0 OR (v_usd + v_cop) <= 0 THEN RAISE EXCEPTION 'Escribe lo que entrega el vendedor'; END IF;
  IF d.currency = 'USD' THEN
    IF v_cop > 0 THEN
      SELECT r.cop_rate INTO v_rate FROM cobranza_rates_for(ctx.target_user_id) r;
      IF v_rate IS NULL OR v_rate <= 0 THEN RAISE EXCEPTION 'No hay tasa en pesos configurada'; END IF;
    END IF;
    v_value := round(v_usd + CASE WHEN v_cop > 0 THEN v_cop / v_rate ELSE 0 END, 2);
    -- los pesos pueden pasarse un poco (billetes/monedas): hasta lo que vale una moneda de 50
    v_slack := COALESCE(50.0 / v_rate, 0);
    IF v_value > v_pending + v_slack + 0.009 THEN RAISE EXCEPTION 'El monto no puede pasar de lo que debe (%)', v_pending; END IF;
    v_paid_now := LEAST(v_value, v_pending);
  ELSE
    IF v_cop > 0 THEN RAISE EXCEPTION 'Esa deuda es en pesos: entrégala en pesos'; END IF;
    IF v_usd > v_pending + 0.009 THEN RAISE EXCEPTION 'El monto no puede pasar de lo que debe (%)', v_pending; END IF;
    v_paid_now := v_usd;
  END IF;
  IF v_usd > 0 THEN
    IF p_breakdown IS NULL OR p_breakdown = '{}'::jsonb THEN RAISE EXCEPTION 'Cuenta los billetes y escribe cuántos hay de cada denominación'; END IF;
    SELECT COALESCE(sum((e.key)::numeric * (e.value)::numeric), 0) INTO bsum FROM jsonb_each_text(p_breakdown) e;
    IF abs(bsum - v_usd) > 0.009 THEN RAISE EXCEPTION 'El detalle de billetes no suma el monto'; END IF;
  END IF;
  IF v_cop > 0 THEN
    IF p_breakdown_cop IS NULL OR p_breakdown_cop = '{}'::jsonb THEN RAISE EXCEPTION 'Cuenta los billetes de pesos y escribe cuántos hay de cada denominación'; END IF;
    SELECT COALESCE(sum((e.key)::numeric * (e.value)::numeric), 0) INTO bsum FROM jsonb_each_text(p_breakdown_cop) e;
    IF abs(bsum - v_cop) > 0.009 THEN RAISE EXCEPTION 'El detalle de billetes de pesos no suma el monto'; END IF;
  END IF;
  SELECT name INTO v_sname FROM sellers WHERE id = d.seller_id;
  IF v_usd > 0 THEN
    INSERT INTO petty_cash_receipt_counters (user_id, last_number) VALUES (ctx.target_user_id, 1)
      ON CONFLICT (user_id) DO UPDATE SET last_number = petty_cash_receipt_counters.last_number + 1 RETURNING last_number INTO v_receipt;
    INSERT INTO petty_cash_movements (user_id, type, currency, amount, concept, seller_id, delivered_by, delivered_by_seller_id, received_by, receipt_number, movement_date, bill_breakdown, entrega_id)
    VALUES (ctx.target_user_id, 'ingreso', d.currency, v_usd, 'Pago de diferencia de entrega · ' || COALESCE(v_sname, 'vendedor') || COALESCE(' · ' || NULLIF(btrim(p_note), ''), ''),
            d.seller_id, COALESCE(v_sname, 'Vendedor'), d.seller_id, COALESCE(ctx.display_name, 'Oficina'), v_receipt, current_date, p_breakdown, d.entrega_id);
  END IF;
  IF v_cop > 0 THEN
    INSERT INTO petty_cash_receipt_counters (user_id, last_number) VALUES (ctx.target_user_id, 1)
      ON CONFLICT (user_id) DO UPDATE SET last_number = petty_cash_receipt_counters.last_number + 1 RETURNING last_number INTO v_receipt;
    INSERT INTO petty_cash_movements (user_id, type, currency, amount, concept, seller_id, delivered_by, delivered_by_seller_id, received_by, exchange_rate, receipt_number, movement_date, bill_breakdown, entrega_id)
    VALUES (ctx.target_user_id, 'ingreso', 'COP', v_cop,
            'Pago de diferencia de entrega en pesos · ' || COALESCE(v_sname, 'vendedor') || ' · COP ' || to_char(v_cop, 'FM999999990') || ' a tasa ' || to_char(v_rate, 'FM999999990.##') || ' = $' || to_char(round(v_cop / v_rate, 2), 'FM999990.00') || COALESCE(' · ' || NULLIF(btrim(p_note), ''), ''),
            d.seller_id, COALESCE(v_sname, 'Vendedor'), d.seller_id, COALESCE(ctx.display_name, 'Oficina'), v_rate, v_receipt, current_date, p_breakdown_cop, d.entrega_id);
  END IF;
  UPDATE seller_cash_debts SET paid = paid + v_paid_now, status = CASE WHEN paid + v_paid_now >= amount - 0.009 THEN 'saldada' ELSE 'pendiente' END,
         settled_at = CASE WHEN paid + v_paid_now >= amount - 0.009 THEN now() END WHERE id = p_debt_id;
END; $function$;
GRANT EXECUTE ON FUNCTION public.settle_seller_cash_debt(bigint, numeric, jsonb, text, numeric, jsonb) TO authenticated;
