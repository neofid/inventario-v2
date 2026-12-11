-- Hueco: cpc_abonos no guardaba el método de pago en el abono mismo; "Relación de cobros" solo podía
-- resolverlo cruzando con cobranza_pagos, y los abonos que no tenían ese cruce salían como "Manual".
-- apply_cpc_abono() es la función que de verdad inserta cada abono real (la usan register_cobranza,
-- edit_cobranza_pago, register_cobranza_multi y cobranza_confirm_apply); aquí se le agrega el método
-- y se actualiza cada una de esas 4 funciones para que se lo pase (todas ya lo tenían disponible).
-- _emit_nc_core (notas de crédito) se deja igual: no es un cobro, no lleva método.

CREATE TABLE IF NOT EXISTS cpc_abonos_backup_pre_metodo AS SELECT * FROM cpc_abonos;

ALTER TABLE cpc_abonos ADD COLUMN IF NOT EXISTS method text;

CREATE OR REPLACE FUNCTION public.apply_cpc_abono(p_cuenta bigint, p_usd numeric, p_notes text, p_method text DEFAULT NULL)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_id bigint; v_paid numeric; v_total numeric;
BEGIN
  INSERT INTO cpc_abonos (cuenta_id, amount, notes, method) VALUES (p_cuenta, p_usd, p_notes, p_method) RETURNING id INTO v_id;
  SELECT COALESCE(sum(amount), 0) INTO v_paid FROM cpc_abonos WHERE cuenta_id = p_cuenta;
  SELECT total_amount INTO v_total FROM cuentas_por_cobrar WHERE id = p_cuenta;
  UPDATE cuentas_por_cobrar SET paid_amount = v_paid,
    status = CASE WHEN v_paid >= v_total THEN 'pagado' WHEN v_paid <= 0 THEN 'pendiente' ELSE 'parcial' END
  WHERE id = p_cuenta;
  RETURN v_id;
END; $function$;

