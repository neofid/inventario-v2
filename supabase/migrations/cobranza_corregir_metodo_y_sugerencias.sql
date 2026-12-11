-- 1) Corregir el método de un pago que todavía no está confirmado (p. ej. se registró como Zelle y era Binance).
--    Lo puede hacer el vendedor dueño de la venta y quien maneja la cobranza; queda en el historial de correcciones con su motivo.
CREATE OR REPLACE FUNCTION public.change_cobranza_pago_method(p_pago_id bigint, p_method_id int, p_account_id int, p_reference text, p_reason text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; pg record; b record; m record; a record; om record; manage boolean; v_acc int; v_ref text; v_old jsonb; v_new jsonb; v_msg text; n_acc int; v_acct text;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.seller_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
  manage := ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['cxc']::text[]);
  SELECT * INTO pg FROM cobranza_pagos WHERE id = p_pago_id AND user_id = ctx.target_user_id FOR UPDATE;
  IF pg IS NULL THEN RAISE EXCEPTION 'Pago no encontrado'; END IF;
  SELECT * INTO b FROM cobranzas WHERE id = pg.cobranza_id;
  IF NOT (manage OR (ctx.role = 'vendedor' AND b.seller_id IS NOT DISTINCT FROM ctx.seller_id)) THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF pg.status <> 'por_confirmar' THEN RAISE EXCEPTION 'Solo se puede cambiar el método de un pago que todavía está por confirmar'; END IF;
  IF pg.method IN ('efectivo', 'saldo_favor') THEN RAISE EXCEPTION 'El efectivo y el saldo a favor no se pueden cambiar de método'; END IF;
  IF char_length(btrim(COALESCE(p_reason, ''))) < 5 THEN RAISE EXCEPTION 'Escribe el motivo del cambio'; END IF;

  SELECT * INTO m FROM payment_methods WHERE id = p_method_id AND user_id = ctx.target_user_id AND active;
  IF m IS NULL THEN RAISE EXCEPTION 'Método de pago no válido'; END IF;
  IF m.cash THEN RAISE EXCEPTION 'No se puede cambiar un pago digital a efectivo'; END IF;
  IF NOT (pg.currency = ANY(m.currencies)) THEN
    RAISE EXCEPTION '% cobra en % y este pago es en %: no se puede cambiar a ese método', m.label, array_to_string(m.currencies, '/'), pg.currency;
  END IF;

  v_acc := p_account_id;
  IF v_acc IS NOT NULL THEN
    SELECT * INTO a FROM payment_accounts WHERE id = v_acc AND method_id = m.id AND active;
    IF a IS NULL THEN RAISE EXCEPTION 'Esa cuenta no pertenece a %', m.label; END IF;
  ELSE
    SELECT count(*) INTO n_acc FROM payment_accounts WHERE method_id = m.id AND active;
    IF n_acc = 1 THEN SELECT id INTO v_acc FROM payment_accounts WHERE method_id = m.id AND active;
    ELSIF n_acc > 1 THEN RAISE EXCEPTION 'Elige a cuál cuenta de % se pagó', m.label;
    END IF;
  END IF;

  v_ref := CASE WHEN p_reference IS NULL THEN pg.reference ELSE NULLIF(btrim(p_reference), '') END;
  IF m.base = 'binance_pay' AND char_length(COALESCE(v_ref, '')) < 4 THEN
    RAISE EXCEPTION 'Para Binance Pay escribe el ID de orden del pago (así se concilia solo con la cuenta)';
  END IF;
  IF m.id IS NOT DISTINCT FROM pg.method_id AND v_acc IS NOT DISTINCT FROM pg.account_id AND v_ref IS NOT DISTINCT FROM pg.reference THEN
    RAISE EXCEPTION 'No hay nada que cambiar';
  END IF;
  v_msg := public.check_cobranza_proof_for(ctx.target_user_id, m.base, v_ref, NULL);
  IF v_msg IS NOT NULL THEN RAISE EXCEPTION '%', v_msg; END IF;

  v_old := jsonb_build_object('method', pg.method, 'method_id', pg.method_id, 'account_id', pg.account_id, 'reference', pg.reference, 'status', pg.status);
  UPDATE cobranza_pagos SET method = m.base, method_id = m.id, account_id = v_acc, reference = v_ref WHERE id = pg.id;
  -- Bancos: Zelle, transferencia y Bancolombia tienen un movimiento "recibido" mientras el pago está por confirmar; Binance y los demás no.
  SELECT * INTO om FROM bank_movements WHERE pago_id = pg.id;
  IF m.base IN ('zelle', 'transferencia_ves', 'bancolombia') THEN
    v_acct := CASE m.base WHEN 'zelle' THEN 'zelle' WHEN 'transferencia_ves' THEN 'bs' ELSE 'bancolombia' END;
    IF om.id IS NOT NULL THEN
      UPDATE bank_movements SET account = v_acct, payment_account_id = v_acc WHERE id = om.id;
    ELSE
      INSERT INTO bank_movements (user_id, account, type, currency, amount, rate, amount_usd, concept, pago_id, cuenta_id, client_id, client_name, seller_id, seller_name, sale_number, created_by, status, created_at, payment_account_id)
      SELECT pg.user_id, v_acct, 'ingreso', pg.currency, pg.amount, pg.rate, pg.amount_usd,
             'Cobranza factura #' || COALESCE(cu.sale_number::text, cu.id::text) || ' · ' || COALESCE(cu.client_name, 'cliente'),
             pg.id, b.cuenta_id, b.client_id, cu.client_name, b.seller_id, sl.name, cu.sale_number, NULL, 'recibido', pg.created_at, v_acc
        FROM cobranzas bb LEFT JOIN cuentas_por_cobrar cu ON cu.id = bb.cuenta_id LEFT JOIN sellers sl ON sl.id = bb.seller_id WHERE bb.id = pg.cobranza_id;
    END IF;
  ELSIF om.id IS NOT NULL AND om.status = 'recibido' THEN
    -- el movimiento anterior no se borra: queda anulado y desvinculado, con la explicación (así el pago de Binance se puede enlazar)
    UPDATE bank_movements SET status = 'rechazado', pago_id = NULL,
           concept = COALESCE(concept, '') || ' · Anulado: el cobro se cambió de método (' || COALESCE(pg.method, '?') || ' → ' || m.label || ')'
     WHERE id = om.id;
  END IF;
  v_new := jsonb_build_object('method', m.base, 'method_id', m.id, 'account_id', v_acc, 'reference', v_ref, 'status', pg.status);
  INSERT INTO cobranza_pago_edits (pago_id, edited_by, reason, before, after) VALUES (pg.id, auth.uid(), 'Cambio de método: ' || btrim(p_reason), v_old, v_new);

  -- Binance Pay: si el dinero ya llegó a la cuenta, se concilia ahora mismo (misma referencia y monto)
  IF m.base = 'binance_pay' THEN
    BEGIN
      PERFORM binance_pay_reconcile(ctx.target_user_id);
    EXCEPTION WHEN OTHERS THEN NULL;
    END;
  END IF;
