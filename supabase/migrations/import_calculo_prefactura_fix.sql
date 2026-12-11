-- Regresión: al agregar el ajuste de precio mayor 1 y los precios manuales (import_precio_sugerido.sql),
-- se volvió a copiar por error la restricción de estatus en save_import_analysis (el cálculo de costos
-- es un trabajo temporal que cambia mientras la factura sigue en "prefactura", antes de cargarla al
-- inventario) -- se quita de nuevo, igual que ya se había hecho en import_calculo_cualquier_estatus.sql.
--
-- Además, get_import_prev_costs (el que decide si un producto "no tiene factura anterior") nunca
-- contaba las facturas anteriores que también siguen en "prefactura": si el producto ya llegó antes
-- pero esa factura previa no se marcó "facturada", salía el asterisco de "sin factura anterior" aunque
-- sí la tenía. Se amplía para contar cualquier estatus salvo cancelada.

CREATE OR REPLACE FUNCTION public.save_import_analysis(p_id bigint, p_pdv numeric, p_pct2 numeric, p_pct3 numeric, p_reparto text, p_note text DEFAULT NULL::text, p_ganancia numeric DEFAULT 30, p_p1adj numeric DEFAULT 0, p_overrides jsonb DEFAULT '{}'::jsonb) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE ctx record; im record;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.display_name INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF NOT (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['compras']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;
  SELECT * INTO im FROM imports WHERE id = p_id AND user_id = ctx.target_user_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Importación no encontrada'; END IF;
  IF im.status = 'cancelada' THEN RAISE EXCEPTION 'Esta importación está cancelada'; END IF;
  IF p_pdv IS NULL OR p_pdv < 0.05 OR p_pdv > 1.5 THEN RAISE EXCEPTION 'El factor PDV debe estar entre 0,05 y 1,50'; END IF;
  IF p_pct2 IS NULL OR p_pct2 < 0 OR p_pct2 > 60 OR p_pct3 IS NULL OR p_pct3 < 0 OR p_pct3 > 60 THEN RAISE EXCEPTION 'Los descuentos deben estar entre 0 y 60 %%'; END IF;
  IF p_ganancia IS NULL OR p_ganancia < 1 OR p_ganancia > 80 THEN RAISE EXCEPTION 'La ganancia debe estar entre 1 y 80 %%'; END IF;
  IF p_p1adj IS NULL OR p_p1adj < -90 OR p_p1adj > 500 THEN RAISE EXCEPTION 'El ajuste del precio mayor 1 debe estar entre -90 y 500 %%'; END IF;
  IF p_reparto NOT IN ('igual', 'proporcional') THEN RAISE EXCEPTION 'Reparto no válido'; END IF;
  p_overrides := COALESCE(p_overrides, '{}'::jsonb);
  IF NOT EXISTS (SELECT 1 FROM import_price_versions WHERE import_id = p_id) THEN
    INSERT INTO import_price_versions (import_id, user_id, params, note, by_name)
    VALUES (p_id, ctx.target_user_id, jsonb_build_object('pdv_factor', im.pdv_factor, 'pct_mayor2', im.pct_mayor2, 'pct_gran', im.pct_gran, 'reparto', im.reparto, 'pct_ganancia', im.pct_ganancia, 'pct_p1_adj', im.pct_p1_adj, 'price_overrides', im.price_overrides), 'Valores iniciales', 'Sistema');
  END IF;
  UPDATE imports SET pdv_factor = p_pdv, pct_mayor2 = p_pct2, pct_gran = p_pct3, reparto = p_reparto, pct_ganancia = p_ganancia, pct_p1_adj = p_p1adj, price_overrides = p_overrides WHERE id = p_id;
  INSERT INTO import_price_versions (import_id, user_id, params, note, by_name)
  VALUES (p_id, ctx.target_user_id, jsonb_build_object('pdv_factor', p_pdv, 'pct_mayor2', p_pct2, 'pct_gran', p_pct3, 'reparto', p_reparto, 'pct_ganancia', p_ganancia, 'pct_p1_adj', p_p1adj, 'price_overrides', p_overrides), NULLIF(btrim(COALESCE(p_note, '')), ''), COALESCE(ctx.display_name, 'Usuario'));
  INSERT INTO import_log (import_id, kind, detail, by_name) VALUES (p_id, 'analysis', jsonb_build_object('pdv_factor', p_pdv, 'pct_mayor2', p_pct2, 'pct_gran', p_pct3, 'reparto', p_reparto, 'pct_ganancia', p_ganancia, 'pct_p1_adj', p_p1adj, 'overrides', (SELECT count(*) FROM jsonb_object_keys(p_overrides))), COALESCE(ctx.display_name, 'Usuario'));
END $$;

CREATE OR REPLACE FUNCTION public.get_import_prev_costs(p_supplier_id bigint DEFAULT NULL::bigint, p_before bigint DEFAULT NULL::bigint) RETURNS TABLE(product_id bigint, unit_cost numeric, import_id bigint, invoice_number text)
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF NOT (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['compras']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;
  RETURN QUERY
  SELECT DISTINCT ON (ii.product_id) ii.product_id::bigint, ii.unit_cost, i.id, i.invoice_number
  FROM import_items ii JOIN imports i ON i.id = ii.import_id
  WHERE i.user_id = ctx.target_user_id AND i.status <> 'cancelada'
    AND (p_supplier_id IS NULL OR i.supplier_id = p_supplier_id) AND (p_before IS NULL OR i.id < p_before)
    AND ii.product_id IS NOT NULL
  ORDER BY ii.product_id, i.id DESC;
END $$;
