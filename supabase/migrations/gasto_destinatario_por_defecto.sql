-- A quién se paga cada tipo de gasto por defecto (el flete varía: se elige cada vez; Tesoro Nacional, SENIAT y otros entes casi no cambian).
ALTER TABLE import_expense_types ADD COLUMN IF NOT EXISTS default_supplier_id bigint REFERENCES suppliers(id) ON DELETE SET NULL;

CREATE OR REPLACE FUNCTION set_import_expense_type_payee(p_id integer, p_supplier bigint) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF NOT (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['compras']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF p_supplier IS NOT NULL AND NOT EXISTS (SELECT 1 FROM suppliers WHERE id = p_supplier AND user_id = ctx.target_user_id) THEN RAISE EXCEPTION 'Proveedor no encontrado'; END IF;
  UPDATE import_expense_types SET default_supplier_id = p_supplier WHERE id = p_id AND user_id = ctx.target_user_id;
END $$;
GRANT EXECUTE ON FUNCTION set_import_expense_type_payee(integer, bigint) TO authenticated;
