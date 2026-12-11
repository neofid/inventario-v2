-- Caja: el ingreso de efectivo cobrado muestra cada factura con su monto y si es pago total o abono.

-- Facturas que cubre un cobro, con el monto aplicado a cada una y si la cancela o es un abono (con el saldo que queda).
-- p_after = false: se llama antes de acreditar el pago (concepto del ingreso en Caja); true: con el pago ya acreditado (saldo actual).
CREATE OR REPLACE FUNCTION public.cobranza_invoices_detail(p_pago_id bigint, p_after boolean DEFAULT false)
RETURNS text
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
  WITH t AS (
    SELECT COALESCE(x.sale_number::text, a.cuenta_id::text) AS sn, a.id AS ord, a.amount_usd AS amt,
           round(CASE WHEN p_after THEN x.total_amount - x.paid_amount ELSE x.total_amount - x.paid_amount - a.amount_usd END, 2) AS saldo
      FROM cobranza_pago_aplicaciones a JOIN cuentas_por_cobrar x ON x.id = a.cuenta_id
     WHERE a.pago_id = p_pago_id AND a.cuenta_id IS NOT NULL)
  SELECT COALESCE(
    (SELECT CASE WHEN count(*) > 1 THEN 'facturas: ' ELSE 'factura ' END ||
            string_agg('#' || t.sn || ' $' || to_char(t.amt, 'FM999999990.00') ||
                       CASE WHEN t.saldo <= 0.005 THEN ' (cancela la factura)' ELSE ' (abono, saldo $' || to_char(t.saldo, 'FM999999990.00') || ')' END,
                       ' + ' ORDER BY t.ord)
       FROM t HAVING count(*) > 0),
    cobranza_invoices_label(p_pago_id))
$function$;

CREATE OR REPLACE FUNCTION public.receive_cobranza_delivery(p_seller_id bigint, p_pago_ids bigint[], p_counted jsonb, p_note text DEFAULT NULL::text, p_accept_difference boolean DEFAULT false, p_breakdown jsonb DEFAULT NULL::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; manage boolean; k text; d record; bsum numeric; pg record; exp_usd numeric := 0; exp_cop numeric := 0; cnt_usd numeric; cnt_cop numeric;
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
  IF (abs(cnt_usd - exp_usd) > 0.009 OR abs(cnt_cop - exp_cop) > 0.009) THEN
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
  IF exp_usd - cnt_usd > 0.009 THEN
    INSERT INTO seller_cash_debts (user_id, seller_id, entrega_id, currency, amount, note) VALUES (ctx.target_user_id, p_seller_id, eid, 'USD', round(exp_usd - cnt_usd, 2), NULLIF(btrim(p_note), ''));
  END IF;
  IF exp_cop - cnt_cop > 0.009 THEN
    INSERT INTO seller_cash_debts (user_id, seller_id, entrega_id, currency, amount, note) VALUES (ctx.target_user_id, p_seller_id, eid, 'COP', round(exp_cop - cnt_cop, 2), NULLIF(btrim(p_note), ''));
  END IF;
  RETURN jsonb_build_object('entrega_id', eid, 'expected', jsonb_build_object('USD', exp_usd, 'COP', exp_cop),
                            'counted', jsonb_build_object('USD', cnt_usd, 'COP', cnt_cop), 'pagos', array_length(p_pago_ids, 1));
END; $function$;

-- Ingresos de Caja ya registrados: se les agrega el detalle por factura (con respaldo del texto anterior).
CREATE TABLE IF NOT EXISTS public.petty_cash_concept_bak_detalle (id bigint PRIMARY KEY, concept text, saved_at timestamptz DEFAULT now());
INSERT INTO public.petty_cash_concept_bak_detalle (id, concept)
  SELECT m.id, m.concept FROM petty_cash_movements m JOIN cobranza_pagos pg ON pg.caja_movement_id = m.id
   WHERE m.concept ~ '^Cobranza facturas? #' ON CONFLICT (id) DO NOTHING;
UPDATE petty_cash_movements m SET concept = regexp_replace(m.concept, '^Cobranza facturas? #[^·]*', 'Cobranza ' || cobranza_invoices_detail(pg.id, true) || ' ')
  FROM cobranza_pagos pg WHERE pg.caja_movement_id = m.id AND m.concept ~ '^Cobranza facturas? #';
