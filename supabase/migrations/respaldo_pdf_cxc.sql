
-- PDF de cuentas por cobrar dentro del respaldo (opcional) y, si se quiere, también como adjunto aparte.
ALTER TABLE public.backup_settings ADD COLUMN IF NOT EXISTS include_cxc_pdf boolean NOT NULL DEFAULT true;
ALTER TABLE public.backup_settings ADD COLUMN IF NOT EXISTS pdf_separate boolean NOT NULL DEFAULT false;

DROP FUNCTION IF EXISTS public.get_backup_settings();
DROP FUNCTION IF EXISTS public.set_backup_settings(boolean, integer[], integer[], text, text[], text, boolean, boolean);

CREATE OR REPLACE FUNCTION public.get_backup_settings()
RETURNS TABLE(enabled boolean, hours integer[], days integer[], tz text, recipients text[], has_password boolean, keep_copy boolean,
              include_cxc_pdf boolean, pdf_separate boolean,
              last_sent_at timestamptz, last_status text, last_detail text, last_bytes integer)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE o uuid := backup_owner();
BEGIN
  IF o IS NULL THEN RETURN; END IF;
  RETURN QUERY SELECT s.enabled, s.hours, s.days, s.tz, s.recipients, (s.zip_password IS NOT NULL AND s.zip_password <> ''), s.keep_copy,
                      s.include_cxc_pdf, s.pdf_separate, s.last_sent_at, s.last_status, s.last_detail, s.last_bytes
                 FROM backup_settings s WHERE s.user_id = o;
  IF NOT FOUND THEN
    RETURN QUERY SELECT false, ARRAY[2], ARRAY[1,2,3,4,5,6,7], 'America/Caracas'::text, '{}'::text[], false, true, true, false,
                        NULL::timestamptz, NULL::text, NULL::text, NULL::integer;
  END IF;
END $function$;

CREATE OR REPLACE FUNCTION public.set_backup_settings(p_enabled boolean, p_hours integer[], p_days integer[], p_tz text, p_recipients text[],
                                                      p_password text DEFAULT NULL, p_clear_password boolean DEFAULT false, p_keep_copy boolean DEFAULT true,
                                                      p_include_cxc_pdf boolean DEFAULT true, p_pdf_separate boolean DEFAULT false)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE o uuid := backup_owner(); r text; h integer; d integer; clean text[] := '{}'; hs integer[] := '{}'; ds integer[] := '{}';
BEGIN
  IF o IS NULL THEN RAISE EXCEPTION 'Solo el administrador puede configurar el respaldo'; END IF;
  FOREACH h IN ARRAY COALESCE(p_hours, '{}') LOOP
    IF h < 0 OR h > 23 THEN RAISE EXCEPTION 'Las horas deben ser de 0 a 23'; END IF;
    IF NOT (h = ANY(hs)) THEN hs := hs || h; END IF;
  END LOOP;
  IF COALESCE(array_length(hs, 1), 0) = 0 THEN RAISE EXCEPTION 'Elige al menos una hora de envío'; END IF;
  IF array_length(hs, 1) > 6 THEN RAISE EXCEPTION 'Máximo 6 envíos al día'; END IF;
  FOREACH d IN ARRAY COALESCE(p_days, '{}') LOOP
    IF d < 1 OR d > 7 THEN RAISE EXCEPTION 'Los días deben ser de 1 (lunes) a 7 (domingo)'; END IF;
    IF NOT (d = ANY(ds)) THEN ds := ds || d; END IF;
  END LOOP;
  IF COALESCE(array_length(ds, 1), 0) = 0 THEN RAISE EXCEPTION 'Elige al menos un día de la semana'; END IF;
  BEGIN PERFORM now() AT TIME ZONE p_tz; EXCEPTION WHEN OTHERS THEN RAISE EXCEPTION 'Zona horaria no válida'; END;
  FOREACH r IN ARRAY COALESCE(p_recipients, '{}') LOOP
    r := lower(btrim(r));
    IF r = '' THEN CONTINUE; END IF;
    IF r !~ '^[^\s@<>"]+@[^\s@<>"]+\.[^\s@<>"]{2,}$' THEN RAISE EXCEPTION 'Correo no válido: %', r; END IF;
    IF NOT (r = ANY(clean)) THEN clean := clean || r; END IF;
  END LOOP;
  IF array_length(clean, 1) > 10 THEN RAISE EXCEPTION 'Máximo 10 correos'; END IF;
  IF p_enabled AND COALESCE(array_length(clean, 1), 0) = 0 THEN RAISE EXCEPTION 'Agrega al menos un correo para activar el respaldo'; END IF;
  IF p_password IS NOT NULL AND btrim(p_password) <> '' AND length(p_password) < 8 THEN RAISE EXCEPTION 'La contraseña del archivo debe tener al menos 8 caracteres'; END IF;
  INSERT INTO backup_settings (user_id, enabled, hour, hours, days, tz, recipients, zip_password, keep_copy, include_cxc_pdf, pdf_separate, updated_at)
  VALUES (o, p_enabled, (SELECT min(x) FROM unnest(hs) x), (SELECT array_agg(x ORDER BY x) FROM unnest(hs) x), (SELECT array_agg(x ORDER BY x) FROM unnest(ds) x),
          p_tz, clean, NULLIF(btrim(COALESCE(p_password, '')), ''), COALESCE(p_keep_copy, true), COALESCE(p_include_cxc_pdf, true), COALESCE(p_pdf_separate, false), now())
  ON CONFLICT (user_id) DO UPDATE SET enabled = EXCLUDED.enabled, hour = EXCLUDED.hour, hours = EXCLUDED.hours, days = EXCLUDED.days, tz = EXCLUDED.tz,
    recipients = EXCLUDED.recipients, keep_copy = EXCLUDED.keep_copy, include_cxc_pdf = EXCLUDED.include_cxc_pdf, pdf_separate = EXCLUDED.pdf_separate, updated_at = now(),
    zip_password = CASE WHEN p_clear_password THEN NULL WHEN NULLIF(btrim(COALESCE(p_password, '')), '') IS NOT NULL THEN EXCLUDED.zip_password ELSE backup_settings.zip_password END;
