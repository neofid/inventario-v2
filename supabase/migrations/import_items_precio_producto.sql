-- El detalle de la importación trae también, por producto, el precio de venta actual, las unidades por caja y el costo promedio (para el análisis de costos).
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
           'items', COALESCE((SELECT jsonb_agg(to_jsonb(t) || jsonb_build_object('price', pr.price, 'units_per_box', pr.units_per_box, 'average_cost', pr.average_cost) ORDER BY t.id) FROM import_items t LEFT JOIN products pr ON pr.id = t.product_id WHERE t.import_id = p_id), '[]'::jsonb),
           'expenses', COALESCE((SELECT jsonb_agg(to_jsonb(e) || jsonb_build_object('paid', (SELECT COALESCE(sum(amount_usd), 0) FROM import_payments WHERE expense_id = e.id AND NOT voided), 'paid_native', (SELECT COALESCE(sum(exp_amount), 0) FROM import_payments WHERE expense_id = e.id AND NOT voided), 'usd_value', import_expense_usd(e.id)) ORDER BY e.id)
                                   FROM import_expenses e WHERE e.import_id = p_id), '[]'::jsonb),
           'payments', COALESCE((SELECT jsonb_agg(to_jsonb(pp) || jsonb_build_object('expense_name', ex.type_name) ORDER BY pp.id DESC)
                                   FROM import_payments pp LEFT JOIN import_expenses ex ON ex.id = pp.expense_id WHERE pp.import_id = p_id), '[]'::jsonb),
           'credit_available', import_credit_available(p_id),
           'credit_sources', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', s.id, 'invoice_number', s.invoice_number, 'available', import_credit_available(s.id)) ORDER BY s.id)
                                         FROM imports s WHERE s.user_id = ctx.target_user_id AND s.supplier_id = im.supplier_id AND s.id <> p_id AND s.status <> 'cancelada' AND import_credit_available(s.id) > 0.004), '[]'::jsonb),
           'log', COALESCE((SELECT jsonb_agg(to_jsonb(l) ORDER BY l.id) FROM import_log l WHERE l.import_id = p_id), '[]'::jsonb));
       END; $function$
;
