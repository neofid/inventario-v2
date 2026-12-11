-- Pago adelantado: el vendedor (u Oficina) recibe un pago de un cliente que no tiene factura abierta.
-- Se registra como cobro sin factura (cobranzas.cuenta_id vacío); al confirmarse (o recibirse el efectivo) queda como saldo a favor del cliente
-- y se aplica solo a la próxima factura a crédito (igual que cualquier excedente).
ALTER TABLE public.cobranzas ALTER COLUMN cuenta_id DROP NOT NULL;

DROP FUNCTION IF EXISTS public.register_cobranza_multi(bigint[], jsonb, text);
CREATE OR REPLACE FUNCTION public.register_cobranza_multi(p_cuenta_ids bigint[], p_pagos jsonb, p_note text DEFAULT NULL::text, p_client_id bigint DEFAULT NULL::bigint)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; cu record; rt record; ap record; cid bigint; el jsonb; ord int;
  v_method text; v_cur text; v_amt numeric; v_rate numeric; v_usd numeric; v_photos text[]; v_status text; pid bigint;
  v_ref text; v_pdate date; v_det numeric; v_hashes text[]; v_mis boolean; v_dup text; v_sender text; v_detcur text;
  v_seller bigint; v_sname text; v_client bigint; n int := 0; v_multi boolean;
  inv_ids bigint[] := '{}'; inv_left numeric[] := '{}'; due numeric := 0; bal numeric; pend numeric;
  pg_ids bigint[] := '{}'; pg_left numeric[] := '{}';
  total_new numeric := 0; fav_total numeric := 0; credit_avail numeric := 0;
  i int; j int; take numeric; v_abono bigint; adv record;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.seller_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR NOT (ctx.role IN ('vendedor', 'oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['cxc']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF (p_cuenta_ids IS NULL OR array_length(p_cuenta_ids, 1) IS NULL) AND p_client_id IS NULL THEN RAISE EXCEPTION 'Elige al menos una factura'; END IF;
  IF p_pagos IS NULL OR jsonb_array_length(p_pagos) = 0 THEN RAISE EXCEPTION 'Agrega al menos un pago'; END IF;
  -- el vendedor siempre fotografía los billetes que recibe en efectivo
  IF ctx.role = 'vendedor' AND EXISTS (SELECT 1 FROM jsonb_array_elements(p_pagos) e
        WHERE e->>'method' = 'efectivo' AND jsonb_array_length(COALESCE(e->'photos', '[]'::jsonb)) = 0) THEN
    RAISE EXCEPTION 'La foto de los billetes es obligatoria en los cobros en efectivo';
  END IF;
  SELECT * INTO rt FROM cobranza_rates_for(ctx.target_user_id);

  FOR cu IN SELECT * FROM cuentas_por_cobrar WHERE id = ANY(p_cuenta_ids) AND user_id = ctx.target_user_id ORDER BY issue_date, id LOOP
    n := n + 1;
    IF cu.status = 'pagado' THEN RAISE EXCEPTION 'La factura #% ya esta pagada', COALESCE(cu.sale_number::text, cu.id::text); END IF;
    IF ctx.role = 'vendedor' AND NOT (cu.seller_id = ctx.seller_id OR cu.client_id IN
         (SELECT c.id FROM clients c WHERE c.user_id = ctx.target_user_id AND c.seller_id = ctx.seller_id)) THEN
      RAISE EXCEPTION 'La factura #% no es de tus clientes', COALESCE(cu.sale_number::text, cu.id::text);
    END IF;
    IF n = 1 THEN v_client := cu.client_id;
    ELSIF cu.client_id IS DISTINCT FROM v_client THEN RAISE EXCEPTION 'Las facturas deben ser del mismo cliente'; END IF;
    SELECT COALESCE(sum(a.amount_usd), 0) INTO pend FROM cobranza_pago_aplicaciones a JOIN cobranza_pagos p ON p.id = a.pago_id
     WHERE a.cuenta_id = cu.id AND p.status = 'por_confirmar';
    bal := (cu.total_amount - cu.paid_amount) - pend;
    IF bal <= 0.005 THEN
      RAISE EXCEPTION 'La factura #% no tiene saldo por cobrar (ya tiene pagos por confirmar)', COALESCE(cu.sale_number::text, cu.id::text);
    END IF;
    inv_ids := inv_ids || cu.id; inv_left := inv_left || bal; due := due + bal;
    IF v_seller IS NULL THEN v_seller := COALESCE(cu.seller_id, (SELECT c.seller_id FROM clients c WHERE c.id = cu.client_id), ctx.seller_id); END IF;
  END LOOP;
  IF n <> COALESCE(array_length(p_cuenta_ids, 1), 0) THEN RAISE EXCEPTION 'Alguna factura no se encontro o esta repetida'; END IF;
  -- pago adelantado: sin facturas, solo el cliente; todo el dinero queda como saldo a favor cuando se confirme
  IF n = 0 THEN
    SELECT c.id, c.seller_id INTO adv FROM clients c WHERE c.id = p_client_id AND c.user_id = ctx.target_user_id;
    IF adv.id IS NULL THEN RAISE EXCEPTION 'Cliente no encontrado'; END IF;
    IF ctx.role = 'vendedor' AND adv.seller_id IS DISTINCT FROM ctx.seller_id THEN RAISE EXCEPTION 'Ese cliente no es tuyo'; END IF;
    v_client := adv.id;
    v_seller := COALESCE(adv.seller_id, ctx.seller_id);
  END IF;
  v_multi := n > 1;
  SELECT name INTO v_sname FROM sellers WHERE id = v_seller;
  IF v_client IS NOT NULL THEN
    SELECT COALESCE(sum(amount_usd), 0) INTO credit_avail FROM client_credits WHERE user_id = ctx.target_user_id AND client_id = v_client;
  END IF;

  INSERT INTO cobranzas (user_id, seller_id, client_id, cuenta_id, created_by, note)
  VALUES (ctx.target_user_id, v_seller, v_client, inv_ids[1], auth.uid(), NULLIF(btrim(p_note), '')) RETURNING id INTO cid;

  -- primero el saldo a favor, despues los demas pagos
  FOR ord IN 1..2 LOOP
    FOR el IN SELECT * FROM jsonb_array_elements(p_pagos) LOOP
      v_method := el->>'method';
      IF (ord = 1) <> (v_method = 'saldo_favor') THEN CONTINUE; END IF;
      v_cur := upper(el->>'currency'); v_amt := (el->>'amount')::numeric;
      SELECT COALESCE(array_agg(x), '{}') INTO v_photos FROM jsonb_array_elements_text(COALESCE(el->'photos', '[]'::jsonb)) x;
      IF v_amt IS NULL OR v_amt <= 0 THEN RAISE EXCEPTION 'Monto invalido'; END IF;
      IF v_method NOT IN ('efectivo','zelle','binance_pay','transferencia_ves','bancolombia','otro','saldo_favor') THEN RAISE EXCEPTION 'Metodo de pago invalido'; END IF;
      IF v_method = 'efectivo' AND v_cur NOT IN ('USD','COP') THEN RAISE EXCEPTION 'El efectivo es en dolares o pesos'; END IF;
      IF v_method IN ('zelle','binance_pay','saldo_favor') THEN v_cur := 'USD'; END IF;
      IF v_method = 'transferencia_ves' THEN v_cur := 'VES'; END IF;
      IF v_method = 'bancolombia' THEN v_cur := 'COP'; END IF;  -- Bancolombia siempre es en pesos
      IF v_cur NOT IN ('USD','COP','VES') THEN RAISE EXCEPTION 'Moneda invalida'; END IF;
      v_ref := NULL; v_pdate := NULL; v_det := NULL; v_hashes := '{}'; v_mis := false; v_sender := NULL;
      IF v_method <> 'saldo_favor' THEN
        -- la foto o el comprobante es opcional (solo se limita a 3)
        IF array_length(v_photos, 1) > 3 THEN RAISE EXCEPTION 'Maximo 3 fotos por pago'; END IF;
      END IF;
      IF v_method NOT IN ('efectivo', 'saldo_favor') THEN
        v_ref := NULLIF(btrim(el->>'reference'), '');
        v_pdate := NULLIF(el->>'proof_date', '')::date;
        v_sender := NULLIF(btrim(el->>'sender_name'), '');
        IF v_method = 'zelle' AND (v_sender IS NULL OR length(v_sender) < 3) THEN
          RAISE EXCEPTION 'Escribe quien envia el Zelle (nombre del titular que hizo el pago)';
        END IF;
        v_det := NULLIF(el->>'detected_amount', '')::numeric;
        v_detcur := upper(NULLIF(btrim(el->>'detected_currency'), ''));
        -- el comprobante debe corresponder al metodo: Bs = transferencia en Bs, USDT = Binance Pay, $ = Zelle
        IF v_detcur IS NOT NULL THEN
          IF v_method = 'zelle' AND v_detcur = 'VES' THEN
            RAISE EXCEPTION 'El comprobante esta en bolivares (Bs) pero el metodo es Zelle. Elige Transferencia en Bs.';
          ELSIF v_method = 'zelle' AND v_detcur = 'USDT' THEN
            RAISE EXCEPTION 'El comprobante dice USDT pero el metodo es Zelle. Elige Binance Pay.';
          ELSIF v_method = 'binance_pay' AND v_detcur = 'VES' THEN
            RAISE EXCEPTION 'El comprobante esta en bolivares (Bs) pero el metodo es Binance Pay. Elige Transferencia en Bs.';
          ELSIF v_method = 'transferencia_ves' AND v_detcur IN ('USD', 'USDT') THEN
            RAISE EXCEPTION 'El comprobante esta en dolares pero el metodo es Transferencia en Bs. Elige Zelle o Binance Pay.';
          ELSIF v_method = 'bancolombia' AND v_detcur IN ('VES', 'USDT') THEN
            RAISE EXCEPTION 'El comprobante no parece ser de Bancolombia (esta en %). Elige el metodo que corresponde.', v_detcur;
          END IF;
        END IF;
        SELECT COALESCE(array_agg(x), '{}') INTO v_hashes FROM jsonb_array_elements_text(COALESCE(el->'photo_hashes', '[]'::jsonb)) x;
        IF v_ref IS NULL OR length(v_ref) < 4 THEN
          RAISE EXCEPTION 'Escribe la referencia del comprobante (numero de confirmacion, memo o id). Si el banco no la ofrece, escribe una que identifique el pago.';
        END IF;
        v_dup := check_cobranza_proof_for(ctx.target_user_id, v_method, v_ref, v_hashes);
        IF v_dup IS NOT NULL THEN RAISE EXCEPTION '%', v_dup; END IF;
        IF v_det IS NOT NULL AND v_det < v_amt - 0.009 THEN
          RAISE EXCEPTION 'El comprobante dice % y estas cobrando %. Un comprobante por menos de lo cobrado no se acepta: carga otro comprobante o corrige el monto.', v_det, v_amt;
        END IF;
        IF v_det IS NOT NULL AND v_det > v_amt + 0.009 THEN v_mis := true; END IF;
      END IF;
      IF v_cur = 'USD' THEN v_rate := 1;
      ELSIF v_cur = 'COP' THEN v_rate := rt.cop_rate;
      ELSE v_rate := rt.ves_rate; END IF;
      IF v_rate IS NULL OR v_rate <= 0 THEN RAISE EXCEPTION 'No hay tasa de cambio para %', v_cur; END IF;
      v_usd := round(v_amt / v_rate, 2);
      total_new := total_new + v_usd;
      IF v_method = 'saldo_favor' THEN fav_total := fav_total + v_usd; END IF;
      v_status := CASE v_method WHEN 'efectivo' THEN 'en_transito' WHEN 'saldo_favor' THEN 'confirmado' ELSE 'por_confirmar' END;
      IF NULLIF(el->>'account_id', '') IS NOT NULL AND NOT EXISTS (SELECT 1 FROM payment_accounts pa WHERE pa.id = (el->>'account_id')::int AND pa.user_id = ctx.target_user_id AND pa.active) THEN
        RAISE EXCEPTION 'Esa cuenta no esta disponible';
      END IF;
      INSERT INTO cobranza_pagos (cobranza_id, user_id, method, currency, amount, rate, amount_usd, photos, status,
                                  reference, proof_date, detected_amount, photo_hashes, mismatch, sender_name, detected_currency, method_id, account_id, hold_confirm)
      VALUES (cid, ctx.target_user_id, v_method, v_cur, v_amt, v_rate, v_usd, v_photos, v_status,
              v_ref, v_pdate, v_det, v_hashes, v_mis, v_sender, v_detcur, NULLIF(el->>'method_id', '')::int, NULLIF(el->>'account_id', '')::int, COALESCE((el->>'confirmed') = 'false', false)) RETURNING id INTO pid;
      IF v_method = 'saldo_favor' THEN
        UPDATE cobranza_pagos SET reviewed_by = auth.uid(), reviewed_at = now() WHERE id = pid;
      END IF;
      pg_ids := pg_ids || pid; pg_left := pg_left || v_usd;
    END LOOP;
  END LOOP;

  IF fav_total > credit_avail + 0.005 THEN
    RAISE EXCEPTION 'El saldo a favor disponible ($ %) no alcanza para usar $ %', round(credit_avail, 2), round(fav_total, 2);
  END IF;
  -- pago menor al total: se aplica como abono desde la factura mas antigua

  -- reparto: la factura mas antigua primero
  FOR j IN 1..n LOOP
    FOR i IN 1..array_length(pg_ids, 1) LOOP
      EXIT WHEN inv_left[j] <= 0.004;
      take := least(pg_left[i], inv_left[j]);
      IF take > 0.004 THEN
        INSERT INTO cobranza_pago_aplicaciones (pago_id, cuenta_id, amount_usd) VALUES (pg_ids[i], inv_ids[j], take);
        pg_left[i] := pg_left[i] - take; inv_left[j] := inv_left[j] - take;
      END IF;
    END LOOP;
  END LOOP;
  -- lo que sobra queda como saldo a favor del cliente (cuando el dinero se confirme)
  FOR i IN 1..array_length(pg_ids, 1) LOOP
    IF pg_left[i] > 0.004 THEN
      IF (SELECT method FROM cobranza_pagos WHERE id = pg_ids[i]) = 'saldo_favor' THEN
        RAISE EXCEPTION 'No uses mas saldo a favor del que necesitas';
      END IF;
      IF v_client IS NULL THEN RAISE EXCEPTION 'La factura no tiene cliente: no se puede dejar saldo a favor'; END IF;
      INSERT INTO cobranza_pago_aplicaciones (pago_id, cuenta_id, amount_usd) VALUES (pg_ids[i], NULL, round(pg_left[i], 2));
    END IF;
  END LOOP;

  -- efectivo y saldo a favor descuentan la deuda de inmediato
  FOR ap IN SELECT a.id, a.pago_id, a.cuenta_id, a.amount_usd, p.method, p.amount, p.currency
              FROM cobranza_pago_aplicaciones a JOIN cobranza_pagos p ON p.id = a.pago_id
             WHERE p.cobranza_id = cid AND a.cuenta_id IS NOT NULL AND p.method IN ('efectivo', 'saldo_favor') ORDER BY a.id LOOP
    IF ap.method = 'efectivo' THEN
      v_abono := apply_cpc_abono(ap.cuenta_id, ap.amount_usd, 'Cobranza en transito · ' || COALESCE(v_sname, 'vendedor') || ' · ' || ap.amount || ' ' || ap.currency
                                 || CASE WHEN v_multi THEN ' · pago que cubre varias facturas' ELSE '' END);
    ELSE
      v_abono := apply_cpc_abono(ap.cuenta_id, ap.amount_usd, 'Saldo a favor aplicado');
      INSERT INTO client_credits (user_id, client_id, amount_usd, kind, pago_id, cuenta_id, note)
      VALUES (ctx.target_user_id, v_client, -ap.amount_usd, 'aplicado', ap.pago_id, ap.cuenta_id, 'Aplicado a la factura');
    END IF;
    UPDATE cobranza_pago_aplicaciones SET abono_id = v_abono WHERE id = ap.id;
    UPDATE cobranza_pagos SET abono_id = COALESCE(abono_id, v_abono) WHERE id = ap.pago_id;
  END LOOP;
  -- los cobros por Binance Pay se confirman solos, sin pasar por Oficina: si el dinero con esa referencia y ese monto ya llegó a la cuenta, se concilia ahora mismo
  -- (si todavía no llegó, la conciliación automática de cada minuto lo hará cuando aparezca)
  IF EXISTS (SELECT 1 FROM cobranza_pagos WHERE cobranza_id = cid AND method = 'binance_pay') THEN
    BEGIN
      PERFORM binance_pay_reconcile(ctx.target_user_id);
    EXCEPTION WHEN OTHERS THEN NULL;
    END;
  END IF;
  RETURN cid;
END $function$;
REVOKE ALL ON FUNCTION public.register_cobranza_multi(bigint[], jsonb, text, bigint) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.register_cobranza_multi(bigint[], jsonb, text, bigint) TO authenticated;

DROP FUNCTION IF EXISTS public.register_cobranza_office(bigint[], jsonb, text);
CREATE OR REPLACE FUNCTION public.register_cobranza_office(p_cuenta_ids bigint[], p_pagos jsonb, p_note text DEFAULT NULL::text, p_client_id bigint DEFAULT NULL::bigint)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
       DECLARE v_can boolean := can_confirm_cobros(); ctx record; cid bigint; pg record; v_receipt integer; mid bigint; v_client text; v_seller text; v_rname text;
       BEGIN
         SELECT ra.role, ra.target_user_id, ra.display_name INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
         IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
         IF NOT (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['cxc']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;
         v_rname := COALESCE(ctx.display_name, 'Oficina');
         -- se registra como siempre (reparto entre facturas, saldo a favor, validaciones)...
         cid := register_cobranza_multi(p_cuenta_ids, p_pagos, p_note, p_client_id);
         -- ...y como lo registra Oficina, se acredita de inmediato: el efectivo entra a Caja y lo demás se confirma en Bancos
         FOR pg IN SELECT p.*, b.client_id, b.seller_id FROM cobranza_pagos p JOIN cobranzas b ON b.id = p.cobranza_id WHERE p.cobranza_id = cid ORDER BY p.id LOOP
           IF pg.method = 'saldo_favor' OR pg.hold_confirm OR NOT v_can THEN CONTINUE; END IF;
           IF pg.method = 'efectivo' THEN
             SELECT name INTO v_client FROM clients WHERE id = pg.client_id;
             SELECT name INTO v_seller FROM sellers WHERE id = pg.seller_id;
             INSERT INTO petty_cash_receipt_counters (user_id, last_number) VALUES (ctx.target_user_id, 1)
               ON CONFLICT (user_id) DO UPDATE SET last_number = petty_cash_receipt_counters.last_number + 1 RETURNING last_number INTO v_receipt;
             INSERT INTO petty_cash_movements (user_id, type, currency, amount, concept, seller_id, delivered_by, delivered_by_seller_id, received_by, exchange_rate, receipt_number, movement_date)
             VALUES (ctx.target_user_id, 'ingreso', pg.currency, pg.amount,
                     'Cobranza ' || cobranza_invoices_label(pg.id) || ' · ' || COALESCE(v_client, 'cliente') || ' · ' || pg.amount || ' ' || pg.currency ||
                       CASE WHEN pg.currency <> 'USD' THEN ' (tasa ' || pg.rate || ' = $' || pg.amount_usd || ')' ELSE '' END,
                     pg.seller_id, COALESCE(v_client, 'Cliente'), NULL, v_rname,
                     CASE WHEN pg.currency = 'USD' THEN NULL ELSE pg.rate END, v_receipt, current_date)
             RETURNING id INTO mid;
             PERFORM cobranza_credit_pago(pg.id);
             UPDATE cobranza_pagos SET status = 'recibido', caja_movement_id = mid, reviewed_by = auth.uid(), reviewed_at = now() WHERE id = pg.id;
           ELSIF (SELECT status FROM cobranza_pagos WHERE id = pg.id) = 'por_confirmar' THEN
             PERFORM confirm_cobranza_pago(pg.id, 'Registrado y confirmado por ' || v_rname);
           END IF;
         END LOOP;
         RETURN cid;
       END; $function$;
REVOKE ALL ON FUNCTION public.register_cobranza_office(bigint[], jsonb, text, bigint) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.register_cobranza_office(bigint[], jsonb, text, bigint) TO authenticated;

CREATE OR REPLACE FUNCTION public.get_role_cobranzas()
 RETURNS TABLE(pago_id bigint, cobranza_id bigint, cuenta_id bigint, sale_number integer, client_id bigint, client_name text, seller_id bigint, seller_name text, method text, currency text, amount numeric, rate numeric, amount_usd numeric, photos text[], status text, note text, created_at timestamp with time zone, reviewed_at timestamp with time zone, reject_reason text, invoice_total numeric, invoice_paid numeric, reference text, proof_date date, detected_amount numeric, mismatch boolean, authorized_note text, invoices jsonb, credit_usd numeric, sender_name text, method_id integer, method_label text, account_id integer, account_label text, source_pago_id bigint, excess_applied jsonb)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
#variable_conflict use_column
DECLARE ctx record; manage boolean;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.seller_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RETURN; END IF;
  manage := ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['cxc']::text[]);
  IF NOT manage AND ctx.role <> 'vendedor' THEN RETURN; END IF;
  RETURN QUERY
  SELECT p.id, b.id, COALESCE(b.cuenta_id, 0), x.sale_number, b.client_id, COALESCE(cl.name, x.client_name), b.seller_id, s.name,
         p.method, p.currency, p.amount, p.rate, p.amount_usd, p.photos, p.status, b.note, p.created_at, p.reviewed_at, p.reject_reason,
         x.total_amount, x.paid_amount, p.reference, p.proof_date, p.detected_amount, p.mismatch, p.authorized_note,
         (SELECT jsonb_agg(jsonb_build_object('cuenta_id', a.cuenta_id, 'sale_number', x2.sale_number, 'usd', a.amount_usd) ORDER BY a.id)
            FROM cobranza_pago_aplicaciones a JOIN cuentas_por_cobrar x2 ON x2.id = a.cuenta_id WHERE a.pago_id = p.id AND a.cuenta_id IS NOT NULL),
         GREATEST(COALESCE((SELECT sum(a.amount_usd) FROM cobranza_pago_aplicaciones a WHERE a.pago_id = p.id AND a.cuenta_id IS NULL), 0)
           - COALESCE((SELECT sum(c2.amount_usd) FROM cobranza_pagos c2 WHERE c2.source_pago_id = p.id), 0), 0),
         p.sender_name, p.method_id, CASE WHEN p.source_pago_id IS NOT NULL THEN 'Excedente de pago' ELSE pm.label END, p.account_id, pa.label,
         p.source_pago_id,
         (SELECT jsonb_agg(jsonb_build_object('cuenta_id', b3.cuenta_id, 'sale_number', x3.sale_number, 'usd', c3.amount_usd) ORDER BY c3.id)
            FROM cobranza_pagos c3 JOIN cobranzas b3 ON b3.id = c3.cobranza_id JOIN cuentas_por_cobrar x3 ON x3.id = b3.cuenta_id WHERE c3.source_pago_id = p.id)
  FROM cobranza_pagos p
  LEFT JOIN payment_methods pm ON pm.id = p.method_id
  LEFT JOIN payment_accounts pa ON pa.id = p.account_id
  JOIN cobranzas b ON b.id = p.cobranza_id
  LEFT JOIN cuentas_por_cobrar x ON x.id = b.cuenta_id
  LEFT JOIN clients cl ON cl.id = b.client_id
  LEFT JOIN sellers s ON s.id = b.seller_id
  WHERE p.user_id = ctx.target_user_id AND (manage OR b.seller_id = ctx.seller_id)
  ORDER BY p.created_at DESC
  LIMIT 800;
END; $function$;

CREATE OR REPLACE FUNCTION public.cobranza_invoices_label(p_pago_id bigint)
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT COALESCE(
    (SELECT CASE WHEN count(*) > 1 THEN 'facturas #' || string_agg(t.sn, ', #' ORDER BY t.ord) ELSE 'factura #' || max(t.sn) END
       FROM (SELECT COALESCE(x.sale_number::text, a.cuenta_id::text) AS sn, a.id AS ord
               FROM cobranza_pago_aplicaciones a JOIN cuentas_por_cobrar x ON x.id = a.cuenta_id
              WHERE a.pago_id = p_pago_id AND a.cuenta_id IS NOT NULL) t HAVING count(*) > 0),
    (SELECT 'factura #' || COALESCE(x.sale_number::text, b.cuenta_id::text)
       FROM cobranza_pagos p JOIN cobranzas b ON b.id = p.cobranza_id JOIN cuentas_por_cobrar x ON x.id = b.cuenta_id WHERE p.id = p_pago_id),
    'pago adelantado (saldo a favor)')
$function$;

CREATE OR REPLACE FUNCTION public.bank_movement_on_pago_insert()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
       DECLARE pg record;
       BEGIN
         pg := NEW;
         IF pg.status = 'por_confirmar' AND pg.method IN ('zelle', 'transferencia_ves', 'bancolombia') THEN
           INSERT INTO bank_movements (user_id, account, type, currency, amount, rate, amount_usd, concept, pago_id, cuenta_id,
                                    client_id, client_name, seller_id, seller_name, sale_number, created_by, status, created_at)
       SELECT pg.user_id,
              CASE pg.method WHEN 'zelle' THEN 'zelle' WHEN 'transferencia_ves' THEN 'bs' WHEN 'bancolombia' THEN 'bancolombia' ELSE 'otro' END,
              'ingreso', pg.currency, pg.amount, pg.rate, pg.amount_usd,
              CASE WHEN b.cuenta_id IS NULL THEN 'Cobranza pago adelantado (saldo a favor) · ' || COALESCE((SELECT c0.name FROM clients c0 WHERE c0.id = b.client_id), 'cliente')
                   ELSE 'Cobranza factura #' || COALESCE(cu.sale_number::text, cu.id::text) || ' · ' || COALESCE(cu.client_name, 'cliente') END,
              pg.id, b.cuenta_id, b.client_id, COALESCE(cu.client_name, (SELECT c1.name FROM clients c1 WHERE c1.id = b.client_id)), b.seller_id, sl.name, cu.sale_number, NULL, 'recibido', pg.created_at
         FROM cobranzas b
         LEFT JOIN cuentas_por_cobrar cu ON cu.id = b.cuenta_id
         LEFT JOIN sellers sl ON sl.id = b.seller_id
        WHERE b.id = pg.cobranza_id
           ON CONFLICT (pago_id) DO NOTHING;
         END IF;
         RETURN NEW;
       END; $function$;

CREATE OR REPLACE FUNCTION public.confirm_cobranza_pago(p_pago_id bigint, p_note text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; pg record; b record; v_abono bigint; nm text; manage boolean; v_sale integer; v_client text; v_seller text; v_acc text;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
  manage := ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['cxc']::text[]);
  IF NOT manage THEN RAISE EXCEPTION 'No autorizado'; END IF;
  SELECT * INTO pg FROM cobranza_pagos WHERE id = p_pago_id AND user_id = ctx.target_user_id;
  IF pg IS NULL THEN RAISE EXCEPTION 'Pago no encontrado'; END IF;
  IF pg.status <> 'por_confirmar' THEN RAISE EXCEPTION 'Este pago ya no está por confirmar'; END IF;
  IF pg.mismatch AND COALESCE(btrim(p_note), '') = '' THEN
    RAISE EXCEPTION 'El monto del comprobante no coincide con el cobrado. Escribe la nota con la que autorizas la diferencia';
  END IF;
  SELECT * INTO b FROM cobranzas WHERE id = pg.cobranza_id;
  v_abono := cobranza_confirm_apply(pg.id);
  -- el dinero entra a Bancos (cuenta segun el metodo), enlazado al vendedor, cliente y factura
  v_acc := CASE pg.method WHEN 'zelle' THEN 'zelle' WHEN 'binance_pay' THEN 'binance_pay' WHEN 'transferencia_ves' THEN 'bs' WHEN 'bancolombia' THEN 'bancolombia' ELSE 'otro' END;
  SELECT sale_number, client_name INTO v_sale, v_client FROM cuentas_por_cobrar WHERE id = b.cuenta_id;
  IF v_client IS NULL THEN SELECT name INTO v_client FROM clients WHERE id = b.client_id; END IF;
  SELECT name INTO v_seller FROM sellers WHERE id = b.seller_id;
  INSERT INTO bank_movements (user_id, account, type, currency, amount, rate, amount_usd, concept, pago_id, cuenta_id,
                              client_id, client_name, seller_id, seller_name, sale_number, created_by)
  VALUES (ctx.target_user_id, v_acc, 'ingreso', pg.currency, pg.amount, pg.rate, pg.amount_usd,
          'Cobranza ' || cobranza_invoices_label(pg.id) || ' · ' || COALESCE(v_client, 'cliente'),
          pg.id, b.cuenta_id, b.client_id, v_client, b.seller_id, v_seller, v_sale, auth.uid())
  ON CONFLICT (pago_id) DO UPDATE SET status = 'confirmado', concept = EXCLUDED.concept;
  UPDATE cobranza_pagos SET status = 'confirmado', authorized_by = CASE WHEN pg.mismatch THEN auth.uid() END, authorized_note = CASE WHEN pg.mismatch THEN btrim(p_note) END, abono_id = v_abono, reviewed_by = auth.uid(), reviewed_at = now() WHERE id = p_pago_id;
END; $function$;

CREATE OR REPLACE FUNCTION public.check_cobranza_proof_for(p_owner uuid, p_method text, p_reference text, p_hashes text[])
 RETURNS text
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE r record;
BEGIN
  IF NULLIF(btrim(p_reference), '') IS NOT NULL THEN
    SELECT x.sale_number INTO r FROM cobranza_pagos p JOIN cobranzas b ON b.id = p.cobranza_id
      LEFT JOIN cuentas_por_cobrar x ON x.id = b.cuenta_id
     WHERE p.user_id = p_owner AND p.method = p_method AND p.status <> 'rechazado'
       AND lower(btrim(p.reference)) = lower(btrim(p_reference)) LIMIT 1;
    IF FOUND THEN
      RETURN 'Ese comprobante ya fue usado (referencia ' || btrim(p_reference) || ') en ' || COALESCE('la factura #' || r.sale_number::text, 'un pago adelantado') || '. Carga otro comprobante.';
    END IF;
  END IF;
  IF p_hashes IS NOT NULL AND array_length(p_hashes, 1) IS NOT NULL THEN
    SELECT x.sale_number INTO r FROM cobranza_pagos p JOIN cobranzas b ON b.id = p.cobranza_id
      LEFT JOIN cuentas_por_cobrar x ON x.id = b.cuenta_id
     WHERE p.user_id = p_owner AND p.status <> 'rechazado' AND p.photo_hashes && p_hashes LIMIT 1;
    IF FOUND THEN
      RETURN 'Esa imagen ya fue usada como comprobante en ' || COALESCE('la factura #' || r.sale_number::text, 'un pago adelantado') || '. Carga otro comprobante.';
    END IF;
  END IF;
  RETURN NULL;
END $function$;

CREATE OR REPLACE FUNCTION public.reconcile_bank_statement(p_kind text, p_file_name text, p_lines text[])
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
       #variable_conflict use_column
       DECLARE ctx record; manage boolean; v_method text; sid bigint; ln text; v_n int := 0; v_conf int := 0;
               pg record; v_ref text; v_line record; v_info record; v_confirmed jsonb := '[]'::jsonb; v_pending jsonb := '[]'::jsonb;
               v_cands jsonb; v_found boolean; v_err text; v_already jsonb := '[]'::jsonb; v_conf_ids bigint[] := '{}'; v_ln text;
       BEGIN
         SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
         IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
         manage := ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['cxc']::text[]);
         IF NOT manage THEN RAISE EXCEPTION 'No autorizado'; END IF;
         IF p_kind NOT IN ('zelle', 'bs', 'bancolombia') THEN RAISE EXCEPTION 'Tipo de estado de cuenta no válido'; END IF;
         v_method := CASE p_kind WHEN 'zelle' THEN 'zelle' WHEN 'bancolombia' THEN 'bancolombia' ELSE 'transferencia_ves' END;
         INSERT INTO bank_statements (user_id, kind, file_name, imported_by) VALUES (ctx.target_user_id, p_kind, left(p_file_name, 200), auth.uid()) RETURNING id INTO sid;
         FOREACH ln IN ARRAY p_lines LOOP
           ln := btrim(regexp_replace(ln, '\s+', ' ', 'g'));
           IF length(ln) < 6 THEN CONTINUE; END IF;
           INSERT INTO bank_statement_lines (statement_id, user_id, kind, line_text, line_norm, line_hash)
           VALUES (sid, ctx.target_user_id, p_kind, left(ln, 500), regexp_replace(upper(ln), '[^A-Z0-9]', '', 'g'), md5(ln))
           ON CONFLICT (user_id, kind, line_hash) DO NOTHING;
           v_n := v_n + 1;
         END LOOP;
         -- 1) coincidencia exacta: la referencia del pago aparece en la línea y el monto es el mismo
         FOR pg IN SELECT * FROM cobranza_pagos WHERE user_id = ctx.target_user_id AND method = v_method AND status = 'por_confirmar' ORDER BY id LOOP
           v_ref := regexp_replace(upper(COALESCE(pg.reference, '')), '[^A-Z0-9]', '', 'g');
           v_found := false;
           IF length(v_ref) >= 4 AND NOT pg.mismatch THEN
             SELECT * INTO v_line FROM bank_statement_lines l
              WHERE l.user_id = ctx.target_user_id AND l.kind = p_kind AND l.used_pago_id IS NULL
                AND position(v_ref IN l.line_norm) > 0
                AND EXISTS (SELECT 1 FROM unnest(statement_amounts(l.line_text, p_kind = 'bancolombia')) a WHERE abs(a - pg.amount) < 0.005)
              ORDER BY l.id LIMIT 1;
             IF FOUND THEN
               BEGIN
                 PERFORM confirm_cobranza_pago(pg.id, 'Conciliado con estado de cuenta');
                 UPDATE bank_statement_lines SET used_pago_id = pg.id WHERE id = v_line.id;
                 v_conf := v_conf + 1; v_conf_ids := v_conf_ids || pg.id;
                 v_found := true;
                 SELECT COALESCE(cu.client_name, (SELECT c0.name FROM clients c0 WHERE c0.id = b.client_id)) AS client_name, cu.sale_number INTO v_info FROM cobranzas b LEFT JOIN cuentas_por_cobrar cu ON cu.id = b.cuenta_id WHERE b.id = pg.cobranza_id;
                 v_confirmed := v_confirmed || jsonb_build_object('pago_id', pg.id, 'client', v_info.client_name, 'sale', v_info.sale_number,
                                  'amount', pg.amount, 'currency', pg.currency, 'reference', pg.reference, 'line', v_line.line_text);
               EXCEPTION WHEN OTHERS THEN
                 GET STACKED DIAGNOSTICS v_err = MESSAGE_TEXT;
                 v_found := false;
               END;
             END IF;
           END IF;
         END LOOP;
         UPDATE bank_statements SET lines_count = v_n, confirmed_count = v_conf WHERE id = sid;
         -- 2) lo que sigue por confirmar, con las líneas del extracto que podrían ser (mismo monto, o misma referencia con otro monto)
         FOR pg IN SELECT * FROM cobranza_pagos WHERE user_id = ctx.target_user_id AND method = v_method AND status = 'por_confirmar' ORDER BY id LOOP
           v_ref := regexp_replace(upper(COALESCE(pg.reference, '')), '[^A-Z0-9]', '', 'g');
           SELECT COALESCE(jsonb_agg(jsonb_build_object('line_id', x.id, 'line', x.line_text, 'reason', x.reason) ORDER BY x.rank, x.id), '[]'::jsonb) INTO v_cands FROM (
             SELECT l.id, l.line_text,
                    CASE WHEN length(v_ref) >= 4 AND position(v_ref IN l.line_norm) > 0 THEN 'misma referencia, distinto monto' ELSE 'mismo monto' END AS reason,
                    CASE WHEN length(v_ref) >= 4 AND position(v_ref IN l.line_norm) > 0 THEN 0 ELSE 1 END AS rank
               FROM bank_statement_lines l
              WHERE l.user_id = ctx.target_user_id AND l.kind = p_kind AND l.used_pago_id IS NULL
                AND ((length(v_ref) >= 4 AND position(v_ref IN l.line_norm) > 0)
                     OR EXISTS (SELECT 1 FROM unnest(statement_amounts(l.line_text, p_kind = 'bancolombia')) a WHERE abs(a - pg.amount) < 0.005))
              ORDER BY rank, l.id LIMIT 4) x;
           SELECT COALESCE(cu.client_name, (SELECT c0.name FROM clients c0 WHERE c0.id = b.client_id)) AS client_name, cu.sale_number INTO v_info FROM cobranzas b LEFT JOIN cuentas_por_cobrar cu ON cu.id = b.cuenta_id WHERE b.id = pg.cobranza_id;
           v_pending := v_pending || jsonb_build_object('pago_id', pg.id, 'client', v_info.client_name, 'sale', v_info.sale_number,
                          'amount', pg.amount, 'currency', pg.currency, 'reference', pg.reference, 'sender', pg.sender_name,
                          'mismatch', pg.mismatch, 'created_at', pg.created_at, 'candidates', v_cands);
         END LOOP;
         FOR pg IN SELECT * FROM cobranza_pagos WHERE user_id = ctx.target_user_id AND method = v_method AND status = 'confirmado' AND NOT (id = ANY(v_conf_ids)) ORDER BY id LOOP
           v_ref := regexp_replace(upper(COALESCE(pg.reference, '')), '[^A-Z0-9]', '', 'g');
           CONTINUE WHEN length(v_ref) < 4;
           v_ln := NULL;
           FOREACH ln IN ARRAY p_lines LOOP
             IF position(v_ref IN regexp_replace(upper(ln), '[^A-Z0-9]', '', 'g')) > 0
                AND EXISTS (SELECT 1 FROM unnest(statement_amounts(ln, p_kind = 'bancolombia')) a WHERE abs(a - pg.amount) < 0.005) THEN
               v_ln := btrim(regexp_replace(ln, '\s+', ' ', 'g'));
               EXIT;
             END IF;
           END LOOP;
           IF v_ln IS NOT NULL THEN
             SELECT COALESCE(cu.client_name, (SELECT c0.name FROM clients c0 WHERE c0.id = b.client_id)) AS client_name, cu.sale_number INTO v_info FROM cobranzas b LEFT JOIN cuentas_por_cobrar cu ON cu.id = b.cuenta_id WHERE b.id = pg.cobranza_id;
             v_already := v_already || jsonb_build_object('pago_id', pg.id, 'client', v_info.client_name, 'sale', v_info.sale_number,
                            'amount', pg.amount, 'currency', pg.currency, 'reference', pg.reference, 'line', v_ln);
           END IF;
         END LOOP;
         RETURN jsonb_build_object('statement_id', sid, 'lines', v_n, 'confirmed', v_confirmed, 'pending', v_pending, 'already', v_already);
       END; $function$;

