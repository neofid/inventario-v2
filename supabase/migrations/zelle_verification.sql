-- Verificación de pagos Zelle por una segunda persona, mediante un enlace con PIN (vence a las 12 horas).
-- Flujo: nuestro personal crea el enlace (sale el enlace y un PIN de 6 dígitos que se entrega aparte) -> la persona abre el enlace,
-- pone el PIN, marca cada pago como "Verificado" o "No encontrado" y al final toca "Enviar confirmación" -> a nosotros nos llega el aviso
-- y el personal da entrada (acredita) con un clic. Nada se acredita sin ese paso.

CREATE TABLE IF NOT EXISTS public.zelle_verifications (
  id bigserial PRIMARY KEY,
  user_id uuid NOT NULL,
  token text NOT NULL UNIQUE,
  pin_hash text NOT NULL,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  expires_at timestamptz NOT NULL,
  revoked_at timestamptz,
  failed_attempts int NOT NULL DEFAULT 0,
  submitted_at timestamptz,
  processed_at timestamptz,
  processed_by uuid
);
CREATE TABLE IF NOT EXISTS public.zelle_verification_items (
  verification_id bigint NOT NULL REFERENCES public.zelle_verifications(id) ON DELETE CASCADE,
  pago_id bigint NOT NULL,
  decision text CHECK (decision IN ('verificado', 'no_encontrado')),
  decided_at timestamptz,
  PRIMARY KEY (verification_id, pago_id)
);
ALTER TABLE public.zelle_verifications ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.zelle_verification_items ENABLE ROW LEVEL SECURITY;
-- sin políticas: solo se accede mediante las funciones de abajo

-- ───────────── personal de la empresa ─────────────
CREATE OR REPLACE FUNCTION public._zelle_staff() RETURNS uuid LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF NOT (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['cxc']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;
  RETURN ctx.target_user_id;
END $$;

CREATE OR REPLACE FUNCTION public.zelle_verification_create(p_hours int DEFAULT 12)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public', 'extensions' AS $$
DECLARE v_owner uuid := public._zelle_staff(); v_token text; v_pin text; v_id bigint; v_n int; b bytea;
BEGIN
  v_token := encode(gen_random_bytes(24), 'hex');
  b := gen_random_bytes(4);
  v_pin := lpad((((get_byte(b,0)::bigint*16777216 + get_byte(b,1)*65536 + get_byte(b,2)*256 + get_byte(b,3)) % 1000000))::text, 6, '0');
  INSERT INTO zelle_verifications (user_id, token, pin_hash, created_by, expires_at)
  VALUES (v_owner, v_token, crypt(v_pin, gen_salt('bf')), auth.uid(), now() + make_interval(hours => GREATEST(1, LEAST(COALESCE(p_hours, 12), 48))))
  RETURNING id INTO v_id;
  -- foto fija de los pagos Zelle que hoy están por confirmar
  INSERT INTO zelle_verification_items (verification_id, pago_id)
  SELECT v_id, p.id FROM cobranza_pagos p WHERE p.user_id = v_owner AND p.status = 'por_confirmar' AND p.method = 'zelle';
  GET DIAGNOSTICS v_n = ROW_COUNT;
  IF v_n = 0 THEN RAISE EXCEPTION 'No hay pagos Zelle por confirmar'; END IF;
  RETURN jsonb_build_object('id', v_id, 'token', v_token, 'pin', v_pin, 'count', v_n,
                            'expires_at', (SELECT expires_at FROM zelle_verifications WHERE id = v_id));
END $$;

CREATE OR REPLACE FUNCTION public.zelle_verification_state()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE v_owner uuid := public._zelle_staff();
BEGIN
  RETURN jsonb_build_object(
    'sessions', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'id', v.id, 'token', v.token, 'created_at', v.created_at, 'expires_at', v.expires_at, 'submitted_at', v.submitted_at, 'processed_at', v.processed_at,
        'revoked', v.revoked_at IS NOT NULL, 'locked', v.failed_attempts >= 5,
        'status', CASE WHEN v.processed_at IS NOT NULL THEN 'procesada' WHEN v.revoked_at IS NOT NULL THEN 'revocada'
                       WHEN v.submitted_at IS NOT NULL THEN 'enviada' WHEN v.expires_at < now() THEN 'vencida' ELSE 'activa' END,
        'total', (SELECT count(*) FROM zelle_verification_items i WHERE i.verification_id = v.id),
        'verificados', (SELECT count(*) FROM zelle_verification_items i WHERE i.verification_id = v.id AND i.decision = 'verificado'),
        'no_encontrados', (SELECT count(*) FROM zelle_verification_items i WHERE i.verification_id = v.id AND i.decision = 'no_encontrado'))
        ORDER BY v.id DESC)
      FROM zelle_verifications v WHERE v.user_id = v_owner AND v.created_at > now() - interval '7 days'), '[]'::jsonb),
    -- decisión por pago de las verificaciones ya enviadas que todavía no se procesan
    'marks', COALESCE((
      SELECT jsonb_object_agg(x.pago_id::text, x.decision) FROM (
        SELECT DISTINCT ON (i.pago_id) i.pago_id, i.decision FROM zelle_verification_items i
          JOIN zelle_verifications v ON v.id = i.verification_id
         WHERE v.user_id = v_owner AND v.submitted_at IS NOT NULL AND v.processed_at IS NULL AND v.revoked_at IS NULL AND i.decision IS NOT NULL
         ORDER BY i.pago_id, v.submitted_at DESC) x), '{}'::jsonb));
