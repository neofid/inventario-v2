-- Reglas de crédito (y la lista de clientes sin restricciones): además del administrador,
-- las puede ver y editar cualquier rol al que se le dé acceso al submódulo "credito" (el mismo
-- que controla si aparece "Reglas de crédito" en Clientes, asignable por rol en Configuración >
-- Usuarios y roles) -- normalmente el rol Cobranza.
CREATE OR REPLACE FUNCTION public.get_credit_rules()
 RETURNS TABLE(max_open_invoices integer, block_on_overdue boolean, block_over_limit boolean, override_roles text[], old_invoice_block boolean, old_invoice_days integer, old_invoice_basis text)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR NOT (ctx.role = 'admin' OR can_access_owner(ctx.target_user_id, ARRAY['credito']::text[])) THEN RETURN; END IF;
  RETURN QUERY SELECT * FROM credit_rules_for(ctx.target_user_id);
END; $function$;

CREATE OR REPLACE FUNCTION public.set_credit_rules(p_max integer, p_overdue boolean, p_limit boolean, p_roles text[], p_old_block boolean DEFAULT false, p_old_days integer DEFAULT 50, p_old_basis text DEFAULT 'emision'::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR NOT (ctx.role = 'admin' OR can_access_owner(ctx.target_user_id, ARRAY['credito']::text[])) THEN
    RAISE EXCEPTION 'Solo el administrador o Cobranza pueden cambiar las reglas de crédito';
  END IF;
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

CREATE OR REPLACE FUNCTION public.get_unrestricted_credit_clients()
 RETURNS TABLE(id bigint, name text, rif text)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR NOT (ctx.role = 'admin' OR can_access_owner(ctx.target_user_id, ARRAY['credito']::text[])) THEN RETURN; END IF;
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
  IF ctx IS NULL OR NOT (ctx.role = 'admin' OR can_access_owner(ctx.target_user_id, ARRAY['credito']::text[])) THEN
    RAISE EXCEPTION 'Solo el administrador o Cobranza pueden cambiar esto';
  END IF;
  UPDATE clients SET credit_unrestricted = COALESCE(p_on, false) WHERE id = p_client_id AND user_id = ctx.target_user_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Cliente no encontrado'; END IF;
END $function$;