END $function$;
REVOKE ALL ON FUNCTION public.change_cobranza_pago_method(bigint, int, int, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.change_cobranza_pago_method(bigint, int, int, text, text) TO authenticated;

-- 2) Conciliación sugerida: pagos de Binance Pay recibidos y sin asignar, con los cobros por confirmar que podrían ser el mismo pago.
--    Solo se SUGIERE (nunca se vincula solo): el monto igual puede ser casualidad. Se compara el TOTAL del pago, no lo que aplica a cada pedido.
CREATE OR REPLACE FUNCTION public.binance_match_suggestions()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; manage boolean;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RETURN '[]'::jsonb; END IF;
  manage := ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['cxc']::text[]);
  IF NOT manage THEN RETURN '[]'::jsonb; END IF;
  RETURN COALESCE((
    SELECT jsonb_agg(x.j ORDER BY x.occurred_at DESC) FROM (
      SELECT i.occurred_at, jsonb_build_object(
        'inbox_id', i.id, 'amount', i.amount, 'currency', i.currency, 'payer_name', i.payer_name,
        'order_id', COALESCE(i.order_id, i.transaction_id), 'occurred_at', i.occurred_at,
        'candidates', (
          SELECT jsonb_agg(c.j ORDER BY c.score DESC, c.created_at DESC) FROM (
            SELECT p.created_at,
                   (1 + CASE WHEN nm.hit THEN 2 ELSE 0 END + CASE WHEN p.created_at::date = i.occurred_at::date THEN 1 ELSE 0 END) AS score,
                   jsonb_build_object(
                     'pago_id', p.id, 'method', p.method, 'sender_name', p.sender_name, 'reference', p.reference, 'amount_usd', p.amount_usd,
                     'created_at', p.created_at, 'client_name', COALESCE(cl.name, cu.client_name), 'seller_name', s.name,
                     'sale_numbers', (SELECT jsonb_agg(x2.sale_number ORDER BY a.id) FROM cobranza_pago_aplicaciones a JOIN cuentas_por_cobrar x2 ON x2.id = a.cuenta_id WHERE a.pago_id = p.id AND a.cuenta_id IS NOT NULL),
                     'score', (1 + CASE WHEN nm.hit THEN 2 ELSE 0 END + CASE WHEN p.created_at::date = i.occurred_at::date THEN 1 ELSE 0 END),
                     'reasons', to_jsonb(ARRAY_REMOVE(ARRAY[
                       'Mismo monto exacto ($' || p.amount_usd || ')',
                       CASE WHEN nm.hit THEN 'El nombre de quien paga coincide con el cliente o con quien envía' END,
                       CASE WHEN p.created_at::date = i.occurred_at::date THEN 'Registrado el mismo día que llegó el pago' END], NULL))) AS j
            FROM cobranza_pagos p
            JOIN cobranzas b ON b.id = p.cobranza_id
            JOIN cuentas_por_cobrar cu ON cu.id = b.cuenta_id
            LEFT JOIN clients cl ON cl.id = b.client_id
            LEFT JOIN sellers s ON s.id = b.seller_id
            CROSS JOIN LATERAL (
              SELECT EXISTS (
                SELECT 1 FROM unnest(string_to_array(lower(regexp_replace(COALESCE(i.payer_name, ''), '[^a-zA-Z0-9áéíóúñÁÉÍÓÚÑ ]', ' ', 'g')), ' ')) w
                WHERE char_length(w) >= 4 AND (lower(COALESCE(cl.name, cu.client_name, '')) LIKE '%' || w || '%' OR lower(COALESCE(p.sender_name, '')) LIKE '%' || w || '%')
              ) AS hit
            ) nm
            WHERE p.user_id = ctx.target_user_id AND p.status = 'por_confirmar' AND p.method NOT IN ('efectivo', 'saldo_favor', 'binance_pay')
              AND p.currency = 'USD' AND abs(p.amount_usd - i.amount) < 0.01
              AND p.created_at BETWEEN i.occurred_at - interval '10 days' AND i.occurred_at + interval '10 days'
          ) c) ) AS j
      FROM binance_pay_inbox i
      WHERE i.user_id = ctx.target_user_id AND i.status = 'recibido' AND i.pago_id IS NULL
    ) x WHERE x.j->'candidates' IS NOT NULL AND x.j->>'candidates' <> 'null'), '[]'::jsonb);