END $$;

CREATE OR REPLACE FUNCTION public.zelle_verification_revoke(p_id bigint)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE v_owner uuid := public._zelle_staff();
BEGIN
  UPDATE zelle_verifications SET revoked_at = now() WHERE id = p_id AND user_id = v_owner AND revoked_at IS NULL AND processed_at IS NULL;
END $$;

-- Da entrada: acredita todos los pagos que la persona marcó como "Verificado". Los "No encontrado" quedan por confirmar para revisarlos.
CREATE OR REPLACE FUNCTION public.zelle_verification_process(p_id bigint)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE v_owner uuid := public._zelle_staff(); v record; it record; ok int := 0; skipped int := 0; nf int := 0;
BEGIN
  SELECT * INTO v FROM zelle_verifications WHERE id = p_id AND user_id = v_owner FOR UPDATE;
  IF v IS NULL THEN RAISE EXCEPTION 'Verificación no encontrada'; END IF;
  IF v.submitted_at IS NULL THEN RAISE EXCEPTION 'La persona todavía no ha enviado su confirmación'; END IF;
  IF v.processed_at IS NOT NULL THEN RAISE EXCEPTION 'Esta verificación ya se procesó'; END IF;
  IF v.revoked_at IS NOT NULL THEN RAISE EXCEPTION 'Este enlace fue revocado'; END IF;
  FOR it IN SELECT i.pago_id, i.decision FROM zelle_verification_items i WHERE i.verification_id = p_id ORDER BY i.pago_id LOOP
    IF it.decision = 'verificado' THEN
      IF EXISTS (SELECT 1 FROM cobranza_pagos WHERE id = it.pago_id AND user_id = v_owner AND status = 'por_confirmar') THEN
        PERFORM confirm_cobranza_pago(it.pago_id, 'Verificado por la persona que confirma Zelle (enlace #' || p_id || ')');
        ok := ok + 1;
      ELSE
        skipped := skipped + 1; -- ya se había confirmado o rechazado por otro lado
      END IF;
    ELSE
      nf := nf + 1;
    END IF;
  END LOOP;
  UPDATE zelle_verifications SET processed_at = now(), processed_by = auth.uid() WHERE id = p_id;
  RETURN jsonb_build_object('confirmados', ok, 'omitidos', skipped, 'no_encontrados', nf);
