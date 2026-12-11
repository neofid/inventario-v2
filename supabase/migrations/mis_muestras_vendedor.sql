-- Permite que el propio vendedor consulte "Mis Muestras" (lo que tiene en su mostrario) con la misma
-- función que ya usa Oficina para ver todos; si quien llama es vendedor, solo ve su propio lote.
CREATE OR REPLACE FUNCTION public.get_mostrario_por_vendedor() RETURNS TABLE(
  seller_id bigint, seller_name text, product_id bigint, sku text, name text, units_per_box integer, quantity integer, delivered_at timestamp with time zone
)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.seller_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('oficina', 'admin', 'vendedor') THEN RAISE EXCEPTION 'No autorizado'; END IF;
  RETURN QUERY
  SELECT m.seller_id, s.name, p.id::bigint, p.sku, p.name, COALESCE(p.units_per_box, 1), m.quantity,
    (SELECT max(sm.created_at) FROM stock_movements sm
      WHERE sm.product_id = p.id AND sm.user_id = ctx.target_user_id AND sm.seller_id = m.seller_id
        AND sm.warehouse = 'mostrario' AND sm.quantity_change > 0)
  FROM mostrario_stock m
  JOIN products p ON p.id = m.product_id AND p.user_id = ctx.target_user_id
  JOIN sellers s ON s.id = m.seller_id AND s.user_id = ctx.target_user_id
  WHERE m.seller_id IS NOT NULL AND m.quantity > 0
    AND (ctx.role <> 'vendedor' OR m.seller_id = ctx.seller_id)
  ORDER BY s.name, p.sku;
END $$;

GRANT EXECUTE ON FUNCTION public.get_mostrario_por_vendedor() TO authenticated;
