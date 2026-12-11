-- Notificaciones push en la web (Safari/iPhone instalado en pantalla de inicio, Chrome, escritorio) con Web Push estándar (claves VAPID).
-- Se envían los mismos avisos que a Android; cada navegador/dispositivo registrado es una suscripción.
CREATE TABLE IF NOT EXISTS public.web_push_subs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL,
  endpoint text NOT NULL UNIQUE,
  p256dh text NOT NULL,
  auth text NOT NULL,
  user_agent text,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE public.web_push_subs ENABLE ROW LEVEL SECURITY;
-- sin políticas: solo se usa mediante las funciones de abajo y las funciones del servidor

CREATE OR REPLACE FUNCTION public.save_web_push(p_endpoint text, p_p256dh text, p_auth text, p_ua text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
BEGIN
  IF auth.uid() IS NULL OR COALESCE(btrim(p_endpoint), '') = '' OR COALESCE(p_p256dh, '') = '' OR COALESCE(p_auth, '') = '' THEN RETURN; END IF;
  INSERT INTO web_push_subs (user_id, endpoint, p256dh, auth, user_agent) VALUES (auth.uid(), p_endpoint, p_p256dh, p_auth, left(p_ua, 300))
  ON CONFLICT (endpoint) DO UPDATE SET user_id = auth.uid(), p256dh = EXCLUDED.p256dh, auth = EXCLUDED.auth, user_agent = EXCLUDED.user_agent, updated_at = now();
END $$;

CREATE OR REPLACE FUNCTION public.delete_web_push(p_endpoint text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
BEGIN
  DELETE FROM web_push_subs WHERE endpoint = p_endpoint AND user_id = auth.uid();
END $$;

REVOKE ALL ON FUNCTION public.save_web_push(text, text, text, text), public.delete_web_push(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.save_web_push(text, text, text, text), public.delete_web_push(text) TO authenticated;