END $$;

-- ───────────── persona que confirma (sin usuario: enlace + PIN) ─────────────
-- Los errores de enlace/PIN se devuelven como respuesta ({"error": ...}) y no con RAISE: un RAISE desharía el contador de intentos fallidos.
CREATE OR REPLACE FUNCTION public._zelle_check(p_token text, p_pin text)
RETURNS public.zelle_verifications LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public', 'extensions' AS $$
DECLARE v zelle_verifications;
BEGIN
  SELECT * INTO v FROM zelle_verifications WHERE token = COALESCE(p_token, '') FOR UPDATE;
  IF v.id IS NULL OR v.revoked_at IS NOT NULL OR v.expires_at < now() OR v.failed_attempts >= 5 THEN RETURN NULL; END IF;
  IF v.pin_hash <> crypt(COALESCE(p_pin, ''), v.pin_hash) THEN
    UPDATE zelle_verifications SET failed_attempts = failed_attempts + 1 WHERE id = v.id;
    RETURN NULL;
  END IF;
  IF v.failed_attempts > 0 THEN UPDATE zelle_verifications SET failed_attempts = 0 WHERE id = v.id; END IF;
  RETURN v;
END $$;

-- Mensaje cuando falla el enlace o el código: dice cuántos intentos quedan (o que el enlace se bloqueó).
CREATE OR REPLACE FUNCTION public._zelle_fail_msg(p_token text) RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE fa int;
BEGIN
  SELECT failed_attempts INTO fa FROM zelle_verifications WHERE token = COALESCE(p_token, '') AND revoked_at IS NULL AND expires_at > now();
  IF fa IS NULL THEN RETURN 'Enlace o código inválido o vencido'; END IF;
  IF fa >= 5 THEN RETURN 'Este enlace se bloqueó por demasiados intentos. Pide uno nuevo a nuestro personal.'; END IF;
  IF fa = 0 THEN RETURN 'Enlace o código inválido o vencido'; END IF;
  RETURN 'Código incorrecto. Te ' || CASE WHEN 5 - fa = 1 THEN 'queda 1 intento.' ELSE 'quedan ' || (5 - fa) || ' intentos.' END;
END $$;
REVOKE ALL ON FUNCTION public._zelle_fail_msg(text) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.zelle_link_open(p_token text, p_pin text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public', 'extensions' AS $$
DECLARE v zelle_verifications;
BEGIN
  v := public._zelle_check(p_token, p_pin);
  IF v.id IS NULL THEN RETURN jsonb_build_object('error', public._zelle_fail_msg(p_token)); END IF;
  RETURN jsonb_build_object(
    'company', COALESCE((SELECT us.company_name FROM user_settings us WHERE us.user_id = v.user_id), 'Diservenca'),
    'expires_at', v.expires_at, 'submitted_at', v.submitted_at,
    'items', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'pago_id', p.id, 'account', COALESCE(pa.label, 'Zelle'), 'date', COALESCE(p.proof_date::text, p.created_at::date::text),
        'amount', p.amount, 'currency', p.currency, 'sender', p.sender_name, 'reference', p.reference,
        'photos', to_jsonb(p.photos), 'decision', i.decision)
        ORDER BY COALESCE(pa.label, ''), COALESCE(p.proof_date::timestamptz, p.created_at), p.id)
      FROM zelle_verification_items i JOIN cobranza_pagos p ON p.id = i.pago_id
      LEFT JOIN payment_accounts pa ON pa.id = p.account_id
      WHERE i.verification_id = v.id), '[]'::jsonb));
END $$;

