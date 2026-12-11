ALTER TABLE cuentas_por_cobrar ADD COLUMN IF NOT EXISTS payment_type text NOT NULL DEFAULT 'credito';;
ALTER TABLE cuentas_por_cobrar DROP CONSTRAINT IF EXISTS cuentas_por_cobrar_payment_type_check;;
ALTER TABLE cuentas_por_cobrar ADD CONSTRAINT cuentas_por_cobrar_payment_type_check CHECK (payment_type IN ('credito','contado'));;
CREATE OR REPLACE FUNCTION public.get_role_client_credit(p_client_id bigint, p_total numeric DEFAULT 0, p_is_credit boolean DEFAULT true)
 RETURNS TABLE(credit_limit numeric, pending numeric, overdue_count integer, overdue_amount numeric, credit_days integer, open_invoices integer, max_open_invoices integer, blocked boolean, reasons text[], can_override boolean, in_transit numeric, por_confirmar numeric, max_cover numeric, covered boolean)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; rl record; rs text[]; u record; cv record;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.seller_id INTO ctx
  FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('vendedor', 'oficina', 'admin') AND NOT EXISTS (
       SELECT 1 FROM credit_rules_for(ctx.target_user_id) q WHERE ctx.role = ANY(q.override_roles)) THEN RETURN; END IF;
  SELECT * INTO rl FROM credit_rules_for(ctx.target_user_id);
  rs := credit_check_reasons(ctx.target_user_id, p_client_id, p_total, p_is_credit);
  SELECT * INTO u FROM client_unremitted(ctx.target_user_id, p_client_id);
  SELECT * INTO cv FROM credit_cover(ctx.target_user_id, p_client_id, p_total);
  RETURN QUERY
  SELECT c.credit_limit,
         COALESCE((SELECT sum(x.total_amount - x.paid_amount) FROM cuentas_por_cobrar x
                   WHERE x.payment_type = 'credito' AND x.user_id = ctx.target_user_id AND x.client_id = c.id AND x.status IN ('pendiente', 'parcial')), 0),
         COALESCE((SELECT count(*) FROM cuentas_por_cobrar x
                   WHERE x.payment_type = 'credito' AND x.user_id = ctx.target_user_id AND x.client_id = c.id AND x.status IN ('pendiente', 'parcial')
                     AND x.due_date < now()), 0)::integer,
         COALESCE((SELECT sum(x.total_amount - x.paid_amount) FROM cuentas_por_cobrar x
                   WHERE x.payment_type = 'credito' AND x.user_id = ctx.target_user_id AND x.client_id = c.id AND x.status IN ('pendiente', 'parcial')
                     AND x.due_date < now()), 0),
         COALESCE(c.credit_days, 30),
         COALESCE((SELECT count(*) FROM cuentas_por_cobrar x
                   WHERE x.payment_type = 'credito' AND x.user_id = ctx.target_user_id AND x.client_id = c.id AND x.status IN ('pendiente', 'parcial')), 0)::integer,
         rl.max_open_invoices,
         COALESCE(array_length(rs, 1), 0) > 0,
         rs,
         false,
         COALESCE(u.in_transit, 0),
         COALESCE(u.por_confirmar, 0),
         COALESCE(cv.max_cover, 0),
         (COALESCE(array_length(rs, 1), 0) > 0 AND COALESCE(cv.covered, false))
  FROM clients c
  WHERE c.id = p_client_id AND c.user_id = ctx.target_user_id
    AND (ctx.role <> 'vendedor' OR c.seller_id = ctx.seller_id);
