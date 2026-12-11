-- Amplía la conciliación del estado de cuenta: antes solo se buscaban ingresos cuyo concepto empezara con
-- "CR.I/REC" o "DR OB" seguidos de una comisión "COMIS. CR.I OB REC"/"COM. PAGO MOVIL" -- muchos movimientos reales
-- (intereses, depósitos, traspasos, impuestos, comisiones de transferencia, etc.) quedaban totalmente invisibles.
--
-- Ahora el emparejamiento ingreso+comisión ya no depende del texto del concepto (cada banco lo redacta distinto):
-- se arma con el tipo de movimiento (ingreso/egreso, que ahora manda la app ya calculado a partir del saldo de
-- cada línea) y la referencia (misma referencia o la siguiente, mismo día, comisión menor al 10% del ingreso).
-- Y se agrega una lista "otros" con TODO movimiento del extracto que no quedó emparejado y que todavía no se
-- había registrado antes, para que no se pierda nada: el usuario decide, línea por línea, si lo registra como
-- ingreso o egreso suelto, o si lo marca como revisado (p. ej. un traspaso entre cuentas propias que ya se
-- contabilizó por otro lado) para que no se lo vuelva a mostrar la próxima vez que suba el mismo estado de cuenta.

CREATE OR REPLACE FUNCTION public.conciliar_extracto_preview(p_banco text, p_accounts integer[], p_lines jsonb)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE v_owner uuid := conciliacion_owner(); res jsonb := '[]'::jsonb; otros jsonb := '[]'::jsonb;
        i record; c record; cand jsonb; n int; same int; pg record; st text; nota text; pct numeric;
        usados text[] := '{}';
BEGIN
  FOR i IN
    SELECT (l ->> 'ref') AS ref, (l ->> 'fecha')::date AS fecha, l ->> 'desc' AS descr, (l ->> 'importe')::numeric AS importe
      FROM jsonb_array_elements(p_lines) l
     WHERE COALESCE(l ->> 'tipo', 'ingreso') = 'ingreso' AND (l ->> 'importe')::numeric > 0
     ORDER BY (l ->> 'fecha')::date, (l ->> 'ref')::bigint
  LOOP
    -- comisión candidata: misma fecha, egreso, referencia igual o la siguiente, monto menor al ingreso y no más del 10%
    SELECT (l ->> 'ref') AS ref, l ->> 'desc' AS descr, -(l ->> 'importe')::numeric AS monto INTO c
      FROM jsonb_array_elements(p_lines) l
     WHERE (l ->> 'fecha')::date = i.fecha AND COALESCE(l ->> 'tipo', 'egreso') = 'egreso'
       AND (l ->> 'ref') IN (i.ref, (i.ref::bigint + 1)::text)
       AND (l ->> 'importe')::numeric > 0 AND (l ->> 'importe')::numeric < i.importe * 0.1
     ORDER BY (l ->> 'ref') = i.ref DESC
     LIMIT 1;
    CONTINUE WHEN c IS NULL;
    usados := usados || i.ref || c.ref;
    pct := round(c.monto / NULLIF(i.importe, 0) * 100, 3);
    nota := CASE WHEN pct < 1.4 OR pct > 1.6 THEN 'La comisión es ' || pct || ' % del ingreso (lo normal es 1,5 %)' END;

    SELECT count(*) INTO same FROM jsonb_array_elements(p_lines) l WHERE (l ->> 'importe')::numeric = i.importe AND COALESCE(l ->> 'tipo', 'ingreso') = 'ingreso';
    SELECT COALESCE(jsonb_agg(jsonb_build_object('pago_id', p.id, 'cliente', COALESCE(m.client_name, ''), 'factura', m.sale_number, 'fecha', m.movement_date, 'comision', p.commission, 'monto', p.amount) ORDER BY m.movement_date), '[]'::jsonb), count(*)
      INTO cand, n
      FROM cobranza_pagos p JOIN bank_movements m ON m.pago_id = p.id AND m.type = 'ingreso'
     WHERE p.user_id = v_owner AND m.payment_account_id = ANY (p_accounts) AND m.currency = 'VES'
       AND p.voided_at IS NULL AND p.status <> 'rechazado' AND m.status <> 'rechazado'
       AND abs(p.amount - i.importe) < 0.01 AND m.movement_date BETWEEN i.fecha - 3 AND i.fecha + 3;

    IF EXISTS (SELECT 1 FROM banco_extracto_lineas WHERE user_id = v_owner AND banco = p_banco AND referencia = i.ref) THEN
      st := 'ya_importada';
    ELSIF n = 0 THEN st := 'sin_cobro';
    ELSIF n = 1 AND same = 1 THEN
      SELECT * INTO pg FROM cobranza_pagos WHERE id = (cand -> 0 ->> 'pago_id')::bigint;
      IF COALESCE(pg.commission, 0) = 0 THEN st := 'listo';
      ELSIF abs(pg.commission - c.monto) < 0.01 THEN st := 'ya_aplicada';
      ELSE st := 'dudoso'; nota := COALESCE(nota || '. ', '') || 'El cobro ya tiene una comisión distinta (Bs ' || pg.commission || ')'; END IF;
    ELSE st := 'dudoso'; nota := COALESCE(nota || '. ', '') || 'Hay más de un cobro posible para este monto: elige cuál es';
    END IF;

    res := res || jsonb_build_object('ref', i.ref, 'fecha', i.fecha, 'descripcion', btrim(i.descr), 'importe', i.importe, 'comision_ref', c.ref, 'comision_desc', btrim(c.descr),
                                     'comision', c.monto, 'pct', pct, 'estado', st, 'nota', nota, 'candidatos', cand);
  END LOOP;

  -- Todo lo demás del extracto que no quedó emparejado arriba y que todavía no se había registrado.
  SELECT COALESCE(jsonb_agg(jsonb_build_object('ref', l ->> 'ref', 'fecha', (l ->> 'fecha')::date, 'descripcion', btrim(l ->> 'desc'),
                                                'importe', (l ->> 'importe')::numeric, 'tipo', COALESCE(l ->> 'tipo', 'ingreso'))
                             ORDER BY (l ->> 'fecha')::date, (l ->> 'ref')::bigint), '[]'::jsonb)
    INTO otros
    FROM jsonb_array_elements(p_lines) l
   WHERE NOT (l ->> 'ref' = ANY (usados))
     AND NOT EXISTS (SELECT 1 FROM banco_extracto_lineas WHERE user_id = v_owner AND banco = p_banco AND referencia = l ->> 'ref');

  RETURN jsonb_build_object('items', res, 'otros', otros);
