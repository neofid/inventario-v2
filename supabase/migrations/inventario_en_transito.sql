-- Inventario en tránsito: productos de las importaciones que todavía no llegan. «Pre-factura» = prefactura; «Confirmadas» = facturada y en tránsito.
-- Una fila por producto de cada importación (un mismo producto puede venir en varias facturas).
CREATE OR REPLACE FUNCTION public.get_inventario_en_transito()
 RETURNS TABLE(import_id bigint, status text, invoice_number text, supplier_name text, expected_date date, product_id bigint, sku text, product_name text,
               quantity integer, unit_cost numeric, units_per_box integer)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR NOT (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['compras', 'productos']::text[])) THEN RETURN; END IF;
  RETURN QUERY
  SELECT i.id, i.status, i.invoice_number, i.supplier_name, i.expected_date, it.product_id, COALESCE(it.sku, p.sku), COALESCE(p.name, it.product_name),
         it.quantity, it.unit_cost, GREATEST(COALESCE(p.units_per_box, 1), 1)
    FROM imports i
    JOIN import_items it ON it.import_id = i.id
    LEFT JOIN products p ON p.id = it.product_id
   WHERE i.user_id = ctx.target_user_id AND i.status IN ('prefactura', 'facturada', 'en_transito')
   ORDER BY i.id, it.id;
END $function$;
GRANT EXECUTE ON FUNCTION public.get_inventario_en_transito() TO authenticated;
