-- Los pagos que llegan por Binance Pay entran a Bancos como "Recibido" (sin asignar): solo pasan a "Confirmado" cuando se concilian con una cobranza
-- (binance_pay_reconcile enlaza el movimiento con el pago y el pago confirmado lo marca como confirmado). Antes entraban ya confirmados.
CREATE OR REPLACE FUNCTION public.binance_pay_ingest(p_user uuid, p_items jsonb, p_account bigint DEFAULT NULL::bigint)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
       DECLARE el jsonb; cfg record; n integer := 0; v_id bigint; v_mov bigint; v_amt numeric; v_cur text; v_when timestamptz; v_payer text; v_tx text; v_ord text; v_label text;
       BEGIN
         SELECT * INTO cfg FROM binance_pay_config WHERE user_id = p_user AND enabled;
         IF cfg IS NULL THEN RETURN 0; END IF;
         IF p_account IS NOT NULL THEN SELECT label INTO v_label FROM binance_accounts WHERE id = p_account AND user_id = p_user; END IF;
         FOR el IN SELECT * FROM jsonb_array_elements(COALESCE(p_items, '[]'::jsonb)) LOOP
           v_tx := btrim(el->>'transaction_id');
           v_ord := NULLIF(btrim(COALESCE(el->>'order_id', '')), '');
           v_amt := (el->>'amount')::numeric;
           v_cur := upper(COALESCE(el->>'currency', ''));
           v_when := to_timestamp(((el->>'time_ms')::numeric) / 1000.0);
           v_payer := NULLIF(btrim(COALESCE(el->>'payer_name', '')), '');
           IF v_tx IS NULL OR v_tx = '' OR v_amt IS NULL OR v_amt <= 0 OR v_when < cfg.sync_from THEN CONTINUE; END IF;
           INSERT INTO binance_pay_inbox (user_id, transaction_id, order_id, order_type, occurred_at, amount, currency, payer_name, payer_binance_id, raw, binance_account_id)
           VALUES (p_user, v_tx, v_ord, el->>'order_type', v_when, v_amt, v_cur, v_payer, el->>'payer_id', el->'raw', p_account)
           ON CONFLICT (user_id, transaction_id) DO NOTHING RETURNING id INTO v_id;
           IF v_id IS NULL THEN CONTINUE; END IF;
           n := n + 1;
           IF v_cur IN ('USDT', 'USDC', 'FDUSD', 'BUSD', 'USD') THEN
             INSERT INTO bank_movements (user_id, account, type, currency, amount, rate, amount_usd, concept, reference, sender_name, movement_date, status)
             VALUES (p_user, 'binance_pay', 'ingreso', 'USD', v_amt, 1, v_amt,
                     'Pago recibido en Binance Pay' || COALESCE(' · ' || v_label, ''), COALESCE(v_ord, v_tx), v_payer, (v_when AT TIME ZONE 'America/Caracas')::date, 'recibido')
             RETURNING id INTO v_mov;
             UPDATE binance_pay_inbox SET bank_movement_id = v_mov WHERE id = v_id;
           ELSE
             -- otra moneda (BNB, BTC...): no se convierte sola, queda para revisar
             UPDATE binance_pay_inbox SET status = 'revisar' WHERE id = v_id;
           END IF;
         END LOOP;
         RETURN n;
       END; $function$;

-- los que ya habían entrado sin asignar a ninguna cobranza dejan de contarse como saldo confirmado
UPDATE public.bank_movements SET status = 'recibido' WHERE account = 'binance_pay' AND pago_id IS NULL AND status = 'confirmado';
