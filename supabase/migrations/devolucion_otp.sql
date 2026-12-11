-- Devoluciones con autorización por código OTP (criterio 'devolucion', configurable en Configuración > Seguridad como los demás).
--  · Cualquier cuenta con acceso a Devoluciones (administrador, oficina, almacén, vendedor) puede PEDIR una devolución, pero solo la autorizan
--    las personas elegidas (otp_approvers, criterio 'devolucion'): reciben un código por correo (y, si el administrador lo activa, un aviso push).
--  · cambio_settings.require_code_devolucion: interruptor (por omisión encendido). otp_push: avisar también por push a quien autoriza (por omisión apagado).

ALTER TABLE public.cambio_settings ADD COLUMN IF NOT EXISTS require_code_devolucion boolean NOT NULL DEFAULT true;
ALTER TABLE public.cambio_settings ADD COLUMN IF NOT EXISTS otp_push boolean NOT NULL DEFAULT false;

-- otp_approvers.criterion acepta el criterio nuevo
DO $$
DECLARE c record;
BEGIN
  FOR c IN SELECT conname FROM pg_constraint WHERE conrelid = 'public.otp_approvers'::regclass AND contype = 'c' AND pg_get_constraintdef(oid) ILIKE '%criterion%' LOOP
    EXECUTE format('ALTER TABLE public.otp_approvers DROP CONSTRAINT %I', c.conname);
  END LOOP;
END $$;
ALTER TABLE public.otp_approvers ADD CONSTRAINT otp_approvers_criterion_check CHECK (criterion IN ('void', 'pedido_credito', 'devolucion'));

-- Datos de quien pide y de quien autoriza (para reportes e historial)
ALTER TABLE public.devoluciones ADD COLUMN IF NOT EXISTS seller_name text;
ALTER TABLE public.devoluciones ADD COLUMN IF NOT EXISTS requested_by uuid;
ALTER TABLE public.devoluciones ADD COLUMN IF NOT EXISTS requested_by_name text;
ALTER TABLE public.devoluciones ADD COLUMN IF NOT EXISTS approved_by uuid;
ALTER TABLE public.devoluciones ADD COLUMN IF NOT EXISTS approved_by_name text;

CREATE OR REPLACE FUNCTION public.devolucion_code_required(p_owner uuid) RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
  SELECT COALESCE((SELECT require_code_devolucion FROM cambio_settings WHERE target_user_id = p_owner), true)
$$;
REVOKE ALL ON FUNCTION public.devolucion_code_required(uuid) FROM PUBLIC, anon, authenticated;

-- ¿hace falta código para quien está en sesión en ese criterio? (interruptor encendido y al menos un autorizador distinto de quien pide)
CREATE OR REPLACE FUNCTION public._otp_needs_code(p_criterion text) RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE ctx record; v_req boolean;
BEGIN
  SELECT ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RETURN false; END IF;
  v_req := CASE p_criterion WHEN 'void' THEN void_code_required(ctx.target_user_id) WHEN 'pedido_credito' THEN pedido_code_required(ctx.target_user_id)
                            WHEN 'devolucion' THEN devolucion_code_required(ctx.target_user_id) ELSE cambio_code_required(ctx.target_user_id) END;
  IF NOT v_req THEN RETURN false; END IF;
  IF p_criterion = 'cambio' THEN
    RETURN EXISTS (SELECT 1 FROM cambio_approvers a WHERE a.target_user_id = ctx.target_user_id AND a.account_id <> auth.uid());
  END IF;
  RETURN EXISTS (SELECT 1 FROM otp_approvers a WHERE a.target_user_id = ctx.target_user_id AND a.criterion = p_criterion AND a.account_id <> auth.uid());
END $$;
REVOKE ALL ON FUNCTION public._otp_needs_code(text) FROM PUBLIC, anon, authenticated;

-- ¿esta cuenta necesita pedir código para registrar una devolución? (la app lo pregunta antes de mostrar el cuadro del código)
CREATE OR REPLACE FUNCTION public.devolucion_needs_code() RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
  SELECT public._otp_needs_code('devolucion')
