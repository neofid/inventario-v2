-- El vendedor puede adjuntar el comprobante de pago de un pedido de contado (el cliente pagó después de hacer el pedido).
-- Queda «pendiente» hasta que Oficina lo apruebe; al aprobar, el método y el comprobante pasan al pedido (payment_method / payment_receipt_url)
-- y al facturar el pedido de contado la venta sale pagada con ese método y comprobante.
ALTER TABLE public.pedidos ADD COLUMN IF NOT EXISTS pay_claim_status text;
ALTER TABLE public.pedidos ADD COLUMN IF NOT EXISTS pay_claim_method text;
ALTER TABLE public.pedidos ADD COLUMN IF NOT EXISTS pay_claim_url text;
ALTER TABLE public.pedidos ADD COLUMN IF NOT EXISTS pay_claim_by uuid;
ALTER TABLE public.pedidos ADD COLUMN IF NOT EXISTS pay_claim_at timestamptz;
ALTER TABLE public.pedidos ADD COLUMN IF NOT EXISTS pay_claim_note text;
ALTER TABLE public.pedidos DROP CONSTRAINT IF EXISTS pedidos_pay_claim_status_chk;
ALTER TABLE public.pedidos ADD CONSTRAINT pedidos_pay_claim_status_chk CHECK (pay_claim_status IS NULL OR pay_claim_status IN ('pendiente', 'aprobado', 'rechazado'));

-- el vendedor (de su propio pedido) u Oficina/admin adjunta método + comprobante
CREATE OR REPLACE FUNCTION public.submit_pedido_pay_claim(p_id integer, p_method text, p_url text)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE ctx record; ped record;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.seller_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('vendedor', 'oficina', 'admin') THEN RAISE EXCEPTION 'No autorizado'; END IF;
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
END $$;

-- Oficina/admin aprueba (pasa método y comprobante al pedido) o rechaza (con una nota para el vendedor)
CREATE OR REPLACE FUNCTION public.review_pedido_pay_claim(p_id integer, p_approve boolean, p_note text DEFAULT NULL)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE ctx record; ped record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('oficina', 'admin') THEN RAISE EXCEPTION 'No autorizado'; END IF;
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
END $$;

-- comprobantes de los pedidos de contado sin facturar: el vendedor ve los suyos; Oficina/admin ven todos
CREATE OR REPLACE FUNCTION public.get_pedido_pay_claims()
 RETURNS TABLE(pedido_id integer, status text, method text, url text, note text, claim_at timestamptz, by_name text, has_receipt boolean)
 LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.seller_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('vendedor', 'oficina', 'admin') THEN RETURN; END IF;
  RETURN QUERY
  SELECT p.id, p.pay_claim_status, p.pay_claim_method, p.pay_claim_url, p.pay_claim_note, p.pay_claim_at,
         (SELECT r.display_name FROM role_ctx r WHERE r.account_id = p.pay_claim_by LIMIT 1),
         COALESCE(p.payment_receipt_url, '') <> ''
  FROM pedidos p
  WHERE p.user_id = ctx.target_user_id AND p.payment_type = 'contado' AND p.invoiced_at IS NULL AND p.sale_number IS NULL AND p.status <> 'cancelado'
    AND (ctx.role IN ('oficina', 'admin') OR p.seller_id = ctx.seller_id);
END $$;

REVOKE ALL ON FUNCTION public.submit_pedido_pay_claim(integer, text, text), public.review_pedido_pay_claim(integer, boolean, text), public.get_pedido_pay_claims() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.submit_pedido_pay_claim(integer, text, text), public.review_pedido_pay_claim(integer, boolean, text), public.get_pedido_pay_claims() TO authenticated;
