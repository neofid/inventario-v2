-- Nómina: conteo de horas extras. Se apuntan día a día (quien administra la nómina) y quedan PENDIENTES hasta que se pagan en una corrida:
-- el Pago las trae solas a la próxima quincena y, al guardar el pago, quedan marcadas como pagadas con el número de esa corrida.
CREATE TABLE IF NOT EXISTS public.nomina_horas_extras_reg (
  id bigserial PRIMARY KEY,
  user_id uuid NOT NULL,
  empleado_id bigint NOT NULL,
  fecha date NOT NULL DEFAULT current_date,
  horas numeric(6,2) NOT NULL CHECK (horas > 0),
  nota text,
  corrida_id bigint,
  creado_por text,
  created_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE public.nomina_horas_extras_reg ENABLE ROW LEVEL SECURITY;
CREATE INDEX IF NOT EXISTS nomina_horas_extras_reg_emp ON public.nomina_horas_extras_reg (user_id, empleado_id, corrida_id);
CREATE TABLE IF NOT EXISTS nomina_prueba.nomina_horas_extras_reg (LIKE public.nomina_horas_extras_reg INCLUDING ALL);

CREATE OR REPLACE FUNCTION public.get_nomina_horas_extras()
 RETURNS jsonb LANGUAGE plpgsql VOLATILE SECURITY DEFINER
AS $function$
DECLARE v_owner uuid := nomina_owner();
BEGIN
  RETURN COALESCE((SELECT jsonb_agg(jsonb_build_object('id', h.id, 'empleado_id', h.empleado_id, 'nombre', e.nombre, 'fecha', h.fecha, 'horas', h.horas, 'nota', h.nota,
                                                      'corrida_id', h.corrida_id, 'creado_por', h.creado_por, 'created_at', h.created_at)
                                     ORDER BY (h.corrida_id IS NOT NULL), h.fecha DESC, h.id DESC)
                     FROM nomina_horas_extras_reg h LEFT JOIN nomina_empleados e ON e.id = h.empleado_id
                    WHERE h.user_id = v_owner AND (h.corrida_id IS NULL OR h.fecha >= current_date - 120)), '[]'::jsonb);
END $function$;

-- Horas pendientes por empleado (las que el Pago trae solas)
CREATE OR REPLACE FUNCTION public.get_nomina_horas_pendientes()
 RETURNS jsonb LANGUAGE plpgsql VOLATILE SECURITY DEFINER
AS $function$
DECLARE v_owner uuid := nomina_owner();
BEGIN
  RETURN COALESCE((SELECT jsonb_object_agg(t.empleado_id::text, t.horas)
                     FROM (SELECT h.empleado_id, sum(h.horas) AS horas FROM nomina_horas_extras_reg h WHERE h.user_id = v_owner AND h.corrida_id IS NULL GROUP BY h.empleado_id) t), '{}'::jsonb);
END $function$;

CREATE OR REPLACE FUNCTION public.add_nomina_horas_extra(p_empleado bigint, p_fecha date, p_horas numeric, p_nota text DEFAULT NULL)
 RETURNS bigint LANGUAGE plpgsql VOLATILE SECURITY DEFINER
AS $function$
DECLARE v_owner uuid := nomina_owner(); v_id bigint;
BEGIN
  IF p_horas IS NULL OR p_horas <= 0 THEN RAISE EXCEPTION 'Escribe las horas'; END IF;
  IF p_horas > 24 THEN RAISE EXCEPTION 'Un día no tiene más de 24 horas'; END IF;
  PERFORM 1 FROM nomina_empleados e WHERE e.id = p_empleado AND e.user_id = v_owner;
  IF NOT FOUND THEN RAISE EXCEPTION 'Empleado no encontrado'; END IF;
  INSERT INTO nomina_horas_extras_reg (user_id, empleado_id, fecha, horas, nota, creado_por)
  VALUES (v_owner, p_empleado, COALESCE(p_fecha, current_date), round(p_horas, 2), NULLIF(btrim(COALESCE(p_nota, '')), ''), actor_name())
  RETURNING id INTO v_id;
  RETURN v_id;
END $function$;

-- Solo se borra lo que todavía no se pagó
CREATE OR REPLACE FUNCTION public.delete_nomina_horas_extra(p_id bigint)
 RETURNS void LANGUAGE plpgsql VOLATILE SECURITY DEFINER
AS $function$
DECLARE v_owner uuid := nomina_owner(); r record;
BEGIN
  SELECT * INTO r FROM nomina_horas_extras_reg WHERE id = p_id AND user_id = v_owner;
  IF NOT FOUND THEN RAISE EXCEPTION 'Registro no encontrado'; END IF;
  IF r.corrida_id IS NOT NULL THEN RAISE EXCEPTION 'Esas horas ya se pagaron (pago #%): no se pueden borrar', r.corrida_id; END IF;
  DELETE FROM nomina_horas_extras_reg WHERE id = p_id;
END $function$;
GRANT EXECUTE ON FUNCTION public.get_nomina_horas_extras(), public.get_nomina_horas_pendientes(), public.add_nomina_horas_extra(bigint, date, numeric, text), public.delete_nomina_horas_extra(bigint) TO authenticated;

CREATE OR REPLACE FUNCTION public.save_nomina_corrida(p jsonb)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
DECLARE v_owner uuid := nomina_owner(); v_id bigint; v_det jsonb := COALESCE(p -> 'detalle', '[]'::jsonb);
BEGIN
  IF btrim(COALESCE(p ->> 'periodo', '')) = '' THEN RAISE EXCEPTION 'Indica el periodo que se paga'; END IF;
  IF jsonb_typeof(v_det) <> 'array' OR jsonb_array_length(v_det) = 0 THEN RAISE EXCEPTION 'No hay empleados en este pago'; END IF;
  IF COALESCE((p ->> 'tasa_ves')::numeric, 0) <= 0 OR COALESCE((p ->> 'tasa_cop')::numeric, 0) <= 0 THEN RAISE EXCEPTION 'Las tasas deben ser mayores que cero'; END IF;
  INSERT INTO nomina_corridas (user_id, periodo, fecha_pago, periodicidad, tasa_ves, tasa_ves_fuente, tasa_cop, bs_pct, banco_cuenta_id, banco_label,
                               total_neto_usd, total_bs, total_usd, total_cop, detalle, nota, created_by)
  VALUES (v_owner, btrim(p ->> 'periodo'), COALESCE(NULLIF(p ->> 'fecha_pago', '')::date, current_date), NULLIF(p ->> 'periodicidad', ''),
          (p ->> 'tasa_ves')::numeric, NULLIF(p ->> 'tasa_ves_fuente', ''), (p ->> 'tasa_cop')::numeric, COALESCE((p ->> 'bs_pct')::numeric, 60),
          NULLIF(p ->> 'banco_cuenta_id', '')::integer, NULLIF(p ->> 'banco_label', ''),
          COALESCE((p ->> 'total_neto_usd')::numeric, 0), COALESCE((p ->> 'total_bs')::numeric, 0), COALESCE((p ->> 'total_usd')::numeric, 0), COALESCE((p ->> 'total_cop')::numeric, 0),
          v_det, NULLIF(btrim(COALESCE(p ->> 'nota', '')), ''), actor_name())
  RETURNING id INTO v_id;
  -- conteo de horas extras: lo apuntado de cada empleado que se paga con horas queda marcado como pagado en esta corrida
  UPDATE nomina_horas_extras_reg h SET corrida_id = v_id
   WHERE h.user_id = v_owner AND h.corrida_id IS NULL
     AND h.empleado_id IN (SELECT (el ->> 'empleado_id')::bigint FROM jsonb_array_elements(v_det) el WHERE COALESCE((el ->> 'horas_extras')::numeric, 0) > 0);
  RETURN v_id;
END $function$
;