$$;

-- autorizadores disponibles (sin contar a quien pide); vacío = no hace falta código
CREATE OR REPLACE FUNCTION public.get_devolucion_approvers() RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('admin', 'oficina', 'almacen', 'vendedor') THEN RAISE EXCEPTION 'No autorizado'; END IF;
  RETURN COALESCE((SELECT jsonb_agg(jsonb_build_object('account_id', a.account_id,
           'name', COALESCE((SELECT r.display_name FROM role_ctx r WHERE r.account_id = a.account_id AND r.target_user_id = ctx.target_user_id LIMIT 1), 'Usuario')) ORDER BY a.created_at)
           FROM otp_approvers a WHERE devolucion_code_required(ctx.target_user_id) AND a.target_user_id = ctx.target_user_id AND a.criterion = 'devolucion' AND a.account_id <> auth.uid()), '[]'::jsonb);
END $$;

CREATE OR REPLACE FUNCTION public.devolucion_code_check(p_approver uuid) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.display_name INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('admin', 'oficina', 'almacen', 'vendedor') THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF p_approver = auth.uid() THEN RAISE EXCEPTION 'Elige a otra persona para que autorice'; END IF;
  IF NOT EXISTS (SELECT 1 FROM otp_approvers a WHERE a.target_user_id = ctx.target_user_id AND a.criterion = 'devolucion' AND a.account_id = p_approver) THEN RAISE EXCEPTION 'Esa persona no autoriza'; END IF;
  RETURN jsonb_build_object('target_user_id', ctx.target_user_id, 'requester_name', COALESCE(ctx.display_name, 'Usuario'),
    'approver_name', COALESCE((SELECT r.display_name FROM role_ctx r WHERE r.account_id = p_approver AND r.target_user_id = ctx.target_user_id LIMIT 1), 'Usuario'),
    'push', COALESCE((SELECT s.otp_push FROM cambio_settings s WHERE s.target_user_id = ctx.target_user_id), false));
END $$;

CREATE OR REPLACE FUNCTION public.verify_devolucion_code(p_code_id uuid, p_code text) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public', 'extensions' AS $$
DECLARE ctx record; k record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('admin', 'oficina', 'almacen', 'vendedor') THEN RAISE EXCEPTION 'No autorizado'; END IF;
  SELECT * INTO k FROM cambio_codes WHERE id = p_code_id AND requester = auth.uid() AND target_user_id = ctx.target_user_id FOR UPDATE;
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'reason', 'invalid'); END IF;
  IF k.used_at IS NOT NULL THEN RETURN jsonb_build_object('ok', false, 'reason', 'used'); END IF;
  IF k.expires_at <= now() THEN RETURN jsonb_build_object('ok', false, 'reason', 'expired'); END IF;
  IF k.attempts >= 5 THEN RETURN jsonb_build_object('ok', false, 'reason', 'locked'); END IF;
  IF encode(digest(convert_to(btrim(COALESCE(p_code, '')) || k.id::text, 'UTF8'), 'sha256'), 'hex') <> k.code_hash THEN
    UPDATE cambio_codes SET attempts = attempts + 1 WHERE id = k.id;
    RETURN jsonb_build_object('ok', false, 'reason', 'wrong', 'left', 4 - k.attempts);
  END IF;
  UPDATE cambio_codes SET verified_at = now() WHERE id = k.id;
  RETURN jsonb_build_object('ok', true);
END $$;

