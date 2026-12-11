-- Tasa en pesos colombianos (COP por 1 USD) con la que se pagó la factura de una importación. Sirve para ver todo en COP
-- y para comparar con la tasa de la importación anterior (diferencial cambiario).
ALTER TABLE public.imports ADD COLUMN IF NOT EXISTS cop_rate numeric;

CREATE OR REPLACE FUNCTION public.set_import_cop_rate(p_id bigint, p_rate numeric)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE ctx record; im record;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.display_name INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF NOT (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['compras']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;
  SELECT * INTO im FROM imports WHERE id = p_id AND user_id = ctx.target_user_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Importación no encontrada'; END IF;
  IF p_rate IS NOT NULL AND (p_rate < 100 OR p_rate > 100000) THEN RAISE EXCEPTION 'La tasa debe estar entre 100 y 100.000 pesos por dólar'; END IF;
  UPDATE imports SET cop_rate = p_rate WHERE id = p_id;
  INSERT INTO import_log (import_id, kind, detail, by_name) VALUES (p_id, 'cop_rate', jsonb_build_object('old', im.cop_rate, 'new', p_rate), COALESCE(ctx.display_name, 'Usuario'));
END $$;
REVOKE ALL ON FUNCTION public.set_import_cop_rate(bigint, numeric) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_import_cop_rate(bigint, numeric) TO authenticated;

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
           'prev_cop', (SELECT jsonb_build_object('id', p.id, 'invoice_number', p.invoice_number, 'supplier_name', p.supplier_name, 'rate', p.cop_rate, 'created_at', p.created_at)
                          FROM imports p WHERE p.user_id = ctx.target_user_id AND p.id < im.id AND p.cop_rate IS NOT NULL AND p.status <> 'cancelada' ORDER BY p.id DESC LIMIT 1),
           'log', COALESCE((SELECT jsonb_agg(to_jsonb(l) ORDER BY l.id) FROM import_log l WHERE l.import_id = p_id), '[]'::jsonb));
       END; $function$;
