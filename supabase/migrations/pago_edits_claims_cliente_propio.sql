-- Mismo problema que en get_role_cobranzas: estas dos funciones tambien filtraban solo por seller_id del
-- registro (cobranza o pedido), sin la excepcion de "cliente propio" que ya tiene get_role_cxc. Un vendedor
-- que es su propio cliente (o cualquier vendedor cuyo cliente recibe un abono registrado por Oficina/Cobranza)
-- no veia el historial de ediciones del cobro ni los reclamos de pago de su pedido.
CREATE OR REPLACE FUNCTION public.get_pago_edits(p_pago_ids bigint[])
 RETURNS TABLE(pago_id bigint, reason text, edited_by_name text, edited_at timestamp with time zone, old_amount numeric, new_amount numeric, currency text)
 LANGUAGE plpgsql STABLE
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; manage boolean;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.seller_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RETURN; END IF;
  manage := ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['cxc']::text[]);
  IF NOT manage AND ctx.role <> 'vendedor' THEN RETURN; END IF;
  RETURN QUERY
  SELECT e.pago_id, e.reason,
         COALESCE((SELECT r.display_name FROM role_ctx r WHERE r.account_id = e.edited_by AND r.target_user_id = ctx.target_user_id LIMIT 1), 'Usuario'),
         e.edited_at, (e.before->>'amount')::numeric, (e.after->>'amount')::numeric, p.currency
    FROM cobranza_pago_edits e
    JOIN cobranza_pagos p ON p.id = e.pago_id
    JOIN cobranzas b ON b.id = p.cobranza_id
   WHERE e.pago_id = ANY(p_pago_ids) AND p.user_id = ctx.target_user_id
     AND (manage OR b.seller_id = ctx.seller_id OR b.client_id IN (SELECT c.id FROM clients c WHERE c.user_id = ctx.target_user_id AND c.seller_id = ctx.seller_id))
   ORDER BY e.edited_at;
END $function$
;

CREATE OR REPLACE FUNCTION public.get_pedido_pay_claims()
 RETURNS TABLE(pedido_id integer, payment_type text, invoiced boolean, status text, method text, url text, note text, claim_at timestamp with time zone, by_name text, has_receipt boolean, client_name text, total numeric, seller_name text, cxc_status text)
 LANGUAGE plpgsql STABLE
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
     AND (ctx.role IN ('oficina', 'admin') OR p.seller_id = ctx.seller_id OR p.client_id IN (SELECT c.id FROM clients c WHERE c.user_id = ctx.target_user_id AND c.seller_id = ctx.seller_id));
END $function$
;
