-- Nueva regla de crédito: un cliente con una factura de N días o más (contados desde la emisión o desde el vencimiento)
-- ya no puede despacharse a crédito, solo de contado. Todo es configurable en Clientes > Reglas de crédito.
ALTER TABLE public.credit_rules
  ADD COLUMN IF NOT EXISTS old_invoice_block boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS old_invoice_days integer NOT NULL DEFAULT 50,
  ADD COLUMN IF NOT EXISTS old_invoice_basis text NOT NULL DEFAULT 'emision';
ALTER TABLE public.credit_rules DROP CONSTRAINT IF EXISTS credit_rules_old_invoice_basis_check;
ALTER TABLE public.credit_rules ADD CONSTRAINT credit_rules_old_invoice_basis_check CHECK (old_invoice_basis IN ('emision', 'vencimiento'));

DROP FUNCTION IF EXISTS public.credit_rules_for(uuid);
CREATE OR REPLACE FUNCTION public.credit_rules_for(p_owner uuid)
 RETURNS TABLE(max_open_invoices integer, block_on_overdue boolean, block_over_limit boolean, override_roles text[],
               old_invoice_block boolean, old_invoice_days integer, old_invoice_basis text)
 LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
  SELECT COALESCE(r.max_open_invoices, NULL), COALESCE(r.block_on_overdue, true), COALESCE(r.block_over_limit, true),
         COALESCE(r.override_roles, ARRAY['oficina']::text[]),
         COALESCE(r.old_invoice_block, false), COALESCE(r.old_invoice_days, 50), COALESCE(r.old_invoice_basis, 'emision')
  FROM (SELECT 1) d LEFT JOIN credit_rules r ON r.user_id = p_owner
$function$;

DROP FUNCTION IF EXISTS public.get_credit_rules();
CREATE OR REPLACE FUNCTION public.get_credit_rules()
 RETURNS TABLE(max_open_invoices integer, block_on_overdue boolean, block_over_limit boolean, override_roles text[],
               old_invoice_block boolean, old_invoice_days integer, old_invoice_basis text)
 LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role <> 'admin' THEN RETURN; END IF;
  RETURN QUERY SELECT * FROM credit_rules_for(ctx.target_user_id);
END; $function$;

DROP FUNCTION IF EXISTS public.set_credit_rules(integer, boolean, boolean, text[]);
CREATE OR REPLACE FUNCTION public.set_credit_rules(p_max integer, p_overdue boolean, p_limit boolean, p_roles text[],
                                                   p_old_block boolean DEFAULT false, p_old_days integer DEFAULT 50, p_old_basis text DEFAULT 'emision')
 RETURNS void
 LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role <> 'admin' THEN RAISE EXCEPTION 'Solo el administrador puede cambiar las reglas de crédito'; END IF;
  IF COALESCE(p_old_days, 0) < 1 OR p_old_days > 3650 THEN RAISE EXCEPTION 'Los días de la regla de facturas antiguas deben estar entre 1 y 3650'; END IF;
  IF COALESCE(p_old_basis, 'emision') NOT IN ('emision', 'vencimiento') THEN RAISE EXCEPTION 'Elige si los días cuentan desde la emisión o desde el vencimiento'; END IF;
  INSERT INTO credit_rules (user_id, max_open_invoices, block_on_overdue, block_over_limit, override_roles, old_invoice_block, old_invoice_days, old_invoice_basis, updated_at)
  VALUES (ctx.target_user_id, NULLIF(p_max, 0), COALESCE(p_overdue, true), COALESCE(p_limit, true),
          COALESCE(p_roles, ARRAY['oficina']::text[]), COALESCE(p_old_block, false), p_old_days, COALESCE(p_old_basis, 'emision'), now())
  ON CONFLICT (user_id) DO UPDATE SET max_open_invoices = EXCLUDED.max_open_invoices,
    block_on_overdue = EXCLUDED.block_on_overdue, block_over_limit = EXCLUDED.block_over_limit,
    override_roles = EXCLUDED.override_roles, old_invoice_block = EXCLUDED.old_invoice_block,
    old_invoice_days = EXCLUDED.old_invoice_days, old_invoice_basis = EXCLUDED.old_invoice_basis, updated_at = now();
END; $function$;

-- La regla nueva dentro de la revisión de crédito (la usan Aprobar pedido, el guardián de pedidos y la ficha de crédito del vendedor)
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

-- Para la columna "Antigüedad" de Cuentas por Cobrar: qué regla está vigente (la ven Cobranza y Administración)
CREATE OR REPLACE FUNCTION public.get_credit_age_rule()
 RETURNS TABLE(enabled boolean, days integer, basis text)
 LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RETURN; END IF;
  RETURN QUERY SELECT q.old_invoice_block, q.old_invoice_days, q.old_invoice_basis FROM credit_rules_for(ctx.target_user_id) q;
END; $function$;
GRANT EXECUTE ON FUNCTION public.get_credit_age_rule() TO authenticated;
GRANT EXECUTE ON FUNCTION public.set_credit_rules(integer, boolean, boolean, text[], boolean, integer, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_credit_rules() TO authenticated;
