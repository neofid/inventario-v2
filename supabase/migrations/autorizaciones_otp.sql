-- Autorizaciones con código OTP configurables por criterio (Configuración > Seguridad > "Autorizaciones con código OTP", solo administrador).
-- Criterios: 'cambio' (cambios entre cuentas), 'void' (anular pagos y abonos) y 'pedido_credito' (aprobar un pedido con restricción de crédito
-- cubierto con dinero en tránsito / por confirmar). Cada criterio tiene su interruptor y su propia lista de autorizadores.
-- 'cambio' conserva sus tablas de siempre (cambio_settings.require_code y cambio_approvers); 'void' usa cambio_settings.require_code_void y
-- 'pedido_credito' cambio_settings.require_code_pedido; los autorizadores de esos dos viven en otp_approvers.

ALTER TABLE public.cambio_settings ADD COLUMN IF NOT EXISTS require_code_pedido boolean NOT NULL DEFAULT true;

CREATE TABLE IF NOT EXISTS public.otp_approvers (
  target_user_id uuid NOT NULL,
  criterion text NOT NULL CHECK (criterion IN ('void', 'pedido_credito')),
  account_id uuid NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (target_user_id, criterion, account_id)
);
ALTER TABLE public.otp_approvers ENABLE ROW LEVEL SECURITY;

-- los autorizadores actuales pasan a los dos criterios nuevos (así no cambia nada hasta que el administrador lo edite)
INSERT INTO public.otp_approvers (target_user_id, criterion, account_id, created_at)
SELECT a.target_user_id, c, a.account_id, a.created_at FROM public.cambio_approvers a, unnest(ARRAY['void', 'pedido_credito']) c
ON CONFLICT DO NOTHING;

CREATE OR REPLACE FUNCTION public.pedido_code_required(p_owner uuid) RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
  SELECT COALESCE((SELECT require_code_pedido FROM cambio_settings WHERE target_user_id = p_owner), true)
$$;
REVOKE ALL ON FUNCTION public.pedido_code_required(uuid) FROM PUBLIC, anon, authenticated;

-- ¿hace falta código para quien está en sesión en ese criterio? (interruptor encendido y al menos un autorizador distinto de quien pide)
CREATE OR REPLACE FUNCTION public._otp_needs_code(p_criterion text) RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE ctx record; v_req boolean;
BEGIN
  SELECT ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RETURN false; END IF;
  v_req := CASE p_criterion WHEN 'void' THEN void_code_required(ctx.target_user_id) WHEN 'pedido_credito' THEN pedido_code_required(ctx.target_user_id) ELSE cambio_code_required(ctx.target_user_id) END;
  IF NOT v_req THEN RETURN false; END IF;
  IF p_criterion = 'cambio' THEN
    RETURN EXISTS (SELECT 1 FROM cambio_approvers a WHERE a.target_user_id = ctx.target_user_id AND a.account_id <> auth.uid());
  END IF;
  RETURN EXISTS (SELECT 1 FROM otp_approvers a WHERE a.target_user_id = ctx.target_user_id AND a.criterion = p_criterion AND a.account_id <> auth.uid());
END $$;
REVOKE ALL ON FUNCTION public._otp_needs_code(text) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public._void_needs_code() RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$ SELECT public._otp_needs_code('void') $$;

-- autorizadores disponibles (sin contar a quien pide); vacío = no hace falta código
CREATE OR REPLACE FUNCTION public.get_void_approvers() RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR NOT can_void_pagos() THEN RAISE EXCEPTION 'No autorizado'; END IF;
  RETURN COALESCE((SELECT jsonb_agg(jsonb_build_object('account_id', a.account_id,
           'name', COALESCE((SELECT r.display_name FROM role_ctx r WHERE r.account_id = a.account_id AND r.target_user_id = ctx.target_user_id LIMIT 1), 'Usuario')) ORDER BY a.created_at)
           FROM otp_approvers a WHERE void_code_required(ctx.target_user_id) AND a.target_user_id = ctx.target_user_id AND a.criterion = 'void' AND a.account_id <> auth.uid()), '[]'::jsonb);
END $$;

CREATE OR REPLACE FUNCTION public.void_code_check(p_approver uuid) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.display_name INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR NOT can_void_pagos() THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF p_approver = auth.uid() THEN RAISE EXCEPTION 'Elige a otra persona para que autorice'; END IF;
  IF NOT EXISTS (SELECT 1 FROM otp_approvers a WHERE a.target_user_id = ctx.target_user_id AND a.criterion = 'void' AND a.account_id = p_approver) THEN RAISE EXCEPTION 'Esa persona no autoriza'; END IF;
  RETURN jsonb_build_object('target_user_id', ctx.target_user_id, 'requester_name', COALESCE(ctx.display_name, 'Usuario'),
    'approver_name', COALESCE((SELECT r.display_name FROM role_ctx r WHERE r.account_id = p_approver AND r.target_user_id = ctx.target_user_id LIMIT 1), 'Usuario'));
