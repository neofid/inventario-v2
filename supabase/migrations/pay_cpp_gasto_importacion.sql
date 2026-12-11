-- Un gasto de una importacion (p. ej. "Colaboracion Organismos") paga con dinero real, igual que la
-- factura principal del proveedor -- y, como la factura principal, tiene su propia fila en
-- cuentas_por_pagar (purchase_id = 'impexp-<id del gasto>', creada por import_sync_expense_cpp). pay_cpp
-- ya sabia reconocer la factura principal (imports.cpp_id) y pasar el pago por pay_import para que quedara
-- en el detalle de la importacion -- pero no reconocia la de un GASTO, asi que un pago hecho desde Cuentas
-- por pagar para un gasto solo quedaba en cpp_abonos, sin crear su import_payments: por eso no se veia
-- reflejado al volver a la pantalla de Importaciones (aunque al reves si, porque esa pantalla si llama a
-- pay_import, que sincroniza hacia cuentas_por_pagar).
-- El gasto de una importacion (Flete Maritimo, Colaboracion Organismos...) se etiquetaba en Cuentas por
-- Pagar con el numero INTERNO de la importacion ("Importacion N°15 · Flete Maritimo"), nunca con el numero
-- de factura real del proveedor que ya se ve en la fila de la factura principal ("ORH260000417") -- asi que
-- aunque las dos filas eran del mismo proveedor, no habia forma de notar que eran de la misma factura. Ahora
-- usa el numero de factura real cuando existe.
CREATE OR REPLACE FUNCTION public.import_sync_expense_cpp(p_import bigint) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $f$
DECLARE im record; e record; v_tot numeric; v_cpp bigint; v_paid numeric; v_name text; v_label text;
BEGIN
  SELECT * INTO im FROM imports WHERE id = p_import;
  IF NOT FOUND THEN RETURN; END IF;
  FOR e IN SELECT * FROM import_expenses WHERE import_id = p_import LOOP
    SELECT id INTO v_cpp FROM cuentas_por_pagar WHERE user_id = im.user_id AND purchase_id = 'impexp-' || e.id;
    v_tot := CASE WHEN e.payee_supplier_id IS NULL THEN 0 ELSE import_expense_usd(e.id) END;
    IF v_tot <= 0 THEN
      IF v_cpp IS NOT NULL AND NOT EXISTS (SELECT 1 FROM cpp_abonos WHERE cuenta_id = v_cpp) THEN DELETE FROM cuentas_por_pagar WHERE id = v_cpp; END IF;
      CONTINUE;
    END IF;
    SELECT name INTO v_name FROM suppliers WHERE id = e.payee_supplier_id;
    v_label := COALESCE(NULLIF(btrim(im.invoice_number), ''), 'Importación N°' || p_import) || ' · ' || e.type_name;
    IF v_cpp IS NULL THEN
      INSERT INTO cuentas_por_pagar (user_id, purchase_id, invoice_number, supplier_id, supplier_name, total_amount, paid_amount, credit_days, issue_date, due_date, status)
      VALUES (im.user_id, 'impexp-' || e.id, v_label, e.payee_supplier_id, v_name, v_tot, 0, 0, im.created_at, NULL, 'pendiente')
      RETURNING id INTO v_cpp;
    END IF;
    SELECT COALESCE(sum(amount), 0) INTO v_paid FROM cpp_abonos WHERE cuenta_id = v_cpp;
    UPDATE cuentas_por_pagar SET total_amount = v_tot, paid_amount = v_paid, supplier_id = e.payee_supplier_id, supplier_name = v_name,
           invoice_number = v_label,
           status = CASE WHEN v_paid >= v_tot AND v_tot > 0 THEN 'pagado' WHEN v_paid > 0 THEN 'parcial' ELSE 'pendiente' END
     WHERE id = v_cpp;
  END LOOP;
  -- cuentas de gastos que ya no existen
  DELETE FROM cuentas_por_pagar c WHERE c.user_id = im.user_id AND c.purchase_id LIKE 'impexp-%'
     AND NOT EXISTS (SELECT 1 FROM import_expenses x WHERE 'impexp-' || x.id = c.purchase_id)
     AND NOT EXISTS (SELECT 1 FROM cpp_abonos a WHERE a.cuenta_id = c.id);
