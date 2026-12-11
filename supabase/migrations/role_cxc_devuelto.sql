-- Cuentas por cobrar del vendedor: además del abonado total, cuánto de eso es devolución (nota de crédito) y no dinero cobrado.
-- El saldo (total - abonado) no cambia.
DROP FUNCTION IF EXISTS public.get_role_cxc();
CREATE OR REPLACE FUNCTION public.get_role_cxc()
 RETURNS TABLE(id bigint, sale_number integer, client_id integer, client_name text, client_rif text, total_amount numeric, paid_amount numeric, credit_days integer, issue_date timestamp with time zone, due_date timestamp with time zone, status text, abonos_count bigint, payment_type text, returned_amount numeric)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.seller_id INTO ctx
  FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('vendedor', 'oficina', 'admin') THEN RETURN; END IF;
  RETURN QUERY
  SELECT x.id, x.sale_number, x.client_id, x.client_name, x.client_rif,
         x.total_amount, x.paid_amount, x.credit_days, x.issue_date, x.due_date, x.status,
         (SELECT count(*) FROM cpc_abonos a WHERE a.cuenta_id = x.id), x.payment_type,
         COALESCE((SELECT sum(a.amount) FROM cpc_abonos a WHERE a.cuenta_id = x.id AND a.kind <> 'pago'), 0)
  FROM cuentas_por_cobrar x
  WHERE x.user_id = ctx.target_user_id
    AND (ctx.role <> 'vendedor'
         OR x.seller_id = ctx.seller_id
         OR x.client_id IN (SELECT c.id FROM clients c WHERE c.user_id = ctx.target_user_id AND c.seller_id = ctx.seller_id))
  ORDER BY x.due_date;
END; $function$
;
GRANT EXECUTE ON FUNCTION public.get_role_cxc() TO authenticated;
