-- Las horas extras apuntadas deben cruzarse con el pago de SU quincena, no con "la próxima corrida que se
-- guarde" sea cual sea: antes, una hora apuntada el 30/10 (quincena 2 de octubre) podía terminar sumada a
-- un pago de la quincena 1 de noviembre solo porque esa fue la próxima que se guardó.

-- Pendientes, ahora opcionalmente acotadas a un rango de fechas (el de la quincena que se está pagando).
DROP FUNCTION IF EXISTS public.get_nomina_horas_pendientes();
CREATE OR REPLACE FUNCTION public.get_nomina_horas_pendientes(p_from date DEFAULT NULL, p_to date DEFAULT NULL)
 RETURNS jsonb LANGUAGE plpgsql VOLATILE SECURITY DEFINER
AS $function$
DECLARE v_owner uuid := nomina_owner();
BEGIN
  RETURN COALESCE((SELECT jsonb_object_agg(t.empleado_id::text, t.horas)
                     FROM (SELECT h.empleado_id, sum(h.horas) AS horas FROM nomina_horas_extras_reg h
                            WHERE h.user_id = v_owner AND h.corrida_id IS NULL
                              AND (p_from IS NULL OR h.fecha >= p_from) AND (p_to IS NULL OR h.fecha <= p_to)
                            GROUP BY h.empleado_id) t), '{}'::jsonb);
END $function$;
GRANT EXECUTE ON FUNCTION public.get_nomina_horas_pendientes(date, date) TO authenticated;

-- Al guardar el pago, solo se marcan como pagadas las horas de la quincena que se está pagando (rango_desde/
-- rango_hasta, que manda la pantalla), no cualquier hora pendiente de otra quincena.
CREATE OR REPLACE FUNCTION public.save_nomina_corrida(p jsonb)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
DECLARE v_owner uuid := nomina_owner(); v_id bigint; v_det jsonb := COALESCE(p -> 'detalle', '[]'::jsonb); v_from date; v_to date;
BEGIN
  IF btrim(COALESCE(p ->> 'periodo', '')) = '' THEN RAISE EXCEPTION 'Indica el periodo que se paga'; END IF;
  IF jsonb_typeof(v_det) <> 'array' OR jsonb_array_length(v_det) = 0 THEN RAISE EXCEPTION 'No hay empleados en este pago'; END IF;
  IF COALESCE((p ->> 'tasa_ves')::numeric, 0) <= 0 OR COALESCE((p ->> 'tasa_cop')::numeric, 0) <= 0 THEN RAISE EXCEPTION 'Las tasas deben ser mayores que cero'; END IF;
  v_from := NULLIF(p ->> 'rango_desde', '')::date;
  v_to := NULLIF(p ->> 'rango_hasta', '')::date;
  INSERT INTO nomina_corridas (user_id, periodo, fecha_pago, periodicidad, tasa_ves, tasa_ves_fuente, tasa_cop, bs_pct, banco_cuenta_id, banco_label,
                               total_neto_usd, total_bs, total_usd, total_cop, detalle, nota, created_by)
  VALUES (v_owner, btrim(p ->> 'periodo'), COALESCE(NULLIF(p ->> 'fecha_pago', '')::date, current_date), NULLIF(p ->> 'periodicidad', ''),
          (p ->> 'tasa_ves')::numeric, NULLIF(p ->> 'tasa_ves_fuente', ''), (p ->> 'tasa_cop')::numeric, COALESCE((p ->> 'bs_pct')::numeric, 60),
          NULLIF(p ->> 'banco_cuenta_id', '')::integer, NULLIF(p ->> 'banco_label', ''),
          COALESCE((p ->> 'total_neto_usd')::numeric, 0), COALESCE((p ->> 'total_bs')::numeric, 0), COALESCE((p ->> 'total_usd')::numeric, 0), COALESCE((p ->> 'total_cop')::numeric, 0),
          v_det, NULLIF(btrim(COALESCE(p ->> 'nota', '')), ''), actor_name())
  RETURNING id INTO v_id;
  -- conteo de horas extras: solo se marca como pagado lo apuntado DENTRO del rango de esta quincena (si la pantalla lo mandó)
  UPDATE nomina_horas_extras_reg h SET corrida_id = v_id
   WHERE h.user_id = v_owner AND h.corrida_id IS NULL
     AND h.empleado_id IN (SELECT (el ->> 'empleado_id')::bigint FROM jsonb_array_elements(v_det) el WHERE COALESCE((el ->> 'horas_extras')::numeric, 0) > 0)
     AND (v_from IS NULL OR h.fecha >= v_from) AND (v_to IS NULL OR h.fecha <= v_to);
  RETURN v_id;
END $function$
;
