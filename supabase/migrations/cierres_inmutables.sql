ALTER TABLE cierres_mensuales ADD COLUMN IF NOT EXISTS period_year int;
ALTER TABLE cierres_mensuales ADD COLUMN IF NOT EXISTS period_month int;
CREATE OR REPLACE FUNCTION public.cierres_inmutables() RETURNS trigger LANGUAGE plpgsql AS $f$
BEGIN
  RAISE EXCEPTION 'Un cierre guardado no se modifica ni se borra';
END $f$;
DROP TRIGGER IF EXISTS cierres_inmutables_trg ON cierres_mensuales;
CREATE TRIGGER cierres_inmutables_trg BEFORE UPDATE OR DELETE ON cierres_mensuales FOR EACH ROW EXECUTE FUNCTION cierres_inmutables();
DROP FUNCTION IF EXISTS public.save_cierre(text, date, jsonb, jsonb);
CREATE OR REPLACE FUNCTION public.save_cierre(p_label text, p_cut_date date, p_totals jsonb, p_data jsonb, p_year int DEFAULT NULL, p_month int DEFAULT NULL) RETURNS bigint
 LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $f$
DECLARE ctx record; v_id bigint;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role <> 'admin' THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF btrim(COALESCE(p_label, '')) = '' THEN RAISE EXCEPTION 'Escribe un nombre para el cierre (por ejemplo: Octubre 2026)'; END IF;
  IF p_year IS NOT NULL AND EXISTS (SELECT 1 FROM cierres_mensuales c WHERE c.user_id = ctx.target_user_id AND c.period_year = p_year AND c.period_month = p_month) THEN
    RAISE EXCEPTION 'Ese mes ya tiene un cierre guardado y no se puede repetir';
  END IF;
  INSERT INTO cierres_mensuales (user_id, label, cut_date, totals, data, created_by, period_year, period_month)
  VALUES (ctx.target_user_id, btrim(p_label), p_cut_date, COALESCE(p_totals, '{}'::jsonb), COALESCE(p_data, '{}'::jsonb), auth.uid(), p_year, p_month) RETURNING id INTO v_id;
  RETURN v_id;
END $f$;
DROP FUNCTION IF EXISTS public.get_cierres();
CREATE OR REPLACE FUNCTION public.get_cierres() RETURNS TABLE(id bigint, label text, cut_date date, totals jsonb, created_at timestamptz, created_by_name text, period_year int, period_month int)
 LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $f$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role <> 'admin' THEN RETURN; END IF;
  RETURN QUERY SELECT c.id, c.label, c.cut_date, c.totals, c.created_at,
    (SELECT r.display_name FROM role_ctx r WHERE r.account_id = c.created_by LIMIT 1), c.period_year, c.period_month
  FROM cierres_mensuales c WHERE c.user_id = ctx.target_user_id ORDER BY c.cut_date DESC, c.id DESC;
END $f$;
GRANT EXECUTE ON FUNCTION public.save_cierre(text, date, jsonb, jsonb, int, int), public.get_cierres() TO authenticated;;
CREATE OR REPLACE FUNCTION public.acct_set_period(p_year integer, p_month integer, p_closed boolean)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE u uuid := acct_ctx();
BEGIN
  IF NOT p_closed AND EXISTS (SELECT 1 FROM cierres_mensuales c WHERE c.user_id = u AND c.period_year = p_year AND c.period_month = p_month) THEN
    RAISE EXCEPTION 'Este mes tiene un cierre guardado: un mes cerrado no se reabre';
  END IF;
  INSERT INTO acct_periods (user_id, year, month, closed, closed_at) VALUES (u, p_year, p_month, p_closed, CASE WHEN p_closed THEN now() END)
  ON CONFLICT (user_id, year, month) DO UPDATE SET closed = EXCLUDED.closed, closed_at = EXCLUDED.closed_at;
END $function$
