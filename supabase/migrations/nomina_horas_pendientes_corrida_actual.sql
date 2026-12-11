-- Nómina: al reabrir una quincena que ya se guardó (pero todavía no se marcó como pagada), sus horas extras
-- habían quedado con corrida_id = esa misma corrida (save_nomina_corrida las marca así desde que se guarda,
-- no solo cuando se paga). get_nomina_horas_pendientes solo traía las horas con corrida_id NULL, así que al
-- reabrir la pantalla el campo "Horas extras" volvía a salir en 0 y, si se guardaba encima, se perdían las
-- horas (y su monto en dólares) que ya tenía esa quincena.
-- Ahora, si se indica p_corrida (la corrida que se está editando), sus horas cuentan igual que las pendientes.

DROP FUNCTION IF EXISTS public.get_nomina_horas_pendientes(date, date);
CREATE OR REPLACE FUNCTION public.get_nomina_horas_pendientes(p_from date DEFAULT NULL, p_to date DEFAULT NULL, p_corrida bigint DEFAULT NULL)
 RETURNS jsonb LANGUAGE plpgsql VOLATILE SECURITY DEFINER
AS $function$
DECLARE v_owner uuid := nomina_owner();
BEGIN
  RETURN COALESCE((SELECT jsonb_object_agg(t.empleado_id::text, t.horas)
                     FROM (SELECT h.empleado_id, sum(h.horas) AS horas FROM nomina_horas_extras_reg h
                            WHERE h.user_id = v_owner AND (h.corrida_id IS NULL OR h.corrida_id = p_corrida)
                              AND (p_from IS NULL OR h.fecha >= p_from) AND (p_to IS NULL OR h.fecha <= p_to)
                            GROUP BY h.empleado_id) t), '{}'::jsonb);
END $function$;
GRANT EXECUTE ON FUNCTION public.get_nomina_horas_pendientes(date, date, bigint) TO authenticated;
