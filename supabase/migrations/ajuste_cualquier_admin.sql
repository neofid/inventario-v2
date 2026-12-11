CREATE OR REPLACE FUNCTION public.get_ajuste_approvers() RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $f$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('admin', 'oficina', 'almacen') THEN RAISE EXCEPTION 'No autorizado'; END IF;
  -- cualquier administrador puede autorizar un ajuste (menos quien lo pide)
  RETURN COALESCE((SELECT jsonb_agg(jsonb_build_object('account_id', rc.account_id, 'name', COALESCE(NULLIF(rc.display_name, ''), 'Administrador')) ORDER BY rc.display_name)
           FROM role_ctx rc WHERE rc.target_user_id = ctx.target_user_id AND rc.role = 'admin' AND rc.active AND rc.account_id <> auth.uid()), '[]'::jsonb);
END $f$;
CREATE OR REPLACE FUNCTION public.ajuste_code_check(p_approver uuid) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $f$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.display_name INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('admin', 'oficina', 'almacen') THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF p_approver = auth.uid() THEN RAISE EXCEPTION 'Elige a otra persona para que autorice'; END IF;
  IF NOT EXISTS (SELECT 1 FROM role_ctx rc WHERE rc.account_id = p_approver AND rc.target_user_id = ctx.target_user_id AND rc.role = 'admin' AND rc.active) THEN RAISE EXCEPTION 'Esa persona no es administrador'; END IF;
  RETURN jsonb_build_object('target_user_id', ctx.target_user_id, 'requester_name', COALESCE(ctx.display_name, 'Usuario'),
    'approver_name', COALESCE((SELECT r.display_name FROM role_ctx r WHERE r.account_id = p_approver AND r.target_user_id = ctx.target_user_id LIMIT 1), 'Administrador'),
    'push', COALESCE((SELECT s.otp_push FROM cambio_settings s WHERE s.target_user_id = ctx.target_user_id), false));
END $f$
