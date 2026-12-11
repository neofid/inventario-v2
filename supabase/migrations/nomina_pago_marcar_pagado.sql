-- Nómina: marcar un pago como pagado. Antes, cada clic en "Guardar el pago" insertaba una fila nueva en
-- nomina_corridas, así que la misma quincena podía terminar duplicada en el historial. Ahora "Guardar" actualiza
-- la corrida de esa quincena mientras no esté marcada como pagada; al marcarla como pagada queda congelada
-- (ya no se puede volver a guardar encima) y es lo que alimenta la contabilidad (ver nomina_contabilidad.sql).

ALTER TABLE public.nomina_corridas ADD COLUMN IF NOT EXISTS pagado boolean NOT NULL DEFAULT false;
ALTER TABLE public.nomina_corridas ADD COLUMN IF NOT EXISTS pagado_at timestamptz;
ALTER TABLE public.nomina_corridas ADD COLUMN IF NOT EXISTS pagado_por text;
ALTER TABLE nomina_prueba.nomina_corridas ADD COLUMN IF NOT EXISTS pagado boolean NOT NULL DEFAULT false;
ALTER TABLE nomina_prueba.nomina_corridas ADD COLUMN IF NOT EXISTS pagado_at timestamptz;
ALTER TABLE nomina_prueba.nomina_corridas ADD COLUMN IF NOT EXISTS pagado_por text;

CREATE OR REPLACE FUNCTION public.save_nomina_corrida(p jsonb)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
DECLARE v_owner uuid := nomina_owner(); v_id bigint; v_det jsonb := COALESCE(p -> 'detalle', '[]'::jsonb); v_from date; v_to date; v_existing record;
BEGIN
  IF btrim(COALESCE(p ->> 'periodo', '')) = '' THEN RAISE EXCEPTION 'Indica el periodo que se paga'; END IF;
  IF jsonb_typeof(v_det) <> 'array' OR jsonb_array_length(v_det) = 0 THEN RAISE EXCEPTION 'No hay empleados en este pago'; END IF;
  IF COALESCE((p ->> 'tasa_ves')::numeric, 0) <= 0 OR COALESCE((p ->> 'tasa_cop')::numeric, 0) <= 0 THEN RAISE EXCEPTION 'Las tasas deben ser mayores que cero'; END IF;
  v_from := NULLIF(p ->> 'rango_desde', '')::date;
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

  -- conteo de horas extras: solo se marca como pagado lo apuntado DENTRO del rango de esta quincena (si la pantalla lo mandó)
  UPDATE nomina_horas_extras_reg h SET corrida_id = v_id
   WHERE h.user_id = v_owner AND h.corrida_id IS NULL
     AND h.empleado_id IN (SELECT (el ->> 'empleado_id')::bigint FROM jsonb_array_elements(v_det) el WHERE COALESCE((el ->> 'horas_extras')::numeric, 0) > 0)
     AND (v_from IS NULL OR h.fecha >= v_from) AND (v_to IS NULL OR h.fecha <= v_to);
  RETURN v_id;
END $function$;
GRANT EXECUTE ON FUNCTION public.save_nomina_corrida(jsonb) TO authenticated;

-- Marca un pago como pagado: a partir de ahí queda congelado (save_nomina_corrida ya no lo toca) y entra a la
-- contabilidad en la próxima sincronización (acct_sync, ver nomina_contabilidad.sql).
CREATE OR REPLACE FUNCTION public.mark_nomina_corrida_pagada(p_id bigint)
 RETURNS void LANGUAGE plpgsql VOLATILE SECURITY DEFINER
AS $function$
DECLARE v_owner uuid := nomina_owner(); r record;
BEGIN
  SELECT * INTO r FROM nomina_corridas WHERE id = p_id AND user_id = v_owner;
  IF NOT FOUND THEN RAISE EXCEPTION 'Pago no encontrado'; END IF;
  IF r.pagado THEN RAISE EXCEPTION 'Ya estaba marcado como pagado'; END IF;
  UPDATE nomina_corridas SET pagado = true, pagado_at = now(), pagado_por = actor_name() WHERE id = p_id;
END $function$;
GRANT EXECUTE ON FUNCTION public.mark_nomina_corrida_pagada(bigint) TO authenticated;
