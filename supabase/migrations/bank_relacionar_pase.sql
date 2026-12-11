-- Cuarto caso de "Sin asignar": dinero que entró y volvió a salir por Binance Pay el mismo día o el siguiente,
-- por el mismo monto -- un "pase" (alguien cobró algo y ese mismo dinero se usó para pagar otra cosa, sin quedarse
-- en la cuenta). No es un traspaso, ni un retiro de caja, ni otro movimiento ya confirmado: son dos "Sin asignar"
-- (uno ingreso, uno egreso) que se cancelan entre sí.
CREATE OR REPLACE FUNCTION public.bank_link_pass_through(p_ingreso_id bigint, p_egreso_id bigint)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE ctx record; v_in record; v_out record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF NOT (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['cajachica']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF p_ingreso_id = p_egreso_id THEN RAISE EXCEPTION 'Elige dos movimientos distintos'; END IF;

  SELECT * INTO v_in FROM bank_movements WHERE id = p_ingreso_id AND user_id = ctx.target_user_id FOR UPDATE;
  SELECT * INTO v_out FROM bank_movements WHERE id = p_egreso_id AND user_id = ctx.target_user_id FOR UPDATE;
  IF v_in IS NULL OR v_out IS NULL THEN RAISE EXCEPTION 'Movimiento no encontrado'; END IF;
  IF v_in.type <> 'ingreso' OR v_out.type <> 'egreso' THEN RAISE EXCEPTION 'Elige un ingreso y un egreso'; END IF;
  IF v_in.status <> 'recibido' OR v_out.status <> 'recibido' THEN RAISE EXCEPTION 'Los dos deben estar "Sin asignar"'; END IF;
  IF v_in.pago_id IS NOT NULL OR v_out.pago_id IS NOT NULL THEN RAISE EXCEPTION 'Uno de los dos ya está asignado a una cobranza'; END IF;
  IF v_in.cambio_id IS NOT NULL OR v_in.caja_movement_id IS NOT NULL OR v_in.duplicate_movement_id IS NOT NULL
     OR v_out.cambio_id IS NOT NULL OR v_out.caja_movement_id IS NOT NULL OR v_out.duplicate_movement_id IS NOT NULL THEN
    RAISE EXCEPTION 'Uno de los dos ya está relacionado con algo';
  END IF;
  IF v_in.account <> v_out.account THEN RAISE EXCEPTION 'Deben ser de la misma cuenta'; END IF;
  IF abs(v_in.amount - v_out.amount) > 0.05 THEN
    RAISE EXCEPTION 'El monto no coincide: el ingreso trae % y el egreso trae %', v_in.amount, v_out.amount;
  END IF;

  UPDATE bank_movements SET status = 'rechazado', duplicate_movement_id = p_egreso_id,
         concept = COALESCE(concept, '') || ' · relacionado con el egreso N°' || p_egreso_id || ' (entró y salió por Binance, no se quedó en la cuenta)'
   WHERE id = p_ingreso_id;
  UPDATE bank_movements SET status = 'rechazado', duplicate_movement_id = p_ingreso_id,
         concept = COALESCE(concept, '') || ' · relacionado con el ingreso N°' || p_ingreso_id || ' (entró y salió por Binance, no se quedó en la cuenta)'
   WHERE id = p_egreso_id;
END $function$;
GRANT EXECUTE ON FUNCTION public.bank_link_pass_through(bigint, bigint) TO authenticated;