CREATE OR REPLACE FUNCTION public.zelle_link_mark(p_token text, p_pin text, p_pago_id bigint, p_decision text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public', 'extensions' AS $$
DECLARE v zelle_verifications;
BEGIN
  v := public._zelle_check(p_token, p_pin);
  IF v.id IS NULL THEN RETURN jsonb_build_object('error', public._zelle_fail_msg(p_token)); END IF;
  IF v.submitted_at IS NOT NULL THEN RETURN jsonb_build_object('error', 'La confirmación ya fue enviada'); END IF;
  IF p_decision IS NOT NULL AND p_decision NOT IN ('verificado', 'no_encontrado') THEN RETURN jsonb_build_object('error', 'Decisión inválida'); END IF;
  UPDATE zelle_verification_items SET decision = p_decision, decided_at = CASE WHEN p_decision IS NULL THEN NULL ELSE now() END
   WHERE verification_id = v.id AND pago_id = p_pago_id;
  RETURN jsonb_build_object('ok', true);
END $$;

CREATE OR REPLACE FUNCTION public.zelle_link_submit(p_token text, p_pin text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public', 'extensions' AS $$
DECLARE v zelle_verifications; pend int;
BEGIN
  v := public._zelle_check(p_token, p_pin);
  IF v.id IS NULL THEN RETURN jsonb_build_object('error', public._zelle_fail_msg(p_token)); END IF;
  IF v.submitted_at IS NOT NULL THEN RETURN jsonb_build_object('error', 'La confirmación ya fue enviada'); END IF;
  SELECT count(*) INTO pend FROM zelle_verification_items WHERE verification_id = v.id AND decision IS NULL;
  IF pend > 0 THEN RETURN jsonb_build_object('error', 'Faltan ' || pend || ' pagos por marcar'); END IF;
  UPDATE zelle_verifications SET submitted_at = now() WHERE id = v.id;
  RETURN jsonb_build_object('ok', true,
    'verificados', (SELECT count(*) FROM zelle_verification_items WHERE verification_id = v.id AND decision = 'verificado'),
    'no_encontrados', (SELECT count(*) FROM zelle_verification_items WHERE verification_id = v.id AND decision = 'no_encontrado'));
END $$;

-- permisos: el personal usa las funciones con sesión; la persona externa solo las tres funciones del enlace
REVOKE ALL ON FUNCTION public._zelle_staff(), public._zelle_check(text, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.zelle_verification_create(int), public.zelle_verification_state(), public.zelle_verification_revoke(bigint), public.zelle_verification_process(bigint) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.zelle_verification_create(int), public.zelle_verification_state(), public.zelle_verification_revoke(bigint), public.zelle_verification_process(bigint) TO authenticated;
REVOKE ALL ON FUNCTION public.zelle_link_open(text, text), public.zelle_link_mark(text, text, bigint, text), public.zelle_link_submit(text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.zelle_link_open(text, text), public.zelle_link_mark(text, text, bigint, text), public.zelle_link_submit(text, text) TO anon, authenticated;

-- el aviso: el contador de pendientes de Oficina incluye las verificaciones recién enviadas
DROP FUNCTION IF EXISTS public.get_cobranza_pending_count();
CREATE OR REPLACE FUNCTION public.get_cobranza_pending_count()
RETURNS TABLE(por_confirmar integer, en_transito integer, verificaciones integer)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE ctx record; manage boolean;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RETURN; END IF;
  manage := ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['cxc']::text[]);
  IF NOT manage THEN RETURN; END IF;
  RETURN QUERY SELECT count(*) FILTER (WHERE p.status = 'por_confirmar')::integer, count(*) FILTER (WHERE p.status = 'en_transito')::integer,
                 (SELECT count(*)::integer FROM zelle_verifications v WHERE v.user_id = ctx.target_user_id AND v.submitted_at IS NOT NULL
                     AND v.processed_at IS NULL AND v.revoked_at IS NULL)
                 FROM cobranza_pagos p WHERE p.user_id = ctx.target_user_id;
END $$;
GRANT EXECUTE ON FUNCTION public.get_cobranza_pending_count() TO authenticated;
