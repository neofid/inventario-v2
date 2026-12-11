ALTER TABLE cambio_settings ADD COLUMN IF NOT EXISTS require_code_precio boolean NOT NULL DEFAULT true;;
CREATE OR REPLACE FUNCTION public.precio_code_required(p_owner uuid) RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public' AS $f$
  SELECT COALESCE((SELECT require_code_precio FROM cambio_settings WHERE target_user_id = p_owner), true) $f$;;
CREATE OR REPLACE FUNCTION public._otp_needs_code(p_criterion text)
 RETURNS boolean
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; v_req boolean;
BEGIN
  SELECT ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RETURN false; END IF;
  v_req := CASE p_criterion WHEN 'void' THEN void_code_required(ctx.target_user_id) WHEN 'pedido_credito' THEN pedido_code_required(ctx.target_user_id)
                            WHEN 'devolucion' THEN devolucion_code_required(ctx.target_user_id) WHEN 'precio' THEN precio_code_required(ctx.target_user_id) ELSE cambio_code_required(ctx.target_user_id) END;
  IF NOT v_req THEN RETURN false; END IF;
  IF p_criterion = 'cambio' THEN
    RETURN EXISTS (SELECT 1 FROM cambio_approvers a WHERE a.target_user_id = ctx.target_user_id AND a.account_id <> auth.uid());
  END IF;
  RETURN EXISTS (SELECT 1 FROM otp_approvers a WHERE a.target_user_id = ctx.target_user_id AND a.criterion = p_criterion AND a.account_id <> auth.uid());
END $function$
;
CREATE OR REPLACE FUNCTION public.get_precio_approvers()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('oficina', 'admin') THEN RAISE EXCEPTION 'No autorizado'; END IF;
  RETURN COALESCE((SELECT jsonb_agg(jsonb_build_object('account_id', a.account_id,
           'name', COALESCE((SELECT r.display_name FROM role_ctx r WHERE r.account_id = a.account_id AND r.target_user_id = ctx.target_user_id LIMIT 1), 'Usuario')) ORDER BY a.created_at)
           FROM otp_approvers a WHERE precio_code_required(ctx.target_user_id) AND a.target_user_id = ctx.target_user_id AND a.criterion = 'precio' AND a.account_id <> auth.uid()), '[]'::jsonb);