END $$;

CREATE OR REPLACE FUNCTION public.get_pedido_approvers() RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('oficina', 'admin') THEN RAISE EXCEPTION 'No autorizado'; END IF;
  RETURN COALESCE((SELECT jsonb_agg(jsonb_build_object('account_id', a.account_id,
           'name', COALESCE((SELECT r.display_name FROM role_ctx r WHERE r.account_id = a.account_id AND r.target_user_id = ctx.target_user_id LIMIT 1), 'Usuario')) ORDER BY a.created_at)
           FROM otp_approvers a WHERE pedido_code_required(ctx.target_user_id) AND a.target_user_id = ctx.target_user_id AND a.criterion = 'pedido_credito' AND a.account_id <> auth.uid()), '[]'::jsonb);
END $$;

CREATE OR REPLACE FUNCTION public.pedido_code_check(p_approver uuid) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.display_name INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('oficina', 'admin') THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF p_approver = auth.uid() THEN RAISE EXCEPTION 'Elige a otra persona para que autorice'; END IF;
  IF NOT EXISTS (SELECT 1 FROM otp_approvers a WHERE a.target_user_id = ctx.target_user_id AND a.criterion = 'pedido_credito' AND a.account_id = p_approver) THEN RAISE EXCEPTION 'Esa persona no autoriza'; END IF;
  RETURN jsonb_build_object('target_user_id', ctx.target_user_id, 'requester_name', COALESCE(ctx.display_name, 'Usuario'),
    'approver_name', COALESCE((SELECT r.display_name FROM role_ctx r WHERE r.account_id = p_approver AND r.target_user_id = ctx.target_user_id LIMIT 1), 'Usuario'));
END $$;

CREATE OR REPLACE FUNCTION public._pedido_use_code(p_code_id uuid, p_pedido bigint) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE ctx record; k record;
BEGIN
  IF NOT public._otp_needs_code('pedido_credito') THEN RETURN; END IF; -- sin interruptor o sin autorizadores no hace falta código
  SELECT ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  SELECT * INTO k FROM cambio_codes WHERE id = p_code_id AND requester = auth.uid() AND target_user_id = ctx.target_user_id FOR UPDATE;
  IF NOT FOUND OR k.used_at IS NOT NULL OR k.verified_at IS NULL OR k.verified_at < now() - interval '5 minutes' THEN RAISE EXCEPTION 'Falta la autorización con código para aprobar este pedido'; END IF;
  IF (k.payload->>'kind') IS DISTINCT FROM 'pedido_credito' OR (k.payload->>'ref')::bigint IS DISTINCT FROM p_pedido THEN RAISE EXCEPTION 'El código es de otro pedido'; END IF;
  UPDATE cambio_codes SET used_at = now() WHERE id = k.id;
END $$;

-- ---- configuración (solo administrador) ----
CREATE OR REPLACE FUNCTION public.admin_get_otp_config() RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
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
       'approvers', COALESCE((SELECT jsonb_agg(a.account_id ORDER BY a.created_at) FROM otp_approvers a WHERE a.target_user_id = ctx.target_user_id AND a.criterion = 'pedido_credito'), '[]'::jsonb)));
END $$;

CREATE OR REPLACE FUNCTION public.admin_set_otp_rule(p_criterion text, p_require boolean, p_approvers uuid[]) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE ctx record; v_id uuid;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role <> 'admin' THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF p_criterion NOT IN ('cambio', 'void', 'pedido_credito') THEN RAISE EXCEPTION 'Criterio no válido'; END IF;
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
    ELSE
      UPDATE cambio_settings SET require_code_pedido = COALESCE(p_require, true) WHERE target_user_id = ctx.target_user_id;
    END IF;
    DELETE FROM otp_approvers WHERE target_user_id = ctx.target_user_id AND criterion = p_criterion;
    INSERT INTO otp_approvers (target_user_id, criterion, account_id) SELECT ctx.target_user_id, p_criterion, x FROM unnest(COALESCE(p_approvers, ARRAY[]::uuid[])) x ON CONFLICT DO NOTHING;
  END IF;
END $$;

REVOKE ALL ON FUNCTION public.get_void_approvers(), public.void_code_check(uuid), public.get_pedido_approvers(), public.pedido_code_check(uuid),
  public.admin_get_otp_config(), public.admin_set_otp_rule(text, boolean, uuid[]) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_void_approvers(), public.void_code_check(uuid), public.get_pedido_approvers(), public.pedido_code_check(uuid),
  public.admin_get_otp_config(), public.admin_set_otp_rule(text, boolean, uuid[]) TO authenticated;
