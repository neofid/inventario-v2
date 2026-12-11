-- Nota de crédito contra la factura de un cliente (Cuentas por Cobrar), para los casos que no son una devolución
-- de mercancía: interés perdonado, error de facturación, descuento posterior o condonación parcial de deuda.
-- Usa el mismo mecanismo que ya existe para notas de crédito (cpc_abonos kind='devolucion': baja el saldo pero
-- no cuenta como dinero cobrado), sin pasar por el flujo de devolución de mercancía (que exige unidades reales).
-- Por ahora sin código OTP (igual que se pidió para el ajuste de bancos); se puede agregar después si hace falta.

ALTER TABLE public.cpc_abonos ADD COLUMN IF NOT EXISTS reason_code text;
ALTER TABLE public.cpc_abonos DROP CONSTRAINT IF EXISTS cpc_abonos_reason_code_check;
ALTER TABLE public.cpc_abonos ADD CONSTRAINT cpc_abonos_reason_code_check
  CHECK (reason_code IS NULL OR reason_code IN ('interes_perdonado', 'error_facturacion', 'descuento_posterior', 'condonacion_parcial'));

CREATE OR REPLACE FUNCTION public.register_cxc_credit_note(p_cuenta_id integer, p_amount numeric, p_scenario text, p_reason text DEFAULT NULL)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; cu record; v_label text; v_pending numeric; v_total_paid numeric;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR NOT (ctx.role IN ('admin', 'oficina') OR can_access_owner(ctx.target_user_id, ARRAY['cxc']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF p_amount IS NULL OR p_amount <= 0 THEN RAISE EXCEPTION 'El monto debe ser mayor que cero'; END IF;
  IF p_scenario NOT IN ('interes_perdonado', 'error_facturacion', 'descuento_posterior', 'condonacion_parcial') THEN RAISE EXCEPTION 'Motivo inválido'; END IF;

  SELECT * INTO cu FROM cuentas_por_cobrar WHERE id = p_cuenta_id AND user_id = ctx.target_user_id FOR UPDATE;
  IF cu.id IS NULL THEN RAISE EXCEPTION 'Cuenta no encontrada'; END IF;
  v_pending := cu.total_amount - cu.paid_amount;
  IF p_amount > v_pending + 0.01 THEN RAISE EXCEPTION 'El monto no puede ser mayor que el saldo pendiente (%)', v_pending; END IF;

  v_label := CASE p_scenario
    WHEN 'interes_perdonado' THEN 'Interés perdonado'
    WHEN 'error_facturacion' THEN 'Error de facturación'
    WHEN 'descuento_posterior' THEN 'Descuento posterior'
    ELSE 'Condonación parcial de deuda' END;

  INSERT INTO cpc_abonos (cuenta_id, amount, payment_date, notes, kind, reason_code)
  VALUES (p_cuenta_id, p_amount, now(), 'Nota de crédito - ' || v_label || COALESCE(': ' || NULLIF(btrim(p_reason), ''), ''), 'devolucion', p_scenario);

  SELECT COALESCE(sum(amount), 0) INTO v_total_paid FROM cpc_abonos WHERE cuenta_id = p_cuenta_id;
  UPDATE cuentas_por_cobrar SET paid_amount = v_total_paid,
         status = CASE WHEN v_total_paid >= total_amount - 0.0001 THEN 'pagado' WHEN v_total_paid > 0 THEN 'parcial' ELSE 'pendiente' END
   WHERE id = p_cuenta_id;
END $function$;
REVOKE ALL ON FUNCTION public.register_cxc_credit_note(integer, numeric, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.register_cxc_credit_note(integer, numeric, text, text) TO authenticated;