END $function$;

-- Registra un movimiento suelto del extracto (sin comisión emparejada): un ingreso o un egreso por su cuenta
-- (p. ej. un depósito, un traspaso, un impuesto o una comisión de transferencia), con la fecha real del extracto,
-- y lo deja marcado para no volver a ofrecerlo si se importa de nuevo el mismo estado de cuenta.
CREATE OR REPLACE FUNCTION public.registrar_movimiento_extracto(
  p_banco text, p_account text, p_payment_account_id integer, p_currency text, p_rate numeric,
  p_ref text, p_fecha date, p_descripcion text, p_importe numeric, p_tipo text, p_concepto text
) RETURNS bigint
 LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE v_owner uuid := conciliacion_owner(); v_usd numeric; v_id bigint;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM payment_accounts pa WHERE pa.id = p_payment_account_id AND pa.user_id = v_owner) THEN
    RAISE EXCEPTION 'Esa cuenta no existe';
  END IF;
  IF EXISTS (SELECT 1 FROM banco_extracto_lineas WHERE user_id = v_owner AND banco = p_banco AND referencia = p_ref) THEN
    RAISE EXCEPTION 'Esta línea ya se importó antes';
  END IF;
  IF p_tipo NOT IN ('ingreso', 'egreso') THEN RAISE EXCEPTION 'Tipo no válido'; END IF;
  IF p_importe IS NULL OR p_importe <= 0 THEN RAISE EXCEPTION 'Monto inválido'; END IF;
  IF p_concepto IS NULL OR btrim(p_concepto) = '' THEN RAISE EXCEPTION 'Escribe un concepto'; END IF;
  IF p_currency = 'USD' THEN
    v_usd := p_importe;
  ELSE
    IF p_rate IS NULL OR p_rate <= 0 THEN RAISE EXCEPTION 'Falta la tasa para convertir a dólares'; END IF;
    v_usd := round(p_importe / p_rate, 2);
  END IF;
  IF p_tipo = 'egreso' AND cambio_available(v_owner, 'bank', p_payment_account_id, p_currency) < p_importe - 0.005 THEN
    RAISE EXCEPTION 'No hay suficiente disponible en esa cuenta: tienes %', cambio_available(v_owner, 'bank', p_payment_account_id, p_currency);
  END IF;
  INSERT INTO bank_movements (user_id, account, type, currency, amount, rate, amount_usd, concept, payment_account_id, movement_date, created_by, status)
  VALUES (v_owner, p_account, p_tipo, p_currency, p_importe, CASE WHEN p_currency = 'USD' THEN NULL ELSE p_rate END, v_usd,
          btrim(p_concepto), p_payment_account_id, p_fecha, auth.uid(), 'confirmado')
  RETURNING id INTO v_id;
  INSERT INTO banco_extracto_lineas (user_id, banco, referencia, fecha, descripcion, importe, tipo, by_name)
  VALUES (v_owner, p_banco, p_ref, p_fecha, p_descripcion, CASE WHEN p_tipo = 'egreso' THEN -p_importe ELSE p_importe END, p_tipo, actor_name())
  ON CONFLICT (user_id, banco, referencia) DO NOTHING;
  RETURN v_id;
END $function$;

-- Marca una línea del extracto como revisada sin crear ningún movimiento de banco (p. ej. un traspaso entre
-- cuentas propias que ya se registró por otro lado): solo para que no se vuelva a ofrecer en la próxima importación.
CREATE OR REPLACE FUNCTION public.marcar_extracto_revisado(p_banco text, p_ref text, p_fecha date, p_descripcion text, p_importe numeric, p_tipo text)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE v_owner uuid := conciliacion_owner();
BEGIN
  IF p_tipo NOT IN ('ingreso', 'egreso') THEN RAISE EXCEPTION 'Tipo no válido'; END IF;
  INSERT INTO banco_extracto_lineas (user_id, banco, referencia, fecha, descripcion, importe, tipo, by_name)
  VALUES (v_owner, p_banco, p_ref, p_fecha, p_descripcion, CASE WHEN p_tipo = 'egreso' THEN -p_importe ELSE p_importe END, p_tipo, actor_name())
  ON CONFLICT (user_id, banco, referencia) DO NOTHING;
END $function$;

GRANT EXECUTE ON FUNCTION public.conciliar_extracto_preview(text, integer[], jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.registrar_movimiento_extracto(text, text, integer, text, numeric, text, date, text, numeric, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.marcar_extracto_revisado(text, text, date, text, numeric, text) TO authenticated;
