CREATE TABLE IF NOT EXISTS notas_credito (
  id bigserial PRIMARY KEY,
  user_id uuid NOT NULL,
  nc_number int NOT NULL,
  devolucion_id bigint NOT NULL REFERENCES devoluciones(id),
  sale_purchase_id text,
  sale_number int,
  client_id bigint,
  client_name text,
  client_rif text,
  total_amount numeric NOT NULL,
  applied_amount numeric NOT NULL DEFAULT 0,
  credit_amount numeric NOT NULL DEFAULT 0,
  cuenta_id bigint,
  notes text,
  created_by uuid,
  created_by_name text,
  approved_by uuid,
  approved_by_name text,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (user_id, nc_number),
  UNIQUE (devolucion_id)
);
ALTER TABLE notas_credito ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS nc_select_own ON notas_credito;
DROP POLICY IF EXISTS nc_select_delegated ON notas_credito;
CREATE POLICY nc_select_own ON notas_credito FOR SELECT USING (auth.uid() = user_id);
CREATE POLICY nc_select_delegated ON notas_credito FOR SELECT USING (can_access_owner(user_id, ARRAY['devoluciones'::text]));

-- núcleo (sin comprobar sesión: lo llama la función pública, que sí la comprueba)
CREATE OR REPLACE FUNCTION public._emit_nc_core(p_owner uuid, p_dev bigint, p_by uuid, p_by_name text, p_appr uuid, p_appr_name text) RETURNS bigint
 LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $f$
DECLARE dv record; cu record; n int; amount numeric; applied numeric := 0; credit numeric := 0; v_client bigint; v_id bigint; label text;
BEGIN
  SELECT * INTO dv FROM devoluciones WHERE id = p_dev AND user_id = p_owner FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Devolución no encontrada'; END IF;
  IF EXISTS (SELECT 1 FROM notas_credito WHERE devolucion_id = p_dev) THEN RAISE EXCEPTION 'Esa devolución ya tiene nota de crédito'; END IF;
  amount := round(dv.total_amount, 2);
  IF amount <= 0 THEN RAISE EXCEPTION 'La devolución no tiene monto'; END IF;
  PERFORM pg_advisory_xact_lock(hashtext('nc:' || p_owner::text));
  SELECT COALESCE(max(nc_number), 0) + 1 INTO n FROM notas_credito WHERE user_id = p_owner;
  label := 'NC-' || lpad(n::text, 4, '0');
  SELECT * INTO cu FROM cuentas_por_cobrar x
   WHERE x.user_id = p_owner AND (x.purchase_id = dv.sale_purchase_id OR (dv.sale_purchase_id IS NULL AND dv.sale_number IS NOT NULL AND x.sale_number = dv.sale_number))
   ORDER BY x.id LIMIT 1 FOR UPDATE;
  v_client := COALESCE(dv.client_id, cu.client_id);
  IF cu.id IS NOT NULL THEN
    applied := least(amount, greatest(cu.total_amount - cu.paid_amount, 0));
    IF applied > 0.004 THEN PERFORM apply_cpc_abono(cu.id, applied, 'Nota de crédito ' || label || ' (devolución N° ' || lpad(COALESCE(dv.devolucion_number, 0)::text, 4, '0') || ')'); ELSE applied := 0; END IF;
  END IF;
  credit := round(amount - applied, 2);
  IF credit > 0.004 THEN
    IF v_client IS NULL THEN RAISE EXCEPTION 'No se puede dejar saldo a favor: la devolución no tiene un cliente registrado'; END IF;
    INSERT INTO client_credits (user_id, client_id, amount_usd, kind, pago_id, cuenta_id, note)
    VALUES (p_owner, v_client, credit, 'exceso', NULL, cu.id, 'Nota de crédito ' || label);
  END IF;
  INSERT INTO notas_credito (user_id, nc_number, devolucion_id, sale_purchase_id, sale_number, client_id, client_name, client_rif, total_amount, applied_amount, credit_amount, cuenta_id, notes, created_by, created_by_name, approved_by, approved_by_name)
  VALUES (p_owner, n, p_dev, dv.sale_purchase_id, dv.sale_number, v_client, dv.client_name, dv.client_rif, amount, applied, credit, cu.id, dv.notes, p_by, p_by_name, p_appr, p_appr_name)
  RETURNING id INTO v_id;
  RETURN v_id;
END $f$;

CREATE OR REPLACE FUNCTION public.emit_nota_credito(p_devolucion_id bigint, p_approver uuid DEFAULT NULL, p_approver_name text DEFAULT NULL) RETURNS bigint
 LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $f$
DECLARE v_owner uuid; v_name text;
BEGIN
  SELECT user_id INTO v_owner FROM devoluciones WHERE id = p_devolucion_id;
  IF v_owner IS NULL THEN RAISE EXCEPTION 'Devolución no encontrada'; END IF;
  -- mismas personas que pueden registrar devoluciones
  IF NOT (auth.uid() = v_owner OR can_access_owner(v_owner, ARRAY['devoluciones'::text])) THEN RAISE EXCEPTION 'No autorizado'; END IF;
  SELECT COALESCE((SELECT display_name FROM role_ctx WHERE account_id = auth.uid() AND active LIMIT 1), 'Administrador') INTO v_name;
  RETURN _emit_nc_core(v_owner, p_devolucion_id, auth.uid(), v_name, p_approver, p_approver_name);
END $f$;
GRANT EXECUTE ON FUNCTION public.emit_nota_credito(bigint, uuid, text) TO authenticated;
REVOKE EXECUTE ON FUNCTION public._emit_nc_core(uuid, bigint, uuid, text, uuid, text) FROM PUBLIC, anon, authenticated
