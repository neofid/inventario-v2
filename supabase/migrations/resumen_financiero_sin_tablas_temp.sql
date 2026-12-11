-- get_resumen_financiero tardaba más de los 8s que tiene el rol "authenticated" (el que usa la app), aunque las
-- tablas son chiquitas (cientos de filas): el motivo no era el tamaño de los datos sino que la función creaba
-- y borraba TRES tablas temporales en cada llamada (CREATE TEMP TABLE + DROP), algo que bajo el modo de
-- conexión por transacción de Supabase (PgBouncer) resulta caro sin importar cuántas filas tenga la tabla.
-- Esta versión hace EXACTAMENTE el mismo cálculo (mismas fórmulas, mismo resultado) pero con subconsultas
-- (WITH) en vez de tablas temporales, para quitar esa sobrecarga.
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

  WITH rf_mov AS MATERIALIZED (
    SELECT 'EFECTIVO' || CASE WHEN currency = 'COP' THEN ' (Pesos)' ELSE '' END AS cuenta, 1 AS orden, currency AS moneda, movement_date AS fecha, type AS tipo,
           COALESCE(NULLIF(btrim(concept), ''), 'Sin concepto') AS concepto, amount AS monto
      FROM petty_cash_movements WHERE user_id = v_owner
    UNION ALL
    SELECT 'CAJA MAYOR' || CASE WHEN currency = 'COP' THEN ' (Pesos)' ELSE '' END, 2, currency, movement_date, type,
           COALESCE(NULLIF(btrim(concept), ''), 'Sin concepto'), amount
      FROM caja_mayor_movements WHERE user_id = v_owner
    UNION ALL
    SELECT COALESCE(pa.label, initcap(replace(b.account, '_', ' '))), 3, b.currency, b.movement_date, b.type,
           COALESCE(NULLIF(btrim(b.concept), ''), 'Sin concepto'), b.amount
      FROM bank_movements b LEFT JOIN payment_accounts pa ON pa.id = b.payment_account_id
     WHERE b.user_id = v_owner AND COALESCE(b.status, 'confirmado') = 'confirmado'
  ),
  rf_acum AS (
    SELECT cuenta, moneda,
           round(sum(CASE WHEN fecha < v_desde THEN (CASE WHEN tipo = 'ingreso' THEN monto ELSE -monto END) ELSE 0 END), 2) AS antes,
           round(sum(CASE WHEN fecha >= v_desde AND fecha < v_hasta_excl THEN (CASE WHEN tipo = 'ingreso' THEN monto ELSE -monto END) ELSE 0 END), 2) AS en_mes
      FROM rf_mov GROUP BY cuenta, moneda
  ),
  rf_saldo_inicial AS (
    SELECT c.cuenta, c.moneda,
           COALESCE(
             (SELECT s.saldo + COALESCE((SELECT round(sum(CASE WHEN m2.tipo = 'ingreso' THEN m2.monto ELSE -m2.monto END), 2)
                                            FROM rf_mov m2 WHERE m2.cuenta = c.cuenta AND m2.moneda = c.moneda AND m2.fecha > s.fecha AND m2.fecha < v_desde), 0)
                FROM resumen_financiero_saldos_iniciales s
               WHERE s.user_id = v_owner AND s.cuenta = c.cuenta AND s.moneda = c.moneda AND s.fecha <= v_desde
               ORDER BY s.fecha DESC LIMIT 1),
             a.antes, 0) AS saldo
      FROM (SELECT DISTINCT cuenta, moneda FROM rf_mov
            UNION SELECT DISTINCT cuenta, moneda FROM resumen_financiero_saldos_iniciales WHERE user_id = v_owner) c
      LEFT JOIN rf_acum a ON a.cuenta = c.cuenta AND a.moneda = c.moneda
  )
  SELECT jsonb_agg(cu ORDER BY (cu ->> 'orden')::int, cu ->> 'cuenta') INTO v_cuentas
    FROM (
      SELECT jsonb_build_object(
        'cuenta', c.cuenta, 'orden', c.orden, 'moneda', c.moneda,
        'saldo_inicial', COALESCE(si.saldo, 0),
        'ingresos', COALESCE((SELECT jsonb_agg(jsonb_build_object('concepto', i.concepto, 'monto', i.monto) ORDER BY i.monto DESC)
                                FROM (SELECT concepto, round(sum(monto), 2) AS monto FROM rf_mov m3
                                       WHERE m3.cuenta = c.cuenta AND m3.moneda = c.moneda AND m3.tipo = 'ingreso' AND m3.fecha >= v_desde AND m3.fecha < v_hasta_excl
                                      GROUP BY concepto) i), '[]'::jsonb),
        'egresos', COALESCE((SELECT jsonb_agg(jsonb_build_object('concepto', e.concepto, 'monto', e.monto) ORDER BY e.monto DESC)
                               FROM (SELECT concepto, round(sum(monto), 2) AS monto FROM rf_mov m4
                                      WHERE m4.cuenta = c.cuenta AND m4.moneda = c.moneda AND m4.tipo <> 'ingreso' AND m4.fecha >= v_desde AND m4.fecha < v_hasta_excl
                                     GROUP BY concepto) e), '[]'::jsonb),
        'saldo_final', COALESCE(si.saldo, 0) + COALESCE(a.en_mes, 0)
      ) AS cu
      FROM (
        SELECT cuenta, moneda, min(orden) AS orden
          FROM (
            SELECT cuenta, orden, moneda FROM rf_mov
            UNION ALL
            SELECT s.cuenta, 4, s.moneda FROM resumen_financiero_saldos_iniciales s WHERE s.user_id = v_owner
          ) u
         GROUP BY cuenta, moneda
      ) c
      LEFT JOIN rf_acum a ON a.cuenta = c.cuenta AND a.moneda = c.moneda
      LEFT JOIN rf_saldo_inicial si ON si.cuenta = c.cuenta AND si.moneda = c.moneda
    ) t;

  RETURN jsonb_build_object('anio', p_anio, 'mes', p_mes, 'ventas_netas', v_ventas, 'cuentas', COALESCE(v_cuentas, '[]'::jsonb));
END
$function$;
GRANT EXECUTE ON FUNCTION public.get_resumen_financiero(int, int) TO authenticated;
