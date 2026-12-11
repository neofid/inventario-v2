-- Un "Sin asignar" puede en realidad ser VARIOS gastos registrados aparte, no uno solo (p. ej. Binance sincronizó
-- un solo envío de -$33.000 que en realidad eran 4 Anticipos a proveedores distintos, registrados cada uno por
-- separado). bank_link_duplicate_to_movement exige un monto exacto 1 a 1; esta variante relaciona el duplicado
-- con VARIOS movimientos ya confirmados cuya suma coincide con su monto.
CREATE TABLE IF NOT EXISTS public.bank_duplicate_group_members (
  id bigserial PRIMARY KEY,
  duplicate_id bigint NOT NULL REFERENCES public.bank_movements(id),
  target_id bigint NOT NULL REFERENCES public.bank_movements(id),
  created_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE public.bank_duplicate_group_members ENABLE ROW LEVEL SECURITY;

CREATE OR REPLACE FUNCTION public.bank_link_duplicate_to_group(p_movement_id bigint, p_target_ids bigint[])
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE ctx record; v_mov record; v_target record; v_sum numeric := 0; v_id bigint; v_list text := '';
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF NOT (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['cajachica']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;

  SELECT * INTO v_mov FROM bank_movements WHERE id = p_movement_id AND user_id = ctx.target_user_id FOR UPDATE;
  IF v_mov IS NULL THEN RAISE EXCEPTION 'Movimiento no encontrado'; END IF;
  IF v_mov.status <> 'recibido' OR v_mov.pago_id IS NOT NULL THEN RAISE EXCEPTION 'Este movimiento ya está confirmado o asignado a una cobranza'; END IF;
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
GRANT EXECUTE ON FUNCTION public.bank_link_duplicate_to_group(bigint, bigint[]) TO authenticated;
