-- Importaciones: permite abonar a la factura por encima de lo que se debe. El excedente queda como saldo a
-- favor con ese proveedor (import_credit_available ya lo calculaba así: GREATEST(0, pagado - total) — solo
-- hacía falta dejar de bloquear el pago antes de llegar ahí). Los gastos de la importación (flete, aduana,
-- etc.) siguen sin poder pagarse de más: ahí no hay un "saldo a favor" por gasto, solo por factura/proveedor.

CREATE OR REPLACE FUNCTION public.pay_import(p_import bigint, p_expense bigint, p_account integer, p_currency text, p_amount numeric, p_rate numeric, p_date date, p_note text)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
       DECLARE ctx record; im record; ex record; v_key text; v_cur text[]; v_usd numeric; v_label text; v_pending numeric; v_concept text; v_bm bigint; v_pid bigint; v_ab bigint; v_total numeric; v_paid numeric; v_exp_amt numeric;
       BEGIN
         SELECT ra.role, ra.target_user_id, ra.display_name INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
         IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
         IF NOT (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['compras']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;
         SELECT * INTO im FROM imports WHERE id = p_import AND user_id = ctx.target_user_id FOR UPDATE;
         IF NOT FOUND THEN RAISE EXCEPTION 'Importación no encontrada'; END IF;
         IF im.status = 'cancelada' THEN RAISE EXCEPTION 'La importación está cancelada'; END IF;
         IF p_amount IS NULL OR p_amount <= 0 THEN RAISE EXCEPTION 'Escribe el monto'; END IF;
         SELECT COALESCE(pm.bank_key, CASE pm.base WHEN 'zelle' THEN 'zelle' WHEN 'binance_pay' THEN 'binance_pay' WHEN 'transferencia_ves' THEN 'bs' WHEN 'bancolombia' THEN 'bancolombia' ELSE 'otro' END), pm.currencies, pm.label || ' · ' || pa.label
           INTO v_key, v_cur, v_label
           FROM payment_accounts pa JOIN payment_methods pm ON pm.id = pa.method_id WHERE pa.id = p_account AND pa.user_id = ctx.target_user_id;
         IF v_key IS NULL THEN RAISE EXCEPTION 'Elige la cuenta de Bancos de donde sale el pago'; END IF;
         IF NOT (p_currency = ANY (v_cur)) THEN RAISE EXCEPTION 'Esa cuenta no maneja %', p_currency; END IF;
         IF p_currency <> 'USD' AND (p_rate IS NULL OR p_rate <= 0) THEN RAISE EXCEPTION 'Escribe la tasa de cambio'; END IF;
         v_usd := CASE WHEN p_currency = 'USD' THEN p_amount ELSE round(p_amount / p_rate, 2) END;
         IF cambio_available(ctx.target_user_id, 'bank', p_account, p_currency) < p_amount - 0.005 THEN
           RAISE EXCEPTION 'No hay suficiente disponible en esa cuenta: tienes %', cambio_available(ctx.target_user_id, 'bank', p_account, p_currency);
         END IF;
         IF p_expense IS NULL THEN
           SELECT COALESCE(sum(quantity * unit_cost), 0) INTO v_total FROM import_items WHERE import_id = p_import;
           SELECT COALESCE(sum(amount_usd), 0) INTO v_paid FROM import_payments WHERE import_id = p_import AND expense_id IS NULL AND NOT voided;
           v_pending := v_total - v_paid;
           v_concept := 'Importación N°' || p_import || ' · Factura' || COALESCE(' ' || im.invoice_number, '') || ' · ' || im.supplier_name;
         ELSE
           SELECT * INTO ex FROM import_expenses WHERE id = p_expense AND import_id = p_import;
           IF NOT FOUND THEN RAISE EXCEPTION 'Gasto no encontrado'; END IF;
           SELECT ex.amount - COALESCE(sum(exp_amount), 0) INTO v_pending FROM import_payments WHERE expense_id = p_expense AND NOT voided;
           v_exp_amt := CASE WHEN p_currency = ex.currency THEN p_amount WHEN ex.currency = 'USD' THEN v_usd ELSE round(v_usd * COALESCE(NULLIF(CASE WHEN p_currency = 'USD' THEN p_rate END, 0), ex.rate), 2) END;
 IF p_currency = 'USD' AND ex.currency <> 'USD' AND ABS(v_pending - v_exp_amt) <= COALESCE(NULLIF(p_rate, 0), ex.rate) * 0.01 THEN v_exp_amt := v_pending; END IF;
           v_concept := 'Importación N°' || p_import || ' · ' || ex.type_name || COALESCE(' · ' || ex.payee, '');
         END IF;
         -- el abono a la factura (no a un gasto) SI puede pasar de lo que falta: el excedente queda como
         -- saldo a favor con el proveedor (import_credit_available lo calcula solo).
         IF p_expense IS NOT NULL AND v_exp_amt > v_pending + 0.01 THEN
           RAISE EXCEPTION 'El pago pasa de lo que falta por pagar de ese gasto (% %)', round(v_pending, 2), ex.currency;
         END IF;
         INSERT INTO bank_movements (user_id, account, type, currency, amount, rate, amount_usd, concept, movement_date, created_by, status, payment_account_id, import_id)
         VALUES (ctx.target_user_id, v_key, 'egreso', p_currency, p_amount, CASE WHEN p_currency = 'USD' THEN NULL ELSE p_rate END, v_usd, v_concept, COALESCE(p_date, current_date), auth.uid(), 'confirmado', p_account, p_import)
         RETURNING id INTO v_bm;
         IF p_expense IS NULL AND im.cpp_id IS NOT NULL THEN
           INSERT INTO cpp_abonos (cuenta_id, amount, notes, payment_date) VALUES (im.cpp_id, v_usd, 'Pago desde Bancos · ' || v_label || CASE WHEN p_currency = 'USD' AND COALESCE(p_rate, 0) > 0 THEN ' · COP ' || translate(to_char(round(v_usd * p_rate, 2), 'FM999,999,999,990.00'), ',.', '.,') || ' a tasa ' || translate(to_char(p_rate, 'FM999,999,990.00'), ',.', '.,') ELSE '' END, COALESCE(p_date, current_date)::timestamptz) RETURNING id INTO v_ab;
           SELECT COALESCE(sum(amount), 0) INTO v_paid FROM cpp_abonos WHERE cuenta_id = im.cpp_id;
           UPDATE cuentas_por_pagar SET paid_amount = v_paid, status = CASE WHEN v_paid >= total_amount AND total_amount > 0 THEN 'pagado' WHEN v_paid > 0 THEN 'parcial' ELSE 'pendiente' END WHERE id = im.cpp_id;
         END IF;
         INSERT INTO import_payments (import_id, expense_id, account_id, label, currency, amount, rate, amount_usd, paid_at, note, bank_movement_id, abono_id, exp_amount, created_by_name)
         VALUES (p_import, p_expense, p_account, v_label, p_currency, p_amount, CASE WHEN p_currency = 'USD' THEN NULL ELSE p_rate END, v_usd, COALESCE(p_date, current_date),
                 NULLIF(btrim(COALESCE(p_note, '')), ''), v_bm, v_ab, v_exp_amt, COALESCE(ctx.display_name, 'Oficina')) RETURNING id INTO v_pid;
         UPDATE bank_movements SET import_payment_id = v_pid WHERE id = v_bm;
         PERFORM import_expense_abono(p_expense, v_pid, v_usd, 'Pago desde Bancos · ' || v_label, p_date);
         RETURN v_pid;
       END; $function$
;