END $function$
;
CREATE OR REPLACE FUNCTION public.precio_code_check(p_approver uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.display_name INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('oficina', 'admin') THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF p_approver = auth.uid() THEN RAISE EXCEPTION 'Elige a otra persona para que autorice'; END IF;
  IF NOT EXISTS (SELECT 1 FROM otp_approvers a WHERE a.target_user_id = ctx.target_user_id AND a.criterion = 'precio' AND a.account_id = p_approver) THEN RAISE EXCEPTION 'Esa persona no autoriza'; END IF;
  RETURN jsonb_build_object('target_user_id', ctx.target_user_id, 'requester_name', COALESCE(ctx.display_name, 'Usuario'),
    'approver_name', COALESCE((SELECT r.display_name FROM role_ctx r WHERE r.account_id = p_approver AND r.target_user_id = ctx.target_user_id LIMIT 1), 'Usuario'));
END $function$
;
CREATE OR REPLACE FUNCTION public.admin_set_otp_rule(p_criterion text, p_require boolean, p_approvers uuid[])
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; v_id uuid;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role <> 'admin' THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF p_criterion NOT IN ('cambio', 'void', 'pedido_credito', 'devolucion', 'precio') THEN RAISE EXCEPTION 'Criterio no válido'; END IF;
  -- solo cuentas de esta empresa pueden autorizar
  FOREACH v_id IN ARRAY COALESCE(p_approvers, ARRAY[]::uuid[]) LOOP
    IF v_id <> ctx.target_user_id
       AND NOT EXISTS (SELECT 1 FROM role_accounts r WHERE r.account_id = v_id AND r.target_user_id = ctx.target_user_id AND r.active)
       AND NOT EXISTS (SELECT 1 FROM viewer_accounts w WHERE w.viewer_id = v_id AND w.target_user_id = ctx.target_user_id AND w.active AND w.full_access) THEN
      RAISE EXCEPTION 'Una de las personas elegidas no pertenece a esta empresa';
    END IF;
  END LOOP;
  INSERT INTO cambio_settings (target_user_id) VALUES (ctx.target_user_id) ON CONFLICT (target_user_id) DO NOTHING;
  IF p_criterion = 'cambio' THEN
    UPDATE cambio_settings SET require_code = COALESCE(p_require, true) WHERE target_user_id = ctx.target_user_id;
    DELETE FROM cambio_approvers WHERE target_user_id = ctx.target_user_id;
    INSERT INTO cambio_approvers (target_user_id, account_id) SELECT ctx.target_user_id, x FROM unnest(COALESCE(p_approvers, ARRAY[]::uuid[])) x ON CONFLICT DO NOTHING;
  ELSE
    IF p_criterion = 'void' THEN
      UPDATE cambio_settings SET require_code_void = COALESCE(p_require, true) WHERE target_user_id = ctx.target_user_id;
    ELSIF p_criterion = 'devolucion' THEN
      UPDATE cambio_settings SET require_code_devolucion = COALESCE(p_require, true) WHERE target_user_id = ctx.target_user_id;
    ELSIF p_criterion = 'precio' THEN
      UPDATE cambio_settings SET require_code_precio = COALESCE(p_require, true) WHERE target_user_id = ctx.target_user_id;
    ELSE
      UPDATE cambio_settings SET require_code_pedido = COALESCE(p_require, true) WHERE target_user_id = ctx.target_user_id;
    END IF;
    DELETE FROM otp_approvers WHERE target_user_id = ctx.target_user_id AND criterion = p_criterion;
    INSERT INTO otp_approvers (target_user_id, criterion, account_id) SELECT ctx.target_user_id, p_criterion, x FROM unnest(COALESCE(p_approvers, ARRAY[]::uuid[])) x ON CONFLICT DO NOTHING;
  END IF;
END $function$
;
CREATE OR REPLACE FUNCTION public.admin_get_otp_config()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role <> 'admin' THEN RAISE EXCEPTION 'No autorizado'; END IF;
  RETURN jsonb_build_object(
    'cambio', jsonb_build_object('require', cambio_code_required(ctx.target_user_id),
       'approvers', COALESCE((SELECT jsonb_agg(a.account_id ORDER BY a.created_at) FROM cambio_approvers a WHERE a.target_user_id = ctx.target_user_id), '[]'::jsonb)),
    'void', jsonb_build_object('require', void_code_required(ctx.target_user_id),
       'approvers', COALESCE((SELECT jsonb_agg(a.account_id ORDER BY a.created_at) FROM otp_approvers a WHERE a.target_user_id = ctx.target_user_id AND a.criterion = 'void'), '[]'::jsonb)),
    'pedido_credito', jsonb_build_object('require', pedido_code_required(ctx.target_user_id),
       'approvers', COALESCE((SELECT jsonb_agg(a.account_id ORDER BY a.created_at) FROM otp_approvers a WHERE a.target_user_id = ctx.target_user_id AND a.criterion = 'pedido_credito'), '[]'::jsonb)),
    'devolucion', jsonb_build_object('require', devolucion_code_required(ctx.target_user_id),
       'approvers', COALESCE((SELECT jsonb_agg(a.account_id ORDER BY a.created_at) FROM otp_approvers a WHERE a.target_user_id = ctx.target_user_id AND a.criterion = 'devolucion'), '[]'::jsonb)),
    'precio', jsonb_build_object('require', precio_code_required(ctx.target_user_id),
       'approvers', COALESCE((SELECT jsonb_agg(a.account_id ORDER BY a.created_at) FROM otp_approvers a WHERE a.target_user_id = ctx.target_user_id AND a.criterion = 'precio'), '[]'::jsonb)),
    'push', COALESCE((SELECT s.otp_push FROM cambio_settings s WHERE s.target_user_id = ctx.target_user_id), false));
END $function$
;
GRANT EXECUTE ON FUNCTION public.get_precio_approvers() TO authenticated; GRANT EXECUTE ON FUNCTION public.precio_code_check(uuid) TO authenticated;