CREATE OR REPLACE FUNCTION public.register_cobranza(p_cuenta_id bigint, p_pagos jsonb, p_note text DEFAULT NULL::text)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; cu record; rt record; cid bigint; el jsonb; v_method text; v_cur text; v_amt numeric; v_rate numeric;
        v_usd numeric; v_photos text[]; v_status text; v_abono bigint; pid bigint; remaining numeric; sum_new numeric := 0;
        v_seller bigint; v_sname text; manage boolean; v_ref text; v_pdate date; v_det numeric; v_hashes text[]; v_mis boolean; v_dup text;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.seller_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('vendedor', 'oficina', 'admin') THEN RAISE EXCEPTION 'No autorizado'; END IF;
  SELECT * INTO cu FROM cuentas_por_cobrar WHERE id = p_cuenta_id AND user_id = ctx.target_user_id;
  IF cu IS NULL THEN RAISE EXCEPTION 'Factura no encontrada'; END IF;
  IF cu.status = 'pagado' THEN RAISE EXCEPTION 'Esa factura ya está pagada'; END IF;
  IF ctx.role = 'vendedor' AND NOT (cu.seller_id = ctx.seller_id OR cu.client_id IN
       (SELECT c.id FROM clients c WHERE c.user_id = ctx.target_user_id AND c.seller_id = ctx.seller_id)) THEN
    RAISE EXCEPTION 'Esa factura no es de tus clientes';
  END IF;
  IF p_pagos IS NULL OR jsonb_array_length(p_pagos) = 0 THEN RAISE EXCEPTION 'Agrega al menos un pago'; END IF;
  SELECT * INTO rt FROM cobranza_rates_for(ctx.target_user_id);
  v_seller := COALESCE(cu.seller_id, (SELECT c.seller_id FROM clients c WHERE c.id = cu.client_id), ctx.seller_id);
  SELECT name INTO v_sname FROM sellers WHERE id = v_seller;

  remaining := (cu.total_amount - cu.paid_amount) - COALESCE((
    SELECT sum(p.amount_usd) FROM cobranza_pagos p JOIN cobranzas b ON b.id = p.cobranza_id
    WHERE b.cuenta_id = cu.id AND p.status = 'por_confirmar'), 0);

  INSERT INTO cobranzas (user_id, seller_id, client_id, cuenta_id, created_by, note)
  VALUES (ctx.target_user_id, v_seller, cu.client_id, cu.id, auth.uid(), NULLIF(btrim(p_note), '')) RETURNING id INTO cid;

  FOR el IN SELECT * FROM jsonb_array_elements(p_pagos) LOOP
    v_method := el->>'method'; v_cur := upper(el->>'currency'); v_amt := (el->>'amount')::numeric;
    SELECT COALESCE(array_agg(x), '{}') INTO v_photos FROM jsonb_array_elements_text(COALESCE(el->'photos', '[]'::jsonb)) x;
    IF v_amt IS NULL OR v_amt <= 0 THEN RAISE EXCEPTION 'Monto inválido'; END IF;
    IF v_method NOT IN ('efectivo','zelle','binance_pay','transferencia_ves','otro') THEN RAISE EXCEPTION 'Método de pago inválido'; END IF;
    IF v_method = 'efectivo' AND v_cur NOT IN ('USD','COP') THEN RAISE EXCEPTION 'El efectivo es en dólares o pesos'; END IF;
    IF v_method IN ('zelle','binance_pay') THEN v_cur := 'USD'; END IF;
    IF v_method = 'transferencia_ves' THEN v_cur := 'VES'; END IF;
    IF v_cur NOT IN ('USD','COP','VES') THEN RAISE EXCEPTION 'Moneda inválida'; END IF;
    IF COALESCE(array_length(v_photos, 1), 0) < 1 THEN RAISE EXCEPTION 'Adjunta la foto o el comprobante del pago'; END IF;
    IF array_length(v_photos, 1) > 3 THEN RAISE EXCEPTION 'Máximo 3 fotos por pago'; END IF;
    -- datos leidos del comprobante (solo pagos digitales)
    v_ref := NULLIF(btrim(el->>'reference'), '');
    v_pdate := NULLIF(el->>'proof_date', '')::date;
    v_det := NULLIF(el->>'detected_amount', '')::numeric;
    SELECT COALESCE(array_agg(x), '{}') INTO v_hashes FROM jsonb_array_elements_text(COALESCE(el->'photo_hashes', '[]'::jsonb)) x;
    v_mis := false;
    IF v_method <> 'efectivo' THEN
      v_dup := check_cobranza_proof_for(ctx.target_user_id, v_method, v_ref, v_hashes);
      IF v_dup IS NOT NULL THEN RAISE EXCEPTION '%', v_dup; END IF;
      -- por menos de lo cobrado no se acepta; por mas queda con diferencia y solo Oficina la autoriza
      IF v_det IS NOT NULL AND v_det < v_amt - 0.009 THEN
        RAISE EXCEPTION 'El comprobante dice % y estas cobrando %. Un comprobante por menos de lo cobrado no se acepta: carga otro comprobante o corrige el monto.', v_det, v_amt;
      END IF;
      IF v_det IS NOT NULL AND v_det > v_amt + 0.009 THEN v_mis := true; END IF;
    ELSE
      v_ref := NULL; v_pdate := NULL; v_det := NULL; v_hashes := '{}';
    END IF;
    -- la tasa la fija el servidor (no el cliente)
    IF v_cur = 'USD' THEN v_rate := 1;
    ELSIF v_cur = 'COP' THEN v_rate := rt.cop_rate;
    ELSE v_rate := rt.ves_rate; END IF;
    IF v_rate IS NULL OR v_rate <= 0 THEN RAISE EXCEPTION 'No hay tasa de cambio para %', v_cur; END IF;
    v_usd := round(v_amt / v_rate, 2);
    sum_new := sum_new + v_usd;
    v_status := CASE WHEN v_method = 'efectivo' THEN 'en_transito' ELSE 'por_confirmar' END;
    INSERT INTO cobranza_pagos (cobranza_id, user_id, method, currency, amount, rate, amount_usd, photos, status,
                                reference, proof_date, detected_amount, photo_hashes, mismatch)
    VALUES (cid, ctx.target_user_id, v_method, v_cur, v_amt, v_rate, v_usd, v_photos, v_status,
            v_ref, v_pdate, v_det, v_hashes, v_mis) RETURNING id INTO pid;
    -- el efectivo descuenta la deuda desde que el vendedor lo marca cobrado con la foto de los billetes
    IF v_method = 'efectivo' THEN
      v_abono := apply_cpc_abono(cu.id, v_usd, 'Cobranza en tránsito · ' || COALESCE(v_sname, 'vendedor') || ' · ' || v_amt || ' ' || v_cur, v_method);
      UPDATE cobranza_pagos SET abono_id = v_abono WHERE id = pid;
    END IF;
  END LOOP;
  IF sum_new > remaining + 0.05 THEN
    RAISE EXCEPTION 'Lo cobrado ($ %) supera lo que falta por cobrar de la factura ($ %)', sum_new, round(remaining, 2);
  END IF;
  RETURN cid;
END; $function$;

