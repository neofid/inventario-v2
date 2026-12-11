-- Cobranza puede cambiar la tasa de un pago en bolívares o en pesos mientras está por confirmar (el cliente recibió o se cobró a destiempo y toma la tasa actual).
-- El vendedor no puede: solo Oficina, administradores y quienes manejan Cuentas por Cobrar. Queda en el historial del pago con el motivo.
-- Al cambiar la tasa se recalculan los dólares del pago, lo que se aplica a su factura y el movimiento del banco.
CREATE OR REPLACE FUNCTION public.change_cobranza_pago_rate(p_pago_id bigint, p_rate numeric, p_reason text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; pg record; b record; cu record; v_napps int; v_usd numeric; v_old jsonb; v_new jsonb; v_pend numeric; v_room numeric; v_cuenta bigint; v_txt text;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF NOT (ctx.role = 'admin' OR can_access_owner(ctx.target_user_id, ARRAY['cxc']::text[])) THEN
    RAISE EXCEPTION 'Solo Cobranza puede cambiar la tasa de un pago';
  END IF;
  SELECT * INTO pg FROM cobranza_pagos WHERE id = p_pago_id AND user_id = ctx.target_user_id FOR UPDATE;
  IF pg IS NULL THEN RAISE EXCEPTION 'Pago no encontrado'; END IF;
  IF pg.status <> 'por_confirmar' THEN RAISE EXCEPTION 'La tasa solo se puede cambiar mientras el pago está por confirmar'; END IF;
  IF pg.currency = 'USD' OR pg.method = 'saldo_favor' THEN RAISE EXCEPTION 'Solo los pagos en bolívares o en pesos tienen tasa'; END IF;
  IF p_rate IS NULL OR p_rate <= 0 THEN RAISE EXCEPTION 'La tasa debe ser mayor que cero'; END IF;
  IF char_length(btrim(COALESCE(p_reason, ''))) < 5 THEN RAISE EXCEPTION 'Escribe el motivo del cambio de tasa'; END IF;
  IF abs(p_rate - COALESCE(pg.rate, 0)) < 0.0001 THEN RAISE EXCEPTION 'La tasa es la misma: no hay nada que cambiar'; END IF;
  SELECT * INTO b FROM cobranzas WHERE id = pg.cobranza_id;
  SELECT count(*) INTO v_napps FROM cobranza_pago_aplicaciones WHERE pago_id = pg.id;
  IF v_napps > 1 THEN RAISE EXCEPTION 'Este pago cubre varias facturas: la tasa no se puede cambiar aquí'; END IF;

  v_usd := round(pg.amount / p_rate, 2);
  IF v_usd <= 0 THEN RAISE EXCEPTION 'Con esa tasa el pago queda en cero dólares'; END IF;
  -- el pago en dólares no puede pasar de lo que admite la factura (descontando lo demás que está por confirmar)
  SELECT COALESCE((SELECT a.cuenta_id FROM cobranza_pago_aplicaciones a WHERE a.pago_id = pg.id AND a.cuenta_id IS NOT NULL LIMIT 1), b.cuenta_id) INTO v_cuenta;
  IF v_cuenta IS NOT NULL THEN
    SELECT * INTO cu FROM cuentas_por_cobrar WHERE id = v_cuenta FOR UPDATE;
    IF cu.id IS NOT NULL THEN
      SELECT COALESCE(sum(a.amount_usd), 0) INTO v_pend FROM cobranza_pago_aplicaciones a JOIN cobranza_pagos q ON q.id = a.pago_id
       WHERE a.cuenta_id = cu.id AND q.status = 'por_confirmar' AND q.id <> pg.id;
      v_room := (cu.total_amount - cu.paid_amount) - v_pend;
      IF v_usd > v_room + 0.01 THEN
        RAISE EXCEPTION 'Con esa tasa el pago sería de % USD y la factura solo admite % USD', public._cxc_money(v_usd), public._cxc_money(round(v_room, 2));
      END IF;
    END IF;
  END IF;

  v_old := jsonb_build_object('amount', pg.amount, 'amount_usd', pg.amount_usd, 'rate', pg.rate, 'status', pg.status);
  UPDATE cobranza_pagos SET rate = p_rate, amount_usd = v_usd WHERE id = pg.id;
  IF v_napps = 1 THEN UPDATE cobranza_pago_aplicaciones SET amount_usd = v_usd WHERE pago_id = pg.id; END IF;
  -- el movimiento del banco (ya descontada la comisión) sigue la nueva tasa
  UPDATE bank_movements SET rate = p_rate, amount_usd = round(amount / p_rate, 2) WHERE pago_id = pg.id;
  v_new := jsonb_build_object('amount', pg.amount, 'amount_usd', v_usd, 'rate', p_rate, 'status', pg.status);
  v_txt := format('Cambio de tasa de %s a %s (de $%s a $%s): %s', public._cxc_money(pg.rate), public._cxc_money(p_rate),
                  public._cxc_money(pg.amount_usd), public._cxc_money(v_usd), btrim(p_reason));
  INSERT INTO cobranza_pago_edits (pago_id, edited_by, reason, before, after) VALUES (pg.id, auth.uid(), v_txt, v_old, v_new);
  RETURN jsonb_build_object('amount_usd', v_usd, 'rate', p_rate, 'antes_usd', pg.amount_usd);
END $function$;
GRANT EXECUTE ON FUNCTION public.change_cobranza_pago_rate(bigint, numeric, text) TO authenticated;
