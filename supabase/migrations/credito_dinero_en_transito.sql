-- Regla de crédito con el dinero que el cliente ya pagó pero aún no está en Oficina:
-- si el cliente tiene facturas vencidas, supera el máximo de facturas o el límite de crédito, normalmente no se le puede facturar a crédito;
-- la excepción es que su dinero EN TRÁNSITO (cobros en efectivo que el vendedor aún no entregó) más el POR CONFIRMAR (Zelle / Binance / transferencias
-- que aún no se verifican) cubra el monto del pedido. En ese caso se puede facturar.

CREATE OR REPLACE FUNCTION public.client_unremitted(p_owner uuid, p_client bigint)
RETURNS TABLE(in_transit numeric, por_confirmar numeric)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
  SELECT COALESCE(sum(CASE WHEN p.status = 'en_transito' THEN COALESCE(p.amount_usd, p.amount) END), 0)::numeric,
         COALESCE(sum(CASE WHEN p.status = 'por_confirmar' THEN COALESCE(p.amount_usd, p.amount) END), 0)::numeric
  FROM cobranza_pagos p
  JOIN cobranzas b ON b.id = p.cobranza_id
  WHERE p.user_id = p_owner AND p.voided_at IS NULL
    AND COALESCE(b.client_id, (SELECT x.client_id FROM cuentas_por_cobrar x WHERE x.id = b.cuenta_id)) = p_client;
$$;
REVOKE ALL ON FUNCTION public.client_unremitted(uuid, bigint) FROM PUBLIC, anon, authenticated;

DROP FUNCTION IF EXISTS public.credit_check_reasons(uuid, bigint, numeric, boolean);
CREATE OR REPLACE FUNCTION public.credit_check_reasons(p_owner uuid, p_client_id bigint, p_total numeric, p_is_credit boolean, p_ignore_cover boolean DEFAULT false)
RETURNS text[]
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE r record; cl record; v_open integer; v_over integer; v_pending numeric; v_cov numeric; res text[] := ARRAY[]::text[];
BEGIN
  IF NOT COALESCE(p_is_credit, true) OR p_client_id IS NULL THEN RETURN res; END IF;
  SELECT * INTO r FROM credit_rules_for(p_owner);
  SELECT * INTO cl FROM clients WHERE id = p_client_id AND user_id = p_owner;
  IF cl IS NULL THEN RETURN res; END IF;
  SELECT count(*), COALESCE(sum(x.total_amount - x.paid_amount), 0),
         count(*) FILTER (WHERE x.due_date < now())
    INTO v_open, v_pending, v_over
  FROM cuentas_por_cobrar x
  WHERE x.user_id = p_owner AND x.client_id = p_client_id AND x.status IN ('pendiente', 'parcial');
  IF r.max_open_invoices IS NOT NULL AND v_open >= r.max_open_invoices THEN
    res := res || format('Tiene %s factura%s pendiente%s (máximo permitido: %s)', v_open, CASE WHEN v_open = 1 THEN '' ELSE 's' END, CASE WHEN v_open = 1 THEN '' ELSE 's' END, r.max_open_invoices);
  END IF;
  IF r.block_on_overdue AND v_over > 0 THEN
    res := res || format('Tiene %s factura%s vencida%s', v_over, CASE WHEN v_over = 1 THEN '' ELSE 's' END, CASE WHEN v_over = 1 THEN '' ELSE 's' END);
  END IF;
  IF r.block_over_limit AND cl.credit_limit IS NOT NULL AND (v_pending + COALESCE(p_total, 0)) > cl.credit_limit THEN
    res := res || 'El pedido supera el crédito disponible';
  END IF;
  -- excepción: el dinero en tránsito + por confirmar del cliente cubre el pedido
  IF NOT COALESCE(p_ignore_cover, false) AND COALESCE(array_length(res, 1), 0) > 0 AND COALESCE(p_total, 0) > 0 THEN
    SELECT u.in_transit + u.por_confirmar INTO v_cov FROM client_unremitted(p_owner, p_client_id) u;
    IF COALESCE(v_cov, 0) >= p_total THEN RETURN ARRAY[]::text[]; END IF;
  END IF;
  RETURN res;
END; $$;

DROP FUNCTION IF EXISTS public.get_role_client_credit(bigint, numeric, boolean);
CREATE OR REPLACE FUNCTION public.get_role_client_credit(p_client_id bigint, p_total numeric DEFAULT 0, p_is_credit boolean DEFAULT true)
RETURNS TABLE(credit_limit numeric, pending numeric, overdue_count integer, overdue_amount numeric, credit_days integer, open_invoices integer, max_open_invoices integer,
              blocked boolean, reasons text[], can_override boolean, in_transit numeric, por_confirmar numeric, waived boolean)
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE ctx record; rl record; rs text[]; rs_raw text[]; u record;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.seller_id INTO ctx
  FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('vendedor', 'oficina', 'admin') AND NOT EXISTS (
       SELECT 1 FROM credit_rules_for(ctx.target_user_id) q WHERE ctx.role = ANY(q.override_roles)) THEN RETURN; END IF;
  SELECT * INTO rl FROM credit_rules_for(ctx.target_user_id);
  rs := credit_check_reasons(ctx.target_user_id, p_client_id, p_total, p_is_credit);
  rs_raw := credit_check_reasons(ctx.target_user_id, p_client_id, p_total, p_is_credit, true);
  SELECT * INTO u FROM client_unremitted(ctx.target_user_id, p_client_id);
  RETURN QUERY
  SELECT c.credit_limit,
         COALESCE((SELECT sum(x.total_amount - x.paid_amount) FROM cuentas_por_cobrar x
                   WHERE x.user_id = ctx.target_user_id AND x.client_id = c.id AND x.status IN ('pendiente', 'parcial')), 0),
         COALESCE((SELECT count(*) FROM cuentas_por_cobrar x
                   WHERE x.user_id = ctx.target_user_id AND x.client_id = c.id AND x.status IN ('pendiente', 'parcial')
                     AND x.due_date < now()), 0)::integer,
         COALESCE((SELECT sum(x.total_amount - x.paid_amount) FROM cuentas_por_cobrar x
                   WHERE x.user_id = ctx.target_user_id AND x.client_id = c.id AND x.status IN ('pendiente', 'parcial')
                     AND x.due_date < now()), 0),
         COALESCE(c.credit_days, 30),
         COALESCE((SELECT count(*) FROM cuentas_por_cobrar x
                   WHERE x.user_id = ctx.target_user_id AND x.client_id = c.id AND x.status IN ('pendiente', 'parcial')), 0)::integer,
         rl.max_open_invoices,
         COALESCE(array_length(rs, 1), 0) > 0,
         rs,
         (ctx.role = 'admin' OR ctx.role = ANY(rl.override_roles)),
         COALESCE(u.in_transit, 0),
         COALESCE(u.por_confirmar, 0),
         (COALESCE(array_length(rs_raw, 1), 0) > 0 AND COALESCE(array_length(rs, 1), 0) = 0)
  FROM clients c
  WHERE c.id = p_client_id AND c.user_id = ctx.target_user_id
    AND (ctx.role <> 'vendedor' OR c.seller_id = ctx.seller_id);
END; $$;
