-- Respaldo por correo: varias horas al día y días de la semana elegibles; zona horaria por defecto Caracas.

-- El respaldo se puede enviar varias veces al día (lista de horas) y solo los días elegidos (1 = lunes ... 7 = domingo). Zona por defecto: Caracas.
ALTER TABLE public.backup_settings ADD COLUMN IF NOT EXISTS hours integer[] NOT NULL DEFAULT '{2}';
ALTER TABLE public.backup_settings ADD COLUMN IF NOT EXISTS days integer[] NOT NULL DEFAULT '{1,2,3,4,5,6,7}';
UPDATE public.backup_settings SET hours = ARRAY[hour] WHERE hours = '{2}' AND hour <> 2;
ALTER TABLE public.backup_settings ALTER COLUMN tz SET DEFAULT 'America/Caracas';
UPDATE public.backup_settings SET tz = 'America/Caracas' WHERE tz = 'America/Bogota' AND last_sent_at IS NULL;

DROP FUNCTION IF EXISTS public.get_backup_settings();
DROP FUNCTION IF EXISTS public.set_backup_settings(boolean, integer, text, text[], text, boolean, boolean);

CREATE OR REPLACE FUNCTION public.get_backup_settings()
RETURNS TABLE(enabled boolean, hours integer[], days integer[], tz text, recipients text[], has_password boolean, keep_copy boolean,
              last_sent_at timestamptz, last_status text, last_detail text, last_bytes integer)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE o uuid := backup_owner();
BEGIN
  IF o IS NULL THEN RETURN; END IF;
  RETURN QUERY SELECT s.enabled, s.hours, s.days, s.tz, s.recipients, (s.zip_password IS NOT NULL AND s.zip_password <> ''), s.keep_copy,
                      s.last_sent_at, s.last_status, s.last_detail, s.last_bytes
                 FROM backup_settings s WHERE s.user_id = o;
  IF NOT FOUND THEN
    RETURN QUERY SELECT false, ARRAY[2], ARRAY[1,2,3,4,5,6,7], 'America/Caracas'::text, '{}'::text[], false, true, NULL::timestamptz, NULL::text, NULL::text, NULL::integer;
  END IF;
END $function$;

CREATE OR REPLACE FUNCTION public.set_backup_settings(p_enabled boolean, p_hours integer[], p_days integer[], p_tz text, p_recipients text[],
                                                      p_password text DEFAULT NULL, p_clear_password boolean DEFAULT false, p_keep_copy boolean DEFAULT true)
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
  INSERT INTO backup_settings (user_id, enabled, hour, hours, days, tz, recipients, zip_password, keep_copy, updated_at)
  VALUES (o, p_enabled, (SELECT min(x) FROM unnest(hs) x), (SELECT array_agg(x ORDER BY x) FROM unnest(hs) x), (SELECT array_agg(x ORDER BY x) FROM unnest(ds) x),
          p_tz, clean, NULLIF(btrim(COALESCE(p_password, '')), ''), COALESCE(p_keep_copy, true), now())
  ON CONFLICT (user_id) DO UPDATE SET enabled = EXCLUDED.enabled, hour = EXCLUDED.hour, hours = EXCLUDED.hours, days = EXCLUDED.days, tz = EXCLUDED.tz,
    recipients = EXCLUDED.recipients, keep_copy = EXCLUDED.keep_copy, updated_at = now(),
    zip_password = CASE WHEN p_clear_password THEN NULL WHEN NULLIF(btrim(COALESCE(p_password, '')), '') IS NOT NULL THEN EXCLUDED.zip_password ELSE backup_settings.zip_password END;
END $function$;
