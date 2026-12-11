-- Permite que un solo registro de cobranza (un solo pago) reparta el dinero entre facturas de VARIOS
-- clientes distintos (sedes de un mismo dueño, por ejemplo), en vez de exigir que todas sean del mismo
-- cliente. Cada factura se sigue cobrando contra su propio cliente (cobranza_pago_aplicaciones ya reparte
-- por factura, sin importar el cliente); lo único que cambia es que ya no se rechaza por mezclar clientes.
--
-- cobranzas.client_id queda en NULL cuando el pago combina varios clientes (antes siempre tenía uno solo):
-- es un campo de resumen, cada aplicación ya sabe su cliente real a través de la factura. Para no complicar
-- el saldo a favor (que es por cliente), en un cobro multi-cliente no se permite usar saldo a favor como
-- método de pago, ni que sobre dinero más allá de las facturas elegidas.

CREATE OR REPLACE FUNCTION public.register_cobranza_multi(p_cuenta_ids bigint[], p_pagos jsonb, p_note text DEFAULT NULL::text, p_client_id bigint DEFAULT NULL::bigint) RETURNS bigint
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $_$
DECLARE v_comm numeric := 0; ctx record; cu record; rt record; ap record; cid bigint; el jsonb; ord int;
  v_method text; v_cur text; v_amt numeric; v_rate numeric; v_usd numeric; v_photos text[]; v_status text; pid bigint;
  v_ref text; v_pdate date; v_det numeric; v_hashes text[]; v_mis boolean; v_dup text; v_sender text; v_detcur text;
  v_seller bigint; v_sname text; v_client bigint; n int := 0; v_multi boolean; v_multi_cliente boolean := false;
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
    ELSIF cu.client_id IS DISTINCT FROM v_client THEN v_multi_cliente := true; END IF;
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
  IF v_multi_cliente THEN
    v_client := NULL; -- el pago abarca varios clientes: cada factura ya guarda su propio cliente, este resumen queda vacío
    IF EXISTS (SELECT 1 FROM jsonb_array_elements(p_pagos) e WHERE e->>'method' = 'saldo_favor') THEN
      RAISE EXCEPTION 'No se puede usar saldo a favor en un cobro que combina facturas de varios clientes';
    END IF;
  END IF;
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
      -- tasa a la que realmente se recibió el pago (puede ser distinta a la del día): solo administradores o quien tenga el permiso «cobranza_tasa»
      IF v_cur <> 'USD' AND NULLIF(el->>'rate', '') IS NOT NULL THEN
        IF NOT (ctx.role = 'admin' OR can_access_owner(ctx.target_user_id, ARRAY['cobranza_tasa']::text[])) THEN RAISE EXCEPTION 'No tienes permiso para cambiar la tasa del pago'; END IF;
        IF (el->>'rate')::numeric <= 0 THEN RAISE EXCEPTION 'La tasa debe ser mayor que cero'; END IF;
        v_rate := (el->>'rate')::numeric;
      END IF;
      IF v_rate IS NULL OR v_rate <= 0 THEN RAISE EXCEPTION 'No hay tasa de cambio para %', v_cur; END IF;
      v_usd := round(v_amt / v_rate, 2);
      total_new := total_new + v_usd;
      IF v_method = 'saldo_favor' THEN fav_total := fav_total + v_usd; END IF;
      v_status := CASE v_method WHEN 'efectivo' THEN 'en_transito' WHEN 'saldo_favor' THEN 'confirmado' ELSE 'por_confirmar' END;
      IF NULLIF(el->>'account_id', '') IS NOT NULL AND NOT EXISTS (SELECT 1 FROM payment_accounts pa WHERE pa.id = (el->>'account_id')::int AND pa.user_id = ctx.target_user_id AND (pa.active OR pa.keep_registrable)) THEN
        RAISE EXCEPTION 'Esa cuenta no esta disponible';
      END IF;
      -- comisión que cobra el banco al recibir un Pago móvil (en bolívares); el pago queda por su monto completo
      v_comm := CASE WHEN v_cur = 'VES' AND v_method = 'transferencia_ves' THEN GREATEST(COALESCE(NULLIF(el->>'commission', '')::numeric, 0), 0) ELSE 0 END;
      IF v_comm > 0 AND v_comm >= v_amt THEN RAISE EXCEPTION 'La comisión del banco no puede ser igual o mayor que el pago'; END IF;
      INSERT INTO cobranza_pagos (cobranza_id, user_id, method, currency, amount, rate, amount_usd, photos, status,
                                  reference, proof_date, detected_amount, photo_hashes, mismatch, sender_name, detected_currency, method_id, account_id, hold_confirm, commission)
      VALUES (cid, ctx.target_user_id, v_method, v_cur, v_amt, v_rate, v_usd, v_photos, v_status,
              v_ref, v_pdate, v_det, v_hashes, v_mis, v_sender, v_detcur, NULLIF(el->>'method_id', '')::int, NULLIF(el->>'account_id', '')::int, COALESCE((el->>'confirmed') = 'false', false), v_comm) RETURNING id INTO pid;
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
  -- lo que sobra queda como saldo a favor del cliente (cuando el dinero se confirme); en un cobro de varios
  -- clientes no hay un solo dueño claro para ese sobrante, asi que no se permite que sobre dinero.
  FOR i IN 1..array_length(pg_ids, 1) LOOP
    IF pg_left[i] > 0.004 THEN
      IF (SELECT method FROM cobranza_pagos WHERE id = pg_ids[i]) = 'saldo_favor' THEN
        RAISE EXCEPTION 'No uses mas saldo a favor del que necesitas';
      END IF;
      IF v_multi_cliente THEN
        RAISE EXCEPTION 'El pago supera el total de las facturas seleccionadas: en un cobro de varios clientes no puede sobrar saldo (ajusta el monto o agrega otra factura)';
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
                                 || CASE WHEN v_multi_cliente THEN ' · pago combinado de varios clientes' WHEN v_multi THEN ' · pago que cubre varias facturas' ELSE '' END);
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
END $_$;
