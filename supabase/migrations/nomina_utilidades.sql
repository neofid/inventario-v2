-- Nómina: Utilidades (bono de fin de año, Art. 132 L.O.T.T.T.). Es un cálculo ANUAL, no día a día como las horas
-- extras: se calcula para todos los empleados que trabajaron algo en el año (prorrateado por los días que
-- realmente estuvieron activos), se puede ajustar antes de pagar, y al marcarse como pagada queda congelada.
-- Usa los parámetros que ya existían en Nómina → Parámetros (grupo "Utilidades"): utilidades_dias,
-- utilidades_dias_max y dias_mes (grupo "General").

CREATE TABLE IF NOT EXISTS public.nomina_utilidades_corridas (
  id bigserial PRIMARY KEY,
  user_id uuid NOT NULL,
  anio integer NOT NULL,
  fecha_pago date NOT NULL DEFAULT current_date,
  detalle jsonb NOT NULL DEFAULT '[]'::jsonb,
  total_usd numeric NOT NULL DEFAULT 0,
  nota text,
  pagado boolean NOT NULL DEFAULT false,
  pagado_at timestamptz,
  pagado_por text,
  created_by text,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (user_id, anio)
);
ALTER TABLE public.nomina_utilidades_corridas ENABLE ROW LEVEL SECURITY;
CREATE TABLE IF NOT EXISTS nomina_prueba.nomina_utilidades_corridas (LIKE public.nomina_utilidades_corridas INCLUDING ALL);

-- Calcula (sin guardar) las utilidades de un año para todos los empleados que trabajaron algo en él: días
-- trabajados dentro del año / 365 (o 366) × los días de utilidades del parámetro, con tope de utilidades_dias_max,
-- sobre el sueldo mensual actual del empleado (sueldo_usd / dias_mes = salario diario).
CREATE OR REPLACE FUNCTION public.calcular_nomina_utilidades(p_anio int)
 RETURNS jsonb LANGUAGE plpgsql VOLATILE SECURITY DEFINER
AS $function$
DECLARE v_owner uuid := nomina_owner(); v_dias_utilidades numeric; v_dias_max numeric; v_dias_mes numeric;
        v_anio_inicio date; v_anio_fin date; v_dias_anio numeric;
BEGIN
  IF p_anio IS NULL THEN RAISE EXCEPTION 'Indica el año'; END IF;
  PERFORM get_nomina_parametros();
  SELECT valor::numeric INTO v_dias_utilidades FROM nomina_parametros WHERE user_id = v_owner AND clave = 'utilidades_dias';
  SELECT valor::numeric INTO v_dias_max FROM nomina_parametros WHERE user_id = v_owner AND clave = 'utilidades_dias_max';
  SELECT valor::numeric INTO v_dias_mes FROM nomina_parametros WHERE user_id = v_owner AND clave = 'dias_mes';
  v_dias_utilidades := COALESCE(v_dias_utilidades, 30);
  v_dias_max := COALESCE(v_dias_max, 120);
  v_dias_mes := COALESCE(v_dias_mes, 30);
  v_anio_inicio := make_date(p_anio, 1, 1);
  v_anio_fin := make_date(p_anio, 12, 31);
  v_dias_anio := (v_anio_fin - v_anio_inicio) + 1;

  RETURN COALESCE((
    WITH base AS (
      SELECT e.id, e.nombre, e.cedula, e.cargo, e.sueldo_usd, e.fecha_ingreso, e.fecha_egreso,
             GREATEST(COALESCE(e.fecha_ingreso, v_anio_inicio), v_anio_inicio) AS desde,
             LEAST(COALESCE(e.fecha_egreso, v_anio_fin), v_anio_fin) AS hasta
        FROM nomina_empleados e
       WHERE e.user_id = v_owner
         AND COALESCE(e.fecha_ingreso, v_anio_inicio) <= v_anio_fin
         AND COALESCE(e.fecha_egreso, v_anio_fin) >= v_anio_inicio
    ), calc AS (
      SELECT b.*, GREATEST(0, (b.hasta - b.desde) + 1) AS dias_trabajados FROM base b
    )
    SELECT jsonb_agg(jsonb_build_object(
        'empleado_id', c.id, 'nombre', c.nombre, 'cedula', c.cedula, 'cargo', c.cargo, 'sueldo_usd', c.sueldo_usd,
        'fecha_ingreso', c.fecha_ingreso, 'fecha_egreso', c.fecha_egreso, 'dias_trabajados', c.dias_trabajados,
        'dias_utilidades', round(LEAST(v_dias_max, v_dias_utilidades * c.dias_trabajados / v_dias_anio)::numeric, 2),
        'monto_usd', round((c.sueldo_usd / v_dias_mes) * LEAST(v_dias_max, v_dias_utilidades * c.dias_trabajados / v_dias_anio), 2)
      ) ORDER BY c.nombre)
    FROM calc c WHERE c.dias_trabajados > 0
  ), '[]'::jsonb);
