-- Tasas de las facturas de importación en pesos (para mostrar totales, pagado y restante en pesos en Cuentas por Pagar).
CREATE OR REPLACE FUNCTION public.get_import_cop_rates()
 RETURNS TABLE(import_id bigint, rate numeric)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RETURN; END IF;
  IF NOT (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['compras']::text[])) THEN RETURN; END IF;
  RETURN QUERY SELECT i.id, i.invoice_rate FROM imports i
   WHERE i.user_id = ctx.target_user_id AND i.invoice_currency = 'COP' AND i.invoice_rate > 0;
END $function$;
GRANT EXECUTE ON FUNCTION public.get_import_cop_rates() TO authenticated;
