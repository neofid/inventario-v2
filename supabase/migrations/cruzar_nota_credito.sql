-- Cruzar una nota de crédito con la factura que afecta. El sistema anterior no las cruzaba: la nota (importada como una cuenta con monto negativo)
-- y la factura seguían apareciendo por separado. Solo administradores y Cobranza.
-- Se aplica el monto menor entre lo que queda de la nota y lo pendiente de la factura: la factura recibe un abono tipo 'devolucion' (no es dinero
-- cobrado) y la nota queda con el abono contrario (negativo), así los dos saldos se reducen igual y el total del cliente no cambia.

-- Facturas del mismo cliente que todavía tienen saldo, para elegir contra cuál se cruza la nota
CREATE OR REPLACE FUNCTION public.get_facturas_para_nc(p_nc bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; nc record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR NOT (ctx.role = 'admin' OR can_access_owner(ctx.target_user_id, ARRAY['cxc']::text[])) THEN RETURN '[]'::jsonb; END IF;
  SELECT * INTO nc FROM cuentas_por_cobrar WHERE id = p_nc AND user_id = ctx.target_user_id;
  IF nc.id IS NULL THEN RETURN '[]'::jsonb; END IF;
  RETURN COALESCE((SELECT jsonb_agg(jsonb_build_object('id', f.id, 'sale_number', f.sale_number, 'total', f.total_amount, 'pending', f.total_amount - f.paid_amount,
                           'issue_date', f.issue_date, 'due_date', f.due_date) ORDER BY f.issue_date, f.id)
                     FROM cuentas_por_cobrar f
                    WHERE f.user_id = nc.user_id AND f.client_id = nc.client_id AND f.id <> nc.id AND f.total_amount > 0 AND f.total_amount - f.paid_amount > 0.004), '[]'::jsonb);
END $function$;
GRANT EXECUTE ON FUNCTION public.get_facturas_para_nc(bigint) TO authenticated;

CREATE OR REPLACE FUNCTION public.cruzar_nota_credito(p_nc bigint, p_factura bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; nc record; f record; v_amt numeric; v_paid_f numeric; v_paid_nc numeric; v_who text;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.display_name INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR NOT (ctx.role = 'admin' OR can_access_owner(ctx.target_user_id, ARRAY['cxc']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;
  SELECT * INTO nc FROM cuentas_por_cobrar WHERE id = p_nc AND user_id = ctx.target_user_id FOR UPDATE;
  SELECT * INTO f FROM cuentas_por_cobrar WHERE id = p_factura AND user_id = ctx.target_user_id FOR UPDATE;
  IF nc.id IS NULL OR f.id IS NULL THEN RAISE EXCEPTION 'Cuenta no encontrada'; END IF;
  IF nc.total_amount >= 0 OR (nc.total_amount - nc.paid_amount) >= -0.004 THEN RAISE EXCEPTION 'Esa nota de crédito ya no tiene saldo por cruzar'; END IF;
  IF f.total_amount <= 0 OR (f.total_amount - f.paid_amount) <= 0.004 THEN RAISE EXCEPTION 'Esa factura no tiene saldo pendiente'; END IF;
  IF nc.client_id IS DISTINCT FROM f.client_id THEN RAISE EXCEPTION 'La nota de crédito y la factura deben ser del mismo cliente'; END IF;
  v_amt := round(LEAST(-(nc.total_amount - nc.paid_amount), f.total_amount - f.paid_amount), 4);
  v_who := COALESCE(ctx.display_name, 'Administrador');

  INSERT INTO cpc_abonos (cuenta_id, amount, payment_date, notes, kind)
  VALUES (f.id, v_amt, now(), format('Nota de crédito N° %s aplicada a esta factura (cruzada por %s)', COALESCE(nc.sale_number::text, nc.id::text), v_who), 'devolucion');
  INSERT INTO cpc_abonos (cuenta_id, amount, payment_date, notes, kind)
  VALUES (nc.id, -v_amt, now(), format('Aplicada a la factura %s (cruzada por %s)', COALESCE(f.sale_number::text, f.id::text), v_who), 'devolucion');

  SELECT COALESCE(sum(amount), 0) INTO v_paid_f FROM cpc_abonos WHERE cuenta_id = f.id;
  SELECT COALESCE(sum(amount), 0) INTO v_paid_nc FROM cpc_abonos WHERE cuenta_id = nc.id;
  UPDATE cuentas_por_cobrar SET paid_amount = v_paid_f,
         status = CASE WHEN v_paid_f >= total_amount THEN 'pagado' WHEN v_paid_f > 0 THEN 'parcial' ELSE 'pendiente' END WHERE id = f.id;
  UPDATE cuentas_por_cobrar SET paid_amount = v_paid_nc,
         status = CASE WHEN v_paid_nc <= total_amount THEN 'pagado' WHEN v_paid_nc < 0 THEN 'parcial' ELSE 'pendiente' END WHERE id = nc.id;
  RETURN jsonb_build_object('monto', v_amt, 'factura', f.sale_number, 'nota', nc.sale_number);
END $function$;
GRANT EXECUTE ON FUNCTION public.cruzar_nota_credito(bigint, bigint) TO authenticated;
