-- El sistema confundía dos cosas distintas en un solo estado: si la plata ya es real (confirmada, cuenta para
-- el Disponible) y si ya se asignó a una cobranza de un cliente. Un ingreso de Binance Pay nuevo quedaba en
-- status='recibido' hasta que alguien lo asignaba a una cobranza -- y ASIGNARLO era lo que lo sumaba al
-- Disponible. Pero la plata ya estaba ahí desde que entró: asignarla a una cobranza es solo decir de quién es,
-- no hacer que exista. Por eso el Disponible pegaba saltos (hacia arriba cuando se asignaba algo viejo) en vez
-- de reflejar la plata real de la cuenta en todo momento.
-- Ahora un ingreso de Binance Pay entra ya 'confirmado' (cuenta para el Disponible desde el primer momento),
-- con pago_id vacío ("Sin asignar") hasta que se concilie con una cobranza -- asignarlo después ya no suma
-- nada, solo le pone nombre a una plata que ya estaba contada.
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
             -- ¿esta misma plata ya quedó registrada por otro lado -- un Cambio que la trajo/llevó, o (si es un
             -- egreso) un gasto ya cargado a mano -- con el mismo monto y fecha cercana? si es así, es el mismo
             -- movimiento: se enlaza con ese en vez de crear uno nuevo.
             SELECT bm.id INTO v_mov FROM bank_movements bm
              WHERE bm.user_id = p_user AND bm.account = 'binance_pay' AND bm.currency = 'USD' AND bm.type = v_tipo
                AND (bm.cambio_id IS NOT NULL OR (bm.status = 'confirmado' AND bm.pago_id IS NULL AND bm.cambio_id IS NULL))
                AND abs(bm.amount - v_abs) < 0.01
                AND bm.movement_date BETWEEN (v_when AT TIME ZONE 'America/Caracas')::date - 2 AND (v_when AT TIME ZONE 'America/Caracas')::date + 2
                AND NOT EXISTS (SELECT 1 FROM binance_pay_inbox bx WHERE bx.bank_movement_id = bm.id)
              ORDER BY abs(bm.movement_date - (v_when AT TIME ZONE 'America/Caracas')::date)
              LIMIT 1;
             IF v_mov IS NULL THEN
               -- el ingreso entra ya confirmado (plata real desde que llega); el egreso sigue "recibido" hasta
               -- que se concilie a mano con el gasto real, para no restar del Disponible sin que nadie lo revise.
               INSERT INTO bank_movements (user_id, account, type, currency, amount, rate, amount_usd, concept, reference, sender_name, movement_date, status)
               VALUES (p_user, 'binance_pay', v_tipo, 'USD', v_abs, 1, v_abs,
                       (CASE WHEN v_tipo = 'egreso' THEN 'Pago enviado por Binance Pay' ELSE 'Pago recibido en Binance Pay' END) || COALESCE(' · ' || v_label, ''),
                       COALESCE(v_ord, v_tx), v_payer, (v_when AT TIME ZONE 'America/Caracas')::date,
                       CASE WHEN v_tipo = 'ingreso' THEN 'confirmado' ELSE 'recibido' END)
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

-- "Por confirmar"/"Sin asignar" de Binance Pay ahora es plata YA confirmada que todavía no tiene pago_id (no
-- es que falte confirmarla, es que falta decir de qué cobranza es). En las demás cuentas sigue siendo dinero
-- que la oficina todavía no ha confirmado (status='recibido'), sin cambios.
CREATE OR REPLACE FUNCTION public.get_bank_balances()
 RETURNS TABLE(account text, currency text, balance numeric, balance_usd numeric,
               disponible numeric, disponible_usd numeric, por_confirmar numeric, por_confirmar_usd numeric)
 LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR NOT (ctx.role IN ('admin', 'oficina') OR can_access_owner(ctx.target_user_id, ARRAY['cajachica']::text[])) THEN RETURN; END IF;
  RETURN QUERY
  SELECT bm.account, bm.currency,
         conf.monto, conf.monto_usd,
         conf.monto - COALESCE(out_.monto, 0), conf.monto_usd - COALESCE(out_.monto_usd, 0),
         COALESCE(in_.monto, 0), COALESCE(in_.monto_usd, 0)
    FROM (SELECT DISTINCT b.account, b.currency FROM bank_movements b WHERE b.user_id = ctx.target_user_id) bm
    LEFT JOIN LATERAL (
      SELECT COALESCE(sum(CASE WHEN type = 'ingreso' THEN amount ELSE -amount END), 0) AS monto,
             COALESCE(sum(CASE WHEN type = 'ingreso' THEN COALESCE(amount_usd, 0) ELSE -COALESCE(amount_usd, 0) END), 0) AS monto_usd
        FROM bank_movements m WHERE m.user_id = ctx.target_user_id AND m.account = bm.account AND m.currency = bm.currency AND m.status = 'confirmado'
    ) conf ON true
    LEFT JOIN LATERAL (
      SELECT CASE WHEN bm.account = 'binance_pay'
               THEN COALESCE(sum(amount) FILTER (WHERE status = 'confirmado' AND pago_id IS NULL), 0)
               ELSE COALESCE(sum(amount) FILTER (WHERE status = 'recibido'), 0)
             END AS monto,
             CASE WHEN bm.account = 'binance_pay'
               THEN COALESCE(sum(COALESCE(amount_usd, 0)) FILTER (WHERE status = 'confirmado' AND pago_id IS NULL), 0)
               ELSE COALESCE(sum(COALESCE(amount_usd, 0)) FILTER (WHERE status = 'recibido'), 0)
             END AS monto_usd
        FROM bank_movements m WHERE m.user_id = ctx.target_user_id AND m.account = bm.account AND m.currency = bm.currency AND m.type = 'ingreso'
    ) in_ ON true
    LEFT JOIN LATERAL (
      SELECT sum(amount) AS monto, sum(COALESCE(amount_usd, 0)) AS monto_usd
        FROM bank_movements m WHERE m.user_id = ctx.target_user_id AND m.account = bm.account AND m.currency = bm.currency AND m.status = 'recibido' AND m.type = 'egreso'
    ) out_ ON true;
END $function$;
REVOKE ALL ON FUNCTION public.get_bank_balances() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_bank_balances() TO authenticated;

-- Los ingresos de Binance Pay que ya estaban "Sin asignar" (recibidos, sin pago_id) antes de este cambio
-- pasan a 'confirmado' una sola vez, para que queden contados de inmediato en el Disponible, sin que nadie
-- tenga que confirmarlos a mano uno por uno. No cambia nada más (ni el monto, ni el concepto, ni pago_id).
UPDATE bank_movements
   SET status = 'confirmado'
 WHERE account = 'binance_pay' AND currency = 'USD' AND type = 'ingreso' AND status = 'recibido' AND pago_id IS NULL;
