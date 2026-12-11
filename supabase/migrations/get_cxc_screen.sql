-- Cuentas por cobrar en UNA sola llamada: las cuentas visibles (propias o delegadas) con sus abonos, el nombre del vendedor
-- y las ventas que tienen detalle. Antes la pantalla hacía 3 o 4 consultas seguidas (cada una cuesta ~0,4 s de red).
CREATE OR REPLACE FUNCTION public.get_cxc_screen()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE v_uid uuid := auth.uid(); res jsonb;
BEGIN
  IF v_uid IS NULL THEN RETURN jsonb_build_object('cuentas', '[]'::jsonb, 'with_detail', '[]'::jsonb); END IF;
  WITH owners AS (
    SELECT o FROM (SELECT DISTINCT user_id AS o FROM cuentas_por_cobrar) t
     WHERE o = v_uid OR can_access_owner(o, ARRAY['cxc', 'ventas', 'reportes']::text[])
  ), vis AS (
    SELECT c.* FROM cuentas_por_cobrar c WHERE c.user_id IN (SELECT o FROM owners)
  )
  SELECT jsonb_build_object(
    'cuentas', COALESCE((
      SELECT jsonb_agg(to_jsonb(v) || jsonb_build_object(
               'cpc_abonos', COALESCE((SELECT jsonb_agg(to_jsonb(a)) FROM cpc_abonos a WHERE a.cuenta_id = v.id), '[]'::jsonb),
               'sellers', (SELECT jsonb_build_object('name', COALESCE(s.name,
                              (SELECT s2.name FROM stock_movements sm JOIN sellers s2 ON s2.id = sm.seller_id
                                WHERE sm.purchase_id = v.purchase_id AND sm.type = 'Salida' LIMIT 1)))
                            FROM (SELECT 1) x LEFT JOIN sellers s ON s.id = v.seller_id))
             ORDER BY v.due_date ASC) FROM vis v), '[]'::jsonb),
    'with_detail', COALESCE((
      SELECT jsonb_agg(DISTINCT sm.purchase_id) FROM stock_movements sm
       WHERE sm.purchase_id IN (SELECT purchase_id FROM vis WHERE purchase_id IS NOT NULL)), '[]'::jsonb)
  ) INTO res;
  RETURN res;
END $$;
REVOKE ALL ON FUNCTION public.get_cxc_screen() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_cxc_screen() TO authenticated;