CREATE OR REPLACE FUNCTION public.edit_cobranza_pago(p_pago_id bigint, p_amount numeric DEFAULT NULL::numeric, p_reference text DEFAULT NULL::text, p_sender_name text DEFAULT NULL::text, p_proof_date date DEFAULT NULL::date, p_photos text[] DEFAULT NULL::text[], p_reason text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; pg record; b record; cu record; ap record; v_napps int; v_usd numeric; v_old jsonb; v_new jsonb;
        v_abono bigint; v_room numeric; v_pend numeric; v_amount_changed boolean := false;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF NOT (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['cxc']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;
  SELECT * INTO pg FROM cobranza_pagos WHERE id = p_pago_id AND user_id = ctx.target_user_id FOR UPDATE;
  IF pg IS NULL THEN RAISE EXCEPTION 'Pago no encontrado'; END IF;
  IF pg.status NOT IN ('por_confirmar', 'en_transito') THEN RAISE EXCEPTION 'Este pago ya fue aprobado: no se puede modificar'; END IF;
  IF COALESCE(btrim(p_reason), '') = '' THEN RAISE EXCEPTION 'Escribe el motivo de la corrección'; END IF;
  IF p_photos IS NOT NULL AND array_length(p_photos, 1) > 3 THEN RAISE EXCEPTION 'Máximo 3 fotos por pago'; END IF;
  SELECT * INTO b FROM cobranzas WHERE id = pg.cobranza_id;
  v_old := jsonb_build_object('amount', pg.amount, 'amount_usd', pg.amount_usd, 'reference', pg.reference, 'sender_name', pg.sender_name,
                              'proof_date', pg.proof_date, 'photos', to_jsonb(pg.photos), 'status', pg.status);

  IF p_amount IS NOT NULL AND abs(p_amount - pg.amount) > 0.0001 THEN
    v_amount_changed := true;
    IF p_amount <= 0 THEN RAISE EXCEPTION 'Monto inválido'; END IF;
    IF pg.status NOT IN ('por_confirmar', 'en_transito') THEN
      RAISE EXCEPTION 'Este pago ya fue aprobado: el monto no se puede cambiar (solo los datos del comprobante)';
    END IF;
    SELECT count(*) INTO v_napps FROM cobranza_pago_aplicaciones WHERE pago_id = pg.id;
    IF v_napps > 1 THEN RAISE EXCEPTION 'Este pago cubre varias facturas: el monto no se puede cambiar aquí'; END IF;
    IF pg.method = 'saldo_favor' THEN RAISE EXCEPTION 'El saldo a favor no se edita'; END IF;
    v_usd := CASE WHEN pg.currency = 'USD' THEN p_amount ELSE round(p_amount / NULLIF(pg.rate, 0), 2) END;
    IF v_usd IS NULL OR v_usd <= 0 THEN RAISE EXCEPTION 'Monto inválido'; END IF;

    IF pg.status = 'en_transito' THEN
      -- el abono ya está aplicado a la factura: se deshace y se vuelve a aplicar con el monto correcto
      PERFORM cobranza_reverse_pago(pg.id);
    END IF;
    SELECT * INTO cu FROM cuentas_por_cobrar WHERE id = b.cuenta_id FOR UPDATE;
    SELECT COALESCE(sum(a.amount_usd), 0) INTO v_pend FROM cobranza_pago_aplicaciones a JOIN cobranza_pagos q ON q.id = a.pago_id
     WHERE a.cuenta_id = cu.id AND q.status = 'por_confirmar' AND q.id <> pg.id;
    v_room := (cu.total_amount - cu.paid_amount) - v_pend;
    IF v_usd > v_room + 0.01 THEN
      RAISE EXCEPTION 'El monto (% USD) supera el saldo de la factura (% USD)', v_usd, round(v_room, 2);
    END IF;

    UPDATE cobranza_pagos SET amount = p_amount, amount_usd = v_usd WHERE id = pg.id;
    IF v_napps = 1 THEN
      UPDATE cobranza_pago_aplicaciones SET amount_usd = v_usd WHERE pago_id = pg.id;
    END IF;
    IF pg.status = 'en_transito' THEN
      IF v_napps = 1 THEN
        SELECT * INTO ap FROM cobranza_pago_aplicaciones WHERE pago_id = pg.id;
        v_abono := apply_cpc_abono(ap.cuenta_id, v_usd, 'Cobranza en transito · ' || COALESCE(b.note, '') || ' · ' || p_amount || ' ' || pg.currency || ' (corregido)', pg.method);
        UPDATE cobranza_pago_aplicaciones SET abono_id = v_abono WHERE id = ap.id;
      ELSE
        v_abono := apply_cpc_abono(b.cuenta_id, v_usd, 'Cobranza en transito · ' || p_amount || ' ' || pg.currency || ' (corregido)', pg.method);
      END IF;
      UPDATE cobranza_pagos SET abono_id = v_abono WHERE id = pg.id;
    END IF;
    -- el movimiento de banco que se creó al registrar el pago sigue el mismo monto
    IF COALESCE(pg.commission, 0) >= p_amount THEN RAISE EXCEPTION 'El monto no puede ser menor que la comisión del banco'; END IF;
    UPDATE bank_movements SET amount = p_amount - COALESCE(pg.commission, 0),
           amount_usd = CASE WHEN COALESCE(pg.commission, 0) > 0 AND COALESCE(pg.rate, 0) > 0 THEN round((p_amount - pg.commission) / pg.rate, 2) ELSE v_usd END
     WHERE pago_id = pg.id;
  END IF;

  UPDATE cobranza_pagos SET
    reference   = CASE WHEN p_reference   IS NULL THEN reference   ELSE NULLIF(btrim(p_reference), '') END,
    sender_name = CASE WHEN p_sender_name IS NULL THEN sender_name ELSE NULLIF(btrim(p_sender_name), '') END,
    proof_date  = COALESCE(p_proof_date, proof_date),
    photos      = COALESCE(p_photos, photos),
    -- una foto nueva ya no coincide con el monto leído del comprobante anterior
    mismatch    = CASE WHEN v_amount_changed OR p_photos IS NOT NULL THEN false ELSE mismatch END
  WHERE id = pg.id;

  SELECT jsonb_build_object('amount', amount, 'amount_usd', amount_usd, 'reference', reference, 'sender_name', sender_name,
                            'proof_date', proof_date, 'photos', to_jsonb(photos), 'status', status) INTO v_new FROM cobranza_pagos WHERE id = pg.id;
  INSERT INTO cobranza_pago_edits (pago_id, edited_by, reason, before, after) VALUES (pg.id, auth.uid(), btrim(p_reason), v_old, v_new);
END $function$;

CREATE OR REPLACE FUNCTION public.register_cobranza_multi(p_cuenta_ids bigint[], p_pagos jsonb, p_note text DEFAULT NULL::text, p_client_id bigint DEFAULT NULL::bigint)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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

  FOR ap IN SELECT a.id, a.pago_id, a.cuenta_id, a.amount_usd, p.method, p.amount, p.currency
              FROM cobranza_pago_aplicaciones a JOIN cobranza_pagos p ON p.id = a.pago_id
             WHERE p.cobranza_id = cid AND a.cuenta_id IS NOT NULL AND p.method IN ('efectivo', 'saldo_favor') ORDER BY a.id LOOP
    IF ap.method = 'efectivo' THEN
      v_abono := apply_cpc_abono(ap.cuenta_id, ap.amount_usd, 'Cobranza en transito · ' || COALESCE(v_sname, 'vendedor') || ' · ' || ap.amount || ' ' || ap.currency
                                 || CASE WHEN v_multi_cliente THEN ' · pago combinado de varios clientes' WHEN v_multi THEN ' · pago que cubre varias facturas' ELSE '' END, ap.method);
    ELSE
      v_abono := apply_cpc_abono(ap.cuenta_id, ap.amount_usd, 'Saldo a favor aplicado', ap.method);
      INSERT INTO client_credits (user_id, client_id, amount_usd, kind, pago_id, cuenta_id, note)
      VALUES (ctx.target_user_id, v_client, -ap.amount_usd, 'aplicado', ap.pago_id, ap.cuenta_id, 'Aplicado a la factura');
    END IF;
    UPDATE cobranza_pago_aplicaciones SET abono_id = v_abono WHERE id = ap.id;
    UPDATE cobranza_pagos SET abono_id = COALESCE(abono_id, v_abono) WHERE id = ap.pago_id;
  END LOOP;
  IF EXISTS (SELECT 1 FROM cobranza_pagos WHERE cobranza_id = cid AND method = 'binance_pay') THEN
    BEGIN
      PERFORM binance_pay_reconcile(ctx.target_user_id);
    EXCEPTION WHEN OTHERS THEN NULL;
    END;
  END IF;
  RETURN cid;
END $function$;

CREATE OR REPLACE FUNCTION public.cobranza_confirm_apply(p_pago_id bigint)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ap record; pg record; b record; v_abono bigint; v_first bigint; v_n int;
BEGIN
  SELECT * INTO pg FROM cobranza_pagos WHERE id = p_pago_id;
  SELECT * INTO b FROM cobranzas WHERE id = pg.cobranza_id;
  IF NOT EXISTS (SELECT 1 FROM cobranza_pago_aplicaciones WHERE pago_id = p_pago_id) THEN
    RETURN apply_cpc_abono(b.cuenta_id, pg.amount_usd, 'Pago confirmado (' || pg.method || ') · ' || pg.amount || ' ' || pg.currency, pg.method);
  END IF;
  SELECT count(*) INTO v_n FROM cobranza_pago_aplicaciones WHERE pago_id = p_pago_id AND cuenta_id IS NOT NULL;
  FOR ap IN SELECT * FROM cobranza_pago_aplicaciones WHERE pago_id = p_pago_id AND cuenta_id IS NOT NULL ORDER BY id LOOP
    v_abono := apply_cpc_abono(ap.cuenta_id, ap.amount_usd, 'Pago confirmado (' || pg.method || ') · ' || pg.amount || ' ' || pg.currency
                               || CASE WHEN v_n > 1 THEN ' · pago que cubre varias facturas' ELSE '' END, pg.method);
    UPDATE cobranza_pago_aplicaciones SET abono_id = v_abono WHERE id = ap.id;
    v_first := COALESCE(v_first, v_abono);
  END LOOP;
  PERFORM cobranza_credit_pago(p_pago_id);
  RETURN v_first;
END $function$;

-- Rellena el método de los abonos que ya existen, cruzando con el pago de Cobranza que los originó
-- (por cobranza_pago_aplicaciones.abono_id o, si no hay aplicación, por cobranza_pagos.abono_id directo).
UPDATE cpc_abonos a SET method = cp.method
  FROM cobranza_pago_aplicaciones cpa JOIN cobranza_pagos cp ON cp.id = cpa.pago_id
 WHERE cpa.abono_id = a.id AND a.method IS NULL AND a.kind = 'pago';

UPDATE cpc_abonos a SET method = cp.method
  FROM cobranza_pagos cp
 WHERE cp.abono_id = a.id AND a.method IS NULL AND a.kind = 'pago';

-- El reporte ahora lee el método directo del abono (ya queda guardado desde que se cobra);
-- se deja el cruce con cobranza_pagos como respaldo por si algún abono viejo no se pudo rellenar.
DROP FUNCTION IF EXISTS public.get_cobros_relacion(date, date);
CREATE OR REPLACE FUNCTION public.get_cobros_relacion(p_desde date, p_hasta date)
 RETURNS TABLE(client_id integer, client_name text, client_rif text, client_phone text,
               seller_id integer, seller_name text,
               abono_id bigint, fecha date, sale_number integer, issue_date date,
               total_amount numeric, monto numeric, saldo numeric, method text)
 LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR NOT (ctx.role IN ('admin', 'oficina') OR can_access_owner(ctx.target_user_id, ARRAY['cxc']::text[])) THEN
    RETURN;
  END IF;
  IF p_desde IS NULL OR p_hasta IS NULL THEN RAISE EXCEPTION 'Indica el rango de fechas'; END IF;
  RETURN QUERY
  SELECT c.client_id, COALESCE(c.client_name, cl.name, 'Sin cliente'), COALESCE(c.client_rif, cl.rif), cl.phone,
         c.seller_id, COALESCE(s.name, 'Sin vendedor'),
         a.id, COALESCE(a.real_date, (a.payment_date AT TIME ZONE 'America/Caracas')::date) AS fecha,
         c.sale_number, (c.issue_date AT TIME ZONE 'America/Caracas')::date,
         c.total_amount, a.amount, round(c.total_amount - c.paid_amount, 2), COALESCE(a.method, cp.method)
    FROM cpc_abonos a
    JOIN cuentas_por_cobrar c ON c.id = a.cuenta_id
    LEFT JOIN clients cl ON cl.id = c.client_id
    LEFT JOIN sellers s ON s.id = c.seller_id
    LEFT JOIN cobranza_pago_aplicaciones cpa ON cpa.abono_id = a.id
    LEFT JOIN cobranza_pagos cp ON cp.id = cpa.pago_id
   WHERE c.user_id = ctx.target_user_id AND a.kind = 'pago'
     AND COALESCE(a.real_date, (a.payment_date AT TIME ZONE 'America/Caracas')::date) BETWEEN p_desde AND p_hasta
   ORDER BY COALESCE(c.client_name, cl.name, 'Sin cliente'), fecha, a.id;
END $function$;
GRANT EXECUTE ON FUNCTION public.get_cobros_relacion(date, date) TO authenticated;
