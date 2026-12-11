-- Costo unitario con que llegó cada producto en la factura anterior (de ese proveedor, si se da): sirve para mostrar el «precio anterior»
-- en el detalle de la importación y para no dejar escribir un costo menor al anterior.
CREATE OR REPLACE FUNCTION public.get_import_prev_costs(p_supplier_id bigint DEFAULT NULL, p_before bigint DEFAULT NULL)
 RETURNS TABLE(product_id bigint, unit_cost numeric, import_id bigint, invoice_number text)
 LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF NOT (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['compras']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;
  RETURN QUERY
  SELECT DISTINCT ON (ii.product_id) ii.product_id::bigint, ii.unit_cost, i.id, i.invoice_number
  FROM import_items ii JOIN imports i ON i.id = ii.import_id
  WHERE i.user_id = ctx.target_user_id AND i.status IN ('facturada', 'en_transito', 'recibida')
    AND (p_supplier_id IS NULL OR i.supplier_id = p_supplier_id) AND (p_before IS NULL OR i.id < p_before)
    AND ii.product_id IS NOT NULL
  ORDER BY ii.product_id, i.id DESC;
END $$;
REVOKE ALL ON FUNCTION public.get_import_prev_costs(bigint, bigint) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_import_prev_costs(bigint, bigint) TO authenticated;
