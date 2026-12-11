-- El comprobante de pago de un pedido de contado (método, foto, quién lo envió) es un asunto de cobranza: Oficina NO lo ve ni lo aprueba.
-- Oficina solo ve en el pedido si es de contado o de crédito. El vendedor lo adjunta y lo aprueba el administrador.
DROP FUNCTION IF EXISTS public.get_pedido_pay_claims();
CREATE OR REPLACE FUNCTION public.get_pedido_pay_claims()
 RETURNS TABLE(pedido_id integer, payment_type text, invoiced boolean, status text, method text, url text, note text, claim_at timestamptz, by_name text, has_receipt boolean)
 LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE ctx record; ofc boolean;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.seller_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('vendedor', 'oficina', 'admin') THEN RETURN; END IF;
  ofc := ctx.role = 'oficina';
  RETURN QUERY
  SELECT p.id, p.payment_type, (p.invoiced_at IS NOT NULL OR p.sale_number IS NOT NULL),
         CASE WHEN ofc THEN NULL ELSE p.pay_claim_status END,
         CASE WHEN ofc THEN NULL ELSE p.pay_claim_method END,
         CASE WHEN ofc THEN NULL ELSE p.pay_claim_url END,
         CASE WHEN ofc THEN NULL ELSE p.pay_claim_note END,
         CASE WHEN ofc THEN NULL ELSE p.pay_claim_at END,
         CASE WHEN ofc THEN NULL ELSE (SELECT r.display_name FROM role_ctx r WHERE r.account_id = p.pay_claim_by LIMIT 1) END,
         (NOT ofc) AND COALESCE(p.payment_receipt_url, '') <> ''
  FROM pedidos p
  WHERE p.user_id = ctx.target_user_id AND p.status <> 'cancelado' AND p.created_at > now() - interval '120 days'
    AND (ctx.role IN ('oficina', 'admin') OR p.seller_id = ctx.seller_id);
END $$;
REVOKE ALL ON FUNCTION public.get_pedido_pay_claims() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_pedido_pay_claims() TO authenticated;

-- solo el vendedor (el suyo) o el administrador adjuntan; solo el administrador aprueba
CREATE OR REPLACE FUNCTION public.submit_pedido_pay_claim(p_id integer, p_method text, p_url text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; ped record;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.seller_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('vendedor', 'admin') THEN RAISE EXCEPTION 'No autorizado'; END IF;
  SELECT * INTO ped FROM pedidos WHERE id = p_id AND user_id = ctx.target_user_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Pedido no encontrado'; END IF;
  IF ctx.role = 'vendedor' AND ped.seller_id IS DISTINCT FROM ctx.seller_id THEN RAISE EXCEPTION 'Ese pedido no es tuyo'; END IF;
  IF ped.payment_type IS DISTINCT FROM 'contado' THEN RAISE EXCEPTION 'Solo los pedidos de contado llevan comprobante de pago'; END IF;
  IF ped.invoiced_at IS NOT NULL OR ped.sale_number IS NOT NULL THEN RAISE EXCEPTION 'El pedido ya está facturado: el cobro se registra en Cobranza'; END IF;
  IF ped.status = 'cancelado' THEN RAISE EXCEPTION 'El pedido está cancelado'; END IF;
  IF ped.pay_claim_status = 'aprobado' THEN RAISE EXCEPTION 'El pago de este pedido ya fue aprobado'; END IF;
  IF COALESCE(btrim(p_method), '') = '' THEN RAISE EXCEPTION 'Elige el método de pago'; END IF;
  IF COALESCE(btrim(p_url), '') = '' THEN RAISE EXCEPTION 'Adjunta el comprobante'; END IF;
  UPDATE pedidos SET pay_claim_status = 'pendiente', pay_claim_method = btrim(p_method), pay_claim_url = btrim(p_url),
         pay_claim_by = auth.uid(), pay_claim_at = now(), pay_claim_note = NULL WHERE id = p_id;
END $function$;

CREATE OR REPLACE FUNCTION public.review_pedido_pay_claim(p_id integer, p_approve boolean, p_note text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; ped record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role <> 'admin' THEN RAISE EXCEPTION 'No autorizado'; END IF;
  SELECT * INTO ped FROM pedidos WHERE id = p_id AND user_id = ctx.target_user_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Pedido no encontrado'; END IF;
  IF ped.pay_claim_status IS DISTINCT FROM 'pendiente' THEN RAISE EXCEPTION 'No hay un comprobante pendiente en este pedido'; END IF;
  IF ped.invoiced_at IS NOT NULL OR ped.sale_number IS NOT NULL THEN RAISE EXCEPTION 'El pedido ya está facturado'; END IF;
  IF p_approve THEN
    UPDATE pedidos SET pay_claim_status = 'aprobado', pay_claim_note = NULLIF(btrim(COALESCE(p_note, '')), ''),
           payment_method = pay_claim_method, payment_receipt_url = pay_claim_url WHERE id = p_id;
  ELSE
    UPDATE pedidos SET pay_claim_status = 'rechazado', pay_claim_note = NULLIF(btrim(COALESCE(p_note, '')), '') WHERE id = p_id;
  END IF;
END $function$;
