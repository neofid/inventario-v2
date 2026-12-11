-- Caso real: cobro de Bs 81.099,00 (operación 1226739892), transferido el 04/11/2026 según el comprobante
-- (proof_date), pero registrado en el sistema el 09/11/2026. El movimiento de banco que se crea al confirmar
-- el cobro nunca fijaba movement_date, así que tomaba el valor por defecto de la columna: CURRENT_DATE (el día
-- en que se registra/confirma, no el día real de la transferencia). La conciliación de extracto solo busca
-- coincidencias dentro de ±3 días: con 5 días de diferencia, el cobro -- que ya existía y ya estaba confirmado
-- -- no aparecía como encontrado, y el sistema lo mostraba como "sin cobro" en Otros movimientos.
-- Ahora movement_date se fija con la fecha del comprobante (proof_date) cuando la hay, para que coincida con
-- la fecha real de la operación bancaria y la conciliación lo encuentre, sin importar cuántos días después se
-- registre el cobro en el sistema.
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
                                    client_id, client_name, seller_id, seller_name, sale_number, created_by, status, created_at, movement_date)
       SELECT pg.user_id,
              CASE pg.method WHEN 'zelle' THEN 'zelle' WHEN 'transferencia_ves' THEN 'bs' WHEN 'bancolombia' THEN 'bancolombia' ELSE 'otro' END,
              'ingreso', pg.currency, pg.amount, pg.rate, pg.amount_usd,
              CASE WHEN b.cuenta_id IS NULL THEN 'Cobranza pago adelantado (saldo a favor) · ' || COALESCE((SELECT c0.name FROM clients c0 WHERE c0.id = b.client_id), 'cliente')
                   ELSE 'Cobranza factura #' || COALESCE(cu.sale_number::text, cu.id::text) || ' · ' || COALESCE(cu.client_name, 'cliente') END,
              pg.id, b.cuenta_id, b.client_id, COALESCE(cu.client_name, (SELECT c1.name FROM clients c1 WHERE c1.id = b.client_id)), b.seller_id, sl.name, cu.sale_number, NULL, 'recibido', pg.created_at,
              COALESCE(pg.proof_date, pg.created_at::date)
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
                              client_id, client_name, seller_id, seller_name, sale_number, created_by, movement_date)
  VALUES (ctx.target_user_id, v_acc, 'ingreso', pg.currency, pg.amount, pg.rate, pg.amount_usd,
          'Cobranza ' || cobranza_invoices_label(pg.id) || ' · ' || COALESCE(v_client, 'cliente'),
          pg.id, b.cuenta_id, b.client_id, v_client, b.seller_id, v_seller, v_sale, auth.uid(),
          COALESCE(pg.proof_date, CURRENT_DATE))
  ON CONFLICT (pago_id) DO UPDATE SET status = 'confirmado', concept = EXCLUDED.concept, movement_date = EXCLUDED.movement_date;
  UPDATE cobranza_pagos SET status = 'confirmado', authorized_by = CASE WHEN pg.mismatch THEN auth.uid() END, authorized_note = CASE WHEN pg.mismatch THEN btrim(p_note) END, abono_id = v_abono, reviewed_by = auth.uid(), reviewed_at = now() WHERE id = p_pago_id;
END; $function$;
