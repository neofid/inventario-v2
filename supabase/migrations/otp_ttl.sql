ALTER TABLE cambio_settings ADD COLUMN IF NOT EXISTS otp_ttl_minutes int NOT NULL DEFAULT 3;
ALTER TABLE cambio_settings DROP CONSTRAINT IF EXISTS cambio_settings_otp_ttl_check;
ALTER TABLE cambio_settings ADD CONSTRAINT cambio_settings_otp_ttl_check CHECK (otp_ttl_minutes BETWEEN 1 AND 30);
CREATE OR REPLACE FUNCTION public.admin_set_otp_ttl(p_minutes int) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $f$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role <> 'admin' THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF p_minutes IS NULL OR p_minutes < 1 OR p_minutes > 30 THEN RAISE EXCEPTION 'El tiempo debe estar entre 1 y 30 minutos'; END IF;
  INSERT INTO cambio_settings (target_user_id) VALUES (ctx.target_user_id) ON CONFLICT (target_user_id) DO NOTHING;
  UPDATE cambio_settings SET otp_ttl_minutes = p_minutes WHERE target_user_id = ctx.target_user_id;
END $f$;
GRANT EXECUTE ON FUNCTION public.admin_set_otp_ttl(int) TO authenticated;;
CREATE OR REPLACE FUNCTION public.admin_get_otp_config()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role <> 'admin' THEN RAISE EXCEPTION 'No autorizado'; END IF;
  RETURN jsonb_build_object(
    'cambio', jsonb_build_object('require', cambio_code_required(ctx.target_user_id),
       'approvers', COALESCE((SELECT jsonb_agg(a.account_id ORDER BY a.created_at) FROM cambio_approvers a WHERE a.target_user_id = ctx.target_user_id), '[]'::jsonb)),
    'void', jsonb_build_object('require', void_code_required(ctx.target_user_id),
       'approvers', COALESCE((SELECT jsonb_agg(a.account_id ORDER BY a.created_at) FROM otp_approvers a WHERE a.target_user_id = ctx.target_user_id AND a.criterion = 'void'), '[]'::jsonb)),
    'pedido_credito', jsonb_build_object('require', pedido_code_required(ctx.target_user_id),
       'approvers', COALESCE((SELECT jsonb_agg(a.account_id ORDER BY a.created_at) FROM otp_approvers a WHERE a.target_user_id = ctx.target_user_id AND a.criterion = 'pedido_credito'), '[]'::jsonb)),
    'devolucion', jsonb_build_object('require', devolucion_code_required(ctx.target_user_id),
       'approvers', COALESCE((SELECT jsonb_agg(a.account_id ORDER BY a.created_at) FROM otp_approvers a WHERE a.target_user_id = ctx.target_user_id AND a.criterion = 'devolucion'), '[]'::jsonb)),
    'precio', jsonb_build_object('require', precio_code_required(ctx.target_user_id),
       'approvers', COALESCE((SELECT jsonb_agg(a.account_id ORDER BY a.created_at) FROM otp_approvers a WHERE a.target_user_id = ctx.target_user_id AND a.criterion = 'precio'), '[]'::jsonb)),
    'ttl', COALESCE((SELECT s.otp_ttl_minutes FROM cambio_settings s WHERE s.target_user_id = ctx.target_user_id), 3),
    'push', COALESCE((SELECT s.otp_push FROM cambio_settings s WHERE s.target_user_id = ctx.target_user_id), false));
END $function$
