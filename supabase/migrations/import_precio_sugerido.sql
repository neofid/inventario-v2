-- Precio sugerido = nuevo costo ÷ (1 − % de ganancia): el % de ganancia sobre el precio es configurable por importación (30 % por defecto) y entra en las versiones.
ALTER TABLE public.imports ADD COLUMN IF NOT EXISTS pct_ganancia numeric NOT NULL DEFAULT 30;
DROP FUNCTION IF EXISTS public.save_import_analysis(bigint, numeric, numeric, numeric, text, text);
-- guarda los parámetros actuales y deja una versión (punto de restauración); la primera vez también guarda los valores iniciales
CREATE OR REPLACE FUNCTION public.save_import_analysis(p_id bigint, p_pdv numeric, p_pct2 numeric, p_pct3 numeric, p_reparto text, p_note text DEFAULT NULL, p_ganancia numeric DEFAULT 30)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE ctx record; im record;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.display_name INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF NOT (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['compras']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;
  SELECT * INTO im FROM imports WHERE id = p_id AND user_id = ctx.target_user_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Importación no encontrada'; END IF;
  IF im.status NOT IN ('facturada', 'en_transito', 'recibida') THEN RAISE EXCEPTION 'El análisis está disponible desde que la importación está facturada'; END IF;
  IF p_pdv IS NULL OR p_pdv < 0.05 OR p_pdv > 1.5 THEN RAISE EXCEPTION 'El factor PDV debe estar entre 0,05 y 1,50'; END IF;
  IF p_pct2 IS NULL OR p_pct2 < 0 OR p_pct2 > 60 OR p_pct3 IS NULL OR p_pct3 < 0 OR p_pct3 > 60 THEN RAISE EXCEPTION 'Los descuentos deben estar entre 0 y 60 %%'; END IF;
  IF p_ganancia IS NULL OR p_ganancia < 1 OR p_ganancia > 80 THEN RAISE EXCEPTION 'La ganancia debe estar entre 1 y 80 %%'; END IF;
  IF p_reparto NOT IN ('igual', 'proporcional') THEN RAISE EXCEPTION 'Reparto no válido'; END IF;
  IF NOT EXISTS (SELECT 1 FROM import_price_versions WHERE import_id = p_id) THEN
    INSERT INTO import_price_versions (import_id, user_id, params, note, by_name)
    VALUES (p_id, ctx.target_user_id, jsonb_build_object('pdv_factor', im.pdv_factor, 'pct_mayor2', im.pct_mayor2, 'pct_gran', im.pct_gran, 'reparto', im.reparto, 'pct_ganancia', im.pct_ganancia), 'Valores iniciales', 'Sistema');
  END IF;
  UPDATE imports SET pdv_factor = p_pdv, pct_mayor2 = p_pct2, pct_gran = p_pct3, reparto = p_reparto, pct_ganancia = p_ganancia WHERE id = p_id;
  INSERT INTO import_price_versions (import_id, user_id, params, note, by_name)
  VALUES (p_id, ctx.target_user_id, jsonb_build_object('pdv_factor', p_pdv, 'pct_mayor2', p_pct2, 'pct_gran', p_pct3, 'reparto', p_reparto, 'pct_ganancia', p_ganancia), NULLIF(btrim(COALESCE(p_note, '')), ''), COALESCE(ctx.display_name, 'Usuario'));
  INSERT INTO import_log (import_id, kind, detail, by_name) VALUES (p_id, 'analysis', jsonb_build_object('pdv_factor', p_pdv, 'pct_mayor2', p_pct2, 'pct_gran', p_pct3, 'reparto', p_reparto, 'pct_ganancia', p_ganancia), COALESCE(ctx.display_name, 'Usuario'));
END $$;

-- vuelve a los parámetros de una versión anterior (y deja constancia como una versión nueva)
CREATE OR REPLACE FUNCTION public.restore_import_analysis(p_id bigint, p_version_id bigint)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE ctx record; im record; v record;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.display_name INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF NOT (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['compras']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;
  SELECT * INTO im FROM imports WHERE id = p_id AND user_id = ctx.target_user_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Importación no encontrada'; END IF;
  SELECT * INTO v FROM import_price_versions WHERE id = p_version_id AND import_id = p_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Esa versión no existe'; END IF;
  UPDATE imports SET pdv_factor = (v.params->>'pdv_factor')::numeric, pct_mayor2 = (v.params->>'pct_mayor2')::numeric, pct_gran = (v.params->>'pct_gran')::numeric, reparto = v.params->>'reparto', pct_ganancia = COALESCE((v.params->>'pct_ganancia')::numeric, 30) WHERE id = p_id;
  INSERT INTO import_price_versions (import_id, user_id, params, note, by_name)
  VALUES (p_id, ctx.target_user_id, v.params, 'Restaurada desde la versión #' || v.id || ' (' || to_char(v.created_at AT TIME ZONE 'America/Caracas', 'DD/MM/YYYY HH24:MI') || ')', COALESCE(ctx.display_name, 'Usuario'));
  INSERT INTO import_log (import_id, kind, detail, by_name) VALUES (p_id, 'analysis', jsonb_build_object('restored_from', v.id) || v.params, COALESCE(ctx.display_name, 'Usuario'));
END $$;

REVOKE ALL ON FUNCTION public.save_import_analysis(bigint, numeric, numeric, numeric, text, text, numeric), public.restore_import_analysis(bigint, bigint) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.save_import_analysis(bigint, numeric, numeric, numeric, text, text, numeric), public.restore_import_analysis(bigint, bigint) TO authenticated;
