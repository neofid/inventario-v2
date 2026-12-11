-- Resumen financiero: medido en producción, tardaba 6-7s. La función recalculaba el saldo "antes del mes"
-- con una subconsulta correlacionada (recorriendo _rf_mov) DOS VECES por cada cuenta/moneda -- una para
-- saldo_inicial y otra, idéntica, para saldo_final -- además de otras dos subconsultas más para el saldo
-- manual guardado. Esta versión agrega _rf_mov UNA sola vez por cuenta/moneda (saldo antes del mes, y los
-- ingresos/egresos del mes) y reutiliza ese resultado para saldo_inicial y saldo_final. Misma lógica, mismo
-- resultado, sin repetir el mismo recorrido de datos cuatro veces.
CREATE OR REPLACE FUNCTION public.get_resumen_financiero(p_anio int, p_mes int)
 RETURNS jsonb
 LANGUAGE plpgsql
 VOLATILE
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  ctx record; v_owner uuid; v_desde date; v_hasta_excl date; v_ventas numeric; v_cuentas jsonb;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR NOT (ctx.role = 'admin' OR can_access_owner(ctx.target_user_id, ARRAY['reportes', 'contabilidad', 'cajachica']::text[])) THEN
    RAISE EXCEPTION 'No autorizado';
  END IF;
  v_owner := ctx.target_user_id;
  IF p_anio IS NULL OR p_mes IS NULL OR p_mes < 1 OR p_mes > 12 THEN RAISE EXCEPTION 'Indica el mes y el año'; END IF;
  v_desde := make_date(p_anio, p_mes, 1);
  v_hasta_excl := (v_desde + interval '1 month')::date;

  SELECT COALESCE(round(sum(-m.quantity_change * COALESCE(m.unit_price, 0))::numeric, 2), 0) INTO v_ventas
    FROM stock_movements m
   WHERE m.user_id = v_owner AND m.type = 'Salida' AND m.quantity_change < 0
     AND (m.timestamp AT TIME ZONE 'America/Caracas') >= v_desde AND (m.timestamp AT TIME ZONE 'America/Caracas') < v_hasta_excl;

  DROP TABLE IF EXISTS _rf_mov;
  CREATE TEMP TABLE _rf_mov (cuenta text, orden int, moneda text, fecha date, tipo text, concepto text, monto numeric) ON COMMIT DROP;

  INSERT INTO _rf_mov
  SELECT 'EFECTIVO' || CASE WHEN currency = 'COP' THEN ' (Pesos)' ELSE '' END, 1, currency, movement_date, type,
         COALESCE(NULLIF(btrim(concept), ''), 'Sin concepto'), amount
    FROM petty_cash_movements WHERE user_id = v_owner;

  INSERT INTO _rf_mov
  SELECT 'CAJA MAYOR' || CASE WHEN currency = 'COP' THEN ' (Pesos)' ELSE '' END, 2, currency, movement_date, type,
         COALESCE(NULLIF(btrim(concept), ''), 'Sin concepto'), amount
    FROM caja_mayor_movements WHERE user_id = v_owner;

  -- el monto va en la moneda real de la cuenta (b.amount), no convertido a dólares: Bancamiga Corriente y
  -- Provincial están en bolívares y deben verse en Bs, no en su equivalente en USD.
  INSERT INTO _rf_mov
  SELECT COALESCE(pa.label, initcap(replace(b.account, '_', ' '))), 3, b.currency, b.movement_date, b.type,
         COALESCE(NULLIF(btrim(b.concept), ''), 'Sin concepto'), b.amount
    FROM bank_movements b LEFT JOIN payment_accounts pa ON pa.id = b.payment_account_id
   WHERE b.user_id = v_owner AND COALESCE(b.status, 'confirmado') = 'confirmado';

  -- un solo recorrido de _rf_mov por cuenta/moneda: lo acumulado antes del mes, y lo entrado/salido en el
  -- mes -- en vez de que cada cuenta vuelva a sumar "antes del mes" por separado para inicio y para cierre.
  DROP TABLE IF EXISTS _rf_acum;
  CREATE TEMP TABLE _rf_acum (cuenta text, moneda text, antes numeric, en_mes numeric) ON COMMIT DROP;
  INSERT INTO _rf_acum
  SELECT cuenta, moneda,
         round(sum(CASE WHEN fecha < v_desde THEN (CASE WHEN tipo = 'ingreso' THEN monto ELSE -monto END) ELSE 0 END), 2),
         round(sum(CASE WHEN fecha >= v_desde AND fecha < v_hasta_excl THEN (CASE WHEN tipo = 'ingreso' THEN monto ELSE -monto END) ELSE 0 END), 2)
    FROM _rf_mov GROUP BY cuenta, moneda;

  -- igual, pero el saldo manual (si lo hay) también se resuelve una sola vez por cuenta/moneda: el más
  -- reciente guardado hasta el 1° del mes, con lo acumulado en _rf_mov desde esa fecha hasta el inicio del mes.
  DROP TABLE IF EXISTS _rf_saldo_inicial;
  CREATE TEMP TABLE _rf_saldo_inicial (cuenta text, moneda text, saldo numeric) ON COMMIT DROP;
  INSERT INTO _rf_saldo_inicial
  SELECT c.cuenta, c.moneda,
         COALESCE(
           (SELECT s.saldo + COALESCE((SELECT round(sum(CASE WHEN m2.tipo = 'ingreso' THEN m2.monto ELSE -m2.monto END), 2)
                                          FROM _rf_mov m2 WHERE m2.cuenta = c.cuenta AND m2.moneda = c.moneda AND m2.fecha > s.fecha AND m2.fecha < v_desde), 0)
              FROM resumen_financiero_saldos_iniciales s
             WHERE s.user_id = v_owner AND s.cuenta = c.cuenta AND s.moneda = c.moneda AND s.fecha <= v_desde
             ORDER BY s.fecha DESC LIMIT 1),
           a.antes, 0)
    FROM (SELECT DISTINCT cuenta, moneda FROM _rf_mov
          UNION SELECT DISTINCT cuenta, moneda FROM resumen_financiero_saldos_iniciales WHERE user_id = v_owner) c
    LEFT JOIN _rf_acum a ON a.cuenta = c.cuenta AND a.moneda = c.moneda;

  SELECT jsonb_agg(cu ORDER BY (cu ->> 'orden')::int, cu ->> 'cuenta') INTO v_cuentas
    FROM (
      SELECT jsonb_build_object(
        'cuenta', c.cuenta, 'orden', c.orden, 'moneda', c.moneda,
        'saldo_inicial', COALESCE(si.saldo, 0),
        'ingresos', COALESCE((SELECT jsonb_agg(jsonb_build_object('concepto', i.concepto, 'monto', i.monto) ORDER BY i.monto DESC)
                                FROM (SELECT concepto, round(sum(monto), 2) AS monto FROM _rf_mov m3
                                       WHERE m3.cuenta = c.cuenta AND m3.moneda = c.moneda AND m3.tipo = 'ingreso' AND m3.fecha >= v_desde AND m3.fecha < v_hasta_excl
                                      GROUP BY concepto) i), '[]'::jsonb),
        'egresos', COALESCE((SELECT jsonb_agg(jsonb_build_object('concepto', e.concepto, 'monto', e.monto) ORDER BY e.monto DESC)
                               FROM (SELECT concepto, round(sum(monto), 2) AS monto FROM _rf_mov m4
                                      WHERE m4.cuenta = c.cuenta AND m4.moneda = c.moneda AND m4.tipo <> 'ingreso' AND m4.fecha >= v_desde AND m4.fecha < v_hasta_excl
                                     GROUP BY concepto) e), '[]'::jsonb),
        'saldo_final', COALESCE(si.saldo, 0) + COALESCE(a.en_mes, 0)
      ) AS cu
      FROM (
        SELECT cuenta, moneda, min(orden) AS orden
          FROM (
            SELECT cuenta, orden, moneda FROM _rf_mov
            UNION ALL
            SELECT s.cuenta, 4, s.moneda FROM resumen_financiero_saldos_iniciales s WHERE s.user_id = v_owner
          ) u
         GROUP BY cuenta, moneda
      ) c
      LEFT JOIN _rf_acum a ON a.cuenta = c.cuenta AND a.moneda = c.moneda
      LEFT JOIN _rf_saldo_inicial si ON si.cuenta = c.cuenta AND si.moneda = c.moneda
    ) t;

  RETURN jsonb_build_object('anio', p_anio, 'mes', p_mes, 'ventas_netas', v_ventas, 'cuentas', COALESCE(v_cuentas, '[]'::jsonb));
END
$function$;
GRANT EXECUTE ON FUNCTION public.get_resumen_financiero(int, int) TO authenticated;
