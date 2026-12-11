-- Registro del teléfono para avisos push. Un teléfono (token) pertenece a la cuenta que tiene la sesión abierta: si antes estaba
-- registrado con otra cuenta (por ejemplo, el administrador y luego un usuario de almacén en el mismo teléfono), pasa a la nueva.
-- Antes la app hacía un upsert directo y la regla de seguridad bloqueaba ese cambio de dueño en silencio.
CREATE OR REPLACE FUNCTION public.save_fcm_token(p_token text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
BEGIN
  IF auth.uid() IS NULL OR COALESCE(btrim(p_token), '') = '' THEN RETURN; END IF;
  INSERT INTO fcm_tokens (user_id, token, updated_at) VALUES (auth.uid(), p_token, now())
  ON CONFLICT (token) DO UPDATE SET user_id = auth.uid(), updated_at = now();
END $$;
REVOKE ALL ON FUNCTION public.save_fcm_token(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.save_fcm_token(text) TO authenticated;

-- Errores del teléfono que no se ven en pantalla (por ejemplo, no poder obtener el token de avisos): quedan aquí para poder revisarlos.
CREATE TABLE IF NOT EXISTS public.client_errors (
  id bigserial PRIMARY KEY,
  user_id uuid,
  area text,
  message text,
  created_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE public.client_errors ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS client_errors_insert ON public.client_errors;
CREATE POLICY client_errors_insert ON public.client_errors FOR INSERT TO authenticated WITH CHECK (user_id = auth.uid());
