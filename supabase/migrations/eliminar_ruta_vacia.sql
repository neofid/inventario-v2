-- Permite a Oficina eliminar una ruta creada que no tenga ningún pedido (ni activo ni retirado),
-- para que no quede estorbando en la lista. Si tiene algún pedido asociado, no se puede borrar.
CREATE OR REPLACE FUNCTION public.delete_role_ruta(p_ruta_id integer) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE ctx record; n int;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('oficina', 'admin') THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF NOT EXISTS (SELECT 1 FROM rutas WHERE id = p_ruta_id AND user_id = ctx.target_user_id) THEN RAISE EXCEPTION 'Ruta no encontrada'; END IF;
  SELECT count(*) INTO n FROM pedidos WHERE ruta_id = p_ruta_id;
  IF n > 0 THEN RAISE EXCEPTION 'Esta ruta tiene % pedido(s): no se puede eliminar', n; END IF;
  DELETE FROM rutas WHERE id = p_ruta_id AND user_id = ctx.target_user_id;
END $$;

GRANT EXECUTE ON FUNCTION public.delete_role_ruta(integer) TO authenticated;
