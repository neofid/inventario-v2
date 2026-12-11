-- Un ingreso de Binance Pay sincronizado automaticamente nace con status='confirmado' (ver binance_pay_ingest:
-- un ingreso ya es dinero real, no necesita un paso de confirmacion aparte). Pero las funciones que relacionan
-- un "Sin asignar" con un traspaso/retiro de caja/otro movimiento exigian status='recibido', un estado que ese
-- tipo de ingreso nunca tiene -- asi que el boton "Relacionar" siempre fallaba con "ya esta confirmado o
-- asignado a una cobranza" para cualquier ingreso de Binance Pay, aunque en realidad no estuviera asignado a
-- nada. Se corrige para aceptar 'recibido' o 'confirmado' como "todavia sin asignar" (ya estan protegidas por
-- los chequeos de que cambio_id/pago_id/caja_movement_id/duplicate_movement_id sean NULL).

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
  IF v_mov.status NOT IN ('recibido', 'confirmado') OR v_mov.pago_id IS NOT NULL THEN RAISE EXCEPTION 'Este movimiento ya está confirmado o asignado a una cobranza'; END IF;
  IF v_mov.cambio_id IS NOT NULL THEN RAISE EXCEPTION 'Este movimiento ya está relacionado con un traspaso'; END IF;

  SELECT * INTO v_cambio FROM cambios WHERE id = p_cambio_id AND user_id = ctx.target_user_id;
  IF v_cambio IS NULL THEN RAISE EXCEPTION 'Traspaso no encontrado'; END IF;

  SELECT * INTO v_leg FROM bank_movements
   WHERE cambio_id = p_cambio_id AND user_id = ctx.target_user_id AND account = v_mov.account AND type = 'ingreso'
   ORDER BY id LIMIT 1;
  IF v_leg IS NULL THEN RAISE EXCEPTION 'Ese traspaso no tiene una entrada en esta misma cuenta'; END IF;
  v_neto := v_leg.amount - (CASE WHEN v_cambio.commission_side = 'destino' THEN COALESCE(v_cambio.commission, 0) ELSE 0 END);
  IF abs(v_neto - v_mov.amount) > 0.05 THEN
    RAISE EXCEPTION 'El monto no coincide: el traspaso trae % neto y este movimiento trae %', v_neto, v_mov.amount;
  END IF;

  UPDATE bank_movements SET status = 'rechazado', cambio_id = p_cambio_id,
         concept = COALESCE(concept, '') || ' · relacionado con el Traspaso N°' || p_cambio_id || ' (duplicado del traspaso, no es un ingreso aparte)'
   WHERE id = p_movement_id;
END $function$;

CREATE OR REPLACE FUNCTION public.bank_link_duplicate_to_caja(p_movement_id bigint, p_caja_id bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; v_mov record; v_caja record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF NOT (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['cajachica']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;

  SELECT * INTO v_mov FROM bank_movements WHERE id = p_movement_id AND user_id = ctx.target_user_id FOR UPDATE;
  IF v_mov IS NULL THEN RAISE EXCEPTION 'Movimiento no encontrado'; END IF;
  IF v_mov.status NOT IN ('recibido', 'confirmado') OR v_mov.pago_id IS NOT NULL THEN RAISE EXCEPTION 'Este movimiento ya está confirmado o asignado a una cobranza'; END IF;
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

CREATE OR REPLACE FUNCTION public.bank_link_duplicate_to_movement(p_movement_id bigint, p_target_id bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; v_mov record; v_target record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF NOT (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['cajachica']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;

  SELECT * INTO v_mov FROM bank_movements WHERE id = p_movement_id AND user_id = ctx.target_user_id FOR UPDATE;
  IF v_mov IS NULL THEN RAISE EXCEPTION 'Movimiento no encontrado'; END IF;
  IF v_mov.status NOT IN ('recibido', 'confirmado') OR v_mov.pago_id IS NOT NULL THEN RAISE EXCEPTION 'Este movimiento ya está confirmado o asignado a una cobranza'; END IF;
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

CREATE OR REPLACE FUNCTION public.bank_link_duplicate_to_group(p_movement_id bigint, p_target_ids bigint[])
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; v_mov record; v_target record; v_sum numeric := 0; v_id bigint; v_list text := '';
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF NOT (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['cajachica']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;

  SELECT * INTO v_mov FROM bank_movements WHERE id = p_movement_id AND user_id = ctx.target_user_id FOR UPDATE;
  IF v_mov IS NULL THEN RAISE EXCEPTION 'Movimiento no encontrado'; END IF;
  IF v_mov.status NOT IN ('recibido', 'confirmado') OR v_mov.pago_id IS NOT NULL THEN RAISE EXCEPTION 'Este movimiento ya está confirmado o asignado a una cobranza'; END IF;
  IF v_mov.cambio_id IS NOT NULL OR v_mov.caja_movement_id IS NOT NULL OR v_mov.duplicate_movement_id IS NOT NULL THEN RAISE EXCEPTION 'Este movimiento ya está relacionado con algo'; END IF;
  IF p_target_ids IS NULL OR array_length(p_target_ids, 1) IS NULL OR array_length(p_target_ids, 1) < 2 THEN
    RAISE EXCEPTION 'Elige al menos dos movimientos (si es uno solo, usa "Relacionar" normal)';
  END IF;

  FOREACH v_id IN ARRAY p_target_ids LOOP
    IF v_id = p_movement_id THEN RAISE EXCEPTION 'Elige otro movimiento'; END IF;
    SELECT * INTO v_target FROM bank_movements WHERE id = v_id AND user_id = ctx.target_user_id;
    IF v_target IS NULL THEN RAISE EXCEPTION 'Movimiento N°% no encontrado', v_id; END IF;
    IF v_target.status <> 'confirmado' THEN RAISE EXCEPTION 'El movimiento N°% todavía no está confirmado', v_id; END IF;
    IF v_target.account <> v_mov.account OR v_target.type <> v_mov.type THEN RAISE EXCEPTION 'Todos deben ser de la misma cuenta y del mismo tipo (ingreso/egreso)'; END IF;
    IF EXISTS (SELECT 1 FROM bank_movements WHERE duplicate_movement_id = v_id)
       OR EXISTS (SELECT 1 FROM bank_duplicate_group_members WHERE target_id = v_id) THEN
      RAISE EXCEPTION 'El movimiento N°% ya está relacionado con otro duplicado', v_id;
    END IF;
    v_sum := v_sum + v_target.amount;
    v_list := v_list || ', N°' || v_id;
  END LOOP;

  IF abs(v_sum - v_mov.amount) > 0.05 THEN
    RAISE EXCEPTION 'La suma no coincide: eligieron % y el duplicado trae %', round(v_sum, 2), v_mov.amount;
  END IF;

  INSERT INTO bank_duplicate_group_members (duplicate_id, target_id) SELECT p_movement_id, unnest(p_target_ids);

  UPDATE bank_movements
     SET status = 'rechazado', duplicate_movement_id = p_target_ids[1],
         concept = COALESCE(concept, '') || ' · relacionado con los movimientos' || v_list || ' (el mismo gasto, repartido en varios)'
   WHERE id = p_movement_id;
END $function$;

CREATE OR REPLACE FUNCTION public.bank_link_pass_through(p_ingreso_id bigint, p_egreso_id bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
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
  IF v_in.status NOT IN ('recibido', 'confirmado') OR v_out.status NOT IN ('recibido', 'confirmado') THEN RAISE EXCEPTION 'Los dos deben estar "Sin asignar"'; END IF;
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
