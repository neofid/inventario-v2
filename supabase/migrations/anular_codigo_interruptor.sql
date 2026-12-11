-- El código OTP para anular pagos tiene su propio interruptor (aparte del de los cambios entre cuentas). Los autorizadores son los mismos.
ALTER TABLE public.cambio_settings ADD COLUMN IF NOT EXISTS require_code_void boolean NOT NULL DEFAULT true;

CREATE OR REPLACE FUNCTION public.void_code_required(p_owner uuid) RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
  SELECT COALESCE((SELECT require_code_void FROM cambio_settings WHERE target_user_id = p_owner), true)
$$;

CREATE OR REPLACE FUNCTION public._void_needs_code() RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE ctx record;
BEGIN
  SELECT ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RETURN false; END IF;
  RETURN void_code_required(ctx.target_user_id)
     AND EXISTS (SELECT 1 FROM cambio_approvers a WHERE a.target_user_id = ctx.target_user_id AND a.account_id <> auth.uid());
END $$;

CREATE OR REPLACE FUNCTION public.get_void_approvers() RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR NOT can_void_pagos() THEN RAISE EXCEPTION 'No autorizado'; END IF;
  RETURN COALESCE((SELECT jsonb_agg(jsonb_build_object('account_id', a.account_id,
           'name', COALESCE((SELECT r.display_name FROM role_ctx r WHERE r.account_id = a.account_id AND r.target_user_id = ctx.target_user_id LIMIT 1), 'Usuario')) ORDER BY a.created_at)
           FROM cambio_approvers a WHERE void_code_required(ctx.target_user_id) AND a.target_user_id = ctx.target_user_id AND a.account_id <> auth.uid()), '[]'::jsonb);
END $$;

CREATE OR REPLACE FUNCTION public.admin_get_void_required() RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role <> 'admin' THEN RAISE EXCEPTION 'No autorizado'; END IF;
  RETURN void_code_required(ctx.target_user_id);
END $$;

CREATE OR REPLACE FUNCTION public.admin_set_void_required(p_on boolean) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role <> 'admin' THEN RAISE EXCEPTION 'No autorizado'; END IF;
  INSERT INTO cambio_settings (target_user_id, require_code_void) VALUES (ctx.target_user_id, COALESCE(p_on, true))
  ON CONFLICT (target_user_id) DO UPDATE SET require_code_void = EXCLUDED.require_code_void;
END $$;

REVOKE ALL ON FUNCTION public.void_code_required(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.admin_get_void_required(), public.admin_set_void_required(boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_get_void_required(), public.admin_set_void_required(boolean) TO authenticated;
