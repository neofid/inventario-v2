-- La API de Binance Pay también reporta los pagos que Diservenca envía a otra cuenta (no solo los que recibe):
-- vienen con el monto en negativo. Antes se descartaban (solo se tomaba amount > 0), así que un retiro hecho
-- directo por Binance Pay nunca bajaba el saldo de Bancos. Ahora también se registran, como "egreso" y
-- "por confirmar" igual que los ingresos (no se confirman solos).
CREATE OR REPLACE FUNCTION public.binance_pay_ingest(p_user uuid, p_items jsonb, p_account bigint DEFAULT NULL::bigint)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
       DECLARE el jsonb; cfg record; n integer := 0; v_id bigint; v_mov bigint; v_amt numeric; v_abs numeric; v_tipo text;
               v_cur text; v_when timestamptz; v_payer text; v_tx text; v_ord text; v_label text;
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
           IF v_tx IS NULL OR v_tx = '' OR v_amt IS NULL OR v_amt = 0 OR v_when < cfg.sync_from THEN CONTINUE; END IF;
           v_abs := abs(v_amt);
           v_tipo := CASE WHEN v_amt < 0 THEN 'egreso' ELSE 'ingreso' END;
           INSERT INTO binance_pay_inbox (user_id, transaction_id, order_id, order_type, occurred_at, amount, currency, payer_name, payer_binance_id, raw, binance_account_id)
           VALUES (p_user, v_tx, v_ord, el->>'order_type', v_when, v_amt, v_cur, v_payer, el->>'payer_id', el->'raw', p_account)
           ON CONFLICT (user_id, transaction_id) DO NOTHING RETURNING id INTO v_id;
           IF v_id IS NULL THEN CONTINUE; END IF;
           n := n + 1;
           IF v_cur IN ('USDT', 'USDC', 'FDUSD', 'BUSD', 'USD') THEN
             INSERT INTO bank_movements (user_id, account, type, currency, amount, rate, amount_usd, concept, reference, sender_name, movement_date, status)
             VALUES (p_user, 'binance_pay', v_tipo, 'USD', v_abs, 1, v_abs,
                     (CASE WHEN v_tipo = 'egreso' THEN 'Pago enviado por Binance Pay' ELSE 'Pago recibido en Binance Pay' END) || COALESCE(' · ' || v_label, ''),
                     COALESCE(v_ord, v_tx), v_payer, (v_when AT TIME ZONE 'America/Caracas')::date, 'recibido')
             RETURNING id INTO v_mov;
             UPDATE binance_pay_inbox SET bank_movement_id = v_mov WHERE id = v_id;
           ELSE
             -- otra moneda (BNB, BTC...): no se convierte sola, queda para revisar
             UPDATE binance_pay_inbox SET status = 'revisar' WHERE id = v_id;
           END IF;
         END LOOP;
         RETURN n;
       END; $function$;

-- la conciliación de duplicados contra Cambios ahora distingue ingreso/egreso en vez de asumir que todo es ingreso
CREATE OR REPLACE FUNCTION public.binance_pay_reconcile_cambios(p_user uuid DEFAULT NULL::uuid) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE n integer;
BEGIN
  WITH unassigned AS (
    SELECT bm.id AS bm_id, bm.user_id, bm.type, bm.amount, bm.movement_date, i.id AS inbox_id,
           row_number() OVER (PARTITION BY bm.user_id, bm.type, round(bm.amount, 2) ORDER BY bm.id) AS rn
      FROM bank_movements bm
      JOIN binance_pay_inbox i ON i.bank_movement_id = bm.id
     WHERE bm.account = 'binance_pay' AND bm.status = 'recibido' AND bm.pago_id IS NULL AND bm.cambio_id IS NULL
       AND (p_user IS NULL OR bm.user_id = p_user)
  ),
  cambios_legs AS (
    SELECT c.id AS cambio_bm_id, c.user_id, c.type, c.amount, c.movement_date,
           row_number() OVER (PARTITION BY c.user_id, c.type, round(c.amount, 2) ORDER BY c.id) AS rn
      FROM bank_movements c
     WHERE c.account = 'binance_pay' AND c.cambio_id IS NOT NULL
       AND (p_user IS NULL OR c.user_id = p_user)
  ),
  matched AS (
    SELECT u.bm_id, u.inbox_id
      FROM unassigned u
      JOIN cambios_legs c ON c.user_id = u.user_id AND c.type = u.type AND round(c.amount, 2) = round(u.amount, 2) AND c.rn = u.rn
     -- el Cambio suele registrarse varios días después de que el dinero realmente entró o salió de Binance
     WHERE abs(c.movement_date - u.movement_date) <= 15
  ),
  del AS (DELETE FROM bank_movements WHERE id IN (SELECT bm_id FROM matched) RETURNING id)
  UPDATE binance_pay_inbox SET status = 'conciliado' WHERE id IN (SELECT inbox_id FROM matched);
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
END $$;

-- trae de una vez los últimos 90 días (antes el sync normal solo mira 3 días hacia atrás) para recuperar
-- los egresos de octubre que nunca se registraron por el filtro viejo; misma llamada que hace binance_pay_tick()
-- cada 5 minutos, solo que con mas dias hacia atras
SELECT net.http_post(
  url := 'https://buivmfbeycazvxwbiwuy.supabase.co/functions/v1/binance-pay-sync?days=90',
  headers := jsonb_build_object('Content-Type', 'application/json', 'Authorization', 'Bearer eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImJ1aXZtZmJleWNhenZ4d2Jpd3V5Iiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTIyNTAzODgsImV4cCI6MjEwNzgyNjM4OH0.-PNCXYHsvQ4onvdh0JjxSwvUklIsWKo-MK0O7edrKIE', 'x-region', 'sa-east-1'),
  body := '{}'::jsonb,
  timeout_milliseconds := 25000
);
