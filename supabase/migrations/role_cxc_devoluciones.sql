-- El vendedor (y Oficina/admin) ve las devoluciones y notas de crédito de una factura desde Cuentas por cobrar.
-- Mismo control de acceso que get_role_cxc_items: un vendedor solo ve sus facturas o las de sus clientes.
CREATE OR REPLACE FUNCTION public.get_role_cxc_devoluciones(p_cuenta_id bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; cu record;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.seller_id INTO ctx
  FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('vendedor', 'oficina', 'admin') THEN RETURN '[]'::jsonb; END IF;
  SELECT x.* INTO cu FROM cuentas_por_cobrar x
  WHERE x.id = p_cuenta_id AND x.user_id = ctx.target_user_id
    AND (ctx.role <> 'vendedor'
         OR x.seller_id = ctx.seller_id
         OR x.client_id IN (SELECT c.id FROM clients c WHERE c.user_id = ctx.target_user_id AND c.seller_id = ctx.seller_id));
  IF NOT FOUND OR cu.sale_number IS NULL THEN RETURN '[]'::jsonb; END IF;
  RETURN COALESCE((
    SELECT jsonb_agg(jsonb_build_object(
      'numero', d.devolucion_number,
      'fecha', d.created_at,
      'total', d.total_amount,
      'notas', d.notes,
      'nc_number', nc.nc_number,
      'nc_aplicado', nc.applied_amount,
      'nc_credito', nc.credit_amount,
      'items', (SELECT COALESCE(jsonb_agg(jsonb_build_object('name', i.product_name, 'qty', i.quantity, 'price', i.unit_price, 'subtotal', i.subtotal) ORDER BY i.id), '[]'::jsonb)
                FROM devolucion_items i WHERE i.devolucion_id = d.id)
    ) ORDER BY d.created_at)
    FROM devoluciones d
    LEFT JOIN notas_credito nc ON nc.devolucion_id = d.id
    WHERE d.user_id = cu.user_id AND d.sale_number = cu.sale_number
  ), '[]'::jsonb);
END; $function$;

GRANT EXECUTE ON FUNCTION public.get_role_cxc_devoluciones(bigint) TO authenticated;
