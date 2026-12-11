CREATE TABLE IF NOT EXISTS boot_events (
  id bigserial PRIMARY KEY,
  created_at timestamptz NOT NULL DEFAULT now(),
  user_hint uuid,
  kind text NOT NULL,
  info jsonb NOT NULL DEFAULT '{}'::jsonb
);
ALTER TABLE boot_events ENABLE ROW LEVEL SECURITY;
CREATE OR REPLACE FUNCTION public.log_boot_event(p_user uuid, p_kind text, p_info jsonb) RETURNS void
 LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $f$
BEGIN
  -- registro de arranque de la app: se puede llamar sin sesión (justo cuando la app no logró abrir y la sesión pudo vencer)
  IF p_kind NOT IN ('lento_abrio', 'lento_15s', 'no_abrio_30s') THEN RETURN; END IF;
  IF length(COALESCE(p_info::text, '')) > 1500 THEN RETURN; END IF;
  IF (SELECT count(*) FROM boot_events WHERE created_at > now() - interval '1 minute') > 200 THEN RETURN; END IF;
  INSERT INTO boot_events (user_hint, kind, info) VALUES (p_user, p_kind, COALESCE(p_info, '{}'::jsonb));
END $f$;
GRANT EXECUTE ON FUNCTION public.log_boot_event(uuid, text, jsonb) TO anon, authenticated
