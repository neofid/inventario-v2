-- Un préstamo a socio/personal registrado por Caja chica guardaba un solo nombre ("Recibido por") para dos
-- cosas distintas: quién recibe físicamente el efectivo y a quién se le carga la deuda. Caso real: el dinero lo
-- recibe un empleado (p. ej. Richard Chávez) pero el préstamo es en realidad del socio Nelson Villamizar -- la
-- cuenta por cobrar debía quedar a nombre de Nelson, no de Richard. Ahora se guardan ambos nombres por separado:
-- "received_by" (quien recibe el efectivo, como siempre) y, solo cuando es distinto, "debtor_name" (a quién se
-- le carga la deuda). La cuenta por cobrar (cxc_internas) se arma siempre a nombre de quien debe.

ALTER TABLE public.petty_cash_movements ADD COLUMN IF NOT EXISTS debtor_name text;

CREATE OR REPLACE FUNCTION trg_cxc_internas_desde_caja() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE c text := coalesce(NEW.concept, ''); v_person text; v_usd numeric; v_kind text; v_id bigint; v_left numeric; v_take numeric; r record;
BEGIN
  IF NEW.cambio_id IS NOT NULL OR NEW.currency NOT IN ('USD', 'COP') THEN RETURN NEW; END IF;
  v_usd := CASE WHEN NEW.currency = 'USD' THEN NEW.amount ELSE round(NEW.amount / nullif(NEW.exchange_rate, 0), 2) END;
  IF v_usd IS NULL OR v_usd <= 0 THEN RETURN NEW; END IF;

  IF NEW.type = 'retiro' AND (c = 'Préstamos socios y tipo de personal' OR c LIKE 'Préstamos socios y tipo de personal · %') THEN
    -- a quién se le carga la deuda: primero el nombre explícito (debtor_name); si no se indicó, quien recibe el dinero
    v_person := nullif(trim(coalesce(NEW.debtor_name, '')), '');
    IF v_person IS NULL THEN v_person := nullif(trim(coalesce(NEW.received_by, '')), ''); END IF;
    IF v_person IS NULL AND NEW.received_by_seller_id IS NOT NULL THEN SELECT name INTO v_person FROM sellers WHERE id = NEW.received_by_seller_id; END IF;
    v_person := coalesce(v_person, 'Sin nombre');
    v_kind := CASE WHEN EXISTS (SELECT 1 FROM cxc_internas WHERE user_id = NEW.user_id AND kind = 'prestamo_socio' AND lower(person) = lower(v_person)) THEN 'prestamo_socio' ELSE 'prestamo_empleado' END;
    INSERT INTO cxc_internas (user_id, kind, person, doc_number, issue_date, description, amount, source_method, source_ref, source_currency, source_amount, source_rate, petty_cash_id)
    VALUES (NEW.user_id, v_kind, v_person, NEW.receipt_number, NEW.movement_date, 'Retiro de caja chica N° ' || coalesce(NEW.receipt_number::text, NEW.id::text) || ' · ' || c, v_usd,
            'Caja chica (' || NEW.currency || ')', NEW.receipt_number::text, CASE WHEN NEW.currency = 'USD' THEN NULL ELSE NEW.currency END,
            CASE WHEN NEW.currency = 'USD' THEN NULL ELSE NEW.amount END, CASE WHEN NEW.currency = 'USD' THEN NULL ELSE NEW.exchange_rate END, NEW.id);
  ELSIF NEW.type = 'ingreso' AND (c = 'Cobro de préstamos a socios y personal' OR c LIKE 'Cobro de préstamos a socios y personal · %') THEN
    v_person := nullif(trim(coalesce(NEW.delivered_by, '')), '');
    IF v_person IS NULL THEN RETURN NEW; END IF;
    v_left := v_usd;
    FOR r IN SELECT * FROM cxc_internas WHERE user_id = NEW.user_id AND kind IN ('prestamo_socio', 'prestamo_empleado') AND lower(person) = lower(v_person) AND status IN ('abierta', 'parcial') ORDER BY issue_date, id LOOP
      EXIT WHEN v_left <= 0.004;
      v_take := round(least(v_left, r.amount - r.paid_amount), 2);
      INSERT INTO cxc_internas_mov (cuenta_id, kind, amount, mov_date, notes, petty_cash_id) VALUES (r.id, 'pago', v_take, NEW.movement_date, 'Cobro por caja chica N° ' || coalesce(NEW.receipt_number::text, NEW.id::text), NEW.id);
      UPDATE cxc_internas SET paid_amount = paid_amount + v_take, status = CASE WHEN paid_amount + v_take >= amount - 0.005 THEN 'cerrada' ELSE 'parcial' END WHERE id = r.id;
      v_left := v_left - v_take;
    END LOOP;
  END IF;
  RETURN NEW;
END $$;

-- Corregir, después de guardado, a quién se le carga la deuda de un préstamo (el comprobante y su cuenta por
-- cobrar ya creada). Si la persona ya tiene otros préstamos como socio, la cuenta se reclasifica a "socio".
CREATE OR REPLACE FUNCTION public.set_petty_cash_debtor_name(p_id bigint, p_name text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; v_name text := btrim(coalesce(p_name, ''));
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF NOT (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['cajachica']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF v_name = '' THEN RAISE EXCEPTION 'Escribe a quién se le carga el préstamo'; END IF;
  UPDATE petty_cash_movements SET debtor_name = v_name WHERE id = p_id AND user_id = ctx.target_user_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Movimiento no encontrado'; END IF;
  UPDATE cxc_internas SET person = v_name,
         kind = CASE WHEN EXISTS (SELECT 1 FROM cxc_internas x WHERE x.user_id = ctx.target_user_id AND x.kind = 'prestamo_socio' AND lower(x.person) = lower(v_name) AND x.id <> cxc_internas.id)
                     THEN 'prestamo_socio' ELSE kind END
   WHERE petty_cash_id = p_id AND kind IN ('prestamo_socio', 'prestamo_empleado');
END $function$;
GRANT EXECUTE ON FUNCTION public.set_petty_cash_debtor_name(bigint, text) TO authenticated;