CREATE OR REPLACE FUNCTION public.binance_pay_reconcile(p_user uuid)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
       DECLARE pg record; i record; b record; n integer := 0; v_abono bigint; v_sale integer; v_client text; v_seller text;
       BEGIN
         FOR pg IN SELECT * FROM cobranza_pagos
                   WHERE user_id = p_user AND method = 'binance_pay' AND status = 'por_confirmar' AND COALESCE(btrim(reference), '') <> ''
                   ORDER BY id LOOP
           SELECT * INTO i FROM binance_pay_inbox
            WHERE user_id = p_user AND status = 'recibido' AND bank_movement_id IS NOT NULL
              AND (regexp_replace(lower(transaction_id), '[^a-z0-9]', '', 'g') = regexp_replace(lower(pg.reference), '[^a-z0-9]', '', 'g')
                   OR regexp_replace(lower(COALESCE(order_id, '')), '[^a-z0-9]', '', 'g') = regexp_replace(lower(pg.reference), '[^a-z0-9]', '', 'g'))
              AND abs(amount - pg.amount) < 0.01
            ORDER BY id LIMIT 1;
           IF i IS NULL THEN CONTINUE; END IF;
           SELECT * INTO b FROM cobranzas WHERE id = pg.cobranza_id;
           v_abono := cobranza_confirm_apply(pg.id);
           SELECT sale_number, client_name INTO v_sale, v_client FROM cuentas_por_cobrar WHERE id = b.cuenta_id;
          IF v_client IS NULL THEN SELECT name INTO v_client FROM clients WHERE id = b.client_id; END IF;
           SELECT name INTO v_seller FROM sellers WHERE id = b.seller_id;
           UPDATE bank_movements SET pago_id = pg.id, cuenta_id = b.cuenta_id, client_id = b.client_id, client_name = v_client,
                  seller_id = b.seller_id, seller_name = v_seller, sale_number = v_sale,
                  concept = 'Cobranza ' || cobranza_invoices_label(pg.id) || ' — ' || COALESCE(v_client, 'cliente') || ' (Binance Pay)'
            WHERE id = i.bank_movement_id;
           UPDATE cobranza_pagos SET status = 'confirmado', abono_id = v_abono, reviewed_at = now(),
                  authorized_note = CASE WHEN pg.mismatch THEN 'Confirmado automáticamente: coincide con el pago de Binance Pay (ID de orden ' || COALESCE(i.order_id, i.transaction_id) || ')' ELSE authorized_note END
            WHERE id = pg.id;
           UPDATE binance_pay_inbox SET status = 'conciliado', pago_id = pg.id WHERE id = i.id;
           n := n + 1;
         END LOOP;
         RETURN n;
       END; $function$;

CREATE OR REPLACE FUNCTION public.cobranza_credit_pago(p_pago_id bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
  IF EXISTS (SELECT 1 FROM client_credits WHERE pago_id = p_pago_id AND kind = 'exceso') THEN RETURN; END IF;
  INSERT INTO client_credits (user_id, client_id, amount_usd, kind, pago_id, note)
  SELECT p.user_id, b.client_id, a.amount_usd, 'exceso', p.id, CASE WHEN b.cuenta_id IS NULL THEN 'Pago adelantado ' ELSE 'Excedente del pago ' END || p.method
    FROM cobranza_pago_aplicaciones a JOIN cobranza_pagos p ON p.id = a.pago_id JOIN cobranzas b ON b.id = p.cobranza_id
   WHERE a.pago_id = p_pago_id AND a.cuenta_id IS NULL AND b.client_id IS NOT NULL;
END $function$;
