CREATE OR REPLACE FUNCTION public.get_pedido_pay_claims()
 RETURNS TABLE(pedido_id integer, payment_type text, invoiced boolean, status text, method text, url text, note text, claim_at timestamp with time zone, by_name text, has_receipt boolean)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; ofc boolean;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.seller_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('vendedor', 'oficina', 'admin') THEN RETURN; END IF;
  ofc := ctx.role = 'oficina';
  RETURN QUERY
  SELECT p.id, p.payment_type, (p.invoiced_at IS NOT NULL OR p.sale_number IS NOT NULL),
         p.pay_claim_status,
         p.pay_claim_method,
         p.pay_claim_url,
         p.pay_claim_note,
         p.pay_claim_at,
         (SELECT r.display_name FROM role_ctx r WHERE r.account_id = p.pay_claim_by LIMIT 1),
         COALESCE(p.payment_receipt_url, '') <> ''
  FROM pedidos p
  WHERE p.user_id = ctx.target_user_id AND p.status <> 'cancelado' AND p.created_at > now() - interval '120 days'
    AND (ctx.role IN ('oficina', 'admin') OR p.seller_id = ctx.seller_id);
END $function$
