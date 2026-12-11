-- Pago adelantado a un proveedor (sin factura todavía): crea una "cuenta por pagar" con total_amount = 0 y el
-- abono completo, para que quede como saldo a favor del proveedor (igual al mecanismo que ya existe cuando se
-- paga de más una factura real). El concepto usa "Anticipos a proveedores · <Proveedor>" -- NO "Pago a
-- proveedor..." -- para que Resumen Financiero lo agrupe aparte como "Anticipos a proveedores", desglosado por
-- proveedor (la categorización ya agrupa por lo que viene antes de " · " en el concepto; no hace falta tocarla).
CREATE OR REPLACE FUNCTION public.register_cpp_advance(p_supplier_id bigint, p_kind text, p_account integer, p_currency text, p_amount numeric, p_rate numeric, p_date date, p_note text, p_receipt_url text DEFAULT NULL)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; v_name text; v_cuenta bigint; v_date date := COALESCE(p_date, current_date);
        v_usd numeric; v_key text; v_cur text[]; v_concept text; v_bm bigint; v_cm bigint; v_ab bigint; v_receipt integer;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.display_name INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF NOT (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['cxp', 'compras', 'cajachica']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;
  SELECT name INTO v_name FROM suppliers WHERE id = p_supplier_id AND user_id = ctx.target_user_id;
  IF v_name IS NULL THEN RAISE EXCEPTION 'Proveedor no encontrado'; END IF;
  IF p_amount IS NULL OR p_amount <= 0 THEN RAISE EXCEPTION 'Escribe el monto'; END IF;
  IF p_kind NOT IN ('caja', 'bank') THEN RAISE EXCEPTION 'Elige de dónde sale el dinero'; END IF;
  IF p_currency <> 'USD' AND (p_rate IS NULL OR p_rate <= 0) THEN RAISE EXCEPTION 'Escribe la tasa de cambio'; END IF;
  v_usd := CASE WHEN p_currency = 'USD' THEN p_amount ELSE round(p_amount / p_rate, 2) END;
  IF cambio_available(ctx.target_user_id, p_kind, p_account, p_currency) < p_amount - 0.005 THEN
    RAISE EXCEPTION 'No hay suficiente disponible: tienes %', cambio_available(ctx.target_user_id, p_kind, p_account, p_currency);
  END IF;
  v_concept := 'Anticipos a proveedores · ' || v_name;
  IF p_kind = 'caja' THEN
    IF p_currency NOT IN ('USD', 'COP') THEN RAISE EXCEPTION 'La Caja solo maneja dólares y pesos'; END IF;
    INSERT INTO petty_cash_receipt_counters (user_id, last_number) VALUES (ctx.target_user_id, 1)
      ON CONFLICT (user_id) DO UPDATE SET last_number = petty_cash_receipt_counters.last_number + 1 RETURNING last_number INTO v_receipt;
    INSERT INTO petty_cash_movements (user_id, type, currency, amount, concept, delivered_by, received_by, exchange_rate, receipt_number, movement_date)
    VALUES (ctx.target_user_id, 'retiro', p_currency, p_amount, v_concept, COALESCE(ctx.display_name, 'Oficina'), v_name, CASE WHEN p_currency = 'COP' THEN p_rate END, v_receipt, v_date)
    RETURNING id INTO v_cm;
  ELSE
    SELECT COALESCE(pm.bank_key, CASE pm.base WHEN 'zelle' THEN 'zelle' WHEN 'binance_pay' THEN 'binance_pay' WHEN 'transferencia_ves' THEN 'bs' WHEN 'bancolombia' THEN 'bancolombia' ELSE 'otro' END), pm.currencies
      INTO v_key, v_cur FROM payment_accounts pa JOIN payment_methods pm ON pm.id = pa.method_id WHERE pa.id = p_account AND pa.user_id = ctx.target_user_id;
    IF v_key IS NULL THEN RAISE EXCEPTION 'Elige la cuenta de Bancos de donde sale el pago'; END IF;
    IF NOT (p_currency = ANY (v_cur)) THEN RAISE EXCEPTION 'Esa cuenta no maneja %', p_currency; END IF;
    INSERT INTO bank_movements (user_id, account, type, currency, amount, rate, amount_usd, concept, movement_date, created_by, status, payment_account_id)
    VALUES (ctx.target_user_id, v_key, 'egreso', p_currency, p_amount, CASE WHEN p_currency = 'USD' THEN NULL ELSE p_rate END, v_usd, v_concept, v_date, auth.uid(), 'confirmado', p_account)
    RETURNING id INTO v_bm;
  END IF;
  INSERT INTO cuentas_por_pagar (user_id, supplier_id, supplier_name, invoice_number, total_amount, paid_amount, credit_days, issue_date, due_date, status, purchase_id)
  VALUES (ctx.target_user_id, p_supplier_id, v_name, 'Anticipo', 0, v_usd, 0, v_date, NULL, 'pagado', 'anticipo')
  RETURNING id INTO v_cuenta;
  INSERT INTO cpp_abonos (cuenta_id, amount, notes, receipt_url, payment_date, bank_movement_id, caja_movement_id, kind)
  VALUES (v_cuenta, v_usd, NULLIF(btrim(COALESCE(p_note, '')), ''), NULLIF(p_receipt_url, ''), v_date::timestamptz, v_bm, v_cm, 'factura')
  RETURNING id INTO v_ab;
  RETURN v_ab;
END $function$;
GRANT EXECUTE ON FUNCTION public.register_cpp_advance(bigint, text, integer, text, numeric, numeric, date, text, text) TO authenticated;
