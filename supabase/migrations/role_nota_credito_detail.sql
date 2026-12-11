-- Detalle completo de una nota de credito (con los items de su devolucion), para que el
-- vendedor (o quien vea Cuentas por cobrar) pueda verla/imprimirla sin necesitar el modulo
-- "devoluciones" -- esa tabla y "notas_credito" estan protegidas por RLS para ese modulo.
CREATE OR REPLACE FUNCTION public.get_role_nota_credito_detail(p_nc_id bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; nc record; cu record;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.seller_id INTO ctx
  FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('vendedor', 'oficina', 'admin') THEN RETURN NULL; END IF;

  SELECT * INTO nc FROM notas_credito x WHERE x.id = p_nc_id AND x.user_id = ctx.target_user_id;
  IF NOT FOUND THEN RETURN NULL; END IF;

  SELECT * INTO cu FROM cuentas_por_cobrar x WHERE x.id = nc.cuenta_id;
  IF ctx.role = 'vendedor' AND NOT (cu.id IS NOT NULL AND (cu.seller_id = ctx.seller_id
       OR cu.client_id IN (SELECT c.id FROM clients c WHERE c.user_id = ctx.target_user_id AND c.seller_id = ctx.seller_id))) THEN
    RETURN NULL;
  END IF;

  RETURN jsonb_build_object(
    'id', nc.id, 'nc_number', nc.nc_number, 'devolucion_id', nc.devolucion_id,
    'client_name', nc.client_name, 'client_rif', nc.client_rif, 'sale_number', nc.sale_number,
    'total_amount', nc.total_amount, 'applied_amount', nc.applied_amount, 'credit_amount', nc.credit_amount,
    'notes', nc.notes, 'created_at', nc.created_at, 'created_by_name', nc.created_by_name, 'approved_by_name', nc.approved_by_name,
    'devolucion_number', (SELECT d.devolucion_number FROM devoluciones d WHERE d.id = nc.devolucion_id),
    'items', (SELECT COALESCE(jsonb_agg(jsonb_build_object('sku', NULL, 'name', i.product_name, 'qty', i.quantity, 'price', i.unit_price, 'sub', i.subtotal) ORDER BY i.id), '[]'::jsonb)
              FROM devolucion_items i WHERE i.devolucion_id = nc.devolucion_id)
  );
END $function$;