END $f$;

CREATE OR REPLACE FUNCTION public.pay_cpp(p_cuenta bigint, p_kind text, p_account integer, p_currency text, p_amount numeric, p_rate numeric, p_date date, p_note text, p_receipt_url text DEFAULT NULL::text)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
       DECLARE ctx record; cp record; v_imp bigint; v_expense bigint; v_usd numeric; v_key text; v_cur text[]; v_label text; v_concept text; v_bm bigint; v_cm bigint; v_ab bigint; v_paid numeric; v_receipt integer; v_date date := COALESCE(p_date, current_date); v_pid bigint;
       BEGIN
         SELECT ra.role, ra.target_user_id, ra.display_name INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
         IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
         IF NOT (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['cxp', 'compras', 'cajachica']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;
         SELECT * INTO cp FROM cuentas_por_pagar WHERE id = p_cuenta AND user_id = ctx.target_user_id FOR UPDATE;
         IF NOT FOUND THEN RAISE EXCEPTION 'Cuenta por pagar no encontrada'; END IF;
         IF p_amount IS NULL OR p_amount <= 0 THEN RAISE EXCEPTION 'Escribe el monto'; END IF;
         IF p_kind NOT IN ('caja', 'bank') THEN RAISE EXCEPTION 'Elige de dónde sale el dinero'; END IF;
         -- si es la factura principal de una importacion, el pago pasa por la importacion (queda en su detalle)
         SELECT id INTO v_imp FROM imports WHERE cpp_id = p_cuenta;
         IF v_imp IS NOT NULL THEN
           IF p_kind <> 'bank' THEN RAISE EXCEPTION 'Las importaciones se pagan desde una cuenta de Bancos'; END IF;
           PERFORM pay_import(v_imp, NULL, p_account, p_currency, p_amount, p_rate, v_date, p_note);
           SELECT abono_id INTO v_ab FROM import_payments WHERE import_id = v_imp AND expense_id IS NULL AND NOT voided ORDER BY id DESC LIMIT 1;
           IF NULLIF(p_receipt_url, '') IS NOT NULL THEN UPDATE cpp_abonos SET receipt_url = p_receipt_url WHERE id = v_ab; END IF;
           RETURN v_ab;
         END IF;
         -- si es un GASTO de una importacion (Colaboracion Organismos, Flete Maritimo...), igual: el pago
         -- pasa por la importacion, no se queda aparte en un abono generico que la pantalla de Importaciones
         -- nunca ve.
         IF cp.purchase_id LIKE 'impexp-%' THEN
           v_expense := substring(cp.purchase_id FROM 8)::bigint;
           SELECT import_id INTO v_imp FROM import_expenses WHERE id = v_expense;
           IF v_imp IS NULL THEN RAISE EXCEPTION 'Gasto de importación no encontrado'; END IF;
           IF p_kind = 'bank' THEN
             PERFORM pay_import(v_imp, v_expense, p_account, p_currency, p_amount, p_rate, v_date, p_note);
           ELSE
             PERFORM pay_import_caja(v_imp, v_expense, p_currency, p_amount, p_rate, v_date, p_note);
           END IF;
           SELECT abono_id INTO v_ab FROM import_payments WHERE expense_id = v_expense AND NOT voided ORDER BY id DESC LIMIT 1;
           IF NULLIF(p_receipt_url, '') IS NOT NULL AND v_ab IS NOT NULL THEN UPDATE cpp_abonos SET receipt_url = p_receipt_url WHERE id = v_ab; END IF;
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
