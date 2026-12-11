-- Anular pagos/abonos con autorización por código OTP al correo: usa los MISMOS autorizadores y el mismo interruptor que los cambios entre cuentas
-- (Bancos > Cambios > "Quién autoriza"). Quien anula elige a uno de ellos, le llega un código (vence a los 3 minutos) y lo escribe.
-- Si no hay autorizadores (o el único es quien anula), se anula sin código, igual que en los cambios.

ALTER FUNCTION public.void_cobranza_pago(bigint, text) RENAME TO _void_pago_core;
ALTER FUNCTION public.void_cpc_abono(bigint, text) RENAME TO _void_abono_core;
DO $$ BEGIN
  EXECUTE replace(pg_get_functiondef('public._void_abono_core(bigint,text)'::regprocedure), 'RETURN void_cobranza_pago(', 'RETURN _void_pago_core(');
END $$;
REVOKE ALL ON FUNCTION public._void_pago_core(bigint, text), public._void_abono_core(bigint, text) FROM PUBLIC, anon, authenticated;

-- ¿hace falta código para quien está en sesión?
CREATE OR REPLACE FUNCTION public._void_needs_code() RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE ctx record;
BEGIN
  SELECT ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RETURN false; END IF;
  RETURN cambio_code_required(ctx.target_user_id)
     AND EXISTS (SELECT 1 FROM cambio_approvers a WHERE a.target_user_id = ctx.target_user_id AND a.account_id <> auth.uid());
END $$;

-- autorizadores disponibles para anular (vacío = no hace falta código)
CREATE OR REPLACE FUNCTION public.get_void_approvers() RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR NOT can_void_pagos() THEN RAISE EXCEPTION 'No autorizado'; END IF;
  RETURN COALESCE((SELECT jsonb_agg(jsonb_build_object('account_id', a.account_id,
           'name', COALESCE((SELECT r.display_name FROM role_ctx r WHERE r.account_id = a.account_id AND r.target_user_id = ctx.target_user_id LIMIT 1), 'Usuario')) ORDER BY a.created_at)
           FROM cambio_approvers a WHERE cambio_code_required(ctx.target_user_id) AND a.target_user_id = ctx.target_user_id AND a.account_id <> auth.uid()), '[]'::jsonb);
END $$;

CREATE OR REPLACE FUNCTION public.void_code_check(p_approver uuid) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.display_name INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR NOT can_void_pagos() THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF p_approver = auth.uid() THEN RAISE EXCEPTION 'Elige a otra persona para que autorice'; END IF;
  IF NOT EXISTS (SELECT 1 FROM cambio_approvers a WHERE a.target_user_id = ctx.target_user_id AND a.account_id = p_approver) THEN RAISE EXCEPTION 'Esa persona no autoriza'; END IF;
  RETURN jsonb_build_object('target_user_id', ctx.target_user_id, 'requester_name', COALESCE(ctx.display_name, 'Usuario'),
    'approver_name', COALESCE((SELECT r.display_name FROM role_ctx r WHERE r.account_id = p_approver AND r.target_user_id = ctx.target_user_id LIMIT 1), 'Usuario'));
END $$;

CREATE OR REPLACE FUNCTION public.verify_void_code(p_code_id uuid, p_code text) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public', 'extensions' AS $$
DECLARE ctx record; k record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR NOT can_void_pagos() THEN RAISE EXCEPTION 'No autorizado'; END IF;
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

-- consume el código verificado para ESTE pago/abono (si fallara la anulación, todo se deshace y el código sigue sin usar)
CREATE OR REPLACE FUNCTION public._void_use_code(p_code_id uuid, p_kind text, p_ref bigint) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE ctx record; k record;
BEGIN
  IF NOT public._void_needs_code() THEN RETURN; END IF;
  SELECT ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  SELECT * INTO k FROM cambio_codes WHERE id = p_code_id AND requester = auth.uid() AND target_user_id = ctx.target_user_id FOR UPDATE;
  IF NOT FOUND OR k.used_at IS NOT NULL OR k.verified_at IS NULL OR k.verified_at < now() - interval '5 minutes' THEN RAISE EXCEPTION 'Falta la autorización de esta anulación'; END IF;
  IF (k.payload->>'kind') IS DISTINCT FROM p_kind OR (k.payload->>'ref')::bigint IS DISTINCT FROM p_ref THEN RAISE EXCEPTION 'El código es de otra anulación'; END IF;
  UPDATE cambio_codes SET used_at = now() WHERE id = k.id;
END $$;
REVOKE ALL ON FUNCTION public._void_needs_code(), public._void_use_code(uuid, text, bigint) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.void_cobranza_pago(p_pago_id bigint, p_reason text, p_code_id uuid DEFAULT NULL) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
BEGIN
  IF NOT can_void_pagos() THEN RAISE EXCEPTION 'No tienes permiso para anular pagos'; END IF;
  PERFORM public._void_use_code(p_code_id, 'void_pago', p_pago_id);
  RETURN public._void_pago_core(p_pago_id, p_reason);
END $$;

CREATE OR REPLACE FUNCTION public.void_cpc_abono(p_abono_id bigint, p_reason text, p_code_id uuid DEFAULT NULL) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
BEGIN
  IF NOT can_void_pagos() THEN RAISE EXCEPTION 'No tienes permiso para anular abonos'; END IF;
  PERFORM public._void_use_code(p_code_id, 'void_abono', p_abono_id);
  RETURN public._void_abono_core(p_abono_id, p_reason);
END $$;

REVOKE ALL ON FUNCTION public.get_void_approvers(), public.void_code_check(uuid), public.verify_void_code(uuid, text),
  public.void_cobranza_pago(bigint, text, uuid), public.void_cpc_abono(bigint, text, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_void_approvers(), public.void_code_check(uuid), public.verify_void_code(uuid, text),
  public.void_cobranza_pago(bigint, text, uuid), public.void_cpc_abono(bigint, text, uuid) TO authenticated;
