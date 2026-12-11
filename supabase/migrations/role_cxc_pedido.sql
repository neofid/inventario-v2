-- Dada una factura (cuenta por cobrar), devuelve el id del pedido del que salió, para abrir el documento del pedido.
-- Mismo control de acceso que get_role_cxc_items. NULL si la factura no viene de un pedido (p. ej. cargada del otro sistema).
CREATE OR REPLACE FUNCTION public.get_role_cxc_pedido(p_cuenta_id bigint)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; cu record; v_id bigint;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.seller_id INTO ctx
  FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('vendedor', 'oficina', 'admin') THEN RETURN NULL; END IF;
  SELECT x.* INTO cu FROM cuentas_por_cobrar x
  WHERE x.id = p_cuenta_id AND x.user_id = ctx.target_user_id
    AND (ctx.role <> 'vendedor'
         OR x.seller_id = ctx.seller_id
         OR x.client_id IN (SELECT c.id FROM clients c WHERE c.user_id = ctx.target_user_id AND c.seller_id = ctx.seller_id));
  IF NOT FOUND OR cu.sale_number IS NULL THEN RETURN NULL; END IF;
  SELECT p.id INTO v_id FROM pedidos p WHERE p.user_id = cu.user_id AND p.sale_number = cu.sale_number ORDER BY p.id DESC LIMIT 1;
  RETURN v_id;
END; $function$;

GRANT EXECUTE ON FUNCTION public.get_role_cxc_pedido(bigint) TO authenticated;
