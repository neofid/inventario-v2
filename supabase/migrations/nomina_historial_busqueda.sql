-- Nómina: buscar en el historial.
-- 1) Horas extras: ahora cada registro trae el periodo de la quincena en la que se pagó (para agruparlas por
--    quincena en pantalla) y se puede filtrar por empleado, por corrida (quincena) o traer todo el historial
--    (antes "pagadas" solo mostraba los últimos 120 días).
-- 2) Nueva función para buscar, por empleado, todas las quincenas en las que aparece (con su propio detalle:
--    sueldo, horas extras, feriados, neto, si ya se pagó) — para el buscador de empleados en Pago.

DROP FUNCTION IF EXISTS public.get_nomina_horas_extras();
CREATE OR REPLACE FUNCTION public.get_nomina_horas_extras(p_empleado bigint DEFAULT NULL, p_corrida bigint DEFAULT NULL, p_todo boolean DEFAULT false)
 RETURNS jsonb LANGUAGE plpgsql VOLATILE SECURITY DEFINER
AS $function$
DECLARE v_owner uuid := nomina_owner();
BEGIN
  RETURN COALESCE((SELECT jsonb_agg(jsonb_build_object('id', h.id, 'empleado_id', h.empleado_id, 'nombre', e.nombre, 'fecha', h.fecha, 'horas', h.horas, 'nota', h.nota,
                                                      'corrida_id', h.corrida_id, 'periodo', c.periodo, 'pagado', COALESCE(c.pagado, false), 'creado_por', h.creado_por, 'created_at', h.created_at)
                                     ORDER BY (h.corrida_id IS NOT NULL), h.fecha DESC, h.id DESC)
                     FROM nomina_horas_extras_reg h LEFT JOIN nomina_empleados e ON e.id = h.empleado_id LEFT JOIN nomina_corridas c ON c.id = h.corrida_id
                    WHERE h.user_id = v_owner
                      AND (h.corrida_id IS NULL OR p_todo OR h.fecha >= current_date - 120)
                      AND (p_empleado IS NULL OR h.empleado_id = p_empleado)
                      AND (p_corrida IS NULL OR h.corrida_id = p_corrida)), '[]'::jsonb);
END $function$;
GRANT EXECUTE ON FUNCTION public.get_nomina_horas_extras(bigint, bigint, boolean) TO authenticated;

-- Todas las quincenas (pagadas o no) en las que aparece un empleado, con su propio renglón del detalle.
CREATE OR REPLACE FUNCTION public.get_nomina_corridas_de_empleado(p_empleado bigint)
 RETURNS jsonb LANGUAGE plpgsql VOLATILE SECURITY DEFINER
AS $function$
DECLARE v_owner uuid := nomina_owner();
BEGIN
  PERFORM 1 FROM nomina_empleados e WHERE e.id = p_empleado AND e.user_id = v_owner;
  IF NOT FOUND THEN RAISE EXCEPTION 'Empleado no encontrado'; END IF;
  RETURN COALESCE((
    SELECT jsonb_agg(jsonb_build_object(
             'id', c.id, 'periodo', c.periodo, 'periodicidad', c.periodicidad, 'fecha_pago', c.fecha_pago,
             'pagado', c.pagado, 'pagado_at', c.pagado_at, 'detalle_empleado', el)
           ORDER BY c.fecha_pago DESC, c.id DESC)
    FROM nomina_corridas c, jsonb_array_elements(c.detalle) el
   WHERE c.user_id = v_owner AND (el ->> 'empleado_id')::bigint = p_empleado
  ), '[]'::jsonb);
END $function$;
GRANT EXECUTE ON FUNCTION public.get_nomina_corridas_de_empleado(bigint) TO authenticated;
