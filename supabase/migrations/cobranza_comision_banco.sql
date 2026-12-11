-- La comisión que cobra el banco (Provincial, Bancaribe…) por una transferencia en Bs solo se sabe al consultar
-- la cuenta, así que se tiene que poder poner al confirmar el pago o después, ya aprobado (no solo al registrarlo,
-- que es lo único que existía). set_cobranza_commission() pone o corrige la comisión de un pago en Bs en
-- cualquier momento y ajusta el movimiento de banco para que quede neto de esa comisión.

CREATE OR REPLACE FUNCTION public.set_cobranza_commission(p_pago_id bigint, p_commission numeric, p_reason text DEFAULT NULL)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; pg record; m record; v_old jsonb; v_new jsonb; v_net numeric;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role = 'vendedor' OR NOT (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['cxc']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;
  SELECT * INTO pg FROM cobranza_pagos WHERE id = p_pago_id AND user_id = ctx.target_user_id FOR UPDATE;
  IF pg.id IS NULL THEN RAISE EXCEPTION 'Pago no encontrado'; END IF;
  IF pg.currency <> 'VES' THEN RAISE EXCEPTION 'La comisión del banco solo aplica a pagos en bolívares'; END IF;
  IF p_commission IS NULL OR p_commission < 0 THEN RAISE EXCEPTION 'La comisión no puede ser negativa'; END IF;
  IF p_commission >= pg.amount THEN RAISE EXCEPTION 'La comisión no puede ser mayor o igual que el monto del pago'; END IF;

  v_old := jsonb_build_object('commission', pg.commission);
  UPDATE cobranza_pagos SET commission = p_commission WHERE id = pg.id;

  SELECT * INTO m FROM bank_movements WHERE pago_id = pg.id AND type = 'ingreso' FOR UPDATE;
  IF m.id IS NOT NULL THEN
    v_net := pg.amount - p_commission;
    UPDATE bank_movements SET amount = v_net,
           amount_usd = CASE WHEN COALESCE(m.rate, 0) > 0 THEN round(v_net / m.rate, 2) ELSE m.amount_usd END,
           concept = regexp_replace(COALESCE(m.concept, ''), ' · neto de comisión del banco \(Bs [0-9.,]+\)$', '')
                      || CASE WHEN p_commission > 0 THEN ' · neto de comisión del banco (Bs ' || to_char(p_commission, 'FM999G999G999D00') || ')' ELSE '' END
     WHERE id = m.id;
  END IF;

  v_new := jsonb_build_object('commission', p_commission);
  INSERT INTO cobranza_pago_edits (pago_id, edited_by, reason, before, after) VALUES (pg.id, auth.uid(), NULLIF(btrim(COALESCE(p_reason, '')), ''), v_old, v_new);
END $function$;
REVOKE ALL ON FUNCTION public.set_cobranza_commission(bigint, numeric, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_cobranza_commission(bigint, numeric, text) TO authenticated;
