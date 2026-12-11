-- Tercer caso de "Sin asignar": a veces el mismo gasto/ingreso quedó registrado DOS veces -- una vez a mano
-- (ej. "Gastos operativos" con su propio ID de orden) y otra porque Binance Pay lo sincronizó solo. No es un
-- traspaso ni un retiro de caja chica: es otro movimiento bancario ya confirmado, de la misma cuenta.
ALTER TABLE public.bank_movements ADD COLUMN IF NOT EXISTS duplicate_movement_id bigint;

CREATE OR REPLACE FUNCTION public.bank_link_duplicate_to_movement(p_movement_id bigint, p_target_id bigint)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE ctx record; v_mov record; v_target record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF NOT (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['cajachica']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;

  SELECT * INTO v_mov FROM bank_movements WHERE id = p_movement_id AND user_id = ctx.target_user_id FOR UPDATE;
  IF v_mov IS NULL THEN RAISE EXCEPTION 'Movimiento no encontrado'; END IF;
  IF v_mov.status <> 'recibido' OR v_mov.pago_id IS NOT NULL THEN RAISE EXCEPTION 'Este movimiento ya está confirmado o asignado a una cobranza'; END IF;
  IF v_mov.cambio_id IS NOT NULL OR v_mov.caja_movement_id IS NOT NULL THEN RAISE EXCEPTION 'Este movimiento ya está relacionado con algo'; END IF;
  IF p_target_id = p_movement_id THEN RAISE EXCEPTION 'Elige otro movimiento'; END IF;

  SELECT * INTO v_target FROM bank_movements WHERE id = p_target_id AND user_id = ctx.target_user_id;
  IF v_target IS NULL THEN RAISE EXCEPTION 'Movimiento a relacionar no encontrado'; END IF;
  IF v_target.status <> 'confirmado' THEN RAISE EXCEPTION 'Ese movimiento todavía no está confirmado'; END IF;
  IF v_target.account <> v_mov.account OR v_target.type <> v_mov.type THEN RAISE EXCEPTION 'Deben ser de la misma cuenta y del mismo tipo (ingreso/egreso)'; END IF;
  IF EXISTS (SELECT 1 FROM bank_movements WHERE duplicate_movement_id = p_target_id) THEN RAISE EXCEPTION 'Ese movimiento ya está relacionado con otro duplicado'; END IF;
  IF abs(v_target.amount - v_mov.amount) > 0.05 THEN
    RAISE EXCEPTION 'El monto no coincide: ese movimiento trae % y este trae %', v_target.amount, v_mov.amount;
  END IF;

  UPDATE bank_movements SET status = 'rechazado', duplicate_movement_id = p_target_id,
         concept = COALESCE(concept, '') || ' · relacionado con el movimiento N°' || p_target_id || ' (el mismo gasto, registrado aparte)'
   WHERE id = p_movement_id;
END $function$;
GRANT EXECUTE ON FUNCTION public.bank_link_duplicate_to_movement(bigint, bigint) TO authenticated;