-- Consume el código verificado para ESTA venta (p_ref = id de la venta): un código sirve una sola vez y solo para lo que se autorizó.
-- Si no hace falta código (interruptor apagado o sin autorizadores) no hace nada. Devuelve quién autorizó.
CREATE OR REPLACE FUNCTION public.devolucion_use_code(p_code_id uuid, p_ref text) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE ctx record; k record;
BEGIN
  SELECT ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF NOT public._otp_needs_code('devolucion') THEN RETURN jsonb_build_object('approver', NULL, 'approver_name', NULL); END IF;
  SELECT * INTO k FROM cambio_codes WHERE id = p_code_id AND requester = auth.uid() AND target_user_id = ctx.target_user_id FOR UPDATE;
  IF NOT FOUND OR k.used_at IS NOT NULL OR k.verified_at IS NULL OR k.verified_at < now() - interval '5 minutes' THEN
    RAISE EXCEPTION 'Falta la autorización con código para registrar esta devolución';
  END IF;
  IF (k.payload->>'kind') IS DISTINCT FROM 'devolucion' OR (k.payload->>'ref') IS DISTINCT FROM p_ref THEN RAISE EXCEPTION 'El código es de otra devolución'; END IF;
  UPDATE cambio_codes SET used_at = now() WHERE id = k.id;
  RETURN jsonb_build_object('approver', k.approver,
    'approver_name', COALESCE((SELECT r.display_name FROM role_ctx r WHERE r.account_id = k.approver AND r.target_user_id = ctx.target_user_id LIMIT 1), 'Usuario'));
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
       'approvers', COALESCE((SELECT jsonb_agg(a.account_id ORDER BY a.created_at) FROM otp_approvers a WHERE a.target_user_id = ctx.target_user_id AND a.criterion = 'pedido_credito'), '[]'::jsonb)),
    'devolucion', jsonb_build_object('require', devolucion_code_required(ctx.target_user_id),
       'approvers', COALESCE((SELECT jsonb_agg(a.account_id ORDER BY a.created_at) FROM otp_approvers a WHERE a.target_user_id = ctx.target_user_id AND a.criterion = 'devolucion'), '[]'::jsonb)),
    'push', COALESCE((SELECT s.otp_push FROM cambio_settings s WHERE s.target_user_id = ctx.target_user_id), false));
END $$;

CREATE OR REPLACE FUNCTION public.admin_set_otp_rule(p_criterion text, p_require boolean, p_approvers uuid[]) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE ctx record; v_id uuid;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role <> 'admin' THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF p_criterion NOT IN ('cambio', 'void', 'pedido_credito', 'devolucion') THEN RAISE EXCEPTION 'Criterio no válido'; END IF;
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
    ELSE
      UPDATE cambio_settings SET require_code_pedido = COALESCE(p_require, true) WHERE target_user_id = ctx.target_user_id;
    END IF;
    DELETE FROM otp_approvers WHERE target_user_id = ctx.target_user_id AND criterion = p_criterion;
    INSERT INTO otp_approvers (target_user_id, criterion, account_id) SELECT ctx.target_user_id, p_criterion, x FROM unnest(COALESCE(p_approvers, ARRAY[]::uuid[])) x ON CONFLICT DO NOTHING;
  END IF;
END $$;

-- Avisar también por push a quien autoriza (aplica a todos los criterios de código)
CREATE OR REPLACE FUNCTION public.admin_set_otp_push(p_on boolean) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role <> 'admin' THEN RAISE EXCEPTION 'No autorizado'; END IF;
  INSERT INTO cambio_settings (target_user_id, otp_push) VALUES (ctx.target_user_id, COALESCE(p_on, false))
  ON CONFLICT (target_user_id) DO UPDATE SET otp_push = EXCLUDED.otp_push;
END $$;

REVOKE ALL ON FUNCTION public.devolucion_needs_code(), public.get_devolucion_approvers(), public.devolucion_code_check(uuid), public.verify_devolucion_code(uuid, text),
  public.devolucion_use_code(uuid, text), public.admin_get_otp_config(), public.admin_set_otp_rule(text, boolean, uuid[]), public.admin_set_otp_push(boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.devolucion_needs_code(), public.get_devolucion_approvers(), public.devolucion_code_check(uuid), public.verify_devolucion_code(uuid, text),
  public.devolucion_use_code(uuid, text), public.admin_get_otp_config(), public.admin_set_otp_rule(text, boolean, uuid[]), public.admin_set_otp_push(boolean) TO authenticated;
