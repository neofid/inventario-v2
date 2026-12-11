-- Confirmaciones parciales de Zelle: quien verifica puede enviar solo los pagos que ya marcó; esos quedan enviados (bloqueados) y
-- los demás siguen en el mismo enlace, con el mismo código, hasta que se envíen o venza.
-- El enlace se cierra (submitted_at) solo cuando ya no queda ningún pago por marcar.
ALTER TABLE public.zelle_verification_items ADD COLUMN IF NOT EXISTS sent_at timestamptz;
UPDATE public.zelle_verification_items i SET sent_at = v.submitted_at
  FROM public.zelle_verifications v
 WHERE v.id = i.verification_id AND v.submitted_at IS NOT NULL AND i.sent_at IS NULL;

CREATE OR REPLACE FUNCTION public.zelle_link_mark(p_token text, p_pin text, p_pago_id bigint, p_decision text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
DECLARE v zelle_verifications;
BEGIN
  v := public._zelle_check(p_token, p_pin);
  IF v.id IS NULL THEN RETURN jsonb_build_object('error', public._zelle_fail_msg(p_token)); END IF;
  IF v.submitted_at IS NOT NULL THEN RETURN jsonb_build_object('error', 'La confirmación ya fue enviada'); END IF;
  IF p_decision IS NOT NULL AND p_decision NOT IN ('verificado', 'no_encontrado') THEN RETURN jsonb_build_object('error', 'Decisión inválida'); END IF;
  IF EXISTS (SELECT 1 FROM zelle_verification_items WHERE verification_id = v.id AND pago_id = p_pago_id AND sent_at IS NOT NULL) THEN
    RETURN jsonb_build_object('error', 'Ese pago ya fue enviado y no se puede cambiar');
  END IF;
  UPDATE zelle_verification_items SET decision = p_decision, decided_at = CASE WHEN p_decision IS NULL THEN NULL ELSE now() END
   WHERE verification_id = v.id AND pago_id = p_pago_id;
  RETURN jsonb_build_object('ok', true);
END $function$;

CREATE OR REPLACE FUNCTION public.zelle_link_open(p_token text, p_pin text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
DECLARE v zelle_verifications;
BEGIN
  v := public._zelle_check(p_token, p_pin);
  IF v.id IS NULL THEN RETURN jsonb_build_object('error', public._zelle_fail_msg(p_token)); END IF;
  PERFORM public._zelle_sync_items(v);
  RETURN jsonb_build_object(
    'company', COALESCE((SELECT us.company_name FROM user_settings us WHERE us.user_id = v.user_id), 'Diservenca'),
    'expires_at', v.expires_at, 'submitted_at', v.submitted_at,
    'items', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'pago_id', p.id, 'account', COALESCE(pa.label, 'Zelle'), 'date', COALESCE(p.proof_date::text, p.created_at::date::text),
        'amount', p.amount, 'currency', p.currency, 'sender', p.sender_name, 'reference', p.reference,
        'photos', to_jsonb(p.photos), 'decision', i.decision, 'sent', i.sent_at IS NOT NULL)
        ORDER BY (i.sent_at IS NOT NULL), COALESCE(pa.label, ''), COALESCE(p.proof_date::timestamptz, p.created_at), p.id)
      FROM zelle_verification_items i JOIN cobranza_pagos p ON p.id = i.pago_id
      LEFT JOIN payment_accounts pa ON pa.id = p.account_id
      WHERE i.verification_id = v.id AND (p.status = 'por_confirmar' OR v.submitted_at IS NOT NULL OR i.sent_at IS NOT NULL)), '[]'::jsonb));
END $function$;

