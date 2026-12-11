-- Permiso para cambiar las tasas de cambio (rol Cobranza).

-- Permiso "tasas": quien lo tenga en los módulos de su rol (o es administrador) puede cambiar las tasas de cambio.
CREATE OR REPLACE FUNCTION public.can_edit_rates()
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
  SELECT EXISTS (SELECT 1 FROM role_ctx c WHERE c.account_id = auth.uid() AND c.active AND c.role = 'admin')
      OR EXISTS (SELECT 1 FROM role_accounts r
                 LEFT JOIN role_templates t ON t.target_user_id = r.target_user_id AND t.role = r.role
                 WHERE r.account_id = auth.uid() AND r.active AND 'tasas' = ANY(COALESCE(r.modules, t.modules)))
$function$;

-- Tasa en pesos de la empresa (COP por dólar).
CREATE OR REPLACE FUNCTION public.set_cop_rate(p_rate numeric)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR NOT can_edit_rates() THEN RAISE EXCEPTION 'No tienes permiso para cambiar las tasas'; END IF;
  IF p_rate IS NULL OR p_rate <= 0 OR p_rate > 1000000 THEN RAISE EXCEPTION 'Escribe una tasa válida'; END IF;
  UPDATE user_settings SET cop_rate = p_rate WHERE user_id = ctx.target_user_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'No se encontró la configuración de la empresa'; END IF;
END $function$;


-- La tasa de Binance (modo variable / por franjas / fija) la cambia el administrador o quien tenga el permiso de tasas.
CREATE OR REPLACE FUNCTION public.set_ves_rate_settings(p_mode text, p_windows jsonb, p_tz text, p_fixed numeric)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; w jsonb; s time; e time; n int := 0;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR NOT can_edit_rates() THEN RAISE EXCEPTION 'No tienes permiso para cambiar las tasas'; END IF;
  IF p_mode NOT IN ('variable', 'franjas', 'fija') THEN RAISE EXCEPTION 'Modo no valido'; END IF;
  BEGIN PERFORM now() AT TIME ZONE p_tz; EXCEPTION WHEN OTHERS THEN RAISE EXCEPTION 'Zona horaria no valida'; END;
  IF p_mode = 'fija' AND (p_fixed IS NULL OR p_fixed <= 0) THEN RAISE EXCEPTION 'Escribe la tasa fija en Bs'; END IF;
  IF p_mode = 'franjas' THEN
    IF jsonb_typeof(p_windows) <> 'array' OR jsonb_array_length(p_windows) = 0 THEN RAISE EXCEPTION 'Agrega al menos una franja'; END IF;
    FOR w IN SELECT * FROM jsonb_array_elements(p_windows) LOOP
      s := (w->>'start')::time; e := (w->>'end')::time;
      IF s >= e THEN RAISE EXCEPTION 'En cada franja la hora de inicio debe ser menor que la de fin'; END IF;
      n := n + 1;
    END LOOP;
  END IF;
  INSERT INTO ves_rate_settings (user_id, mode, windows, tz, fixed_rate, updated_at)
  VALUES (ctx.target_user_id, p_mode, COALESCE(p_windows, '[]'::jsonb), p_tz, CASE WHEN p_mode = 'fija' THEN p_fixed END, now())
  ON CONFLICT (user_id) DO UPDATE SET mode = EXCLUDED.mode, windows = EXCLUDED.windows, tz = EXCLUDED.tz,
    fixed_rate = EXCLUDED.fixed_rate, updated_at = now();
END $function$;


-- Solo el rol Cobranza lo tiene por ahora (con respaldo de cómo estaba).
CREATE TABLE IF NOT EXISTS public.role_templates_bak_tasas AS SELECT *, now() AS saved_at FROM public.role_templates;
UPDATE public.role_templates SET modules = array_append(modules, 'tasas')
 WHERE label = 'Cobranza' AND custom AND NOT ('tasas' = ANY(modules));
