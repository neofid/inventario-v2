-- Clientes sin restricciones de crédito (socios): se marcan en Clientes > Reglas de crédito y quedan
-- exentos de TODAS las reglas de crédito (límite de monto, facturas pendientes, vencidas, factura
-- antigua) -- credit_check_reasons() nunca les devuelve ningún motivo de bloqueo.
ALTER TABLE public.clients ADD COLUMN IF NOT EXISTS credit_unrestricted boolean NOT NULL DEFAULT false;

CREATE OR REPLACE FUNCTION public.credit_check_reasons(p_owner uuid, p_client_id bigint, p_total numeric, p_is_credit boolean)
 RETURNS text[]
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE r record; cl record; v_open integer; v_over integer; v_pending numeric; v_age integer; res text[] := ARRAY[]::text[];
BEGIN
  IF NOT COALESCE(p_is_credit, true) OR p_client_id IS NULL THEN RETURN res; END IF;
  SELECT * INTO r FROM credit_rules_for(p_owner);
  SELECT * INTO cl FROM clients WHERE id = p_client_id AND user_id = p_owner;
  IF cl IS NULL THEN RETURN res; END IF;
  IF cl.credit_unrestricted THEN RETURN res; END IF;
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
  -- factura demasiado antigua: el cliente solo puede despacharse de contado (configurable: días y desde cuándo se cuentan)
  IF r.old_invoice_block AND r.old_invoice_days IS NOT NULL THEN
    SELECT max(CASE WHEN r.old_invoice_basis = 'vencimiento' THEN (current_date - x.due_date::date) ELSE (current_date - x.issue_date::date) END)
      INTO v_age
    FROM cuentas_por_cobrar x
    WHERE x.user_id = p_owner AND x.client_id = p_client_id AND x.status IN ('pendiente', 'parcial');
    IF v_age IS NOT NULL AND v_age >= r.old_invoice_days THEN
      res := res || format('Tiene una factura con %s días desde su %s (límite %s): solo se despacha de contado', v_age,
                           CASE WHEN r.old_invoice_basis = 'vencimiento' THEN 'vencimiento' ELSE 'emisión' END, r.old_invoice_days);
    END IF;
  END IF;
  RETURN res;
END $function$;

CREATE OR REPLACE FUNCTION public.get_unrestricted_credit_clients()
 RETURNS TABLE(id bigint, name text, rif text)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role <> 'admin' THEN RETURN; END IF;
  RETURN QUERY SELECT c.id, c.name, c.rif FROM clients c WHERE c.user_id = ctx.target_user_id AND c.credit_unrestricted ORDER BY c.name;
END $function$;

CREATE OR REPLACE FUNCTION public.set_client_credit_unrestricted(p_client_id bigint, p_on boolean)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role <> 'admin' THEN RAISE EXCEPTION 'Solo el administrador puede cambiar esto'; END IF;
  UPDATE clients SET credit_unrestricted = COALESCE(p_on, false) WHERE id = p_client_id AND user_id = ctx.target_user_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Cliente no encontrado'; END IF;
END $function$;
