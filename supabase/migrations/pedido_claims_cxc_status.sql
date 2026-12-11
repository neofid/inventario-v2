-- El aviso "Facturados sin aprobar el pago" seguía mostrando pedidos que Oficina ya había cobrado a mano en
-- Cuentas por Cobrar (su cuenta ya está "pagado"), porque solo miraba pay_claim_status del pedido (que nadie
-- actualiza al registrar el abono). Se agrega el estatus de su cuenta por cobrar para poder ocultarlos una vez
-- resueltos, y para distinguir el caso más grave: un pedido de contado facturado cuya cuenta por cobrar nunca
-- se creó (quedó sin ningún registro del dinero, por una falla al facturar).
DROP FUNCTION IF EXISTS public.get_pedido_pay_claims();
CREATE OR REPLACE FUNCTION public.get_pedido_pay_claims()
 RETURNS TABLE(pedido_id integer, payment_type text, invoiced boolean, status text, method text, url text, note text, claim_at timestamptz, by_name text, has_receipt boolean,
               client_name text, total numeric, seller_name text, cxc_status text)
 LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.seller_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('vendedor', 'oficina', 'admin') THEN RETURN; END IF;
  RETURN QUERY
  SELECT p.id, p.payment_type, (p.invoiced_at IS NOT NULL OR p.sale_number IS NOT NULL),
         p.pay_claim_status, p.pay_claim_method, p.pay_claim_url, p.pay_claim_note, p.pay_claim_at,
         (SELECT r.display_name FROM role_ctx r WHERE r.account_id = p.pay_claim_by LIMIT 1),
         COALESCE(p.payment_receipt_url, '') <> '',
         p.client_name, p.total, s.name, cxc.status
    FROM pedidos p
    LEFT JOIN sellers s ON s.id = p.seller_id
    LEFT JOIN cuentas_por_cobrar cxc ON cxc.user_id = p.user_id AND cxc.purchase_id = p.sale_purchase_id
   WHERE p.user_id = ctx.target_user_id AND p.status <> 'cancelado' AND p.created_at > now() - interval '120 days'
     AND (ctx.role IN ('oficina', 'admin') OR p.seller_id = ctx.seller_id);
END $$;
GRANT EXECUTE ON FUNCTION public.get_pedido_pay_claims() TO authenticated;
