-- Historial completo de las verificaciones de Zelle hechas por el enlace con PIN: quién la creó, cuándo se
-- envió/procesó, y el detalle de cada pago (cuenta, monto, remitente, fecha, decisión). A diferencia de
-- zelle_verification_state() (que solo trae las activas/enviadas de los últimos 7 días, sin el detalle por
-- pago), esta trae todo el rango de días que se pida, cualquiera sea su estatus, con los pagos incluidos.

CREATE OR REPLACE FUNCTION public.get_zelle_verification_history(p_days int DEFAULT 90)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE v_owner uuid := public._zelle_staff();
BEGIN
  RETURN COALESCE((
    SELECT jsonb_agg(jsonb_build_object(
      'id', v.id, 'created_at', v.created_at,
      'created_by_name', (SELECT r.display_name FROM role_ctx r WHERE r.account_id = v.created_by LIMIT 1),
      'expires_at', v.expires_at, 'submitted_at', v.submitted_at, 'processed_at', v.processed_at,
      'processed_by_name', (SELECT r.display_name FROM role_ctx r WHERE r.account_id = v.processed_by LIMIT 1),
      'revoked_at', v.revoked_at,
      'status', CASE WHEN v.processed_at IS NOT NULL THEN 'procesada' WHEN v.revoked_at IS NOT NULL THEN 'revocada'
                     WHEN v.submitted_at IS NOT NULL THEN 'enviada' WHEN v.expires_at < now() THEN 'vencida' ELSE 'activa' END,
      'total', (SELECT count(*) FROM zelle_verification_items i WHERE i.verification_id = v.id),
      'verificados', (SELECT count(*) FROM zelle_verification_items i WHERE i.verification_id = v.id AND i.decision = 'verificado'),
      'no_encontrados', (SELECT count(*) FROM zelle_verification_items i WHERE i.verification_id = v.id AND i.decision = 'no_encontrado'),
      'items', COALESCE((
        SELECT jsonb_agg(jsonb_build_object(
          'pago_id', p.id, 'account', COALESCE(pa.label, 'Zelle'),
          'date', COALESCE(p.proof_date::text, p.created_at::date::text),
          'amount', p.amount, 'currency', p.currency, 'sender', p.sender_name, 'reference', p.reference,
          'decision', it.decision, 'decided_at', it.decided_at, 'pago_status', p.status)
          ORDER BY COALESCE(pa.label, ''), p.id)
        FROM zelle_verification_items it JOIN cobranza_pagos p ON p.id = it.pago_id
        LEFT JOIN payment_accounts pa ON pa.id = p.account_id
       WHERE it.verification_id = v.id), '[]'::jsonb))
      ORDER BY v.id DESC)
    FROM zelle_verifications v
   WHERE v.user_id = v_owner AND v.created_at > now() - make_interval(days => GREATEST(1, LEAST(COALESCE(p_days, 90), 365)))
  ), '[]'::jsonb);
END $$;
REVOKE ALL ON FUNCTION public.get_zelle_verification_history(int) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_zelle_verification_history(int) TO authenticated;