CREATE OR REPLACE FUNCTION public.zelle_link_submit(p_token text, p_pin text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
DECLARE v zelle_verifications; n int; pend int; vv int; nf int;
BEGIN
  v := public._zelle_check(p_token, p_pin);
  IF v.id IS NULL THEN RETURN jsonb_build_object('error', public._zelle_fail_msg(p_token)); END IF;
  IF v.submitted_at IS NOT NULL THEN RETURN jsonb_build_object('error', 'La confirmación ya fue enviada'); END IF;
  PERFORM public._zelle_sync_items(v);
  -- se envían los pagos ya marcados; los demás siguen en el enlace
  UPDATE zelle_verification_items i SET sent_at = now()
    FROM cobranza_pagos p
   WHERE i.verification_id = v.id AND i.sent_at IS NULL AND i.decision IS NOT NULL AND p.id = i.pago_id AND p.status = 'por_confirmar';
  GET DIAGNOSTICS n = ROW_COUNT;
  IF n = 0 THEN RETURN jsonb_build_object('error', 'Marca al menos un pago para poder enviar'); END IF;
  SELECT count(*) INTO vv FROM zelle_verification_items WHERE verification_id = v.id AND sent_at = now() AND decision = 'verificado';
  SELECT count(*) INTO nf FROM zelle_verification_items WHERE verification_id = v.id AND sent_at = now() AND decision = 'no_encontrado';
  SELECT count(*) INTO pend FROM zelle_verification_items i JOIN cobranza_pagos p ON p.id = i.pago_id AND p.status = 'por_confirmar'
   WHERE i.verification_id = v.id AND i.sent_at IS NULL;
  IF pend = 0 THEN UPDATE zelle_verifications SET submitted_at = now() WHERE id = v.id; END IF;
  RETURN jsonb_build_object('ok', true, 'enviados', n, 'pendientes', pend, 'verificados', vv, 'no_encontrados', nf);
END $function$;

CREATE OR REPLACE FUNCTION public.zelle_verification_process(p_id bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_owner uuid := public._zelle_staff(); v record; it record; ok int := 0; skipped int := 0; nf int := 0; sent int := 0;
BEGIN
  SELECT * INTO v FROM zelle_verifications WHERE id = p_id AND user_id = v_owner FOR UPDATE;
  IF v IS NULL THEN RAISE EXCEPTION 'Verificación no encontrada'; END IF;
  IF v.processed_at IS NOT NULL THEN RAISE EXCEPTION 'Esta verificación ya se procesó'; END IF;
  IF v.revoked_at IS NOT NULL THEN RAISE EXCEPTION 'Este enlace fue revocado'; END IF;
  SELECT count(*) INTO sent FROM zelle_verification_items WHERE verification_id = p_id AND sent_at IS NOT NULL;
  IF sent = 0 THEN RAISE EXCEPTION 'La persona todavía no ha enviado su confirmación'; END IF;
  FOR it IN SELECT i.pago_id, i.decision FROM zelle_verification_items i WHERE i.verification_id = p_id AND i.sent_at IS NOT NULL ORDER BY i.pago_id LOOP
    IF NOT EXISTS (SELECT 1 FROM cobranza_pagos WHERE id = it.pago_id AND user_id = v_owner AND status = 'por_confirmar') THEN
      skipped := skipped + 1; -- ya se había confirmado o rechazado por otro lado
    ELSIF it.decision = 'verificado' THEN
      PERFORM confirm_cobranza_pago(it.pago_id, 'Verificado por la persona que confirma Zelle (enlace #' || p_id || ')');
      ok := ok + 1;
    ELSIF it.decision = 'no_encontrado' THEN
      PERFORM reject_cobranza_pago(it.pago_id, 'No encontrado en el banco por quien verifica Zelle (enlace #' || p_id || ')');
      nf := nf + 1;
    END IF;
  END LOOP;
  -- si el enlace sigue abierto (envío parcial), se cierra solo cuando la persona envíe lo que falta
  IF v.submitted_at IS NOT NULL THEN
    UPDATE zelle_verifications SET processed_at = now(), processed_by = auth.uid() WHERE id = p_id;
  END IF;
  RETURN jsonb_build_object('confirmados', ok, 'omitidos', skipped, 'no_encontrados', nf, 'rechazados', nf);
END $function$;

CREATE OR REPLACE FUNCTION public.zelle_verification_state()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_owner uuid := public._zelle_staff();
BEGIN
  RETURN jsonb_build_object(
    'sessions', COALESCE((
      SELECT jsonb_agg(s.j ORDER BY s.id DESC) FROM (
        SELECT v.id, jsonb_build_object(
          'id', v.id, 'token', v.token, 'created_at', v.created_at, 'expires_at', v.expires_at, 'submitted_at', v.submitted_at, 'processed_at', v.processed_at,
          'revoked', v.revoked_at IS NOT NULL, 'locked', v.failed_attempts >= 5,
          'partial', v.submitted_at IS NULL AND x.waiting > 0,
          'status', CASE WHEN v.processed_at IS NOT NULL THEN 'procesada' WHEN v.revoked_at IS NOT NULL THEN 'revocada'
                         WHEN v.submitted_at IS NOT NULL OR x.waiting > 0 THEN 'enviada' WHEN v.expires_at < now() THEN 'vencida' ELSE 'activa' END,
          'total', (SELECT count(*) FROM zelle_verification_items i WHERE i.verification_id = v.id),
          'por_marcar', (SELECT count(*) FROM zelle_verification_items i JOIN cobranza_pagos p ON p.id = i.pago_id AND p.status = 'por_confirmar' WHERE i.verification_id = v.id AND i.sent_at IS NULL),
          'verificados', x.ver, 'no_encontrados', x.nof) AS j
        FROM zelle_verifications v
        CROSS JOIN LATERAL (
          SELECT
            count(*) FILTER (WHERE i.sent_at IS NOT NULL AND p.status = 'por_confirmar') AS waiting,
            count(*) FILTER (WHERE i.decision = 'verificado' AND (v.submitted_at IS NOT NULL OR (i.sent_at IS NOT NULL AND p.status = 'por_confirmar'))) AS ver,
            count(*) FILTER (WHERE i.decision = 'no_encontrado' AND (v.submitted_at IS NOT NULL OR (i.sent_at IS NOT NULL AND p.status = 'por_confirmar'))) AS nof
          FROM zelle_verification_items i JOIN cobranza_pagos p ON p.id = i.pago_id WHERE i.verification_id = v.id
        ) x
        WHERE v.user_id = v_owner AND v.created_at > now() - interval '7 days') s), '[]'::jsonb),
    -- decisión por pago de lo ya enviado que todavía no se procesa
    'marks', COALESCE((
      SELECT jsonb_object_agg(y.pago_id::text, y.decision) FROM (
        SELECT DISTINCT ON (i.pago_id) i.pago_id, i.decision FROM zelle_verification_items i
          JOIN zelle_verifications v ON v.id = i.verification_id
         WHERE v.user_id = v_owner AND v.processed_at IS NULL AND v.revoked_at IS NULL AND i.decision IS NOT NULL
           AND (v.submitted_at IS NOT NULL OR i.sent_at IS NOT NULL)
         ORDER BY i.pago_id, COALESCE(i.sent_at, v.submitted_at) DESC) y), '{}'::jsonb));
END $function$;
