-- Diferencial cambiario realizado: si, con todo lo que entró y salió en bolívares y en pesos, se ganó o se
-- perdió valor en dólares por el movimiento de la tasa. Se trata cada bolívar y cada peso como si fuera
-- inventario con su propio "costo" en dólares (a la tasa del día que entró) y, cuando sale, se consume el
-- más antiguo primero (FIFO): la diferencia entre lo que valía en dólares cuando entró y lo que vale cuando
-- sale es la ganancia o la pérdida realizada de ese bolívar/peso.
--
-- Los traspasos entre dos cuentas de la MISMA moneda (Bs→Bs, por ejemplo entre Provincial y Bancamiga) no
-- llevan tasa (no hay conversión real) y por eso no entran en la cuenta: no cambian cuánto bolívar tiene el
-- negocio en total, así que no tienen efecto cambiario. Caja y Caja mayor solo manejan USD y COP (no Bs), así
-- que para Bs la única fuente es Bancos.

CREATE OR REPLACE FUNCTION public.get_diferencial_cambiario(p_anio int DEFAULT NULL, p_mes int DEFAULT NULL)
 RETURNS jsonb
 LANGUAGE plpgsql
 VOLATILE
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  ctx record; v_owner uuid; v_desde date; v_hasta_excl date;
  v_monedas text[] := ARRAY['VES', 'COP']; v_moneda text;
  v_result jsonb := '[]'::jsonb;
  r record; lot record; v_need numeric; v_consumido numeric; v_tasa_entrada numeric; v_ganancia numeric;
  v_total numeric; v_sin_origen numeric; v_eventos jsonb;
  v_com_total numeric; v_com_eventos jsonb;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR NOT (ctx.role = 'admin' OR can_access_owner(ctx.target_user_id, ARRAY['reportes', 'contabilidad', 'cajachica']::text[])) THEN
    RAISE EXCEPTION 'No autorizado';
  END IF;
  v_owner := ctx.target_user_id;
  IF p_anio IS NOT NULL AND p_mes IS NOT NULL THEN
    v_desde := make_date(p_anio, p_mes, 1);
    v_hasta_excl := (v_desde + interval '1 month')::date;
  ELSE
    v_desde := DATE '0001-01-01';
    v_hasta_excl := DATE '9999-12-31';
  END IF;

  FOREACH v_moneda IN ARRAY v_monedas LOOP
    DROP TABLE IF EXISTS _dc_lotes;
    CREATE TEMP TABLE _dc_lotes (id bigserial PRIMARY KEY, fecha date, tasa numeric, restante numeric) ON COMMIT DROP;
    v_total := 0;
    v_sin_origen := 0;
    v_eventos := '[]'::jsonb;

    FOR r IN
      SELECT fecha, tipo, monto, tasa, origen, rid, aproximado FROM (
        -- la comisión de un traspaso entre dos cuentas de la MISMA moneda (p. ej. Bancamiga → Provincial, ambas
        -- en Bs) no lleva tasa propia (el traspaso no convierte nada), pero sí es un bolívar que de verdad sale
        -- del negocio: se valora con el promedio de la tasa de Binance de ese día, como mejor estimación.
        SELECT b.movement_date AS fecha, CASE WHEN b.type = 'ingreso' THEN 'ingreso' ELSE 'egreso' END AS tipo, b.amount AS monto,
               COALESCE(b.rate, CASE WHEN b.cambio_id IS NOT NULL AND b.concept ILIKE 'Comisión%' AND v_moneda = 'VES'
                                      THEN (SELECT round(avg(br.rate), 4) FROM binance_rates br WHERE br.fetched_at::date = b.movement_date) END) AS tasa,
               COALESCE(pa.label, initcap(replace(b.account, '_', ' '))) AS origen, b.id AS rid, b.rate IS NULL AS aproximado
          FROM bank_movements b LEFT JOIN payment_accounts pa ON pa.id = b.payment_account_id
         WHERE b.user_id = v_owner AND b.currency = v_moneda AND COALESCE(b.status, 'confirmado') = 'confirmado'
           AND (b.rate IS NOT NULL OR (b.cambio_id IS NOT NULL AND b.concept ILIKE 'Comisión%'))
        UNION ALL
        SELECT movement_date, CASE WHEN type = 'ingreso' THEN 'ingreso' ELSE 'egreso' END, amount, exchange_rate, 'Caja', id, false
          FROM petty_cash_movements WHERE user_id = v_owner AND currency = v_moneda AND exchange_rate IS NOT NULL
        UNION ALL
        SELECT movement_date, CASE WHEN type = 'ingreso' THEN 'ingreso' ELSE 'egreso' END, amount, exchange_rate, 'Caja mayor', id, false
          FROM caja_mayor_movements WHERE user_id = v_owner AND currency = v_moneda AND exchange_rate IS NOT NULL
      ) u
      ORDER BY fecha, rid
    LOOP
      IF r.tasa IS NULL THEN
        -- no se consiguió ni tasa propia ni una de respaldo (p. ej. sin historial de Binance ese día): no se
        -- valora, para no dañar el total con un dato que no existe.
        CONTINUE;
      END IF;
      IF r.tipo = 'ingreso' THEN
        INSERT INTO _dc_lotes (fecha, tasa, restante) VALUES (r.fecha, r.tasa, r.monto);
      ELSE
        v_need := r.monto;
        WHILE v_need > 0.0001 LOOP
          SELECT * INTO lot FROM _dc_lotes WHERE restante > 0.0001 ORDER BY fecha, id LIMIT 1;
          IF NOT FOUND THEN
            -- salió más de lo que el sistema vio entrar (p. ej. un saldo de antes de empezar a registrar aquí):
            -- no se sabe a qué tasa entró, así que esa parte no se valora (ni ganancia ni pérdida).
            v_sin_origen := v_sin_origen + v_need;
            v_need := 0;
            EXIT;
          END IF;
          v_consumido := LEAST(v_need, lot.restante);
          v_tasa_entrada := lot.tasa;
          UPDATE _dc_lotes SET restante = restante - v_consumido WHERE id = lot.id;
          v_ganancia := round(v_consumido * (1.0 / r.tasa - 1.0 / v_tasa_entrada), 2);
          IF r.fecha >= v_desde AND r.fecha < v_hasta_excl THEN
            v_total := v_total + v_ganancia;
            v_eventos := v_eventos || jsonb_build_object('fecha', r.fecha, 'origen', r.origen, 'monto', v_consumido, 'tasa_entrada', v_tasa_entrada, 'tasa_salida', r.tasa, 'ganancia_usd', v_ganancia, 'aproximado', r.aproximado);
          END IF;
          v_need := v_need - v_consumido;
        END LOOP;
      END IF;
    END LOOP;

    v_result := v_result || jsonb_build_object(
      'moneda', v_moneda,
      'ganancia_perdida_usd', round(v_total, 2),
      'sin_origen_conocido', round(v_sin_origen, 2),
      'eventos', COALESCE((SELECT jsonb_agg(e ORDER BY e ->> 'fecha' DESC) FROM jsonb_array_elements(v_eventos) e), '[]'::jsonb)
    );
  END LOOP;

  -- traspasos entre dos cuentas en dólares (p. ej. Zelle → Binance): no hay tasa de cambio (son la misma
  -- moneda), pero la comisión que se paga por mover el dinero sí es una pérdida real; como no entra en el
  -- cálculo de Bs/COP de arriba (ese solo mira las monedas que sí tienen tasa), se cuenta aparte.
  SELECT COALESCE(round(sum(c.commission), 2), 0),
         COALESCE(jsonb_agg(jsonb_build_object('fecha', c.movement_date, 'origen', c.note, 'id', c.id, 'ganancia_usd', -c.commission) ORDER BY c.movement_date DESC), '[]'::jsonb)
    INTO v_com_total, v_com_eventos
    FROM cambios c
   WHERE c.user_id = v_owner AND NOT COALESCE(c.voided, false) AND c.from_currency = 'USD' AND c.to_currency = 'USD'
     AND COALESCE(c.commission, 0) > 0 AND c.movement_date >= v_desde AND c.movement_date < v_hasta_excl;

  -- facturas de importación en pesos (p. ej. un proveedor que factura en COP) pagadas directamente en
  -- dólares: la factura se carga a una sola tasa fija (imports.invoice_rate), pero cada abono se hizo a la
  -- tasa real de ese día (anotada en import_payments.cop_note_rate, o la propia si el abono ya era en COP).
  -- Si la tasa real resultó más favorable que la de carga, se necesitaron menos dólares de los presupuestados
  -- para cubrir los mismos pesos: esa diferencia es una ganancia (o pérdida) real, aparte de la de Bs/COP de
  -- arriba (esos abonos muchas veces no mueven ni un bolívar ni un peso real, por eso no entran ahí).
  DECLARE v_fact_total numeric := 0; v_fact_eventos jsonb := '[]'::jsonb; imp record; v_pesos numeric; v_usados numeric; v_sin_nota numeric; v_g numeric;
  BEGIN
    FOR imp IN
      SELECT i.id, i.invoice_number, i.supplier_name, i.invoice_rate
        FROM imports i
       WHERE i.user_id = v_owner AND i.invoice_currency = 'COP' AND COALESCE(i.invoice_rate, 0) > 0 AND i.status <> 'cancelada'
    LOOP
      SELECT
        COALESCE(sum(CASE WHEN p.currency = 'COP' THEN p.amount WHEN p.cop_note_amount IS NOT NULL THEN p.cop_note_amount END), 0),
        COALESCE(sum(CASE WHEN p.currency = 'COP' OR p.cop_note_amount IS NOT NULL THEN p.amount_usd ELSE 0 END), 0),
        COALESCE(sum(CASE WHEN p.currency <> 'COP' AND p.cop_note_amount IS NULL THEN p.amount_usd ELSE 0 END), 0)
        INTO v_pesos, v_usados, v_sin_nota
        FROM import_payments p
       WHERE p.import_id = imp.id AND p.expense_id IS NULL AND NOT p.voided
         AND p.paid_at >= v_desde AND p.paid_at < v_hasta_excl;
      IF v_pesos > 0 THEN
        v_g := round(v_pesos / imp.invoice_rate - v_usados, 2);
        IF abs(v_g) > 0.005 THEN
          v_fact_total := v_fact_total + v_g;
          v_fact_eventos := v_fact_eventos || jsonb_build_object(
            'import_id', imp.id, 'factura', COALESCE(imp.invoice_number, 'N°' || imp.id), 'proveedor', imp.supplier_name,
            'pesos_cubiertos', round(v_pesos, 2), 'tasa_factura', imp.invoice_rate, 'dolares_usados', round(v_usados, 2),
            'ganancia_usd', v_g, 'sin_tasa_anotada', round(v_sin_nota, 2));
        END IF;
      END IF;
    END LOOP;

    RETURN jsonb_build_object('anio', p_anio, 'mes', p_mes, 'monedas', v_result,
                               'comisiones_traspasos_usd', jsonb_build_object('total_usd', -v_com_total, 'eventos', v_com_eventos),
                               'facturas_en_pesos', jsonb_build_object('total_usd', round(v_fact_total, 2),
                                   'eventos', COALESCE((SELECT jsonb_agg(e ORDER BY (e ->> 'ganancia_usd')::numeric DESC) FROM jsonb_array_elements(v_fact_eventos) e), '[]'::jsonb)));
  END;
END
$function$;
GRANT EXECUTE ON FUNCTION public.get_diferencial_cambiario(int, int) TO authenticated;
