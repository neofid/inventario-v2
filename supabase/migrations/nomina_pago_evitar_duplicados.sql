-- `nomina_pago_marcar_pagado.sql` ya había arreglado que "Guardar el pago" actualizara la corrida existente de
-- esa quincena en vez de duplicarla (y la bloqueara en cuanto se marca como pagada). Pero una migración
-- posterior (nomina_horas_extras_por_quincena.sql, para que las horas extras solo se crucen con SU quincena)
-- volvió a sustituir save_nomina_corrida por una versión que solo hace INSERT -- sin darse cuenta, deshizo ese
-- arreglo. Resultado real: la Quincena 2 de Noviembre 2026 quedó duplicada (dos corridas idénticas, sin pagar)
-- porque cada clic en "Guardar" (de Astrid, y luego del dueño) insertó una fila nueva en vez de actualizar la
-- que ya existía. Esta migración junta de nuevo esa protección (actualiza en vez de duplicar; bloquea si ya
-- está pagada) con el ajuste más reciente del rango de horas pendientes (solo límite superior p_to).

CREATE OR REPLACE FUNCTION public.save_nomina_corrida(p jsonb)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
DECLARE v_owner uuid := nomina_owner(); v_id bigint; v_det jsonb := COALESCE(p -> 'detalle', '[]'::jsonb); v_to date; v_existing record;
BEGIN
  IF btrim(COALESCE(p ->> 'periodo', '')) = '' THEN RAISE EXCEPTION 'Indica el periodo que se paga'; END IF;
  IF jsonb_typeof(v_det) <> 'array' OR jsonb_array_length(v_det) = 0 THEN RAISE EXCEPTION 'No hay empleados en este pago'; END IF;
  IF COALESCE((p ->> 'tasa_ves')::numeric, 0) <= 0 OR COALESCE((p ->> 'tasa_cop')::numeric, 0) <= 0 THEN RAISE EXCEPTION 'Las tasas deben ser mayores que cero'; END IF;
  v_to := NULLIF(p ->> 'rango_hasta', '')::date;

  -- misma quincena ya guardada antes: se actualiza esa fila (no se duplica); si ya está pagada, no se toca.
  SELECT * INTO v_existing FROM nomina_corridas
   WHERE user_id = v_owner AND periodo = btrim(p ->> 'periodo') AND COALESCE(periodicidad, '') = COALESCE(NULLIF(p ->> 'periodicidad', ''), '')
   ORDER BY created_at DESC LIMIT 1;
  IF v_existing.id IS NOT NULL AND v_existing.pagado THEN
    RAISE EXCEPTION 'Esta quincena ya se marcó como pagada (pago N° %): no se puede modificar', v_existing.id;
  END IF;

  IF v_existing.id IS NOT NULL THEN
    UPDATE nomina_corridas SET
      fecha_pago = COALESCE(NULLIF(p ->> 'fecha_pago', '')::date, current_date), periodicidad = NULLIF(p ->> 'periodicidad', ''),
      tasa_ves = (p ->> 'tasa_ves')::numeric, tasa_ves_fuente = NULLIF(p ->> 'tasa_ves_fuente', ''), tasa_cop = (p ->> 'tasa_cop')::numeric,
      bs_pct = COALESCE((p ->> 'bs_pct')::numeric, 60), banco_cuenta_id = NULLIF(p ->> 'banco_cuenta_id', '')::integer, banco_label = NULLIF(p ->> 'banco_label', ''),
      total_neto_usd = COALESCE((p ->> 'total_neto_usd')::numeric, 0), total_bs = COALESCE((p ->> 'total_bs')::numeric, 0),
      total_usd = COALESCE((p ->> 'total_usd')::numeric, 0), total_cop = COALESCE((p ->> 'total_cop')::numeric, 0),
      detalle = v_det, nota = NULLIF(btrim(COALESCE(p ->> 'nota', '')), ''), created_by = actor_name()
     WHERE id = v_existing.id
    RETURNING id INTO v_id;
  ELSE
    INSERT INTO nomina_corridas (user_id, periodo, fecha_pago, periodicidad, tasa_ves, tasa_ves_fuente, tasa_cop, bs_pct, banco_cuenta_id, banco_label,
                                 total_neto_usd, total_bs, total_usd, total_cop, detalle, nota, created_by)
    VALUES (v_owner, btrim(p ->> 'periodo'), COALESCE(NULLIF(p ->> 'fecha_pago', '')::date, current_date), NULLIF(p ->> 'periodicidad', ''),
            (p ->> 'tasa_ves')::numeric, NULLIF(p ->> 'tasa_ves_fuente', ''), (p ->> 'tasa_cop')::numeric, COALESCE((p ->> 'bs_pct')::numeric, 60),
            NULLIF(p ->> 'banco_cuenta_id', '')::integer, NULLIF(p ->> 'banco_label', ''),
            COALESCE((p ->> 'total_neto_usd')::numeric, 0), COALESCE((p ->> 'total_bs')::numeric, 0), COALESCE((p ->> 'total_usd')::numeric, 0), COALESCE((p ->> 'total_cop')::numeric, 0),
            v_det, NULLIF(btrim(COALESCE(p ->> 'nota', '')), ''), actor_name())
    RETURNING id INTO v_id;
  END IF;

  -- conteo de horas extras: se marca como pagado todo lo pendiente apuntado hasta el fin de esta quincena (si la
  -- pantalla lo mandó), sin importar qué tan vieja sea la fecha en que se apuntó.
  UPDATE nomina_horas_extras_reg h SET corrida_id = v_id
   WHERE h.user_id = v_owner AND h.corrida_id IS NULL
     AND h.empleado_id IN (SELECT (el ->> 'empleado_id')::bigint FROM jsonb_array_elements(v_det) el WHERE COALESCE((el ->> 'horas_extras')::numeric, 0) > 0)
     AND (v_to IS NULL OR h.fecha <= v_to);
  RETURN v_id;
END $function$;
GRANT EXECUTE ON FUNCTION public.save_nomina_corrida(jsonb) TO authenticated;
