-- Detalle completo de los abonos de una cuenta por pagar: de qué cuenta salió cada pago, el monto en su moneda y la tasa, quién lo registró y los comprobantes.
CREATE OR REPLACE FUNCTION public.get_cpp_abono_details(p_cuenta bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; v_out jsonb;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR NOT (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['cxp', 'compras', 'cajachica']::text[])) THEN RETURN '[]'::jsonb; END IF;
  IF NOT EXISTS (SELECT 1 FROM cuentas_por_pagar c WHERE c.id = p_cuenta AND c.user_id = ctx.target_user_id) THEN RETURN '[]'::jsonb; END IF;
  SELECT COALESCE(jsonb_agg(x ORDER BY (x->>'payment_date'), (x->>'id')::bigint), '[]'::jsonb) INTO v_out FROM (
    SELECT jsonb_build_object(
      'id', a.id, 'amount_usd', a.amount, 'payment_date', a.payment_date, 'notes', a.notes, 'kind', a.kind,
      'source', COALESCE(
                  NULLIF(ip.label, ''),
                  CASE WHEN bm.id IS NOT NULL THEN COALESCE(pmeth.label || ' · ' || pacc.label, bm.account) END,
                  CASE WHEN pc.id IS NOT NULL THEN 'Caja (efectivo)' END),
      'currency', COALESCE(ip.currency, bm.currency, pc.currency, 'USD'),
      'amount_native', COALESCE(ip.amount, bm.amount, pc.amount, a.amount),
      'rate', COALESCE(ip.rate, bm.rate, pc.exchange_rate),
      'by', COALESCE(NULLIF(ip.created_by_name, ''), (SELECT r.display_name FROM role_ctx r WHERE r.account_id = bm.created_by LIMIT 1), NULLIF(pc.delivered_by, '')),
      'reference', bm.reference,
      'receipts', COALESCE(to_jsonb(ip.receipts), to_jsonb(bm.receipts), '[]'::jsonb),
      'receipt_url', a.receipt_url,
      'expense', (SELECT e.type_name FROM import_expenses e WHERE e.id = ip.expense_id)
    ) AS x
    FROM cpp_abonos a
    LEFT JOIN import_payments ip ON ip.id = a.import_payment_id OR ip.abono_id = a.id
    LEFT JOIN bank_movements bm ON bm.id = a.bank_movement_id
    LEFT JOIN payment_accounts pacc ON pacc.id = bm.payment_account_id
    LEFT JOIN payment_methods pmeth ON pmeth.id = pacc.method_id
    LEFT JOIN petty_cash_movements pc ON pc.id = a.caja_movement_id
    WHERE a.cuenta_id = p_cuenta
  ) t;
  RETURN v_out;
END $function$;
GRANT EXECUTE ON FUNCTION public.get_cpp_abono_details(bigint) TO authenticated;
