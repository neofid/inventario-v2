-- Salidas de Binance (USDT): se registran desde "Registrar Retiro", descuentan de la cuenta Binance y no llevan conteo de billetes.
-- Llevan el monto y el correo electrónico / ID de usuario de Binance de quien recibe (queda en la referencia del movimiento).
-- Las cuentas de Binance salen de Métodos de pago (método base «binance_pay»): si más adelante hay más cuentas, aparecen solas en la lista.

CREATE OR REPLACE FUNCTION public.get_binance_accounts()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; v_accounts jsonb; v_bal numeric;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR NOT (ctx.role IN ('admin', 'oficina') OR can_access_owner(ctx.target_user_id, ARRAY['cajachica']::text[])) THEN
    RETURN jsonb_build_object('accounts', '[]'::jsonb, 'balance', 0);
  END IF;
  SELECT COALESCE(jsonb_agg(jsonb_build_object('id', pa.id, 'label', pa.label) ORDER BY pa.sort, pa.id), '[]'::jsonb)
    INTO v_accounts
    FROM payment_accounts pa JOIN payment_methods pm ON pm.id = pa.method_id
   WHERE pa.user_id = ctx.target_user_id AND pa.active AND pm.base = 'binance_pay';
  SELECT COALESCE(sum(CASE WHEN bm.type = 'ingreso' THEN bm.amount ELSE -bm.amount END), 0) INTO v_bal
    FROM bank_movements bm WHERE bm.user_id = ctx.target_user_id AND bm.account = 'binance_pay' AND bm.status = 'confirmado';
  RETURN jsonb_build_object('accounts', v_accounts, 'balance', v_bal);
END; $function$;
GRANT EXECUTE ON FUNCTION public.get_binance_accounts() TO authenticated;

CREATE OR REPLACE FUNCTION public.register_binance_salida(p_account_id integer, p_amount numeric, p_recipient text, p_concept text,
    p_truck_id bigint DEFAULT NULL, p_expense_type text DEFAULT NULL, p_notes text DEFAULT NULL, p_date date DEFAULT NULL)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; v_bal numeric; v_label text; v_id bigint; v_date date := COALESCE(p_date, (now() AT TIME ZONE 'America/Caracas')::date);
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR NOT (ctx.role IN ('admin', 'oficina') OR can_access_owner(ctx.target_user_id, ARRAY['cajachica']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF p_amount IS NULL OR p_amount <= 0 THEN RAISE EXCEPTION 'El monto debe ser mayor que cero'; END IF;
  IF COALESCE(btrim(p_recipient), '') = '' THEN RAISE EXCEPTION 'Indica el correo electrónico o el ID de usuario de Binance de quien recibe'; END IF;
  IF COALESCE(btrim(p_concept), '') = '' THEN RAISE EXCEPTION 'Indica el concepto'; END IF;
  SELECT pa.label INTO v_label FROM payment_accounts pa JOIN payment_methods pm ON pm.id = pa.method_id
   WHERE pa.id = p_account_id AND pa.user_id = ctx.target_user_id AND pa.active AND pm.base = 'binance_pay';
  IF v_label IS NULL THEN RAISE EXCEPTION 'Esa no es una cuenta de Binance'; END IF;
  IF p_truck_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM trucks t WHERE t.id = p_truck_id AND t.user_id = ctx.target_user_id) THEN RAISE EXCEPTION 'Camión no válido'; END IF;
  SELECT COALESCE(sum(CASE WHEN type = 'ingreso' THEN amount ELSE -amount END), 0) INTO v_bal
    FROM bank_movements WHERE user_id = ctx.target_user_id AND account = 'binance_pay' AND status = 'confirmado';
  IF p_amount > v_bal + 0.004 THEN
    RAISE EXCEPTION 'La salida (% USDT) supera el saldo de Binance (% USDT)', to_char(p_amount, 'FM999G999G999D00'), to_char(v_bal, 'FM999G999G999D00');
  END IF;
  -- Binance se maneja 1 USDT = 1 USD, igual que sus ingresos
  INSERT INTO bank_movements (user_id, account, type, currency, amount, rate, amount_usd, concept, payment_account_id, movement_date, created_by, status, reference, truck_id, expense_type, notes)
  VALUES (ctx.target_user_id, 'binance_pay', 'egreso', 'USD', p_amount, NULL, p_amount, btrim(p_concept), p_account_id, v_date, auth.uid(), 'confirmado',
          btrim(p_recipient), p_truck_id, p_expense_type, NULLIF(btrim(COALESCE(p_notes, '')), ''))
  RETURNING id INTO v_id;
  RETURN jsonb_build_object('id', v_id, 'cuenta', v_label, 'destino', btrim(p_recipient));
END; $function$;
GRANT EXECUTE ON FUNCTION public.register_binance_salida(integer, numeric, text, text, bigint, text, text, date) TO authenticated;
