-- Saldo a favor de un proveedor (anticipos/abonos de una compra aún no cargada): al cargar la siguiente factura del mismo
-- proveedor se descuentan solos y los abonos originales (con su detalle) pasan a esa factura.
CREATE OR REPLACE FUNCTION public.cpp_apply_supplier_credit() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $fn$
DECLARE src record; ab record; v_need numeric; v_credit numeric; v_take numeric; v_new bigint; v_paid numeric; v_imp bigint; v_left numeric;
BEGIN
  IF NEW.supplier_id IS NULL OR COALESCE(NEW.total_amount, 0) <= 0 THEN RETURN NEW; END IF;
  v_need := NEW.total_amount - COALESCE(NEW.paid_amount, 0);
  IF v_need <= 0.005 THEN RETURN NEW; END IF;
  IF NEW.purchase_id LIKE 'imp-%' THEN v_imp := substring(NEW.purchase_id from 5)::bigint; END IF;
  FOR src IN SELECT * FROM cuentas_por_pagar WHERE user_id = NEW.user_id AND supplier_id = NEW.supplier_id AND id <> NEW.id AND paid_amount - total_amount > 0.005 ORDER BY id LOOP
    EXIT WHEN v_need <= 0.005;
    v_credit := src.paid_amount - src.total_amount;
    FOR ab IN SELECT * FROM cpp_abonos WHERE cuenta_id = src.id ORDER BY payment_date, id LOOP
      EXIT WHEN v_need <= 0.005 OR v_credit <= 0.005;
      v_take := least(ab.amount, v_need, v_credit);
      IF v_take >= ab.amount - 0.005 THEN
        UPDATE cpp_abonos SET cuenta_id = NEW.id WHERE id = ab.id; v_new := ab.id;
      ELSE
        UPDATE cpp_abonos SET amount = amount - v_take WHERE id = ab.id;
        INSERT INTO cpp_abonos (cuenta_id, amount, notes, payment_date) VALUES (NEW.id, v_take, ab.notes, ab.payment_date) RETURNING id INTO v_new;
      END IF;
      v_need := v_need - v_take; v_credit := v_credit - v_take;
      IF v_imp IS NOT NULL THEN
        INSERT INTO import_payments (import_id, expense_id, account_id, label, currency, amount, rate, amount_usd, paid_at, note, abono_id, created_by_name)
        VALUES (v_imp, NULL, NULL, 'Saldo a favor · ' || COALESCE(ab.notes, 'abono'), 'USD', v_take, NULL, v_take, COALESCE(ab.payment_date::date, current_date), NULL, v_new, 'Saldo a favor del proveedor');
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

DROP TRIGGER IF EXISTS trg_cpp_supplier_credit ON cuentas_por_pagar;
CREATE TRIGGER trg_cpp_supplier_credit AFTER INSERT OR UPDATE OF total_amount ON cuentas_por_pagar
  FOR EACH ROW WHEN (pg_trigger_depth() = 0) EXECUTE FUNCTION cpp_apply_supplier_credit();
