-- Recibir efectivo del vendedor comparando el VALOR TOTAL (dólares + pesos a la tasa del día), no moneda por moneda.
-- · Sobrante de hasta $2: se acepta sin nota. Más de $2: hay que dar vuelto (o aceptar con nota).
-- · Faltante: cualquier faltante pide nota y queda como deuda del vendedor en dólares.
-- · La caja queda con lo que realmente entró: la diferencia en cada moneda se registra como "ajuste de la entrega".
DROP FUNCTION IF EXISTS public.receive_cobranza_delivery(bigint, bigint[], jsonb, text, boolean, jsonb, numeric, numeric, numeric, numeric);
DROP FUNCTION IF EXISTS public.receive_cobranza_delivery(bigint, bigint[], jsonb, text, boolean, jsonb, numeric, numeric);
CREATE OR REPLACE FUNCTION public.receive_cobranza_delivery(p_seller_id bigint, p_pago_ids bigint[], p_counted jsonb, p_note text DEFAULT NULL::text, p_accept_difference boolean DEFAULT false, p_breakdown jsonb DEFAULT NULL::jsonb, p_change_cop numeric DEFAULT NULL::numeric, p_change_usd numeric DEFAULT NULL::numeric)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; manage boolean; k text; bsum numeric; pg record; exp_usd numeric := 0; exp_cop numeric := 0; cnt_usd numeric; cnt_cop numeric;
        v_rate numeric; v_du numeric; v_dc numeric; v_diff numeric; v_legacy boolean; v_match boolean; v_tol constant numeric := 2;
        v_change numeric := 0; v_change_usd numeric := 0; v_rest numeric := 0; v_delta numeric; cur text;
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
  SELECT r.cop_rate INTO v_rate FROM cobranza_rates_for(ctx.target_user_id) r;
  v_legacy := v_rate IS NULL OR v_rate <= 0;
  v_du := round(cnt_usd - exp_usd, 2);
  v_dc := round(cnt_cop - exp_cop, 2);
  IF v_legacy AND abs(v_dc) > 0.009 THEN RAISE EXCEPTION 'No hay tasa en pesos configurada: no se puede comparar el efectivo en pesos'; END IF;
  -- diferencia de valor: dólares de más/menos + pesos de más/menos convertidos a la tasa del día
  v_diff := CASE WHEN v_legacy THEN v_du ELSE round(v_du + v_dc / v_rate, 2) END;

  -- vuelto del sobrante (más de $2): en pesos (múltiplos de 50), en dólares enteros o combinado
  IF COALESCE(p_change_cop, 0) > 0 OR COALESCE(p_change_usd, 0) > 0 THEN
    IF v_diff <= v_tol THEN RAISE EXCEPTION 'No sobra dinero para dar vuelto (el sobrante hasta $% se acepta sin vuelto)', v_tol; END IF;
    v_change_usd := COALESCE(p_change_usd, 0);
    IF v_change_usd > 0 AND (v_change_usd <> floor(v_change_usd) OR v_change_usd > v_diff + 0.009) THEN
      RAISE EXCEPTION 'El vuelto en dólares debe ser en dólares enteros y no puede pasar de lo que sobra ($%)', floor(v_diff);
    END IF;
    IF COALESCE(p_change_cop, 0) > 0 THEN
      IF v_legacy THEN RAISE EXCEPTION 'No hay tasa en pesos configurada'; END IF;
      IF mod(p_change_cop, 50) <> 0 THEN RAISE EXCEPTION 'El vuelto en pesos debe ser en múltiplos de 50'; END IF;
      v_rest := round(p_change_cop / v_rate, 2);
      IF v_diff - v_change_usd - v_rest >= 1 THEN
        RAISE EXCEPTION 'Falta devolver $% del sobrante: da más dólares o más pesos', round(v_diff - v_change_usd - v_rest, 2);
      END IF;
      IF v_rest - (v_diff - v_change_usd) > 50.0 / v_rate + 0.009 THEN
        RAISE EXCEPTION 'Estás devolviendo de más: sobran $% y el vuelto vale $%', v_diff, round(v_change_usd + v_rest, 2);
      END IF;
      v_change := p_change_cop;
    ELSE
      v_rest := round(v_diff - v_change_usd, 2);
      IF v_rest >= 1 THEN RAISE EXCEPTION 'Falta devolver $% del sobrante: da más dólares o el resto en pesos', v_rest; END IF;
    END IF;
  END IF;
  -- detalle de billetes y monedas del vuelto (si viene): cada moneda debe sumar lo que se devuelve
  IF (v_change_usd > 0 OR v_change > 0) AND p_breakdown IS NOT NULL AND jsonb_typeof(p_breakdown->'vuelto') = 'object' THEN
    IF v_change_usd > 0 THEN
      SELECT COALESCE(sum((e.key)::numeric * (e.value)::numeric), 0) INTO bsum FROM jsonb_each_text(COALESCE(p_breakdown->'vuelto'->'USD', '{}'::jsonb)) e;
      IF abs(bsum - v_change_usd) > 0.009 THEN RAISE EXCEPTION 'El detalle de billetes del vuelto en dólares no suma $%', v_change_usd; END IF;
    END IF;
    IF v_change > 0 THEN
      SELECT COALESCE(sum((e.key)::numeric * (e.value)::numeric), 0) INTO bsum FROM jsonb_each_text(COALESCE(p_breakdown->'vuelto'->'COP', '{}'::jsonb)) e;
      IF abs(bsum - v_change) > 0.009 THEN RAISE EXCEPTION 'El detalle de billetes y monedas del vuelto en pesos no suma COP %', v_change; END IF;
    END IF;
  END IF;
  IF cnt_usd + cnt_cop <= 0 THEN RAISE EXCEPTION 'Cuenta los billetes que entrega el vendedor'; END IF;
  -- el conteo de billetes de cada moneda debe sumar lo contado
  FOREACH k IN ARRAY ARRAY['USD', 'COP'] LOOP
    IF (CASE k WHEN 'USD' THEN cnt_usd ELSE cnt_cop END) > 0 THEN
      IF p_breakdown IS NULL OR jsonb_typeof(p_breakdown->k) IS DISTINCT FROM 'object' OR p_breakdown->k = '{}'::jsonb THEN
        RAISE EXCEPTION 'Cuenta los billetes de % y escribe cuántos hay de cada denominación', k;
      END IF;
      SELECT COALESCE(sum((e.key)::numeric * (e.value)::numeric), 0) INTO bsum FROM jsonb_each_text(p_breakdown->k) e;
      IF abs(bsum - (CASE k WHEN 'USD' THEN cnt_usd ELSE cnt_cop END)) > 0.009 THEN
        RAISE EXCEPTION 'El detalle de billetes de % no suma lo contado', k;
      END IF;
    END IF;
  END LOOP;
  -- ¿cuadra? valor total dentro de [0, +$2] o con vuelto dado; cualquier otra diferencia pide nota
  v_match := (v_change > 0 OR v_change_usd > 0 OR (v_diff >= -0.009 AND v_diff <= v_tol + 0.009));
  IF NOT v_match THEN
    IF NOT p_accept_difference THEN
      RAISE EXCEPTION 'La suma contada no coincide. Esperado: USD % / COP % · Contado: USD % / COP % · Diferencia de valor: $%', exp_usd, exp_cop, cnt_usd, cnt_cop, v_diff;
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

  -- ajuste de la entrega: la caja queda con lo que realmente entró en cada moneda (cambio entre monedas, sobrante o faltante)
  FOREACH cur IN ARRAY ARRAY['USD', 'COP'] LOOP
    v_delta := CASE cur WHEN 'USD' THEN v_du ELSE v_dc END;
    IF abs(v_delta) > 0.009 THEN
      INSERT INTO petty_cash_receipt_counters (user_id, last_number) VALUES (ctx.target_user_id, 1)
        ON CONFLICT (user_id) DO UPDATE SET last_number = petty_cash_receipt_counters.last_number + 1 RETURNING last_number INTO v_receipt;
      INSERT INTO petty_cash_movements (user_id, type, currency, amount, concept, seller_id, delivered_by, delivered_by_seller_id, received_by, received_by_seller_id,
                                        exchange_rate, receipt_number, movement_date, entrega_id)
      VALUES (ctx.target_user_id, CASE WHEN v_delta > 0 THEN 'ingreso' ELSE 'retiro' END, cur, abs(v_delta),
              'Ajuste de la entrega · ' ||
                CASE WHEN v_du * v_dc < 0 THEN 'cambio entre monedas' WHEN v_delta > 0 THEN 'sobrante' ELSE 'faltante' END ||
                ' en ' || CASE cur WHEN 'USD' THEN 'dólares' ELSE 'pesos' END || ' (' || CASE WHEN v_delta > 0 THEN '+' ELSE '-' END || to_char(abs(v_delta), 'FM999999990.00') || ')' ||
                CASE WHEN NOT v_legacy THEN ' · tasa ' || to_char(v_rate, 'FM999999990.##') ELSE '' END,
              p_seller_id,
              CASE WHEN v_delta > 0 THEN COALESCE(v_sname, 'Vendedor') ELSE v_rname END,
              CASE WHEN v_delta > 0 THEN p_seller_id END,
              CASE WHEN v_delta > 0 THEN v_rname ELSE COALESCE(v_sname, 'Vendedor') END,
              CASE WHEN v_delta > 0 THEN NULL ELSE p_seller_id END,
              CASE WHEN cur = 'USD' OR v_legacy THEN NULL ELSE v_rate END, v_receipt, current_date, eid);
    END IF;
  END LOOP;

  -- vuelto que se entrega al vendedor
  IF v_change > 0 OR v_change_usd > 0 THEN
    UPDATE cobranza_entregas SET change_cop = NULLIF(v_change, 0), change_usd = NULLIF(v_change_usd, 0) WHERE id = eid;
    IF v_change_usd > 0 THEN
      INSERT INTO petty_cash_receipt_counters (user_id, last_number) VALUES (ctx.target_user_id, 1)
        ON CONFLICT (user_id) DO UPDATE SET last_number = petty_cash_receipt_counters.last_number + 1 RETURNING last_number INTO v_receipt;
      INSERT INTO petty_cash_movements (user_id, type, currency, amount, concept, seller_id, delivered_by, received_by, received_by_seller_id,
                                        exchange_rate, receipt_number, movement_date, entrega_id)
      VALUES (ctx.target_user_id, 'retiro', 'USD', v_change_usd,
              'Vuelto en dólares a ' || COALESCE(v_sname, 'vendedor') || ' por $' || to_char(v_diff, 'FM999990.00') || ' de más en su entrega',
              p_seller_id, v_rname, COALESCE(v_sname, 'Vendedor'), p_seller_id, NULL, v_receipt, current_date, eid);
    END IF;
    IF v_change > 0 THEN
      INSERT INTO petty_cash_receipt_counters (user_id, last_number) VALUES (ctx.target_user_id, 1)
        ON CONFLICT (user_id) DO UPDATE SET last_number = petty_cash_receipt_counters.last_number + 1 RETURNING last_number INTO v_receipt;
      INSERT INTO petty_cash_movements (user_id, type, currency, amount, concept, seller_id, delivered_by, received_by, received_by_seller_id,
                                        exchange_rate, receipt_number, movement_date, entrega_id)
      VALUES (ctx.target_user_id, 'retiro', 'COP', v_change,
              'Vuelto en pesos a ' || COALESCE(v_sname, 'vendedor') || ' por $' || to_char(v_diff, 'FM999990.00') || ' de más en su entrega (tasa ' || to_char(v_rate, 'FM999999990.##') || ')',
              p_seller_id, v_rname, COALESCE(v_sname, 'Vendedor'), p_seller_id, v_rate, v_receipt, current_date, eid);
    END IF;
  END IF;

  -- faltante de valor: deuda del vendedor en dólares
  IF v_diff < -0.009 THEN
    INSERT INTO seller_cash_debts (user_id, seller_id, entrega_id, currency, amount, note)
    VALUES (ctx.target_user_id, p_seller_id, eid, 'USD', round(-v_diff, 2), NULLIF(btrim(p_note), ''));
  END IF;
  RETURN jsonb_build_object('entrega_id', eid, 'expected', jsonb_build_object('USD', exp_usd, 'COP', exp_cop),
                            'counted', jsonb_build_object('USD', cnt_usd, 'COP', cnt_cop), 'pagos', array_length(p_pago_ids, 1),
                            'diff_usd', v_diff, 'change_cop', v_change, 'change_usd', v_change_usd);
END; $function$;
GRANT EXECUTE ON FUNCTION public.receive_cobranza_delivery(bigint, bigint[], jsonb, text, boolean, jsonb, numeric, numeric) TO authenticated;
