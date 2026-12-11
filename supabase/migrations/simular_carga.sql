-- Simulador de carga: pedidos sin ruta en cualquier etapa previa al despacho (solo lectura, con su peso).
CREATE OR REPLACE FUNCTION public.get_role_pedidos_para_simular()
 RETURNS TABLE(id integer, client_name text, client_rif text, seller_id bigint, seller_name text, status text, total numeric, notes text, created_at timestamp with time zone, item_count bigint, weight_kg numeric, missing_weight bigint, invoiced boolean, zone_id bigint, zone_name text)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('oficina', 'admin') THEN RETURN; END IF;
  RETURN QUERY
  SELECT p.id, p.client_name, p.client_rif, p.seller_id, s.name, p.status, p.total, p.notes, p.created_at,
         (SELECT count(*) FROM pedido_items pi WHERE pi.pedido_id = p.id),
         pedido_weight_kg(p.id),
         (SELECT count(*) FROM pedido_items pi LEFT JOIN products pr ON pr.id = pi.product_id
           WHERE pi.pedido_id = p.id AND COALESCE(pr.weight_kg, 0) = 0),
         (p.status = 'listo_despacho'), cz.zone_id, zz.name
  FROM pedidos p LEFT JOIN sellers s ON s.id = p.seller_id
  LEFT JOIN clients cz ON cz.id = p.client_id LEFT JOIN zones zz ON zz.id = cz.zone_id
  WHERE p.user_id = ctx.target_user_id AND p.status IN ('nuevo', 'aprobado', 'preparando', 'preparado', 'listo_despacho') AND p.ruta_id IS NULL
  ORDER BY p.created_at;
END; $function$;
GRANT EXECUTE ON FUNCTION public.get_role_pedidos_para_simular() TO authenticated;

-- Existencia: lo que piden los pedidos elegidos (los aún no facturados) contra lo que hay, por producto.
CREATE OR REPLACE FUNCTION public.simular_carga_stock(p_pedido_ids integer[])
 RETURNS TABLE(product_id bigint, sku text, name text, needed numeric, stock numeric, pedidos integer[])
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('oficina', 'admin') THEN RETURN; END IF;
  RETURN QUERY
  SELECT pr.id::bigint, pr.sku, pr.name, sum(pi.quantity)::numeric, COALESCE(pr.quantity, 0)::numeric, array_agg(DISTINCT p.id)
  FROM pedidos p JOIN pedido_items pi ON pi.pedido_id = p.id JOIN products pr ON pr.id = pi.product_id
  WHERE p.user_id = ctx.target_user_id AND p.id = ANY(p_pedido_ids) AND p.status <> 'listo_despacho'  -- los facturados ya descontaron su existencia
  GROUP BY pr.id, pr.sku, pr.name, pr.quantity
  ORDER BY pr.name;
END; $function$;
GRANT EXECUTE ON FUNCTION public.simular_carga_stock(integer[]) TO authenticated;
