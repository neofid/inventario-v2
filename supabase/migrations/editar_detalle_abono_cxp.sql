-- Editar el detalle (la nota) de un abono de una cuenta por pagar. Solo cambia el texto: el monto, la fecha y los saldos no se tocan.
CREATE OR REPLACE FUNCTION public.edit_cpp_abono_note(p_abono bigint, p_notes text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; v_cuenta bigint;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF NOT (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['cxp', 'compras', 'cajachica']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;
  SELECT a.cuenta_id INTO v_cuenta FROM cpp_abonos a JOIN cuentas_por_pagar c ON c.id = a.cuenta_id
   WHERE a.id = p_abono AND c.user_id = ctx.target_user_id;
  IF v_cuenta IS NULL THEN RAISE EXCEPTION 'Abono no encontrado'; END IF;
  UPDATE cpp_abonos SET notes = NULLIF(btrim(COALESCE(p_notes, '')), '') WHERE id = p_abono;
END $function$;
GRANT EXECUTE ON FUNCTION public.edit_cpp_abono_note(bigint, text) TO authenticated;
