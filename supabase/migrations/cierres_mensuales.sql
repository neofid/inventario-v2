CREATE TABLE IF NOT EXISTS cierres_mensuales (
  id bigserial PRIMARY KEY,
  user_id uuid NOT NULL,
  label text NOT NULL,
  cut_date date NOT NULL,
  totals jsonb NOT NULL DEFAULT '{}'::jsonb,
  data jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE cierres_mensuales ENABLE ROW LEVEL SECURITY;
CREATE OR REPLACE FUNCTION public.save_cierre(p_label text, p_cut_date date, p_totals jsonb, p_data jsonb) RETURNS bigint
 LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $f$
DECLARE ctx record; v_id bigint;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role <> 'admin' THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF btrim(COALESCE(p_label, '')) = '' THEN RAISE EXCEPTION 'Escribe un nombre para el cierre (por ejemplo: Octubre 2026)'; END IF;
  INSERT INTO cierres_mensuales (user_id, label, cut_date, totals, data, created_by)
  VALUES (ctx.target_user_id, btrim(p_label), p_cut_date, COALESCE(p_totals, '{}'::jsonb), COALESCE(p_data, '{}'::jsonb), auth.uid()) RETURNING id INTO v_id;
  RETURN v_id;
END $f$;
CREATE OR REPLACE FUNCTION public.get_cierres() RETURNS TABLE(id bigint, label text, cut_date date, totals jsonb, created_at timestamptz, created_by_name text)
 LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $f$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role <> 'admin' THEN RETURN; END IF;
  RETURN QUERY SELECT c.id, c.label, c.cut_date, c.totals, c.created_at,
    (SELECT r.display_name FROM role_ctx r WHERE r.account_id = c.created_by LIMIT 1)
  FROM cierres_mensuales c WHERE c.user_id = ctx.target_user_id ORDER BY c.cut_date DESC, c.id DESC;
END $f$;
CREATE OR REPLACE FUNCTION public.get_cierre_data(p_id bigint) RETURNS jsonb
 LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $f$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role <> 'admin' THEN RETURN NULL; END IF;
  RETURN (SELECT jsonb_build_object('label', c.label, 'cut_date', c.cut_date, 'totals', c.totals, 'data', c.data) FROM cierres_mensuales c WHERE c.id = p_id AND c.user_id = ctx.target_user_id);
END $f$;
GRANT EXECUTE ON FUNCTION public.save_cierre(text, date, jsonb, jsonb), public.get_cierres(), public.get_cierre_data(bigint) TO authenticated
