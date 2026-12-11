-- Lo mismo que "Relacionar con un traspaso" pero para cuando el dinero "Sin asignar" en realidad es un gasto que
-- se pagó con Binance Pay (u otro método) en vez de salir de Caja chica -- el retiro de caja chica ya existe y
-- quedó registrado, solo que nunca se enlazó con el movimiento bancario que de verdad lo pagó.
ALTER TABLE public.bank_movements ADD COLUMN IF NOT EXISTS caja_movement_id bigint;

CREATE OR REPLACE FUNCTION public.bank_link_duplicate_to_caja(p_movement_id bigint, p_caja_id bigint)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE ctx record; v_mov record; v_caja record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF NOT (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['cajachica']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;

  SELECT * INTO v_mov FROM bank_movements WHERE id = p_movement_id AND user_id = ctx.target_user_id FOR UPDATE;
  IF v_mov IS NULL THEN RAISE EXCEPTION 'Movimiento no encontrado'; END IF;
  IF v_mov.status <> 'recibido' OR v_mov.pago_id IS NOT NULL THEN RAISE EXCEPTION 'Este movimiento ya está confirmado o asignado a una cobranza'; END IF;
  IF v_mov.cambio_id IS NOT NULL OR v_mov.caja_movement_id IS NOT NULL THEN RAISE EXCEPTION 'Este movimiento ya está relacionado con algo'; END IF;

  SELECT * INTO v_caja FROM petty_cash_movements WHERE id = p_caja_id AND user_id = ctx.target_user_id;
  IF v_caja IS NULL THEN RAISE EXCEPTION 'Movimiento de caja chica no encontrado'; END IF;
  IF v_caja.type <> 'retiro' THEN RAISE EXCEPTION 'Solo se puede relacionar con un retiro de caja chica'; END IF;
  IF EXISTS (SELECT 1 FROM bank_movements WHERE caja_movement_id = p_caja_id) THEN RAISE EXCEPTION 'Ese retiro de caja chica ya está relacionado con otro movimiento'; END IF;
  IF abs(v_caja.amount - v_mov.amount) > 0.05 THEN
    RAISE EXCEPTION 'El monto no coincide: la caja chica registra % y este movimiento trae %', v_caja.amount, v_mov.amount;
  END IF;

  UPDATE bank_movements SET status = 'rechazado', caja_movement_id = p_caja_id,
         concept = COALESCE(concept, '') || ' · relacionado con el retiro de Caja chica N°' || p_caja_id || ' (pagó esto, no es un movimiento aparte)'
   WHERE id = p_movement_id;
END $function$;
GRANT EXECUTE ON FUNCTION public.bank_link_duplicate_to_caja(bigint, bigint) TO authenticated;
