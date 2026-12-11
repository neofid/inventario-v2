-- Un producto solo se puede eliminar si nunca tuvo movimientos (existencias, pedidos, devoluciones, importaciones, ajustes, presupuestos).
CREATE OR REPLACE FUNCTION public.product_ids_with_movements() RETURNS SETOF bigint LANGUAGE sql STABLE AS $$
  SELECT product_id::bigint FROM stock_movements WHERE product_id IS NOT NULL
  UNION SELECT product_id::bigint FROM pedido_items WHERE product_id IS NOT NULL
  UNION SELECT product_id::bigint FROM devolucion_items WHERE product_id IS NOT NULL
  UNION SELECT product_id::bigint FROM import_items WHERE product_id IS NOT NULL
  UNION SELECT product_id::bigint FROM inventory_adjustment_lines WHERE product_id IS NOT NULL
  UNION SELECT product_id::bigint FROM presupuesto_items WHERE product_id IS NOT NULL
$$;
CREATE OR REPLACE FUNCTION public.product_has_movements(p_id bigint) RETURNS boolean LANGUAGE sql STABLE AS $$
  SELECT EXISTS (SELECT 1 FROM public.product_ids_with_movements() x WHERE x = p_id)
$$;
GRANT EXECUTE ON FUNCTION public.product_ids_with_movements() TO authenticated;
GRANT EXECUTE ON FUNCTION public.product_has_movements(bigint) TO authenticated;
