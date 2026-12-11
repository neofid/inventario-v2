-- El enlace de verificación Zelle se mantiene al día: cada vez que la persona lo abre o lo actualiza, se agregan los pagos Zelle
-- que hayan caído "por confirmar" después de crearlo (mientras no haya enviado su confirmación). Vence a las 24 horas.
-- Los pagos que ya se confirmaron/rechazaron/anularon por otro lado dejan de mostrarse y no cuentan como pendientes.

DROP FUNCTION IF EXISTS public.zelle_verification_create(int);
CREATE OR REPLACE FUNCTION public.zelle_verification_create(p_hours int DEFAULT 24)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public', 'extensions' AS $$
DECLARE v_owner uuid := public._zelle_staff(); v_token text; v_pin text; v_id bigint; v_n int; b bytea;
BEGIN
  v_token := encode(gen_random_bytes(24), 'hex');
  b := gen_random_bytes(4);
  v_pin := lpad((((get_byte(b,0)::bigint*16777216 + get_byte(b,1)*65536 + get_byte(b,2)*256 + get_byte(b,3)) % 1000000))::text, 6, '0');
  INSERT INTO zelle_verifications (user_id, token, pin_hash, created_by, expires_at)
  VALUES (v_owner, v_token, crypt(v_pin, gen_salt('bf')), auth.uid(), now() + make_interval(hours => GREATEST(1, LEAST(COALESCE(p_hours, 24), 48))))
  RETURNING id INTO v_id;
  INSERT INTO zelle_verification_items (verification_id, pago_id)
  SELECT v_id, p.id FROM cobranza_pagos p WHERE p.user_id = v_owner AND p.status = 'por_confirmar' AND p.method = 'zelle';
  GET DIAGNOSTICS v_n = ROW_COUNT;
  IF v_n = 0 THEN RAISE EXCEPTION 'No hay pagos Zelle por confirmar'; END IF;
  RETURN jsonb_build_object('id', v_id, 'token', v_token, 'pin', v_pin, 'count', v_n,
                            'expires_at', (SELECT expires_at FROM zelle_verifications WHERE id = v_id));
END $$;
REVOKE ALL ON FUNCTION public.zelle_verification_create(int) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.zelle_verification_create(int) TO authenticated;

-- agrega al enlace los pagos Zelle por confirmar que todavía no tiene (solo si aún no se envió)
CREATE OR REPLACE FUNCTION public._zelle_sync_items(v zelle_verifications) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
BEGIN
  IF v.submitted_at IS NOT NULL THEN RETURN; END IF;
  INSERT INTO zelle_verification_items (verification_id, pago_id)
  SELECT v.id, p.id FROM cobranza_pagos p
   WHERE p.user_id = v.user_id AND p.status = 'por_confirmar' AND p.method = 'zelle'
     AND p.created_at >= v.created_at - interval '1 minute'
  ON CONFLICT DO NOTHING;
END $$;
REVOKE ALL ON FUNCTION public._zelle_sync_items(zelle_verifications) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.zelle_link_open(p_token text, p_pin text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public', 'extensions' AS $$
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
        'photos', to_jsonb(p.photos), 'decision', i.decision)
        ORDER BY COALESCE(pa.label, ''), COALESCE(p.proof_date::timestamptz, p.created_at), p.id)
      FROM zelle_verification_items i JOIN cobranza_pagos p ON p.id = i.pago_id
      LEFT JOIN payment_accounts pa ON pa.id = p.account_id
      WHERE i.verification_id = v.id AND (p.status = 'por_confirmar' OR v.submitted_at IS NOT NULL)), '[]'::jsonb));
END $$;

CREATE OR REPLACE FUNCTION public.zelle_link_submit(p_token text, p_pin text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public', 'extensions' AS $$
DECLARE v zelle_verifications; pend int;
BEGIN
  v := public._zelle_check(p_token, p_pin);
  IF v.id IS NULL THEN RETURN jsonb_build_object('error', public._zelle_fail_msg(p_token)); END IF;
  IF v.submitted_at IS NOT NULL THEN RETURN jsonb_build_object('error', 'La confirmación ya fue enviada'); END IF;
  PERFORM public._zelle_sync_items(v);
  SELECT count(*) INTO pend FROM zelle_verification_items i JOIN cobranza_pagos p ON p.id = i.pago_id AND p.status = 'por_confirmar'
   WHERE i.verification_id = v.id AND i.decision IS NULL;
  IF pend > 0 THEN RETURN jsonb_build_object('error', 'Faltan ' || pend || ' pagos por marcar (llegaron pagos nuevos; actualiza la página)'); END IF;
  UPDATE zelle_verifications SET submitted_at = now() WHERE id = v.id;
  RETURN jsonb_build_object('ok', true,
    'verificados', (SELECT count(*) FROM zelle_verification_items WHERE verification_id = v.id AND decision = 'verificado'),
    'no_encontrados', (SELECT count(*) FROM zelle_verification_items WHERE verification_id = v.id AND decision = 'no_encontrado'));
END $$;

-- Al dar entrada: los "Verificado" se acreditan y los "No encontrado" quedan RECHAZADOS (Oficina los ve con ese estatus y el motivo).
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
  UPDATE zelle_verifications SET processed_at = now(), processed_by = auth.uid() WHERE id = p_id;
  RETURN jsonb_build_object('confirmados', ok, 'omitidos', skipped, 'no_encontrados', nf, 'rechazados', nf);
END $$;
