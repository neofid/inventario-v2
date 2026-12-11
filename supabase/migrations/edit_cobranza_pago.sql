-- Corregir un pago que todavía NO está aprobado (por_confirmar o en_transito): monto, comprobante, referencia, quien envía, fecha. Nunca elimina.
-- Cada cambio queda en el historial cobranza_pago_edits (antes y después).
-- Reglas:
--  * el monto solo se cambia mientras el pago no esté aprobado (por_confirmar o en_transito) y cubra UNA sola factura;
--  * en pagos ya aprobados o que cubren varias facturas solo se corrigen los datos del comprobante (referencia, quien envía,
--    fecha y fotos), nunca el dinero.

CREATE TABLE IF NOT EXISTS public.cobranza_pago_edits (
  id bigserial PRIMARY KEY,
  pago_id bigint NOT NULL,
  edited_by uuid,
  edited_at timestamptz NOT NULL DEFAULT now(),
  reason text,
  before jsonb,
  after jsonb
);
ALTER TABLE public.cobranza_pago_edits ENABLE ROW LEVEL SECURITY;

CREATE OR REPLACE FUNCTION public.edit_cobranza_pago(
  p_pago_id bigint, p_amount numeric DEFAULT NULL, p_reference text DEFAULT NULL, p_sender_name text DEFAULT NULL,
  p_proof_date date DEFAULT NULL, p_photos text[] DEFAULT NULL, p_reason text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE ctx record; pg record; b record; cu record; ap record; v_napps int; v_usd numeric; v_old jsonb; v_new jsonb;
        v_abono bigint; v_room numeric; v_pend numeric; v_amount_changed boolean := false;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF NOT (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['cxc']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;
  SELECT * INTO pg FROM cobranza_pagos WHERE id = p_pago_id AND user_id = ctx.target_user_id FOR UPDATE;
  IF pg IS NULL THEN RAISE EXCEPTION 'Pago no encontrado'; END IF;
  IF pg.status NOT IN ('por_confirmar', 'en_transito') THEN RAISE EXCEPTION 'Este pago ya fue aprobado: no se puede modificar'; END IF;
  IF COALESCE(btrim(p_reason), '') = '' THEN RAISE EXCEPTION 'Escribe el motivo de la corrección'; END IF;
  IF p_photos IS NOT NULL AND array_length(p_photos, 1) > 3 THEN RAISE EXCEPTION 'Máximo 3 fotos por pago'; END IF;
  SELECT * INTO b FROM cobranzas WHERE id = pg.cobranza_id;
  v_old := jsonb_build_object('amount', pg.amount, 'amount_usd', pg.amount_usd, 'reference', pg.reference, 'sender_name', pg.sender_name,
                              'proof_date', pg.proof_date, 'photos', to_jsonb(pg.photos), 'status', pg.status);

  IF p_amount IS NOT NULL AND abs(p_amount - pg.amount) > 0.0001 THEN
    v_amount_changed := true;
    IF p_amount <= 0 THEN RAISE EXCEPTION 'Monto inválido'; END IF;
    IF pg.status NOT IN ('por_confirmar', 'en_transito') THEN
      RAISE EXCEPTION 'Este pago ya fue aprobado: el monto no se puede cambiar (solo los datos del comprobante)';
    END IF;
    SELECT count(*) INTO v_napps FROM cobranza_pago_aplicaciones WHERE pago_id = pg.id;
    IF v_napps > 1 THEN RAISE EXCEPTION 'Este pago cubre varias facturas: el monto no se puede cambiar aquí'; END IF;
    IF pg.method = 'saldo_favor' THEN RAISE EXCEPTION 'El saldo a favor no se edita'; END IF;
    v_usd := CASE WHEN pg.currency = 'USD' THEN p_amount ELSE round(p_amount / NULLIF(pg.rate, 0), 2) END;
    IF v_usd IS NULL OR v_usd <= 0 THEN RAISE EXCEPTION 'Monto inválido'; END IF;

    IF pg.status = 'en_transito' THEN
      -- el abono ya está aplicado a la factura: se deshace y se vuelve a aplicar con el monto correcto
      PERFORM cobranza_reverse_pago(pg.id);
    END IF;
    SELECT * INTO cu FROM cuentas_por_cobrar WHERE id = b.cuenta_id FOR UPDATE;
    SELECT COALESCE(sum(a.amount_usd), 0) INTO v_pend FROM cobranza_pago_aplicaciones a JOIN cobranza_pagos q ON q.id = a.pago_id
     WHERE a.cuenta_id = cu.id AND q.status = 'por_confirmar' AND q.id <> pg.id;
    v_room := (cu.total_amount - cu.paid_amount) - v_pend;
    IF v_usd > v_room + 0.01 THEN
      RAISE EXCEPTION 'El monto (% USD) supera el saldo de la factura (% USD)', v_usd, round(v_room, 2);
    END IF;

    UPDATE cobranza_pagos SET amount = p_amount, amount_usd = v_usd WHERE id = pg.id;
    IF v_napps = 1 THEN
      UPDATE cobranza_pago_aplicaciones SET amount_usd = v_usd WHERE pago_id = pg.id;
    END IF;
    IF pg.status = 'en_transito' THEN
      IF v_napps = 1 THEN
        SELECT * INTO ap FROM cobranza_pago_aplicaciones WHERE pago_id = pg.id;
        v_abono := apply_cpc_abono(ap.cuenta_id, v_usd, 'Cobranza en transito · ' || COALESCE(b.note, '') || ' · ' || p_amount || ' ' || pg.currency || ' (corregido)');
        UPDATE cobranza_pago_aplicaciones SET abono_id = v_abono WHERE id = ap.id;
      ELSE
        v_abono := apply_cpc_abono(b.cuenta_id, v_usd, 'Cobranza en transito · ' || p_amount || ' ' || pg.currency || ' (corregido)');
      END IF;
      UPDATE cobranza_pagos SET abono_id = v_abono WHERE id = pg.id;
    END IF;
    -- el movimiento de banco que se creó al registrar el pago sigue el mismo monto
    UPDATE bank_movements SET amount = p_amount, amount_usd = v_usd WHERE pago_id = pg.id;
  END IF;

  UPDATE cobranza_pagos SET
    reference   = CASE WHEN p_reference   IS NULL THEN reference   ELSE NULLIF(btrim(p_reference), '') END,
    sender_name = CASE WHEN p_sender_name IS NULL THEN sender_name ELSE NULLIF(btrim(p_sender_name), '') END,
    proof_date  = COALESCE(p_proof_date, proof_date),
    photos      = COALESCE(p_photos, photos),
    -- una foto nueva ya no coincide con el monto leído del comprobante anterior
    mismatch    = CASE WHEN v_amount_changed OR p_photos IS NOT NULL THEN false ELSE mismatch END
  WHERE id = pg.id;

  SELECT jsonb_build_object('amount', amount, 'amount_usd', amount_usd, 'reference', reference, 'sender_name', sender_name,
                            'proof_date', proof_date, 'photos', to_jsonb(photos), 'status', status) INTO v_new FROM cobranza_pagos WHERE id = pg.id;
  INSERT INTO cobranza_pago_edits (pago_id, edited_by, reason, before, after) VALUES (pg.id, auth.uid(), btrim(p_reason), v_old, v_new);
END $$;

REVOKE ALL ON FUNCTION public.edit_cobranza_pago(bigint, numeric, text, text, date, text[], text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.edit_cobranza_pago(bigint, numeric, text, text, date, text[], text) TO authenticated;