END $function$;
REVOKE ALL ON FUNCTION public.binance_match_suggestions() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.binance_match_suggestions() TO authenticated;

-- Vincular el pago de Binance con el cobro sugerido: el cobro pasa a Binance Pay con el ID de orden y se concilia (queda confirmado).
CREATE OR REPLACE FUNCTION public.link_binance_to_pago(p_inbox_id bigint, p_pago_id bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; i record; pg record; m record; v_acc int; n_acc int;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR NOT (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['cxc']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;
  SELECT * INTO i FROM binance_pay_inbox WHERE id = p_inbox_id AND user_id = ctx.target_user_id FOR UPDATE;
  IF i IS NULL THEN RAISE EXCEPTION 'Pago de Binance no encontrado'; END IF;
  IF i.status <> 'recibido' OR i.pago_id IS NOT NULL THEN RAISE EXCEPTION 'Ese pago de Binance ya está asignado'; END IF;
  SELECT * INTO pg FROM cobranza_pagos WHERE id = p_pago_id AND user_id = ctx.target_user_id FOR UPDATE;
  IF pg IS NULL OR pg.status <> 'por_confirmar' THEN RAISE EXCEPTION 'Ese cobro ya no está por confirmar'; END IF;
  IF abs(pg.amount_usd - i.amount) >= 0.01 THEN RAISE EXCEPTION 'Los montos no coinciden'; END IF;
  SELECT * INTO m FROM payment_methods WHERE user_id = ctx.target_user_id AND base = 'binance_pay' AND active ORDER BY id LIMIT 1;
  IF m IS NULL THEN RAISE EXCEPTION 'No hay método Binance Pay activo'; END IF;
  SELECT count(*) INTO n_acc FROM payment_accounts WHERE method_id = m.id AND active;
  IF n_acc = 1 THEN SELECT id INTO v_acc FROM payment_accounts WHERE method_id = m.id AND active; END IF;
  PERFORM public.change_cobranza_pago_method(pg.id, m.id, v_acc, COALESCE(i.order_id, i.transaction_id),
          'Vinculado por Cobranza con el pago de Binance Pay recibido (ID ' || COALESCE(i.order_id, i.transaction_id) || ')');
  IF NOT EXISTS (SELECT 1 FROM binance_pay_inbox WHERE id = i.id AND status = 'conciliado') THEN
    RAISE EXCEPTION 'No se pudo conciliar el pago con el de Binance; revisa que el monto y el ID coincidan';
  END IF;
END $function$;
REVOKE ALL ON FUNCTION public.link_binance_to_pago(bigint, bigint) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.link_binance_to_pago(bigint, bigint) TO authenticated;
