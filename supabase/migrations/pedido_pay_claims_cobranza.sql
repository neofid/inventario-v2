-- El comprobante de un pedido de contado sin facturar (pay_claim_*) quedaba invisible para Oficina:
-- no sumaba en "pagos por confirmar" del dashboard/Bancos y la función que lista los comprobantes
-- le devolvía todo en null. Ahora Oficina y administrador ven y aprueban estos comprobantes igual
-- que los de Cobranza; el vendedor sigue viendo solo el suyo, tal como antes.

-- 1) El contador de "pagos por confirmar" ahora también cuenta los comprobantes de pedidos sin facturar.
DROP FUNCTION IF EXISTS public.get_cobranza_pending_count();
CREATE OR REPLACE FUNCTION public.get_cobranza_pending_count()
RETURNS TABLE(por_confirmar integer, en_transito integer, verificaciones integer)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE ctx record; manage boolean; v_pedidos integer;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RETURN; END IF;
  manage := ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['cxc']::text[]);
  IF NOT manage THEN RETURN; END IF;
  SELECT count(*)::integer INTO v_pedidos FROM pedidos pd
   WHERE pd.user_id = ctx.target_user_id AND pd.pay_claim_status = 'pendiente' AND pd.invoiced_at IS NULL AND pd.sale_number IS NULL;
  RETURN QUERY SELECT count(*) FILTER (WHERE p.status = 'por_confirmar')::integer + v_pedidos, count(*) FILTER (WHERE p.status = 'en_transito')::integer,
                 (SELECT count(*)::integer FROM zelle_verifications v WHERE v.user_id = ctx.target_user_id AND v.submitted_at IS NOT NULL
                     AND v.processed_at IS NULL AND v.revoked_at IS NULL)
                 FROM cobranza_pagos p WHERE p.user_id = ctx.target_user_id;
END $$;
GRANT EXECUTE ON FUNCTION public.get_cobranza_pending_count() TO authenticated;

-- 2) Oficina deja de ver todo en null; se agrega cliente/total/vendedor para poder mostrarlo en una lista.
DROP FUNCTION IF EXISTS public.get_pedido_pay_claims();
CREATE OR REPLACE FUNCTION public.get_pedido_pay_claims()
 RETURNS TABLE(pedido_id integer, payment_type text, invoiced boolean, status text, method text, url text, note text, claim_at timestamptz, by_name text, has_receipt boolean,
               client_name text, total numeric, seller_name text)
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
         p.client_name, p.total, s.name
    FROM pedidos p
    LEFT JOIN sellers s ON s.id = p.seller_id
   WHERE p.user_id = ctx.target_user_id AND p.status <> 'cancelado' AND p.created_at > now() - interval '120 days'
     AND (ctx.role IN ('oficina', 'admin') OR p.seller_id = ctx.seller_id);
END $$;
GRANT EXECUTE ON FUNCTION public.get_pedido_pay_claims() TO authenticated;

-- 3) Oficina ve el comprobante (y el monto) pero NO lo aprueba: solo lo aprueban Cobranza (módulo 'cobranza') o un administrador.
CREATE OR REPLACE FUNCTION public.review_pedido_pay_claim(p_id integer, p_approve boolean, p_note text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; ped record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR NOT (ctx.role = 'admin' OR can_access_owner(ctx.target_user_id, ARRAY['cobranza']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;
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
GRANT EXECUTE ON FUNCTION public.review_pedido_pay_claim(integer, boolean, text) TO authenticated;
