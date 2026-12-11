-- get_inventario_en_transito() solo dejaba pasar a roles de Compras/Productos. El Cierre mensual (Contabilidad)
-- lo usa para armar "Inventario en tránsito", pero ese rol está etiquetado como 'cajachica', así que la función
-- devolvía vacío sin avisar. Se agrega 'cajachica' a los tags permitidos, sin tocar el resto de la lógica.
DROP FUNCTION IF EXISTS public.get_inventario_en_transito();
CREATE OR REPLACE FUNCTION public.get_inventario_en_transito()
 RETURNS TABLE(import_id bigint, status text, invoice_number text, supplier_name text, expected_date date, product_id bigint, sku text, product_name text,
               quantity integer, unit_cost numeric, landed_unit_cost numeric, units_per_box integer)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR NOT (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['compras', 'productos', 'cajachica']::text[])) THEN RETURN; END IF;
  RETURN QUERY
  WITH exp AS (
    SELECT e.import_id, sum(CASE WHEN e.currency = 'USD' THEN e.amount ELSE CASE WHEN COALESCE(e.rate, 0) > 0 THEN e.amount / e.rate ELSE 0 END END) AS usd
      FROM import_expenses e GROUP BY e.import_id
  ), inv AS (
    SELECT it.import_id, sum(it.quantity * it.unit_cost) AS total, sum(it.quantity) AS units
      FROM import_items it GROUP BY it.import_id
  )
  SELECT i.id, i.status, i.invoice_number, i.supplier_name, i.expected_date, it.product_id, COALESCE(it.sku, p.sku), COALESCE(p.name, it.product_name),
         it.quantity, it.unit_cost,
         it.unit_cost + CASE
           WHEN it.quantity <= 0 THEN 0
           WHEN i.reparto = 'proporcional' THEN (CASE WHEN COALESCE(inv.total, 0) > 0 THEN it.unit_cost * COALESCE(exp.usd, 0) / inv.total ELSE 0 END)
           ELSE (CASE WHEN COALESCE(inv.units, 0) > 0 THEN COALESCE(exp.usd, 0) / inv.units ELSE 0 END)
         END,
         GREATEST(COALESCE(p.units_per_box, 1), 1)
    FROM imports i
    JOIN import_items it ON it.import_id = i.id
    LEFT JOIN products p ON p.id = it.product_id
    LEFT JOIN exp ON exp.import_id = i.id
    LEFT JOIN inv ON inv.import_id = i.id
   WHERE i.user_id = ctx.target_user_id AND i.status IN ('prefactura', 'facturada', 'en_transito')
   ORDER BY i.id, it.id;
END $function$;
GRANT EXECUTE ON FUNCTION public.get_inventario_en_transito() TO authenticated;
