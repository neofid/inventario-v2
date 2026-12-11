-- Análisis de costos de una importación: parámetros por importación (factor PDV, descuentos de mayor 2 y gran mayor, método de reparto de gastos)
-- con historial de versiones («puntos de restauración») para poder cambiarlos y volver atrás.
--  · PDV = precio de venta mínimo sugerido = nuevo costo ÷ pdv_factor (por ejemplo, factor 0,70). Se pone a mano y se puede ajustar (tasas cambiarias).
ALTER TABLE public.imports ADD COLUMN IF NOT EXISTS pdv_factor numeric NOT NULL DEFAULT 0.70;
ALTER TABLE public.imports ADD COLUMN IF NOT EXISTS pct_mayor2 numeric NOT NULL DEFAULT 0;
ALTER TABLE public.imports ADD COLUMN IF NOT EXISTS pct_gran numeric NOT NULL DEFAULT 5;
ALTER TABLE public.imports ADD COLUMN IF NOT EXISTS reparto text NOT NULL DEFAULT 'igual';

CREATE TABLE IF NOT EXISTS public.import_price_versions (
  id bigserial PRIMARY KEY,
  import_id bigint NOT NULL REFERENCES public.imports(id) ON DELETE CASCADE,
  user_id uuid NOT NULL,
  params jsonb NOT NULL,
  note text,
  by_name text,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS import_price_versions_import_idx ON public.import_price_versions (import_id, id DESC);
ALTER TABLE public.import_price_versions ENABLE ROW LEVEL SECURITY;

-- guarda los parámetros actuales y deja una versión (punto de restauración); la primera vez también guarda los valores iniciales
CREATE OR REPLACE FUNCTION public.save_import_analysis(p_id bigint, p_pdv numeric, p_pct2 numeric, p_pct3 numeric, p_reparto text, p_note text DEFAULT NULL)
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
  IF p_reparto NOT IN ('igual', 'proporcional') THEN RAISE EXCEPTION 'Reparto no válido'; END IF;
  IF NOT EXISTS (SELECT 1 FROM import_price_versions WHERE import_id = p_id) THEN
    INSERT INTO import_price_versions (import_id, user_id, params, note, by_name)
    VALUES (p_id, ctx.target_user_id, jsonb_build_object('pdv_factor', im.pdv_factor, 'pct_mayor2', im.pct_mayor2, 'pct_gran', im.pct_gran, 'reparto', im.reparto), 'Valores iniciales', 'Sistema');
  END IF;
  UPDATE imports SET pdv_factor = p_pdv, pct_mayor2 = p_pct2, pct_gran = p_pct3, reparto = p_reparto WHERE id = p_id;
  INSERT INTO import_price_versions (import_id, user_id, params, note, by_name)
  VALUES (p_id, ctx.target_user_id, jsonb_build_object('pdv_factor', p_pdv, 'pct_mayor2', p_pct2, 'pct_gran', p_pct3, 'reparto', p_reparto), NULLIF(btrim(COALESCE(p_note, '')), ''), COALESCE(ctx.display_name, 'Usuario'));
  INSERT INTO import_log (import_id, kind, detail, by_name) VALUES (p_id, 'analysis', jsonb_build_object('pdv_factor', p_pdv, 'pct_mayor2', p_pct2, 'pct_gran', p_pct3, 'reparto', p_reparto), COALESCE(ctx.display_name, 'Usuario'));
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
  UPDATE imports SET pdv_factor = (v.params->>'pdv_factor')::numeric, pct_mayor2 = (v.params->>'pct_mayor2')::numeric, pct_gran = (v.params->>'pct_gran')::numeric, reparto = v.params->>'reparto' WHERE id = p_id;
  INSERT INTO import_price_versions (import_id, user_id, params, note, by_name)
  VALUES (p_id, ctx.target_user_id, v.params, 'Restaurada desde la versión #' || v.id || ' (' || to_char(v.created_at AT TIME ZONE 'America/Caracas', 'DD/MM/YYYY HH24:MI') || ')', COALESCE(ctx.display_name, 'Usuario'));
  INSERT INTO import_log (import_id, kind, detail, by_name) VALUES (p_id, 'analysis', jsonb_build_object('restored_from', v.id) || v.params, COALESCE(ctx.display_name, 'Usuario'));
END $$;

REVOKE ALL ON FUNCTION public.save_import_analysis(bigint, numeric, numeric, numeric, text, text), public.restore_import_analysis(bigint, bigint) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.save_import_analysis(bigint, numeric, numeric, numeric, text, text), public.restore_import_analysis(bigint, bigint) TO authenticated;

CREATE OR REPLACE FUNCTION public.get_import(p_id bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
       DECLARE ctx record; im record;
       BEGIN
         SELECT ra.role, ra.target_user_id, ra.display_name INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
         IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
         IF NOT (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['compras']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;
         SELECT * INTO im FROM imports WHERE id = p_id AND user_id = ctx.target_user_id;
         IF NOT FOUND THEN RETURN NULL; END IF;
         RETURN jsonb_build_object(
           'import', to_jsonb(im) - 'user_id',
           'items', COALESCE((SELECT jsonb_agg(to_jsonb(t) || jsonb_build_object('marca', pr.marca, 'price', pr.price, 'units_per_box', pr.units_per_box, 'average_cost', pr.average_cost) ORDER BY t.id) FROM import_items t LEFT JOIN products pr ON pr.id = t.product_id WHERE t.import_id = p_id), '[]'::jsonb),
           'expenses', COALESCE((SELECT jsonb_agg(to_jsonb(e) || jsonb_build_object('paid', (SELECT COALESCE(sum(amount_usd), 0) FROM import_payments WHERE expense_id = e.id AND NOT voided), 'paid_native', (SELECT COALESCE(sum(exp_amount), 0) FROM import_payments WHERE expense_id = e.id AND NOT voided), 'usd_value', import_expense_usd(e.id)) ORDER BY e.id)
                                   FROM import_expenses e WHERE e.import_id = p_id), '[]'::jsonb),
           'payments', COALESCE((SELECT jsonb_agg(to_jsonb(pp) || jsonb_build_object('expense_name', ex.type_name) ORDER BY pp.id DESC)
                                   FROM import_payments pp LEFT JOIN import_expenses ex ON ex.id = pp.expense_id WHERE pp.import_id = p_id), '[]'::jsonb),
           'credit_available', import_credit_available(p_id),
           'credit_sources', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', s.id, 'invoice_number', s.invoice_number, 'available', import_credit_available(s.id)) ORDER BY s.id)
                                         FROM imports s WHERE s.user_id = ctx.target_user_id AND s.supplier_id = im.supplier_id AND s.id <> p_id AND s.status <> 'cancelada' AND import_credit_available(s.id) > 0.004), '[]'::jsonb),
           'analysis_versions', COALESCE((SELECT jsonb_agg(to_jsonb(v) - 'user_id' ORDER BY v.id DESC) FROM (SELECT * FROM import_price_versions WHERE import_id = p_id ORDER BY id DESC LIMIT 40) v), '[]'::jsonb),
           'log', COALESCE((SELECT jsonb_agg(to_jsonb(l) ORDER BY l.id) FROM import_log l WHERE l.import_id = p_id), '[]'::jsonb));
       END; $function$
;
