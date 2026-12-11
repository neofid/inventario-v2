-- Resumen financiero (reemplaza al anterior "ganancia/margen/inventario"): el mismo formato que se llevaba a
-- mano en Excel mes a mes -- Caja (efectivo) y cada cuenta de Bancos, con su saldo al inicio del mes, los
-- ingresos y egresos agrupados por concepto (tal cual se escribieron al registrar cada movimiento) y el saldo
-- al cierre -- armado con los movimientos reales que ya están en el sistema (Caja, Caja mayor y Bancos).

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

  -- ventas netas del mes (igual que en la contabilidad: precio de venta, sin el costo)
  SELECT COALESCE(round(sum(-m.quantity_change * COALESCE(m.unit_price, 0))::numeric, 2), 0) INTO v_ventas
    FROM stock_movements m
   WHERE m.user_id = v_owner AND m.type = 'Salida' AND m.quantity_change < 0
     AND (m.timestamp AT TIME ZONE 'America/Caracas') >= v_desde AND (m.timestamp AT TIME ZONE 'America/Caracas') < v_hasta_excl;

  DROP TABLE IF EXISTS _rf_mov;
  CREATE TEMP TABLE _rf_mov (cuenta text, orden int, moneda text, fecha date, tipo text, concepto text, monto numeric) ON COMMIT DROP;

  -- Caja (efectivo), por moneda
  INSERT INTO _rf_mov
  SELECT 'EFECTIVO' || CASE WHEN currency = 'COP' THEN ' (Pesos)' ELSE '' END, 1, currency, movement_date, type,
         COALESCE(NULLIF(btrim(concept), ''), 'Sin concepto'), amount
    FROM petty_cash_movements WHERE user_id = v_owner;

  -- Caja mayor, por moneda
  INSERT INTO _rf_mov
  SELECT 'CAJA MAYOR' || CASE WHEN currency = 'COP' THEN ' (Pesos)' ELSE '' END, 2, currency, movement_date, type,
         COALESCE(NULLIF(btrim(concept), ''), 'Sin concepto'), amount
    FROM caja_mayor_movements WHERE user_id = v_owner;

  -- Bancos: una cuenta por cada payment_account (o por el método genérico si no quedó asociada a ninguna)
  INSERT INTO _rf_mov
  SELECT COALESCE(pa.label, initcap(replace(b.account, '_', ' '))), 3, b.currency, b.movement_date, b.type,
         COALESCE(NULLIF(btrim(b.concept), ''), 'Sin concepto'), COALESCE(b.amount_usd, b.amount)
    FROM bank_movements b LEFT JOIN payment_accounts pa ON pa.id = b.payment_account_id
   WHERE b.user_id = v_owner AND COALESCE(b.status, 'confirmado') = 'confirmado';

  SELECT jsonb_agg(cu ORDER BY (cu ->> 'orden')::int, cu ->> 'cuenta') INTO v_cuentas
    FROM (
      SELECT jsonb_build_object(
        'cuenta', c.cuenta, 'orden', c.orden, 'moneda', c.moneda,
        'saldo_inicial', COALESCE((SELECT round(sum(CASE WHEN m2.tipo = 'ingreso' THEN m2.monto ELSE -m2.monto END), 2)
                                      FROM _rf_mov m2 WHERE m2.cuenta = c.cuenta AND m2.moneda = c.moneda AND m2.fecha < v_desde), 0),
        'ingresos', COALESCE((SELECT jsonb_agg(jsonb_build_object('concepto', i.concepto, 'monto', i.monto) ORDER BY i.monto DESC)
                                FROM (SELECT concepto, round(sum(monto), 2) AS monto FROM _rf_mov m3
                                       WHERE m3.cuenta = c.cuenta AND m3.moneda = c.moneda AND m3.tipo = 'ingreso' AND m3.fecha >= v_desde AND m3.fecha < v_hasta_excl
                                      GROUP BY concepto) i), '[]'::jsonb),
        'egresos', COALESCE((SELECT jsonb_agg(jsonb_build_object('concepto', e.concepto, 'monto', e.monto) ORDER BY e.monto DESC)
                               FROM (SELECT concepto, round(sum(monto), 2) AS monto FROM _rf_mov m4
                                      WHERE m4.cuenta = c.cuenta AND m4.moneda = c.moneda AND m4.tipo <> 'ingreso' AND m4.fecha >= v_desde AND m4.fecha < v_hasta_excl
                                     GROUP BY concepto) e), '[]'::jsonb),
        'saldo_final', COALESCE((SELECT round(sum(CASE WHEN m5.tipo = 'ingreso' THEN m5.monto ELSE -m5.monto END), 2)
                                    FROM _rf_mov m5 WHERE m5.cuenta = c.cuenta AND m5.moneda = c.moneda AND m5.fecha < v_hasta_excl), 0)
      ) AS cu
      FROM (SELECT DISTINCT cuenta, orden, moneda FROM _rf_mov) c
    ) t;

  RETURN jsonb_build_object('anio', p_anio, 'mes', p_mes, 'ventas_netas', v_ventas, 'cuentas', COALESCE(v_cuentas, '[]'::jsonb));
END
$function$;
GRANT EXECUTE ON FUNCTION public.get_resumen_financiero(int, int) TO authenticated;
