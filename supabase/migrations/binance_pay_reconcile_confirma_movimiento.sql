-- binance_pay_reconcile() enlazaba el movimiento bancario con el cobro (pago_id, cliente, concepto) y marcaba
-- el COBRO (cobranza_pagos) como confirmado, pero nunca marcaba el MOVIMIENTO (bank_movements) como confirmado:
-- se quedaba para siempre en "recibido", sin contarse en el Disponible de Bancos, aunque en Cobranza ya apareciera
-- como pagado. Cuando mucho despues alguien lo confirmaba a mano (o una limpieza lo hacia en lote), el Disponible
-- de Binance Pay pegaba un salto grande y repentino con fecha vieja -- eso es lo que generaba la necesidad de
-- "sincerar" el saldo cada cierto tiempo. Ahora el movimiento se confirma en el mismo momento que el cobro.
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
                  seller_id = b.seller_id, seller_name = v_seller, sale_number = v_sale, status = 'confirmado',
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
