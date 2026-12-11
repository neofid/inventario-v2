-- Vuelto también cuando el vendedor entrega pesos de más: en pesos, en dólares enteros (a la tasa) o combinado.
DROP FUNCTION IF EXISTS public.receive_cobranza_delivery(bigint, bigint[], jsonb, text, boolean, jsonb, numeric, numeric);
CREATE OR REPLACE FUNCTION public.receive_cobranza_delivery(p_seller_id bigint, p_pago_ids bigint[], p_counted jsonb, p_note text DEFAULT NULL::text, p_accept_difference boolean DEFAULT false, p_breakdown jsonb DEFAULT NULL::jsonb, p_change_cop numeric DEFAULT NULL::numeric, p_change_usd numeric DEFAULT NULL::numeric, p_csur_cop numeric DEFAULT NULL::numeric, p_csur_usd numeric DEFAULT NULL::numeric)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; manage boolean; k text; d record; bsum numeric; pg record; exp_usd numeric := 0; exp_cop numeric := 0; cnt_usd numeric; cnt_cop numeric;
        v_rate numeric; v_surplus numeric := 0; v_change numeric := 0; v_change_usd numeric := 0; v_rest numeric := 0; v_scop numeric := 0; v_left numeric; v_csur_cop numeric := 0; v_csur_usd numeric := 0; v_tusd numeric; v_tcop numeric;
        eid bigint; v_receipt integer; mid bigint; v_sname text; v_rname text; v_sale integer; v_client text;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.display_name INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
  manage := ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['cxc']::text[]);
  IF NOT manage THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF p_pago_ids IS NULL OR array_length(p_pago_ids, 1) IS NULL THEN RAISE EXCEPTION 'Elige los cobros que entregó el vendedor'; END IF;
  SELECT COALESCE(sum(CASE WHEN p.currency = 'USD' THEN p.amount END), 0), COALESCE(sum(CASE WHEN p.currency = 'COP' THEN p.amount END), 0)
    INTO exp_usd, exp_cop
  FROM cobranza_pagos p JOIN cobranzas b ON b.id = p.cobranza_id
  WHERE p.id = ANY(p_pago_ids) AND p.user_id = ctx.target_user_id AND p.status = 'en_transito' AND p.method = 'efectivo' AND b.seller_id = p_seller_id;
  IF (SELECT count(*) FROM cobranza_pagos p JOIN cobranzas b ON b.id = p.cobranza_id
      WHERE p.id = ANY(p_pago_ids) AND p.user_id = ctx.target_user_id AND p.status = 'en_transito' AND p.method = 'efectivo' AND b.seller_id = p_seller_id)
     <> array_length(p_pago_ids, 1) THEN
    RAISE EXCEPTION 'Alguno de los cobros no está en tránsito o no es de ese vendedor';
  END IF;
  cnt_usd := COALESCE((p_counted->>'USD')::numeric, 0);
  cnt_cop := COALESCE((p_counted->>'COP')::numeric, 0);
  -- vuelto del sobrante en dólares: en pesos (a la tasa de la empresa, múltiplos de 50), en dólares enteros o combinado.
  -- Lo que se da en dólares son billetes enteros; el resto se convierte a pesos; si queda menos de $1, esos centavos quedan como sobrante de la caja.
  IF COALESCE(p_change_cop, 0) > 0 OR COALESCE(p_change_usd, 0) > 0 THEN
    v_surplus := round(cnt_usd - exp_usd, 2);
    IF v_surplus <= 0 THEN RAISE EXCEPTION 'No sobra dinero en dólares: no hay vuelto que dar'; END IF;
    v_change_usd := COALESCE(p_change_usd, 0);
    IF v_change_usd > 0 AND (v_change_usd <> floor(v_change_usd) OR v_change_usd > v_surplus + 0.009) THEN
      RAISE EXCEPTION 'El vuelto en dólares debe ser en dólares enteros y no puede pasar de lo que sobra ($%)', floor(v_surplus);
    END IF;
    IF COALESCE(p_change_cop, 0) > 0 THEN
      SELECT r.cop_rate INTO v_rate FROM cobranza_rates_for(ctx.target_user_id) r;
      IF v_rate IS NULL OR v_rate <= 0 THEN RAISE EXCEPTION 'No hay tasa en pesos configurada'; END IF;
      IF mod(p_change_cop, 50) <> 0 THEN RAISE EXCEPTION 'El vuelto en pesos debe ser en múltiplos de 50'; END IF;
      v_rest := round(p_change_cop / v_rate, 2);            -- lo que valen en dólares los pesos del vuelto
      IF v_surplus - v_change_usd - v_rest >= 1 THEN
        RAISE EXCEPTION 'Falta devolver $% del sobrante: da más dólares o más pesos', round(v_surplus - v_change_usd - v_rest, 2);
      END IF;
      IF v_rest - (v_surplus - v_change_usd) > 50.0 / v_rate + 0.009 THEN
        RAISE EXCEPTION 'Estás devolviendo de más: sobran $% y el vuelto vale $%', v_surplus, round(v_change_usd + v_rest, 2);
      END IF;
      v_change := p_change_cop;
    ELSE
      v_rest := round(v_surplus - v_change_usd, 2);
      IF v_rest >= 1 THEN
        RAISE EXCEPTION 'Falta devolver $% del sobrante: da más dólares o el resto en pesos', v_rest;
      END IF;
    END IF;
  END IF;
  -- vuelto del sobrante en pesos: en pesos (múltiplos de 50), en dólares enteros a la tasa, o combinado; lo que quede (menos de 50 pesos) queda como sobrante de la caja
  IF COALESCE(p_csur_cop, 0) > 0 OR COALESCE(p_csur_usd, 0) > 0 THEN
    v_scop := round(cnt_cop - exp_cop, 2);
    IF v_scop <= 0 THEN RAISE EXCEPTION 'No sobra dinero en pesos: no hay vuelto que dar'; END IF;
    IF v_rate IS NULL THEN SELECT r.cop_rate INTO v_rate FROM cobranza_rates_for(ctx.target_user_id) r; END IF;
    IF COALESCE(p_csur_usd, 0) > 0 AND (v_rate IS NULL OR v_rate <= 0) THEN RAISE EXCEPTION 'No hay tasa en pesos configurada'; END IF;
    IF COALESCE(p_csur_usd, 0) > 0 AND p_csur_usd <> floor(p_csur_usd) THEN RAISE EXCEPTION 'El vuelto en dólares debe ser en dólares enteros'; END IF;
    IF COALESCE(p_csur_cop, 0) > 0 AND mod(p_csur_cop, 50) <> 0 THEN RAISE EXCEPTION 'El vuelto en pesos debe ser en múltiplos de 50'; END IF;
    v_csur_cop := COALESCE(p_csur_cop, 0);
    v_csur_usd := COALESCE(p_csur_usd, 0);
    v_left := v_scop - v_csur_cop - v_csur_usd * COALESCE(v_rate, 0);
    IF v_left < -0.009 THEN RAISE EXCEPTION 'Estás devolviendo de más: sobran COP % y el vuelto vale COP %', v_scop, round(v_csur_cop + v_csur_usd * COALESCE(v_rate, 0), 2); END IF;
    IF v_left >= 50 THEN RAISE EXCEPTION 'Falta devolver COP % del sobrante en pesos', round(v_left, 2); END IF;
  END IF;
  v_tusd := v_change_usd + v_csur_usd;
  v_tcop := v_change + v_csur_cop;
  -- detalle de billetes y monedas del vuelto (si viene): cada moneda debe sumar lo que se devuelve
  IF (v_tusd > 0 OR v_tcop > 0) AND p_breakdown IS NOT NULL AND jsonb_typeof(p_breakdown->'vuelto') = 'object' THEN
    IF v_tusd > 0 THEN
      SELECT COALESCE(sum((e.key)::numeric * (e.value)::numeric), 0) INTO bsum FROM jsonb_each_text(COALESCE(p_breakdown->'vuelto'->'USD', '{}'::jsonb)) e;
      IF abs(bsum - v_tusd) > 0.009 THEN RAISE EXCEPTION 'El detalle de billetes del vuelto en dólares no suma $%', v_tusd; END IF;
    END IF;
    IF v_tcop > 0 THEN
      SELECT COALESCE(sum((e.key)::numeric * (e.value)::numeric), 0) INTO bsum FROM jsonb_each_text(COALESCE(p_breakdown->'vuelto'->'COP', '{}'::jsonb)) e;
      IF abs(bsum - v_tcop) > 0.009 THEN RAISE EXCEPTION 'El detalle de billetes y monedas del vuelto en pesos no suma COP %', v_tcop; END IF;
    END IF;
  END IF;
  FOREACH k IN ARRAY ARRAY['USD', 'COP'] LOOP
    IF (CASE k WHEN 'USD' THEN exp_usd ELSE exp_cop END) > 0 OR (CASE k WHEN 'USD' THEN cnt_usd ELSE cnt_cop END) > 0 THEN
      IF p_breakdown IS NULL OR jsonb_typeof(p_breakdown->k) IS DISTINCT FROM 'object' OR p_breakdown->k = '{}'::jsonb THEN
        RAISE EXCEPTION 'Cuenta los billetes de % y escribe cuántos hay de cada denominación', k;
      END IF;
      SELECT COALESCE(sum((e.key)::numeric * (e.value)::numeric), 0) INTO bsum FROM jsonb_each_text(p_breakdown->k) e;
      IF abs(bsum - (CASE k WHEN 'USD' THEN cnt_usd ELSE cnt_cop END)) > 0.009 THEN
        RAISE EXCEPTION 'El detalle de billetes de % no suma lo contado', k;
      END IF;
    END IF;
  END LOOP;
  IF (abs(cnt_usd - exp_usd - v_surplus) > 0.009 OR abs(cnt_cop - exp_cop - v_scop) > 0.009) THEN
    IF NOT p_accept_difference THEN
      RAISE EXCEPTION 'La suma contada no coincide. Esperado: USD % / COP % · Contado: USD % / COP %', exp_usd, exp_cop, cnt_usd, cnt_cop;
    END IF;
    IF COALESCE(btrim(p_note), '') = '' THEN RAISE EXCEPTION 'Si hay diferencia, escribe la nota que la explica'; END IF;
  END IF;
  SELECT name INTO v_sname FROM sellers WHERE id = p_seller_id;
  v_rname := COALESCE(ctx.display_name, 'Oficina');
  INSERT INTO cobranza_entregas (user_id, seller_id, received_by, expected, counted, note, breakdown)
  VALUES (ctx.target_user_id, p_seller_id, auth.uid(), jsonb_build_object('USD', exp_usd, 'COP', exp_cop),
          jsonb_build_object('USD', cnt_usd, 'COP', cnt_cop), NULLIF(btrim(p_note), ''), p_breakdown) RETURNING id INTO eid;
  FOR pg IN SELECT p.*, b.cuenta_id, b.client_id FROM cobranza_pagos p JOIN cobranzas b ON b.id = p.cobranza_id
            WHERE p.id = ANY(p_pago_ids) ORDER BY p.id LOOP
    SELECT sale_number INTO v_sale FROM cuentas_por_cobrar WHERE id = pg.cuenta_id;
    SELECT name INTO v_client FROM clients WHERE id = pg.client_id;
    INSERT INTO petty_cash_receipt_counters (user_id, last_number) VALUES (ctx.target_user_id, 1)
      ON CONFLICT (user_id) DO UPDATE SET last_number = petty_cash_receipt_counters.last_number + 1
      RETURNING last_number INTO v_receipt;
    INSERT INTO petty_cash_movements (user_id, type, currency, amount, concept, seller_id, delivered_by, delivered_by_seller_id,
                                      received_by, exchange_rate, receipt_number, movement_date, entrega_id)
    VALUES (ctx.target_user_id, 'ingreso', pg.currency, pg.amount,
            'Cobranza ' || cobranza_invoices_detail(pg.id) || ' · ' || COALESCE(v_client, 'cliente') ||
              ' · ' || pg.amount || ' ' || pg.currency ||
              CASE WHEN pg.currency <> 'USD' THEN ' (tasa ' || pg.rate || ' = $' || pg.amount_usd || ')' ELSE '' END,
            p_seller_id, COALESCE(v_sname, 'Vendedor'), p_seller_id, v_rname,
            CASE WHEN pg.currency = 'USD' THEN NULL ELSE pg.rate END, v_receipt, current_date, eid)
    RETURNING id INTO mid;
    PERFORM cobranza_credit_pago(pg.id);
    UPDATE cobranza_pagos SET status = 'recibido', caja_movement_id = mid, entrega_id = eid,
           reviewed_by = auth.uid(), reviewed_at = now() WHERE id = pg.id;
  END LOOP;
  IF v_change > 0 OR v_change_usd > 0 THEN
    UPDATE cobranza_entregas SET change_cop = NULLIF(v_change, 0), change_usd = NULLIF(v_change_usd, 0) WHERE id = eid;
    -- entra a la caja todo lo que sobró en dólares y salen los dólares y/o los pesos del vuelto
    INSERT INTO petty_cash_receipt_counters (user_id, last_number) VALUES (ctx.target_user_id, 1)
      ON CONFLICT (user_id) DO UPDATE SET last_number = petty_cash_receipt_counters.last_number + 1 RETURNING last_number INTO v_receipt;
    INSERT INTO petty_cash_movements (user_id, type, currency, amount, concept, seller_id, delivered_by, delivered_by_seller_id, received_by,
                                      exchange_rate, receipt_number, movement_date, entrega_id)
    VALUES (ctx.target_user_id, 'ingreso', 'USD', v_surplus,
            'Sobrante de la entrega ($' || to_char(v_surplus, 'FM999990.00') || ') devuelto como vuelto en ' ||
              CASE WHEN v_change_usd > 0 AND v_change > 0 THEN 'dólares y pesos' WHEN v_change_usd > 0 THEN 'dólares' ELSE 'pesos' END ||
              CASE WHEN v_change > 0 THEN ' (COP ' || to_char(v_change, 'FM999999990') || ' · tasa ' || to_char(v_rate, 'FM999999990.##') || ')' ELSE '' END,
            p_seller_id, COALESCE(v_sname, 'Vendedor'), p_seller_id, v_rname, NULL, v_receipt, current_date, eid);
    IF v_change_usd > 0 THEN
      INSERT INTO petty_cash_receipt_counters (user_id, last_number) VALUES (ctx.target_user_id, 1)
        ON CONFLICT (user_id) DO UPDATE SET last_number = petty_cash_receipt_counters.last_number + 1 RETURNING last_number INTO v_receipt;
      INSERT INTO petty_cash_movements (user_id, type, currency, amount, concept, seller_id, delivered_by, received_by, received_by_seller_id,
                                        exchange_rate, receipt_number, movement_date, entrega_id)
      VALUES (ctx.target_user_id, 'retiro', 'USD', v_change_usd,
              'Vuelto en dólares a ' || COALESCE(v_sname, 'vendedor') || ' por $' || to_char(v_surplus, 'FM999990.00') || ' de más en su entrega',
              p_seller_id, v_rname, COALESCE(v_sname, 'Vendedor'), p_seller_id, NULL, v_receipt, current_date, eid);
    END IF;
    IF v_change > 0 THEN
      INSERT INTO petty_cash_receipt_counters (user_id, last_number) VALUES (ctx.target_user_id, 1)
        ON CONFLICT (user_id) DO UPDATE SET last_number = petty_cash_receipt_counters.last_number + 1 RETURNING last_number INTO v_receipt;
      INSERT INTO petty_cash_movements (user_id, type, currency, amount, concept, seller_id, delivered_by, received_by, received_by_seller_id,
                                        exchange_rate, receipt_number, movement_date, entrega_id)
      VALUES (ctx.target_user_id, 'retiro', 'COP', v_change,
              'Vuelto en pesos a ' || COALESCE(v_sname, 'vendedor') || ' por $' || to_char(v_rest, 'FM999990.00') || ' de más en su entrega (tasa ' || to_char(v_rate, 'FM999999990.##') || ')',
              p_seller_id, v_rname, COALESCE(v_sname, 'Vendedor'), p_seller_id, v_rate, v_receipt, current_date, eid);
    END IF;
  END IF;
  IF v_csur_cop > 0 OR v_csur_usd > 0 THEN
    UPDATE cobranza_entregas SET change_cop = NULLIF(COALESCE(change_cop, 0) + v_csur_cop, 0), change_usd = NULLIF(COALESCE(change_usd, 0) + v_csur_usd, 0) WHERE id = eid;
    INSERT INTO petty_cash_receipt_counters (user_id, last_number) VALUES (ctx.target_user_id, 1)
      ON CONFLICT (user_id) DO UPDATE SET last_number = petty_cash_receipt_counters.last_number + 1 RETURNING last_number INTO v_receipt;
    INSERT INTO petty_cash_movements (user_id, type, currency, amount, concept, seller_id, delivered_by, delivered_by_seller_id, received_by,
                                      exchange_rate, receipt_number, movement_date, entrega_id)
    VALUES (ctx.target_user_id, 'ingreso', 'COP', v_scop,
            'Sobrante de la entrega (COP ' || to_char(v_scop, 'FM999999990') || ') devuelto como vuelto en ' ||
              CASE WHEN v_csur_usd > 0 AND v_csur_cop > 0 THEN 'dólares y pesos' WHEN v_csur_usd > 0 THEN 'dólares' ELSE 'pesos' END,
            p_seller_id, COALESCE(v_sname, 'Vendedor'), p_seller_id, v_rname, NULL, v_receipt, current_date, eid);
    IF v_csur_usd > 0 THEN
      INSERT INTO petty_cash_receipt_counters (user_id, last_number) VALUES (ctx.target_user_id, 1)
        ON CONFLICT (user_id) DO UPDATE SET last_number = petty_cash_receipt_counters.last_number + 1 RETURNING last_number INTO v_receipt;
      INSERT INTO petty_cash_movements (user_id, type, currency, amount, concept, seller_id, delivered_by, received_by, received_by_seller_id,
                                        exchange_rate, receipt_number, movement_date, entrega_id)
      VALUES (ctx.target_user_id, 'retiro', 'USD', v_csur_usd,
              'Vuelto en dólares a ' || COALESCE(v_sname, 'vendedor') || ' por COP ' || to_char(v_scop, 'FM999999990') || ' de más en su entrega (tasa ' || to_char(v_rate, 'FM999999990.##') || ')',
              p_seller_id, v_rname, COALESCE(v_sname, 'Vendedor'), p_seller_id, NULL, v_receipt, current_date, eid);
    END IF;
    IF v_csur_cop > 0 THEN
      INSERT INTO petty_cash_receipt_counters (user_id, last_number) VALUES (ctx.target_user_id, 1)
        ON CONFLICT (user_id) DO UPDATE SET last_number = petty_cash_receipt_counters.last_number + 1 RETURNING last_number INTO v_receipt;
      INSERT INTO petty_cash_movements (user_id, type, currency, amount, concept, seller_id, delivered_by, received_by, received_by_seller_id,
                                        exchange_rate, receipt_number, movement_date, entrega_id)
      VALUES (ctx.target_user_id, 'retiro', 'COP', v_csur_cop,
              'Vuelto en pesos a ' || COALESCE(v_sname, 'vendedor') || ' por COP ' || to_char(v_scop, 'FM999999990') || ' de más en su entrega',
              p_seller_id, v_rname, COALESCE(v_sname, 'Vendedor'), p_seller_id, NULL, v_receipt, current_date, eid);
    END IF;
  END IF;
  IF exp_usd - cnt_usd > 0.009 THEN
    INSERT INTO seller_cash_debts (user_id, seller_id, entrega_id, currency, amount, note) VALUES (ctx.target_user_id, p_seller_id, eid, 'USD', round(exp_usd - cnt_usd, 2), NULLIF(btrim(p_note), ''));
  END IF;
  IF exp_cop - cnt_cop > 0.009 THEN
    INSERT INTO seller_cash_debts (user_id, seller_id, entrega_id, currency, amount, note) VALUES (ctx.target_user_id, p_seller_id, eid, 'COP', round(exp_cop - cnt_cop, 2), NULLIF(btrim(p_note), ''));
  END IF;
  RETURN jsonb_build_object('entrega_id', eid, 'expected', jsonb_build_object('USD', exp_usd, 'COP', exp_cop),
                            'counted', jsonb_build_object('USD', cnt_usd, 'COP', cnt_cop), 'pagos', array_length(p_pago_ids, 1), 'change_cop', v_tcop, 'change_usd', v_tusd);
END; $function$;
GRANT EXECUTE ON FUNCTION public.receive_cobranza_delivery(bigint, bigint[], jsonb, text, boolean, jsonb, numeric, numeric, numeric, numeric) TO authenticated;
