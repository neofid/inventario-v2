-- Respaldo diario por correo: configuración, exportación y tarea programada.

-- Respaldo diario por correo (configurable por el administrador).
CREATE TABLE IF NOT EXISTS public.backup_settings (
  user_id uuid PRIMARY KEY,
  enabled boolean NOT NULL DEFAULT false,
  hour integer NOT NULL DEFAULT 2 CHECK (hour BETWEEN 0 AND 23),
  tz text NOT NULL DEFAULT 'America/Bogota',
  recipients text[] NOT NULL DEFAULT '{}',
  zip_password text,
  keep_copy boolean NOT NULL DEFAULT true,
  last_sent_at timestamptz,
  last_status text,
  last_detail text,
  last_bytes integer,
  updated_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE public.backup_settings ENABLE ROW LEVEL SECURITY;

-- dueño de la cuenta si quien llama es administrador (null si no lo es)
CREATE OR REPLACE FUNCTION public.backup_owner()
RETURNS uuid LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$ SELECT c.target_user_id FROM role_ctx c WHERE c.account_id = auth.uid() AND c.active AND c.role = 'admin' LIMIT 1 $function$;

CREATE OR REPLACE FUNCTION public.get_backup_settings()
RETURNS TABLE(enabled boolean, hour integer, tz text, recipients text[], has_password boolean, keep_copy boolean,
              last_sent_at timestamptz, last_status text, last_detail text, last_bytes integer)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE o uuid := backup_owner();
BEGIN
  IF o IS NULL THEN RETURN; END IF;
  RETURN QUERY SELECT s.enabled, s.hour, s.tz, s.recipients, (s.zip_password IS NOT NULL AND s.zip_password <> ''), s.keep_copy,
                      s.last_sent_at, s.last_status, s.last_detail, s.last_bytes
                 FROM backup_settings s WHERE s.user_id = o;
  IF NOT FOUND THEN
    RETURN QUERY SELECT false, 2, 'America/Bogota'::text, '{}'::text[], false, true, NULL::timestamptz, NULL::text, NULL::text, NULL::integer;
  END IF;
END $function$;

CREATE OR REPLACE FUNCTION public.set_backup_settings(p_enabled boolean, p_hour integer, p_tz text, p_recipients text[],
                                                      p_password text DEFAULT NULL, p_clear_password boolean DEFAULT false, p_keep_copy boolean DEFAULT true)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE o uuid := backup_owner(); r text; clean text[] := '{}';
BEGIN
  IF o IS NULL THEN RAISE EXCEPTION 'Solo el administrador puede configurar el respaldo'; END IF;
  IF p_hour IS NULL OR p_hour < 0 OR p_hour > 23 THEN RAISE EXCEPTION 'La hora debe ser de 0 a 23'; END IF;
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
  INSERT INTO backup_settings (user_id, enabled, hour, tz, recipients, zip_password, keep_copy, updated_at)
  VALUES (o, p_enabled, p_hour, p_tz, clean, NULLIF(btrim(COALESCE(p_password, '')), ''), COALESCE(p_keep_copy, true), now())
  ON CONFLICT (user_id) DO UPDATE SET enabled = EXCLUDED.enabled, hour = EXCLUDED.hour, tz = EXCLUDED.tz, recipients = EXCLUDED.recipients,
    keep_copy = EXCLUDED.keep_copy, updated_at = now(),
    zip_password = CASE WHEN p_clear_password THEN NULL WHEN NULLIF(btrim(COALESCE(p_password, '')), '') IS NOT NULL THEN EXCLUDED.zip_password ELSE backup_settings.zip_password END;
END $function$;

-- Exportación de todas las tablas (la usa solo la función del servidor). No incluye claves, códigos ni tokens de acceso.
CREATE OR REPLACE FUNCTION public.backup_export()
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE t text; v jsonb; res jsonb := '{}'::jsonb;
  excluded text[] := ARRAY['otp_codes', 'cambio_codes', 'fcm_tokens', 'bot_sessions', 'demo_links', 'binance_accounts', 'binance_pay_config',
                           'zelle_verifications', 'zelle_verification_items', 'driver_position_log', 'driver_positions', 'ruta_positions', 'client_errors'];
BEGIN
  FOR t IN SELECT table_name::text FROM information_schema.tables WHERE table_schema = 'public' AND table_type = 'BASE TABLE' AND table_name <> ALL(excluded) ORDER BY 1 LOOP
    EXECUTE format('SELECT COALESCE(jsonb_agg(to_jsonb(x)), ''[]''::jsonb) FROM public.%I x', t) INTO v;
    res := res || jsonb_build_object(t, v);
  END LOOP;
  SELECT COALESCE(jsonb_agg(jsonb_build_object('bucket', o.bucket_id, 'name', o.name, 'size', (o.metadata->>'size')::bigint, 'created_at', o.created_at)), '[]'::jsonb)
    INTO v FROM storage.objects o;
  RETURN res || jsonb_build_object('_archivos_en_almacenamiento', v);
END $function$;
REVOKE EXECUTE ON FUNCTION public.backup_export() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.backup_export() TO service_role;

-- Cada hora (al minuto 5) se despierta la función del servidor; ella decide si toca enviar el respaldo según la hora configurada.
CREATE OR REPLACE FUNCTION public.backup_tick()
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public', 'extensions'
AS $function$
BEGIN
  IF EXISTS (SELECT 1 FROM backup_settings WHERE enabled) THEN
    PERFORM net.http_post(
      url := 'https://buivmfbeycazvxwbiwuy.supabase.co/functions/v1/send-daily-backup',
      headers := jsonb_build_object('Content-Type', 'application/json', 'Authorization', 'Bearer ANON_KEY_AQUI'),
      body := '{"mode":"tick"}'::jsonb, timeout_milliseconds := 25000);
  END IF;
END $function$;

-- Copia privada de cada respaldo (solo la función del servidor la usa)
INSERT INTO storage.buckets (id, name, public) VALUES ('respaldos', 'respaldos', false) ON CONFLICT (id) DO NOTHING;
