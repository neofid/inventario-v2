-- Resumen financiero: permite fijar a mano el saldo inicial de una cuenta en una fecha (p. ej. el saldo con el
-- que cerró octubre, para arrancar noviembre con el número correcto) en vez de depender solo del historial que
-- tiene el sistema -- útil sobre todo ahora, que el sistema no tiene movimientos de antes de octubre 2026.

CREATE TABLE IF NOT EXISTS public.resumen_financiero_saldos_iniciales (
  id bigserial PRIMARY KEY,
  user_id uuid NOT NULL,
  cuenta text NOT NULL,
  moneda text NOT NULL,
  fecha date NOT NULL,
  saldo numeric NOT NULL,
  nota text,
  created_by text,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (user_id, cuenta, moneda, fecha)
);
ALTER TABLE public.resumen_financiero_saldos_iniciales ENABLE ROW LEVEL SECURITY;

CREATE OR REPLACE FUNCTION public.set_resumen_financiero_saldo_inicial(p_cuenta text, p_moneda text, p_fecha date, p_saldo numeric, p_nota text DEFAULT NULL)
 RETURNS void LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE ctx record; v_owner uuid;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.display_name INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR NOT (ctx.role = 'admin' OR can_access_owner(ctx.target_user_id, ARRAY['reportes', 'contabilidad', 'cajachica']::text[])) THEN
    RAISE EXCEPTION 'No autorizado';
  END IF;
  v_owner := ctx.target_user_id;
  IF btrim(COALESCE(p_cuenta, '')) = '' THEN RAISE EXCEPTION 'Indica la cuenta'; END IF;
  INSERT INTO resumen_financiero_saldos_iniciales (user_id, cuenta, moneda, fecha, saldo, nota, created_by)
  VALUES (v_owner, btrim(p_cuenta), COALESCE(p_moneda, 'USD'), p_fecha, p_saldo, NULLIF(btrim(COALESCE(p_nota, '')), ''), COALESCE(ctx.display_name, 'Oficina'))
  ON CONFLICT (user_id, cuenta, moneda, fecha) DO UPDATE SET saldo = excluded.saldo, nota = excluded.nota, created_by = excluded.created_by, created_at = now();
END $function$;
GRANT EXECUTE ON FUNCTION public.set_resumen_financiero_saldo_inicial(text, text, date, numeric, text) TO authenticated;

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

  SELECT jsonb_agg(cu ORDER BY (cu ->> 'orden')::int, cu ->> 'cuenta') INTO v_cuentas
    FROM (
      SELECT jsonb_build_object(
        'cuenta', c.cuenta, 'orden', c.orden, 'moneda', c.moneda,
        'saldo_inicial', COALESCE(
          (SELECT s.saldo + COALESCE((SELECT round(sum(CASE WHEN m2.tipo = 'ingreso' THEN m2.monto ELSE -m2.monto END), 2)
                                         FROM _rf_mov m2 WHERE m2.cuenta = c.cuenta AND m2.moneda = c.moneda AND m2.fecha > s.fecha AND m2.fecha < v_desde), 0)
             FROM resumen_financiero_saldos_iniciales s
            WHERE s.user_id = v_owner AND s.cuenta = c.cuenta AND s.moneda = c.moneda AND s.fecha <= v_desde
            ORDER BY s.fecha DESC LIMIT 1),
          (SELECT round(sum(CASE WHEN m2.tipo = 'ingreso' THEN m2.monto ELSE -m2.monto END), 2) FROM _rf_mov m2 WHERE m2.cuenta = c.cuenta AND m2.moneda = c.moneda AND m2.fecha < v_desde),
          0),
        'ingresos', COALESCE((SELECT jsonb_agg(jsonb_build_object('concepto', i.concepto, 'monto', i.monto) ORDER BY i.monto DESC)
                                FROM (SELECT concepto, round(sum(monto), 2) AS monto FROM _rf_mov m3
                                       WHERE m3.cuenta = c.cuenta AND m3.moneda = c.moneda AND m3.tipo = 'ingreso' AND m3.fecha >= v_desde AND m3.fecha < v_hasta_excl
                                      GROUP BY concepto) i), '[]'::jsonb),
        'egresos', COALESCE((SELECT jsonb_agg(jsonb_build_object('concepto', e.concepto, 'monto', e.monto) ORDER BY e.monto DESC)
                               FROM (SELECT concepto, round(sum(monto), 2) AS monto FROM _rf_mov m4
                                      WHERE m4.cuenta = c.cuenta AND m4.moneda = c.moneda AND m4.tipo <> 'ingreso' AND m4.fecha >= v_desde AND m4.fecha < v_hasta_excl
                                     GROUP BY concepto) e), '[]'::jsonb),
        'saldo_final', (
          COALESCE((SELECT s.saldo + COALESCE((SELECT round(sum(CASE WHEN m2.tipo = 'ingreso' THEN m2.monto ELSE -m2.monto END), 2)
                                                  FROM _rf_mov m2 WHERE m2.cuenta = c.cuenta AND m2.moneda = c.moneda AND m2.fecha > s.fecha AND m2.fecha < v_desde), 0)
                      FROM resumen_financiero_saldos_iniciales s
                     WHERE s.user_id = v_owner AND s.cuenta = c.cuenta AND s.moneda = c.moneda AND s.fecha <= v_desde
                     ORDER BY s.fecha DESC LIMIT 1),
                    (SELECT round(sum(CASE WHEN m2.tipo = 'ingreso' THEN m2.monto ELSE -m2.monto END), 2) FROM _rf_mov m2 WHERE m2.cuenta = c.cuenta AND m2.moneda = c.moneda AND m2.fecha < v_desde),
                    0)
          + COALESCE((SELECT round(sum(CASE WHEN m6.tipo = 'ingreso' THEN m6.monto ELSE -m6.monto END), 2) FROM _rf_mov m6 WHERE m6.cuenta = c.cuenta AND m6.moneda = c.moneda AND m6.fecha >= v_desde AND m6.fecha < v_hasta_excl), 0)
        )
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
    ) t;

  RETURN jsonb_build_object('anio', p_anio, 'mes', p_mes, 'ventas_netas', v_ventas, 'cuentas', COALESCE(v_cuentas, '[]'::jsonb));
END
$function$;
GRANT EXECUTE ON FUNCTION public.get_resumen_financiero(int, int) TO authenticated;
