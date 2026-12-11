-- Usuarios SIN correo: entran con un nombre de usuario y contraseña. Por dentro el sistema de acceso exige un correo, así que se guarda uno
-- interno e inventado (usuario@usuario.diservenca.com) que NUNCA recibe mensajes. La app muestra y pide solo el nombre de usuario.

CREATE OR REPLACE FUNCTION public.admin_create_staff_username(
  p_username text, p_password text, p_role text, p_display_name text, p_seller_id integer DEFAULT NULL, p_modules text[] DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public', 'auth', 'extensions' AS $$
DECLARE u text := lower(btrim(COALESCE(p_username, '')));
BEGIN
  IF u !~ '^[a-z0-9][a-z0-9._-]{2,29}$' THEN
    RAISE EXCEPTION 'El usuario debe tener de 3 a 30 caracteres: letras, números, punto, guion o guion bajo (sin espacios ni @)';
  END IF;
  RETURN admin_create_staff(u || '@usuario.diservenca.com', p_password, p_role, p_display_name, p_seller_id, p_modules);
END $$;
REVOKE ALL ON FUNCTION public.admin_create_staff_username(text, text, text, text, integer, text[]) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_create_staff_username(text, text, text, text, integer, text[]) TO authenticated;

-- Los correos del sistema (comprobantes, órdenes) nunca se mandan a la dirección interna de un usuario sin correo.
DO $$
DECLARE f text; src text;
BEGIN
  FOREACH f IN ARRAY ARRAY['get_cobranza_email_targets', 'get_sale_email_targets'] LOOP
    SELECT pg_get_functiondef(p.oid) INTO src FROM pg_proc p WHERE p.proname = f AND p.pronamespace = 'public'::regnamespace;
    IF src LIKE '%SELECT u.email INTO v_seller_email%' THEN
      src := replace(src, 'SELECT u.email INTO v_seller_email',
                     'SELECT CASE WHEN u.email LIKE ''%@usuario.diservenca.com'' THEN NULL ELSE u.email END INTO v_seller_email');
      EXECUTE src;
    END IF;
  END LOOP;
END $$;
