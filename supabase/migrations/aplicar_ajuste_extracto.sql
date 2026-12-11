-- Conciliar banco: cuando un ingreso con comisión en el extracto NO corresponde a un cobro de cliente
-- (queda en "Sin cobro registrado", p. ej. un interés que pagó el banco), antes había que ir aparte a
-- "Registrar ajuste" dos veces (el ingreso y la comisión). Esta función hace ambas cosas de una vez,
-- con la fecha real del extracto, y deja la línea marcada como importada para no duplicarla si se
-- vuelve a subir el mismo estado de cuenta.
CREATE OR REPLACE FUNCTION public.aplicar_ajuste_extracto(
  p_banco text, p_account text, p_payment_account_id integer, p_currency text, p_rate numeric,
  p_ref text, p_fecha date, p_descripcion text, p_importe numeric, p_concepto_ingreso text,
  p_comision_ref text, p_comision_desc text, p_comision numeric, p_concepto_comision text DEFAULT 'Comisión bancaria'
) RETURNS bigint
 LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE v_owner uuid := conciliacion_owner(); v_usd_in numeric; v_usd_com numeric; v_id bigint;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM payment_accounts pa WHERE pa.id = p_payment_account_id AND pa.user_id = v_owner) THEN
    RAISE EXCEPTION 'Esa cuenta no existe';
  END IF;
  IF EXISTS (SELECT 1 FROM banco_extracto_lineas WHERE user_id = v_owner AND banco = p_banco AND referencia = p_ref) THEN
    RAISE EXCEPTION 'Esta línea ya se importó antes';
  END IF;
  IF p_importe IS NULL OR p_importe <= 0 THEN RAISE EXCEPTION 'Monto inválido'; END IF;
  IF p_comision IS NULL OR p_comision <= 0 OR p_comision >= p_importe THEN RAISE EXCEPTION 'Comisión inválida'; END IF;
  IF p_concepto_ingreso IS NULL OR btrim(p_concepto_ingreso) = '' THEN RAISE EXCEPTION 'Escribe un concepto para el ingreso'; END IF;
  IF p_currency = 'USD' THEN
    v_usd_in := p_importe; v_usd_com := p_comision;
  ELSE
    IF p_rate IS NULL OR p_rate <= 0 THEN RAISE EXCEPTION 'Falta la tasa para convertir a dólares'; END IF;
    v_usd_in := round(p_importe / p_rate, 2); v_usd_com := round(p_comision / p_rate, 2);
  END IF;
  INSERT INTO bank_movements (user_id, account, type, currency, amount, rate, amount_usd, concept, payment_account_id, movement_date, created_by, status)
  VALUES (v_owner, p_account, 'ingreso', p_currency, p_importe, CASE WHEN p_currency = 'USD' THEN NULL ELSE p_rate END, v_usd_in,
          btrim(p_concepto_ingreso), p_payment_account_id, p_fecha, auth.uid(), 'confirmado')
  RETURNING id INTO v_id;
  INSERT INTO bank_movements (user_id, account, type, currency, amount, rate, amount_usd, concept, payment_account_id, movement_date, created_by, status)
  VALUES (v_owner, p_account, 'egreso', p_currency, p_comision, CASE WHEN p_currency = 'USD' THEN NULL ELSE p_rate END, v_usd_com,
          btrim(COALESCE(NULLIF(p_concepto_comision, ''), 'Comisión bancaria')), p_payment_account_id, p_fecha, auth.uid(), 'confirmado');
  INSERT INTO banco_extracto_lineas (user_id, banco, referencia, fecha, descripcion, importe, tipo, par_referencia, by_name)
  VALUES (v_owner, p_banco, p_ref, p_fecha, p_descripcion, p_importe, 'ingreso', p_comision_ref, actor_name())
  ON CONFLICT (user_id, banco, referencia) DO NOTHING;
  INSERT INTO banco_extracto_lineas (user_id, banco, referencia, fecha, descripcion, importe, tipo, par_referencia, by_name)
  VALUES (v_owner, p_banco, p_comision_ref, p_fecha, p_comision_desc, -p_comision, 'comision', p_ref, actor_name())
  ON CONFLICT (user_id, banco, referencia) DO NOTHING;
  RETURN v_id;
END $function$;

GRANT EXECUTE ON FUNCTION public.aplicar_ajuste_extracto(text, text, integer, text, numeric, text, date, text, numeric, text, text, text, numeric, text) TO authenticated;
