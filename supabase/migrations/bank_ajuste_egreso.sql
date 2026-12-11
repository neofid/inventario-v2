-- "Registrar ajuste" ahora también admite egresos (ej. comisión bancaria mensual), no solo ingresos como intereses.
-- Mismo botón/pantalla, con un selector de Ingreso/Egreso -- el egreso valida que haya disponible en la cuenta.
DROP FUNCTION IF EXISTS public.register_bank_adjustment(text, integer, text, numeric, numeric, text, date, text, text);

CREATE OR REPLACE FUNCTION public.register_bank_adjustment(
  p_account text, p_payment_account_id integer, p_currency text, p_amount numeric,
  p_rate numeric DEFAULT NULL, p_concept text DEFAULT 'Interés bancario',
  p_date date DEFAULT NULL, p_reference text DEFAULT NULL, p_notes text DEFAULT NULL, p_type text DEFAULT 'ingreso'
) RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; v_date date := COALESCE(p_date, (now() AT TIME ZONE 'America/Caracas')::date); v_amount_usd numeric; v_id bigint; v_type text := COALESCE(NULLIF(p_type, ''), 'ingreso');
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR NOT (ctx.role IN ('admin', 'oficina') OR can_access_owner(ctx.target_user_id, ARRAY['cajachica']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF p_amount IS NULL OR p_amount <= 0 THEN RAISE EXCEPTION 'El monto debe ser mayor que cero'; END IF;
  IF p_concept IS NULL OR btrim(p_concept) = '' THEN RAISE EXCEPTION 'Escribe un concepto'; END IF;
  IF v_type NOT IN ('ingreso', 'egreso') THEN RAISE EXCEPTION 'Tipo no válido'; END IF;
  IF NOT EXISTS (SELECT 1 FROM payment_accounts pa WHERE pa.id = p_payment_account_id AND pa.user_id = ctx.target_user_id) THEN
    RAISE EXCEPTION 'Esa cuenta no existe';
  END IF;
  IF p_currency = 'USD' THEN
    v_amount_usd := p_amount;
  ELSE
    IF p_rate IS NULL OR p_rate <= 0 THEN RAISE EXCEPTION 'Falta la tasa para convertir a dólares'; END IF;
    v_amount_usd := round(p_amount / p_rate, 2);
  END IF;
  IF v_type = 'egreso' AND cambio_available(ctx.target_user_id, 'bank', p_payment_account_id, p_currency) < p_amount - 0.005 THEN
    RAISE EXCEPTION 'No hay suficiente disponible en esa cuenta: tienes %', cambio_available(ctx.target_user_id, 'bank', p_payment_account_id, p_currency);
  END IF;
  INSERT INTO bank_movements (user_id, account, type, currency, amount, rate, amount_usd, concept, payment_account_id, movement_date, created_by, status, reference, notes)
  VALUES (ctx.target_user_id, p_account, v_type, p_currency, p_amount, CASE WHEN p_currency = 'USD' THEN NULL ELSE p_rate END, v_amount_usd,
          btrim(p_concept), p_payment_account_id, v_date, auth.uid(), 'confirmado', NULLIF(btrim(COALESCE(p_reference, '')), ''), NULLIF(btrim(COALESCE(p_notes, '')), ''))
  RETURNING id INTO v_id;
  RETURN v_id;
END $function$;
REVOKE ALL ON FUNCTION public.register_bank_adjustment(text, integer, text, numeric, numeric, text, date, text, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.register_bank_adjustment(text, integer, text, numeric, numeric, text, date, text, text, text) TO authenticated;
