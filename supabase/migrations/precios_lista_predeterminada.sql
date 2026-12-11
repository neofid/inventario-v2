ALTER TABLE cambio_settings ADD COLUMN IF NOT EXISTS default_price_list text NOT NULL DEFAULT 'mayor1';
CREATE OR REPLACE FUNCTION public.get_default_price_list() RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $f$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role <> 'admin' THEN RETURN 'mayor1'; END IF;
  RETURN COALESCE((SELECT default_price_list FROM cambio_settings WHERE target_user_id = ctx.target_user_id), 'mayor1');
END $f$;
CREATE OR REPLACE FUNCTION public.set_default_price_list(p_list text) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $f$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role <> 'admin' THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF p_list NOT IN ('mayor1','mayor2','gran','pdv') THEN RAISE EXCEPTION 'Lista no válida'; END IF;
  INSERT INTO cambio_settings (target_user_id) VALUES (ctx.target_user_id) ON CONFLICT (target_user_id) DO NOTHING;
  UPDATE cambio_settings SET default_price_list = p_list WHERE target_user_id = ctx.target_user_id;
END $f$;
GRANT EXECUTE ON FUNCTION public.get_default_price_list() TO authenticated;
GRANT EXECUTE ON FUNCTION public.set_default_price_list(text) TO authenticated;
