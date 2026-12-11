-- Blindaje contra el desajuste de saldo de Binance Pay (ya pasó dos veces: hubo que "sincerar" el saldo a mano).
-- Causa: cuando se registra un Cambio que trae dinero a Binance (p. ej. "Cambio N°9 · Zelle → Binance"), se crea
-- un bank_movements ya 'confirmado' con cambio_id. Pero esa misma plata, al llegar a Binance Pay, también la
-- detecta la sincronización automática (binance_pay_ingest) y crea OTRO bank_movements de esa misma plata, esta
-- vez 'recibido' (sin asignar). Si ese "recibido" se termina confirmando por cualquier otro lado, la plata quedó
-- contada dos veces: una por el Cambio, otra por la sincronización.
-- Ahora, antes de crear el movimiento de la sincronización, se revisa si ya existe un movimiento de un Cambio
-- (cambio_id no nulo) a esta cuenta, mismo monto (± 1 centavo) y fecha cercana (± 2 días), que todavía no esté
-- vinculado a ningún otro pago de Binance Pay. Si lo hay, la transacción se registra en el buzón (para no volver
-- a procesarla si Binance la reporta de nuevo) pero NO se crea un bank_movements nuevo: se enlaza directamente
-- al movimiento del Cambio que ya representa esa plata.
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
             -- ¿esta plata ya entró como un Cambio (traspaso propio) a esta misma cuenta? si es así, es el mismo
             -- dinero: se enlaza con ese movimiento en vez de crear uno nuevo.
             SELECT bm.id INTO v_mov FROM bank_movements bm
              WHERE bm.user_id = p_user AND bm.account = 'binance_pay' AND bm.currency = 'USD' AND bm.type = 'ingreso' AND bm.cambio_id IS NOT NULL
                AND abs(bm.amount - v_amt) < 0.01
                AND bm.movement_date BETWEEN (v_when AT TIME ZONE 'America/Caracas')::date - 2 AND (v_when AT TIME ZONE 'America/Caracas')::date + 2
                AND NOT EXISTS (SELECT 1 FROM binance_pay_inbox bx WHERE bx.bank_movement_id = bm.id)
              ORDER BY abs(bm.movement_date - (v_when AT TIME ZONE 'America/Caracas')::date)
              LIMIT 1;
             IF v_mov IS NULL THEN
               INSERT INTO bank_movements (user_id, account, type, currency, amount, rate, amount_usd, concept, reference, sender_name, movement_date, status)
               VALUES (p_user, 'binance_pay', 'ingreso', 'USD', v_amt, 1, v_amt,
                       'Pago recibido en Binance Pay' || COALESCE(' · ' || v_label, ''), COALESCE(v_ord, v_tx), v_payer, (v_when AT TIME ZONE 'America/Caracas')::date, 'recibido')
               RETURNING id INTO v_mov;
             END IF;
             UPDATE binance_pay_inbox SET bank_movement_id = v_mov WHERE id = v_id;
           ELSE
             -- otra moneda (BNB, BTC...): no se convierte sola, queda para revisar
             UPDATE binance_pay_inbox SET status = 'revisar' WHERE id = v_id;
           END IF;
         END LOOP;
         RETURN n;
       END; $function$;