END $function$;

CREATE OR REPLACE FUNCTION public.get_nomina_utilidades_corridas()
 RETURNS jsonb LANGUAGE plpgsql VOLATILE SECURITY DEFINER
AS $function$
DECLARE v_owner uuid := nomina_owner();
BEGIN
  RETURN COALESCE((SELECT jsonb_agg(to_jsonb(c) - 'user_id' ORDER BY c.anio DESC) FROM nomina_utilidades_corridas c WHERE c.user_id = v_owner), '[]'::jsonb);
END $function$;

-- Guarda (o actualiza, si todavía no está pagada) el cálculo de un año, ya revisado/ajustado por quien administra.
CREATE OR REPLACE FUNCTION public.save_nomina_utilidades(p_anio int, p_fecha_pago date, p_detalle jsonb, p_nota text DEFAULT NULL)
 RETURNS bigint LANGUAGE plpgsql VOLATILE SECURITY DEFINER
AS $function$
DECLARE v_owner uuid := nomina_owner(); v_id bigint; v_total numeric; v_pagado boolean;
BEGIN
  IF p_anio IS NULL THEN RAISE EXCEPTION 'Indica el año'; END IF;
  IF jsonb_typeof(p_detalle) <> 'array' OR jsonb_array_length(p_detalle) = 0 THEN RAISE EXCEPTION 'No hay empleados en este cálculo'; END IF;
  SELECT COALESCE(sum((el ->> 'monto_usd')::numeric), 0) INTO v_total FROM jsonb_array_elements(p_detalle) el;
  SELECT id, pagado INTO v_id, v_pagado FROM nomina_utilidades_corridas WHERE user_id = v_owner AND anio = p_anio;
  IF v_id IS NOT NULL THEN
    IF v_pagado THEN RAISE EXCEPTION 'Las utilidades de % ya están pagadas', p_anio; END IF;
    UPDATE nomina_utilidades_corridas SET fecha_pago = COALESCE(p_fecha_pago, current_date), detalle = p_detalle, total_usd = v_total,
           nota = NULLIF(btrim(COALESCE(p_nota, '')), ''), created_by = actor_name()
     WHERE id = v_id;
  ELSE
    INSERT INTO nomina_utilidades_corridas (user_id, anio, fecha_pago, detalle, total_usd, nota, created_by)
    VALUES (v_owner, p_anio, COALESCE(p_fecha_pago, current_date), p_detalle, v_total, NULLIF(btrim(COALESCE(p_nota, '')), ''), actor_name())
    RETURNING id INTO v_id;
  END IF;
  RETURN v_id;
END $function$;

CREATE OR REPLACE FUNCTION public.mark_nomina_utilidades_pagada(p_id bigint)
 RETURNS void LANGUAGE plpgsql VOLATILE SECURITY DEFINER
AS $function$
DECLARE v_owner uuid := nomina_owner();
BEGIN
  UPDATE nomina_utilidades_corridas SET pagado = true, pagado_at = now(), pagado_por = actor_name()
   WHERE id = p_id AND user_id = v_owner AND NOT pagado;
  IF NOT FOUND THEN RAISE EXCEPTION 'No se encontró o ya estaba marcada como pagada'; END IF;
END $function$;

-- Solo se puede borrar lo que todavía no se ha pagado (para corregir un cálculo antes de pagarlo).
CREATE OR REPLACE FUNCTION public.delete_nomina_utilidades(p_id bigint)
 RETURNS void LANGUAGE plpgsql VOLATILE SECURITY DEFINER
AS $function$
DECLARE v_owner uuid := nomina_owner(); r record;
BEGIN
  SELECT * INTO r FROM nomina_utilidades_corridas WHERE id = p_id AND user_id = v_owner;
  IF NOT FOUND THEN RAISE EXCEPTION 'No encontrado'; END IF;
  IF r.pagado THEN RAISE EXCEPTION 'Ya está pagado: no se puede borrar'; END IF;
  DELETE FROM nomina_utilidades_corridas WHERE id = p_id;
END $function$;

GRANT EXECUTE ON FUNCTION public.calcular_nomina_utilidades(int), public.get_nomina_utilidades_corridas(), public.save_nomina_utilidades(int, date, jsonb, text),
  public.mark_nomina_utilidades_pagada(bigint), public.delete_nomina_utilidades(bigint) TO authenticated;
