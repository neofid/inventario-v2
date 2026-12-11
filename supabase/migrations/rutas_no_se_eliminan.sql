-- Las rutas no se eliminan: quedan en el registro (con sus paradas, entregas y fechas).
CREATE OR REPLACE FUNCTION public.delete_role_ruta(p_ruta_id integer)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
  RAISE EXCEPTION 'Las rutas no se eliminan: quedan en el registro';
END;
$function$;
