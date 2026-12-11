-- Un Traspaso hacia una cuenta de Binance Pay queda registrado DOS veces: una vez como el movimiento del propio
-- traspaso (ya confirmado y enlazado a él) y otra vez porque Binance Pay sincroniza solo lo que le llega, sin
-- saber que ese dinero ya venía de un traspaso -- entra como un ingreso aparte, "Sin asignar" (status='recibido',
-- sin pago_id), y se queda ahí para siempre porque la conciliación automática solo busca pagos de clientes, no
-- traspasos. Esto permite marcarlo a mano: se enlaza al traspaso (cambio_id) y se saca de "Sin asignar"
-- (status='rechazado', igual que cualquier movimiento descartado) sin borrar el registro ni perder el rastro.

CREATE OR REPLACE FUNCTION public.bank_link_duplicate_to_cambio(p_movement_id bigint, p_cambio_id bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; v_mov record; v_leg record; v_cambio record; v_neto numeric;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF NOT (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['cajachica']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;

  SELECT * INTO v_mov FROM bank_movements WHERE id = p_movement_id AND user_id = ctx.target_user_id FOR UPDATE;
  IF v_mov IS NULL THEN RAISE EXCEPTION 'Movimiento no encontrado'; END IF;
  IF v_mov.status <> 'recibido' OR v_mov.pago_id IS NOT NULL THEN RAISE EXCEPTION 'Este movimiento ya está confirmado o asignado a una cobranza'; END IF;
  IF v_mov.cambio_id IS NOT NULL THEN RAISE EXCEPTION 'Este movimiento ya está relacionado con un traspaso'; END IF;

  SELECT * INTO v_cambio FROM cambios WHERE id = p_cambio_id AND user_id = ctx.target_user_id;
  IF v_cambio IS NULL THEN RAISE EXCEPTION 'Traspaso no encontrado'; END IF;

  -- el traspaso elegido debe tener su propia pierna (ya confirmada) en la misma cuenta, por un monto cercano
  SELECT * INTO v_leg FROM bank_movements
   WHERE cambio_id = p_cambio_id AND user_id = ctx.target_user_id AND account = v_mov.account AND type = 'ingreso'
   ORDER BY id LIMIT 1;
  IF v_leg IS NULL THEN RAISE EXCEPTION 'Ese traspaso no tiene una entrada en esta misma cuenta'; END IF;
  -- la pierna de entrada se registra por el monto bruto (to_amount); si la comisión sale del destino, se resta
  -- aparte como otro movimiento -- lo que de verdad llega (y lo que sincroniza el banco) ya es el monto neto.
  v_neto := v_leg.amount - (CASE WHEN v_cambio.commission_side = 'destino' THEN COALESCE(v_cambio.commission, 0) ELSE 0 END);
  IF abs(v_neto - v_mov.amount) > 0.05 THEN
    RAISE EXCEPTION 'El monto no coincide: el traspaso trae % neto y este movimiento trae %', v_neto, v_mov.amount;
  END IF;

  UPDATE bank_movements SET status = 'rechazado', cambio_id = p_cambio_id,
         concept = COALESCE(concept, '') || ' · relacionado con el Traspaso N°' || p_cambio_id || ' (duplicado del traspaso, no es un ingreso aparte)'
   WHERE id = p_movement_id;
END $function$;
GRANT EXECUTE ON FUNCTION public.bank_link_duplicate_to_cambio(bigint, bigint) TO authenticated;