END $function$
;
CREATE OR REPLACE FUNCTION public.credit_check_reasons(p_owner uuid, p_client_id bigint, p_total numeric, p_is_credit boolean)
 RETURNS text[]
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE r record; cl record; v_open integer; v_over integer; v_pending numeric; res text[] := ARRAY[]::text[];
BEGIN
  IF NOT COALESCE(p_is_credit, true) OR p_client_id IS NULL THEN RETURN res; END IF;
  SELECT * INTO r FROM credit_rules_for(p_owner);
  SELECT * INTO cl FROM clients WHERE id = p_client_id AND user_id = p_owner;
  IF cl IS NULL THEN RETURN res; END IF;
  SELECT count(*), COALESCE(sum(x.total_amount - x.paid_amount), 0), count(*) FILTER (WHERE x.due_date < now())
    INTO v_open, v_pending, v_over
  FROM cuentas_por_cobrar x
  WHERE x.payment_type = 'credito' AND x.user_id = p_owner AND x.client_id = p_client_id AND x.status IN ('pendiente', 'parcial');
  -- sin límite de monto: manda la cantidad de facturas pendientes
  IF cl.credit_limit IS NULL AND r.max_open_invoices IS NOT NULL AND v_open >= r.max_open_invoices THEN
    res := res || format('Tiene %s factura%s pendiente%s (máximo permitido: %s)', v_open, CASE WHEN v_open = 1 THEN '' ELSE 's' END, CASE WHEN v_open = 1 THEN '' ELSE 's' END, r.max_open_invoices);
  END IF;
  IF r.block_on_overdue AND v_over > 0 THEN
    res := res || format('Tiene %s factura%s vencida%s', v_over, CASE WHEN v_over = 1 THEN '' ELSE 's' END, CASE WHEN v_over = 1 THEN '' ELSE 's' END);
  END IF;
  -- con límite de monto: el pedido no puede pasar de lo disponible
  IF r.block_over_limit AND cl.credit_limit IS NOT NULL AND (v_pending + COALESCE(p_total, 0)) > cl.credit_limit THEN
    res := res || 'El pedido supera el crédito disponible';
  END IF;
  RETURN res;
END $function$
;
CREATE OR REPLACE FUNCTION public.credit_cover(p_owner uuid, p_client_id bigint, p_total numeric)
 RETURNS TABLE(held numeric, max_cover numeric, covered boolean)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE cl record; u record; v_pending numeric; v_held numeric; v_max numeric;
BEGIN
  SELECT * INTO cl FROM clients WHERE id = p_client_id AND user_id = p_owner;
  SELECT * INTO u FROM client_unremitted(p_owner, p_client_id);
  SELECT COALESCE(sum(x.total_amount - x.paid_amount), 0) INTO v_pending FROM cuentas_por_cobrar x
   WHERE x.payment_type = 'credito' AND x.user_id = p_owner AND x.client_id = p_client_id AND x.status IN ('pendiente', 'parcial');
  v_held := COALESCE(u.in_transit, 0) + COALESCE(u.por_confirmar, 0);
  v_max := CASE WHEN cl.credit_limit IS NOT NULL THEN GREATEST(cl.credit_limit - v_pending, 0) + v_held ELSE v_held END;
  RETURN QUERY SELECT v_held, v_max, (COALESCE(p_total, 0) > 0 AND p_total <= v_max + 0.004);
END $function$
;
DROP FUNCTION IF EXISTS public.get_role_cxc();;
CREATE OR REPLACE FUNCTION public.get_role_cxc()
 RETURNS TABLE(id bigint, sale_number integer, client_id integer, client_name text, client_rif text, total_amount numeric, paid_amount numeric, credit_days integer, issue_date timestamp with time zone, due_date timestamp with time zone, status text, abonos_count bigint, payment_type text)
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
         (SELECT count(*) FROM cpc_abonos a WHERE a.cuenta_id = x.id), x.payment_type
  FROM cuentas_por_cobrar x
  WHERE x.user_id = ctx.target_user_id
    AND (ctx.role <> 'vendedor'
         OR x.seller_id = ctx.seller_id
         OR x.client_id IN (SELECT c.id FROM clients c WHERE c.user_id = ctx.target_user_id AND c.seller_id = ctx.seller_id))
  ORDER BY x.due_date;
END; $function$
;
GRANT EXECUTE ON FUNCTION public.get_role_cxc() TO authenticated;