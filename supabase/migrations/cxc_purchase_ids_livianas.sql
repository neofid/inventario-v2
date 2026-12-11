-- Reporte de ventas marca cada venta como "a crédito" si tiene una Cuenta por Cobrar asociada. Para eso
-- traía TODA la tabla cuentas_por_cobrar con sus abonos anidados (select('*, cpc_abonos(*), sellers(name)'))
-- cuando solo hacía falta el purchase_id -- con cientos de cuentas esto tardaba varios segundos. Esta
-- función devuelve solo esa lista, sin abonos ni el resto de columnas.
CREATE OR REPLACE FUNCTION public.get_cxc_purchase_ids()
 RETURNS text[]
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; v_owner uuid; v_ids text[];
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR NOT (ctx.role = 'admin' OR can_access_owner(ctx.target_user_id, ARRAY['cxc', 'ventas', 'reportes']::text[])) THEN
    RAISE EXCEPTION 'No autorizado';
  END IF;
  v_owner := ctx.target_user_id;
  SELECT COALESCE(array_agg(DISTINCT c.purchase_id), ARRAY[]::text[]) INTO v_ids
    FROM cuentas_por_cobrar c WHERE c.user_id = v_owner AND c.purchase_id IS NOT NULL;
  RETURN v_ids;
END
$function$;
GRANT EXECUTE ON FUNCTION public.get_cxc_purchase_ids() TO authenticated;
