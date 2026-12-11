-- Pagar de más a un proveedor está permitido: la diferencia queda como saldo a favor suyo (se descuenta de su próxima factura o gasto).
CREATE OR REPLACE FUNCTION public.pay_cpp(p_cuenta bigint, p_kind text, p_account integer, p_currency text, p_amount numeric, p_rate numeric, p_date date, p_note text, p_receipt_url text DEFAULT NULL::text)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
       DECLARE ctx record; cp record; v_imp bigint; v_usd numeric; v_key text; v_cur text[]; v_label text; v_concept text; v_bm bigint; v_cm bigint; v_ab bigint; v_paid numeric; v_receipt integer; v_date date := COALESCE(p_date, current_date);
       BEGIN
         SELECT ra.role, ra.target_user_id, ra.display_name INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
         IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
         IF NOT (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['cxp', 'compras', 'cajachica']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;
         SELECT * INTO cp FROM cuentas_por_pagar WHERE id = p_cuenta AND user_id = ctx.target_user_id FOR UPDATE;
         IF NOT FOUND THEN RAISE EXCEPTION 'Cuenta por pagar no encontrada'; END IF;
         IF p_amount IS NULL OR p_amount <= 0 THEN RAISE EXCEPTION 'Escribe el monto'; END IF;
         IF p_kind NOT IN ('caja', 'bank') THEN RAISE EXCEPTION 'Elige de dónde sale el dinero'; END IF;
         -- si es la factura de una importación, el pago pasa por la importación (queda en su detalle)
         SELECT id INTO v_imp FROM imports WHERE cpp_id = p_cuenta;
         IF v_imp IS NOT NULL THEN
           IF p_kind <> 'bank' THEN RAISE EXCEPTION 'Las importaciones se pagan desde una cuenta de Bancos'; END IF;
           PERFORM pay_import(v_imp, NULL, p_account, p_currency, p_amount, p_rate, v_date, p_note);
           SELECT abono_id INTO v_ab FROM import_payments WHERE import_id = v_imp AND expense_id IS NULL AND NOT voided ORDER BY id DESC LIMIT 1;
           IF NULLIF(p_receipt_url, '') IS NOT NULL THEN UPDATE cpp_abonos SET receipt_url = p_receipt_url WHERE id = v_ab; END IF;
           RETURN v_ab;
         END IF;
         IF p_currency <> 'USD' AND (p_rate IS NULL OR p_rate <= 0) THEN RAISE EXCEPTION 'Escribe la tasa de cambio'; END IF;
         v_usd := CASE WHEN p_currency = 'USD' THEN p_amount ELSE round(p_amount / p_rate, 2) END;
         -- un pago puede pasar de lo que se debe: lo que sobra queda como saldo a favor del proveedor
         IF cambio_available(ctx.target_user_id, p_kind, p_account, p_currency) < p_amount - 0.005 THEN
           RAISE EXCEPTION 'No hay suficiente disponible: tienes %', cambio_available(ctx.target_user_id, p_kind, p_account, p_currency);
         END IF;
         v_concept := 'Pago a proveedor · ' || COALESCE(cp.supplier_name, 'proveedor') || COALESCE(' · Factura ' || cp.invoice_number, '');
         IF p_kind = 'caja' THEN
           IF p_currency NOT IN ('USD', 'COP') THEN RAISE EXCEPTION 'La Caja solo maneja dólares y pesos'; END IF;
           INSERT INTO petty_cash_receipt_counters (user_id, last_number) VALUES (ctx.target_user_id, 1)
             ON CONFLICT (user_id) DO UPDATE SET last_number = petty_cash_receipt_counters.last_number + 1 RETURNING last_number INTO v_receipt;
           INSERT INTO petty_cash_movements (user_id, type, currency, amount, concept, delivered_by, received_by, exchange_rate, receipt_number, movement_date)
           VALUES (ctx.target_user_id, 'retiro', p_currency, p_amount, v_concept, COALESCE(ctx.display_name, 'Oficina'), COALESCE(cp.supplier_name, 'Proveedor'), CASE WHEN p_currency = 'COP' THEN p_rate END, v_receipt, v_date)
           RETURNING id INTO v_cm;
         ELSE
           SELECT COALESCE(pm.bank_key, CASE pm.base WHEN 'zelle' THEN 'zelle' WHEN 'binance_pay' THEN 'binance_pay' WHEN 'transferencia_ves' THEN 'bs' WHEN 'bancolombia' THEN 'bancolombia' ELSE 'otro' END), pm.currencies
             INTO v_key, v_cur FROM payment_accounts pa JOIN payment_methods pm ON pm.id = pa.method_id WHERE pa.id = p_account AND pa.user_id = ctx.target_user_id;
           IF v_key IS NULL THEN RAISE EXCEPTION 'Elige la cuenta de Bancos de donde sale el pago'; END IF;
           IF NOT (p_currency = ANY (v_cur)) THEN RAISE EXCEPTION 'Esa cuenta no maneja %', p_currency; END IF;
           INSERT INTO bank_movements (user_id, account, type, currency, amount, rate, amount_usd, concept, movement_date, created_by, status, payment_account_id)
           VALUES (ctx.target_user_id, v_key, 'egreso', p_currency, p_amount, CASE WHEN p_currency = 'USD' THEN NULL ELSE p_rate END, v_usd, v_concept, v_date, auth.uid(), 'confirmado', p_account)
           RETURNING id INTO v_bm;
         END IF;
         INSERT INTO cpp_abonos (cuenta_id, amount, notes, receipt_url, payment_date, bank_movement_id, caja_movement_id)
         VALUES (p_cuenta, v_usd, NULLIF(btrim(COALESCE(p_note, '')), ''), NULLIF(p_receipt_url, ''), v_date::timestamptz, v_bm, v_cm) RETURNING id INTO v_ab;
         SELECT COALESCE(sum(amount), 0) INTO v_paid FROM cpp_abonos WHERE cuenta_id = p_cuenta;
         UPDATE cuentas_por_pagar SET paid_amount = v_paid, status = CASE WHEN v_paid >= total_amount AND total_amount > 0 THEN 'pagado' WHEN v_paid > 0 THEN 'parcial' ELSE 'pendiente' END WHERE id = p_cuenta;
         RETURN v_ab;
       END; $function$
;
