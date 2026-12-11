-- Saldo a favor de un proveedor, aplicado solo al tipo de cuenta que le corresponde:
--   · abonos «de factura» (kind = 'factura') se descuentan de la próxima FACTURA del mismo proveedor;
--   · pagos «de gasto» (kind = 'gasto', ej. un pago adelantado a Tesoro Nacional) se descuentan del próximo GASTO de importación
--     cuyo destinatario sea ese proveedor (se registra también como pago de ese gasto en la importación).
ALTER TABLE cpp_abonos ADD COLUMN IF NOT EXISTS kind text NOT NULL DEFAULT 'factura';

CREATE OR REPLACE FUNCTION public.cpp_apply_supplier_credit() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $fn$
DECLARE src record; ab record; v_need numeric; v_credit numeric; v_take numeric; v_new bigint; v_paid numeric; v_imp bigint; v_exp bigint; v_kind text; v_ex_cur text; v_ex_rate numeric; v_pid bigint; v_rate numeric;
BEGIN
  IF NEW.supplier_id IS NULL OR COALESCE(NEW.total_amount, 0) <= 0 OR COALESCE(NEW.purchase_id, '') LIKE 'gasto-%' THEN RETURN NEW; END IF;
  v_need := NEW.total_amount - COALESCE(NEW.paid_amount, 0);
  IF v_need <= 0.005 THEN RETURN NEW; END IF;
  IF COALESCE(NEW.purchase_id, '') LIKE 'impexp-%' THEN
    v_kind := 'gasto';
    v_exp := substring(NEW.purchase_id from 8)::bigint;
    SELECT e.currency, e.rate, e.import_id INTO v_ex_cur, v_ex_rate, v_imp FROM import_expenses e WHERE e.id = v_exp;
  ELSE
    v_kind := 'factura';
    IF COALESCE(NEW.purchase_id, '') LIKE 'imp-%' THEN v_imp := substring(NEW.purchase_id from 5)::bigint; END IF;
  END IF;
  FOR src IN SELECT * FROM cuentas_por_pagar WHERE user_id = NEW.user_id AND supplier_id = NEW.supplier_id AND id <> NEW.id AND COALESCE(purchase_id, '') NOT LIKE 'gasto-%' ORDER BY id LOOP
    EXIT WHEN v_need <= 0.005;
    SELECT COALESCE(sum(a.amount), 0) INTO v_credit FROM cpp_abonos a WHERE a.cuenta_id = src.id AND a.kind = v_kind;
    -- solo hay saldo a favor cuando lo abonado de ese tipo pasa de lo que se debe en esa cuenta
    v_credit := LEAST(v_credit, src.paid_amount - src.total_amount);
    IF v_credit <= 0.005 THEN CONTINUE; END IF;
    FOR ab IN SELECT * FROM cpp_abonos WHERE cuenta_id = src.id AND kind = v_kind ORDER BY payment_date, id LOOP
      EXIT WHEN v_need <= 0.005 OR v_credit <= 0.005;
      v_take := least(ab.amount, v_need, v_credit);
      IF v_take >= ab.amount - 0.005 THEN
        UPDATE cpp_abonos SET cuenta_id = NEW.id WHERE id = ab.id; v_new := ab.id;
      ELSE
        UPDATE cpp_abonos SET amount = amount - v_take WHERE id = ab.id;
        INSERT INTO cpp_abonos (cuenta_id, amount, notes, payment_date, kind) VALUES (NEW.id, v_take, ab.notes, ab.payment_date, ab.kind) RETURNING id INTO v_new;
      END IF;
      v_need := v_need - v_take; v_credit := v_credit - v_take;
      IF v_imp IS NOT NULL THEN
        v_rate := CASE WHEN v_exp IS NULL OR v_ex_cur = 'USD' THEN 1 ELSE COALESCE(NULLIF(v_ex_rate, 0), 1) END;
        INSERT INTO import_payments (import_id, expense_id, account_id, label, currency, amount, rate, amount_usd, exp_amount, paid_at, note, abono_id, created_by_name)
        VALUES (v_imp, v_exp, NULL, 'Saldo a favor · ' || COALESCE(ab.notes, 'abono'), 'USD', v_take, NULL, v_take, CASE WHEN v_exp IS NULL THEN NULL ELSE round(v_take * v_rate, 2) END,
                COALESCE(ab.payment_date::date, current_date), NULL, CASE WHEN v_exp IS NULL THEN v_new ELSE NULL END, 'Saldo a favor del proveedor')
        RETURNING id INTO v_pid;
        IF v_exp IS NOT NULL THEN UPDATE cpp_abonos SET import_payment_id = v_pid WHERE id = v_new; END IF;
      END IF;
    END LOOP;
    SELECT COALESCE(sum(amount), 0) INTO v_paid FROM cpp_abonos WHERE cuenta_id = src.id;
    IF v_paid <= 0.005 AND src.total_amount = 0 THEN
      DELETE FROM cuentas_por_pagar WHERE id = src.id;
    ELSE
      UPDATE cuentas_por_pagar SET paid_amount = v_paid, status = CASE WHEN v_paid >= total_amount AND total_amount > 0 THEN 'pagado' WHEN v_paid > 0 THEN 'parcial' ELSE 'pendiente' END WHERE id = src.id;
    END IF;
  END LOOP;
  SELECT COALESCE(sum(amount), 0) INTO v_paid FROM cpp_abonos WHERE cuenta_id = NEW.id;
  UPDATE cuentas_por_pagar SET paid_amount = v_paid, status = CASE WHEN v_paid >= total_amount AND total_amount > 0 THEN 'pagado' WHEN v_paid > 0 THEN 'parcial' ELSE 'pendiente' END WHERE id = NEW.id;
  RETURN NULL;
END $fn$;
