-- Editar y eliminar reglas de comisión. Lo ya liquidado no cambia: cada liquidación guarda su propio cálculo (snapshot).
CREATE OR REPLACE FUNCTION public.update_comision_regla(p_id bigint, p_vigente_desde date, p_porcentaje numeric, p_dias_sin integer, p_dias_cargo integer, p_facturas_desde date, p_nota text)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER
AS $function$
DECLARE v_owner uuid := comision_owner(); r record;
BEGIN
  SELECT * INTO r FROM comision_reglas WHERE id = p_id AND user_id = v_owner FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Regla no encontrada'; END IF;
  IF p_porcentaje IS NULL OR p_porcentaje < 0 OR p_porcentaje > 100 THEN RAISE EXCEPTION 'El porcentaje debe estar entre 0 y 100'; END IF;
  IF r.seller_id IS NULL AND (p_dias_sin IS NULL OR p_dias_sin < 0) THEN RAISE EXCEPTION 'Indica los días de mora desde los cuales no se paga comisión'; END IF;
  IF p_dias_sin IS NOT NULL AND p_dias_cargo IS NOT NULL AND p_dias_cargo < p_dias_sin THEN RAISE EXCEPTION 'Los días para cargar la factura al aliado no pueden ser menos que los de «sin comisión»'; END IF;
  UPDATE comision_reglas SET vigente_desde = COALESCE(p_vigente_desde, vigente_desde), porcentaje = p_porcentaje,
         dias_sin_comision = CASE WHEN r.seller_id IS NULL THEN p_dias_sin ELSE NULL END,
         dias_cargo = CASE WHEN r.seller_id IS NULL THEN p_dias_cargo ELSE NULL END,
         cargos_facturas_desde = CASE WHEN r.seller_id IS NULL THEN p_facturas_desde ELSE NULL END,
         nota = NULLIF(btrim(COALESCE(p_nota, '')), '')
   WHERE id = p_id;
END $function$;

CREATE OR REPLACE FUNCTION public.delete_comision_regla(p_id bigint)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER
AS $function$
DECLARE v_owner uuid := comision_owner();
BEGIN
  DELETE FROM comision_reglas WHERE id = p_id AND user_id = v_owner;
  IF NOT FOUND THEN RAISE EXCEPTION 'Regla no encontrada'; END IF;
END $function$;

GRANT EXECUTE ON FUNCTION public.update_comision_regla(bigint, date, numeric, integer, integer, date, text), public.delete_comision_regla(bigint) TO authenticated;