END $function$;

-- Datos para el PDF de cuentas por cobrar: cada factura con sus abonos y, de cada abono, el pago que lo originó (método, referencia, quién envía, cuenta).
-- También los pagos ya registrados que todavía no se acreditan (por confirmar o en tránsito). Solo la usa la función del servidor.
CREATE OR REPLACE FUNCTION public.backup_cxc_report(p_owner uuid)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
  SELECT jsonb_build_object(
    'empresa', (SELECT us.company_name FROM user_settings us WHERE us.user_id = p_owner),
    'cuentas', COALESCE((
      SELECT jsonb_agg(f.j ORDER BY f.client_name, f.due_date, f.id) FROM (
        SELECT x.id, x.client_name, x.due_date, jsonb_build_object(
          'id', x.id, 'pedido', x.sale_number, 'cliente_id', x.client_id, 'cliente', x.client_name, 'rif', x.client_rif,
          'telefono', k.phone, 'telefono2', k.phone2, 'limite_credito', k.credit_limit, 'vendedor', s.name,
          'total', x.total_amount, 'abonado', x.paid_amount, 'dias_credito', x.credit_days, 'emision', x.issue_date, 'vence', x.due_date, 'estado', x.status,
          'abonos', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('fecha', a.payment_date, 'monto', a.amount, 'nota', a.notes,
              'pago', (SELECT jsonb_build_object('metodo', COALESCE(pm.label, p.method), 'referencia', p.reference, 'envia', p.sender_name, 'cuenta', pa.label,
                                                 'estado', p.status, 'fecha_comprobante', p.proof_date, 'moneda', p.currency, 'monto_pago', p.amount)
                         FROM cobranza_pago_aplicaciones ap JOIN cobranza_pagos p ON p.id = ap.pago_id
                         LEFT JOIN payment_methods pm ON pm.id = p.method_id LEFT JOIN payment_accounts pa ON pa.id = p.account_id
                        WHERE ap.abono_id = a.id LIMIT 1)) ORDER BY a.payment_date, a.id)
              FROM cpc_abonos a WHERE a.cuenta_id = x.id), '[]'::jsonb),
          'pendientes', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('fecha', p.created_at, 'monto_usd', ap.amount_usd, 'metodo', COALESCE(pm.label, p.method), 'referencia', p.reference,
                                                'envia', p.sender_name, 'cuenta', pa.label, 'estado', p.status) ORDER BY p.created_at)
              FROM cobranza_pago_aplicaciones ap JOIN cobranza_pagos p ON p.id = ap.pago_id
              LEFT JOIN payment_methods pm ON pm.id = p.method_id LEFT JOIN payment_accounts pa ON pa.id = p.account_id
             WHERE ap.cuenta_id = x.id AND p.status IN ('por_confirmar', 'en_transito')), '[]'::jsonb)
        ) AS j
        FROM cuentas_por_cobrar x LEFT JOIN clients k ON k.id = x.client_id LEFT JOIN sellers s ON s.id = x.seller_id
        WHERE x.user_id = p_owner) f), '[]'::jsonb))
$function$;
REVOKE EXECUTE ON FUNCTION public.backup_cxc_report(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.backup_cxc_report(uuid) TO service_role;
