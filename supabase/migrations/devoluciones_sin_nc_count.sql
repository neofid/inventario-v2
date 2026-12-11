-- Cuenta las devoluciones registradas que todavia no tienen su nota de credito emitida (y por lo
-- tanto no descontaron nada de la factura del cliente). Se usa para poner un aviso en el menu de
-- "Devoluciones" y que Oficina no se olvide de emitirla -- si se olvida, el vendedor sigue cobrando
-- el monto completo de la factura, sin descontar lo devuelto.
CREATE OR REPLACE FUNCTION public.get_devoluciones_sin_nc_count()
 RETURNS integer
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; manage boolean; n integer;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RETURN 0; END IF;
  manage := ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['devoluciones']::text[]);
  IF NOT manage THEN RETURN 0; END IF;
  SELECT count(*)::integer INTO n FROM devoluciones d
   WHERE d.user_id = ctx.target_user_id
     AND NOT EXISTS (SELECT 1 FROM notas_credito nc WHERE nc.devolucion_id = d.id);
  RETURN n;
END $function$;
