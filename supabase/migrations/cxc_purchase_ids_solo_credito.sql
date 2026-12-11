-- Desde que toda venta de contado crea su propia cuenta por cobrar (para poder registrar en Cobranza con qué
-- se pagó), esta función empezó a devolver también los purchase_id de ventas de CONTADO -- el Reporte de
-- ventas usa esta lista solo para marcar una venta como "a crédito" (etiqueta, y si no se ha cobrado, la
-- cuenta en "Pendiente de cobro"), así que de contado terminaban mostrándose como crédito. Se filtra para
-- traer solo las cuentas que de verdad son a crédito.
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
    FROM cuentas_por_cobrar c WHERE c.user_id = v_owner AND c.purchase_id IS NOT NULL AND c.payment_type = 'credito';
  RETURN v_ids;
END
$function$;
GRANT EXECUTE ON FUNCTION public.get_cxc_purchase_ids() TO authenticated;
