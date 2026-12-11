-- El botón "Confirmar" que usa la oficina para revisar pagos es genérico para todos los métodos: para
-- Binance Pay, confirmaba el cobro con solo el visto bueno de la oficina, sin comparar nada contra la API de
-- Binance -- aunque ya existe binance_pay_reconcile(), que sí hace esa comparación (mismo ID de orden/
-- comprobante y monto), esa función solo corría en otros momentos (al registrar el cobro, al confirmar otro
-- pago...), nunca en el botón de Confirmar en sí. Eso dejaba abierta la puerta a confirmar a mano un cobro de
-- Binance Pay que el cliente dice haber hecho pero que nunca llegó realmente a la cuenta.
-- Ahora, al confirmar un cobro de Binance Pay, primero se corre esa misma comparación: si el ID de orden/
-- comprobante y el monto coinciden con una transacción real ya sincronizada de Binance, se confirma (como
-- siempre). Si NO coincide con nada real, el cobro se rechaza solo (status='rechazado', con el motivo), en vez
-- de poder confirmarse a mano sin esa verificación.
-- La función ahora devuelve un texto con lo que pasó, para que la pantalla le diga a la oficina si de verdad
-- se confirmó o si se rechazó por no encontrar la transacción.
CREATE OR REPLACE FUNCTION public.confirm_cobranza_pago(p_pago_id bigint, p_note text DEFAULT NULL::text)
 RETURNS text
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

  IF pg.method = 'binance_pay' THEN
    -- solo se confirma si el ID de orden/comprobante y el monto coinciden con una transacción real ya
    -- sincronizada de Binance Pay; si no, se rechaza solo en vez de confirmarse a mano sin verificar.
    PERFORM binance_pay_reconcile(ctx.target_user_id);
    SELECT * INTO pg FROM cobranza_pagos WHERE id = p_pago_id;
    IF pg.status = 'confirmado' THEN
      RETURN 'Pago confirmado: coincide con la transacción real de Binance Pay.';
    END IF;
    UPDATE cobranza_pagos
       SET status = 'rechazado', reviewed_by = auth.uid(), reviewed_at = now(),
           reject_reason = 'No se encontró en Binance Pay ninguna transacción con ese ID de orden/comprobante y monto.'
     WHERE id = p_pago_id;
    RETURN 'Rechazado: no se encontró en Binance Pay ninguna transacción con ese ID de orden/comprobante y monto. Verifica el dato con el cliente.';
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
  RETURN 'Pago confirmado.';
END; $function$;
