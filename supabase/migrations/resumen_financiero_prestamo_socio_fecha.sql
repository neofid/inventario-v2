-- Un prestamo a socios/personal se veia en el Resumen financiero con la nota (el motivo) como si fuera el
-- nombre de la transaccion, por ejemplo "ARREGLO LAVADORA CASA ATLIO" -- no se veia profesional, y tampoco
-- decia a quien ni en que fecha fue el prestamo. Ahora el concepto trae, aparte, a quien se le presto
-- (debtor_name) y la fecha; la nota sigue viajando al final para quien la necesite (la pantalla la deja
-- oculta detras de un icono, y el PDF pregunta si se incluye o no al imprimir).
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
  SELECT 'EFECTIVO' || CASE WHEN pm.currency = 'COP' THEN ' (Pesos)' ELSE ' (Dólares)' END, 1, pm.currency, pm.movement_date, pm.type,
         CASE
           -- "Hacia caja mayor" a secas, o con lo que sea que se haya escrito aparte (p. ej. "· recibo N°403"):
           -- siempre se le agrega quién lo recibió, al final de lo que ya traía, no en vez de.
           WHEN pm.concept LIKE 'Hacia caja mayor%'
                AND COALESCE(NULLIF(btrim(COALESCE(pm.received_by, '')), ''), sr.name, NULLIF(btrim(COALESCE(cm.received_by, '')), ''), NULLIF(btrim(COALESCE(cm.person, '')), '')) IS NOT NULL
             THEN pm.concept || ' · ' || COALESCE(NULLIF(btrim(pm.received_by), ''), sr.name, NULLIF(btrim(cm.received_by), ''), NULLIF(btrim(cm.person), ''))
           WHEN pm.concept LIKE 'Ajuste de la entrega%' AND sv.name IS NOT NULL
             THEN pm.concept || ' · ' || sv.name
           -- cualquier otro traspaso con Caja mayor (concepto libre, identificado por el enlace petty_cash_id,
           -- no por el texto): se marca como tal para que el resumen los agrupe a todos juntos.
           WHEN cm.id IS NOT NULL AND pm.concept NOT LIKE 'Hacia caja mayor%'
             THEN 'Traspaso ' || (CASE pm.type WHEN 'ingreso' THEN 'desde la Caja mayor' ELSE 'hacia la Caja mayor' END)
                  || ' · ' || COALESCE(NULLIF(btrim(pm.concept), ''), 'Sin concepto')
           -- a quién se le prestó y en qué fecha, aparte de la nota (el motivo) -- la pantalla/PDF deciden
           -- si esa nota se muestra o no, pero el nombre y la fecha siempre van.
           WHEN pm.concept = 'Préstamos socios y tipo de personal'
             THEN pm.concept || ' · ' || COALESCE(NULLIF(btrim(pm.debtor_name), ''), '') || ' · ' || to_char(pm.movement_date, 'DD/MM/YYYY')
                  || CASE WHEN NULLIF(btrim(COALESCE(pm.notes, '')), '') IS NOT NULL THEN ' · ' || btrim(pm.notes) ELSE '' END
           WHEN COALESCE(NULLIF(btrim(pm.concept), ''), 'Sin concepto') NOT LIKE '%·%' AND NULLIF(btrim(COALESCE(pm.notes, '')), '') IS NOT NULL
             THEN COALESCE(NULLIF(btrim(pm.concept), ''), 'Sin concepto') || ' · ' || btrim(pm.notes)
           ELSE COALESCE(NULLIF(btrim(pm.concept), ''), 'Sin concepto')
         END,
         pm.amount
    FROM petty_cash_movements pm
    LEFT JOIN sellers sr ON sr.id = pm.received_by_seller_id
    LEFT JOIN sellers sv ON sv.id = pm.seller_id
    LEFT JOIN caja_mayor_movements cm ON cm.petty_cash_id = pm.id
   WHERE pm.user_id = v_owner;

  INSERT INTO _rf_mov
  SELECT 'CAJA MAYOR EFECTIVO' || CASE WHEN currency = 'COP' THEN ' (Pesos)' ELSE ' (Dólares)' END, 2, currency, movement_date, type,
         CASE
           -- la otra cara del mismo traspaso (ve arriba, lado EFECTIVO): aquí también se identifica por el
           -- enlace (petty_cash_id apunta al movimiento de la Caja principal), no por el texto.
           WHEN petty_cash_id IS NOT NULL
             THEN 'Traspaso ' || (CASE type WHEN 'ingreso' THEN 'desde la Caja principal' ELSE 'hacia la Caja principal' END)
                  || ' · ' || COALESCE(NULLIF(btrim(concept), ''), 'Sin concepto')
           ELSE COALESCE(NULLIF(btrim(concept), ''), 'Sin concepto')
         END,
         amount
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
  -- Esta suma (y por lo tanto el saldo inicial/final) SÍ incluye la Sinceración: el saldo tiene que seguir
  -- cuadrando con el real; lo único que se oculta es su línea en el desglose de ingresos/egresos de abajo.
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
                                         AND m3.concepto NOT LIKE 'Sinceración de saldo real%'
                                      GROUP BY concepto) i), '[]'::jsonb),
        'egresos', COALESCE((SELECT jsonb_agg(jsonb_build_object('concepto', e.concepto, 'monto', e.monto) ORDER BY e.monto DESC)
                               FROM (SELECT concepto, round(sum(monto), 2) AS monto FROM _rf_mov m4
                                      WHERE m4.cuenta = c.cuenta AND m4.moneda = c.moneda AND m4.tipo <> 'ingreso' AND m4.fecha >= v_desde AND m4.fecha < v_hasta_excl
                                        AND m4.concepto NOT LIKE 'Sinceración de saldo real%'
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
