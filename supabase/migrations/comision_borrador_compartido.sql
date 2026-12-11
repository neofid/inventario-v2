-- Borrador de comisiones COMPARTIDO por aliado y mes (mismo patrón que nomina_borradores): mientras Oficina
-- va escribiendo el plan de cuotas de cada cargo, queda guardado en el servidor -- así Cobranza puede ver
-- y preparar el dinero por vendedor antes de liquidar el mes, y si dos personas abren el mismo aliado en
-- pantallas distintas, ambas ven lo último que se escribió (de cualquiera de las dos) en vez de pisarse.
CREATE TABLE IF NOT EXISTS public.comision_borradores (
  owner_id uuid NOT NULL,
  seller_id integer NOT NULL,
  periodo date NOT NULL,
  payload jsonb NOT NULL,
  updated_by text,
  updated_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (owner_id, seller_id, periodo)
);
ALTER TABLE public.comision_borradores ENABLE ROW LEVEL SECURITY;
-- modo de prueba de Aliados comerciales (ver comisiones_modo_prueba.sql): misma tabla, vacía, aparte.
CREATE TABLE IF NOT EXISTS comision_prueba.comision_borradores (LIKE public.comision_borradores INCLUDING ALL);

CREATE OR REPLACE FUNCTION public.save_comision_borrador(p_seller integer, p_periodo date, p_payload jsonb)
 RETURNS void LANGUAGE plpgsql VOLATILE SECURITY DEFINER
AS $function$
DECLARE v_owner uuid := comision_owner(); v_ini date := date_trunc('month', p_periodo)::date;
BEGIN
  INSERT INTO comision_borradores (owner_id, seller_id, periodo, payload, updated_by, updated_at)
  VALUES (v_owner, p_seller, v_ini, p_payload, actor_name(), now())
  ON CONFLICT (owner_id, seller_id, periodo) DO UPDATE SET payload = excluded.payload, updated_by = excluded.updated_by, updated_at = excluded.updated_at;
END $function$;
GRANT EXECUTE ON FUNCTION public.save_comision_borrador(integer, date, jsonb) TO authenticated;

CREATE OR REPLACE FUNCTION public.get_comision_borrador(p_seller integer, p_periodo date)
 RETURNS jsonb LANGUAGE plpgsql VOLATILE SECURITY DEFINER
AS $function$
DECLARE v_owner uuid := comision_owner(); v_ini date := date_trunc('month', p_periodo)::date; r record;
BEGIN
  SELECT * INTO r FROM comision_borradores WHERE owner_id = v_owner AND seller_id = p_seller AND periodo = v_ini;
  IF NOT FOUND THEN RETURN NULL; END IF;
  RETURN r.payload || jsonb_build_object('_updated_by', r.updated_by, '_updated_at', r.updated_at);
END $function$;
GRANT EXECUTE ON FUNCTION public.get_comision_borrador(integer, date) TO authenticated;

CREATE OR REPLACE FUNCTION public.clear_comision_borrador(p_seller integer, p_periodo date)
 RETURNS void LANGUAGE plpgsql VOLATILE SECURITY DEFINER
AS $function$
DECLARE v_owner uuid := comision_owner(); v_ini date := date_trunc('month', p_periodo)::date;
BEGIN
  DELETE FROM comision_borradores WHERE owner_id = v_owner AND seller_id = p_seller AND periodo = v_ini;
END $function$;
GRANT EXECUTE ON FUNCTION public.clear_comision_borrador(integer, date) TO authenticated;

-- al liquidar el mes, el borrador ya no hace falta (los montos quedaron grabados en comision_cargos)
CREATE OR REPLACE FUNCTION public.liquidar_comision(p_periodo date, p_seller integer, p_cuotas jsonb DEFAULT '{}'::jsonb, p_montos jsonb DEFAULT '{}'::jsonb)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
DECLARE v_owner uuid := comision_owner(); v_ini date := date_trunc('month', p_periodo)::date; r jsonb; v_id bigint; c jsonb; cg bigint; m jsonb; v_cu int; v_monto numeric; v_aplic numeric;
BEGIN
  IF v_ini >= date_trunc('month', (now() AT TIME ZONE 'America/Caracas'))::date THEN RAISE EXCEPTION 'Solo se puede liquidar un mes ya terminado'; END IF;
  IF EXISTS (SELECT 1 FROM comision_liquidaciones WHERE user_id = v_owner AND seller_id = p_seller AND periodo = v_ini) THEN RAISE EXCEPTION 'Ese mes ya está liquidado para este aliado'; END IF;
  r := comision_calcular_aliado(v_owner, p_seller, v_ini, p_cuotas, p_montos);
  INSERT INTO comision_liquidaciones (user_id, seller_id, periodo, cobrado, comision_generada, retenida, comision_a_pagar, cruce, neto, snapshot, by_name)
  VALUES (v_owner, p_seller, v_ini, (r -> 'resumen' ->> 'cobrado')::numeric, (r -> 'resumen' ->> 'comision_generada')::numeric, (r -> 'resumen' ->> 'retenida')::numeric,
          (r -> 'resumen' ->> 'comision_a_pagar')::numeric, (r -> 'resumen' ->> 'cruce')::numeric, (r -> 'resumen' ->> 'neto')::numeric, r, actor_name()) RETURNING id INTO v_id;
  -- cargos nuevos
  FOR c IN SELECT * FROM jsonb_array_elements(r -> 'cargos_nuevos') LOOP
    v_cu := GREATEST((c ->> 'cuotas')::int, 1); v_monto := (c ->> 'saldo')::numeric;
    INSERT INTO comision_cargos (user_id, seller_id, cuenta_id, sale_number, client_name, monto, saldo, cuotas, cuota_mensual, periodo_origen, by_name)
    VALUES (v_owner, p_seller, (c ->> 'cuenta_id')::bigint, (c ->> 'factura')::int, c ->> 'cliente', v_monto, v_monto, v_cu, (c ->> 'cuota')::numeric, v_ini, actor_name()) RETURNING id INTO cg;
    -- descuento de la primera cuota (si lo hubo)
    SELECT COALESCE((x ->> 'descontado')::numeric, 0) INTO v_aplic FROM jsonb_array_elements(r -> 'cruce') x WHERE x ->> 'tipo' = 'nuevo' AND (x ->> 'cuenta_id')::bigint = (c ->> 'cuenta_id')::bigint LIMIT 1;
    IF COALESCE(v_aplic, 0) > 0 THEN
      INSERT INTO comision_cargo_movs (cargo_id, liquidacion_id, periodo, monto) VALUES (cg, v_id, v_ini, v_aplic);
      UPDATE comision_cargos SET saldo = saldo - v_aplic, estado = CASE WHEN saldo - v_aplic <= 0.004 THEN 'saldado' ELSE 'activo' END WHERE id = cg;
    END IF;
  END LOOP;
  -- cuotas de cargos existentes
  FOR m IN SELECT * FROM jsonb_array_elements(r -> 'cruce') x WHERE x ->> 'tipo' = 'existente' LOOP
    v_aplic := (m ->> 'descontado')::numeric;
    IF v_aplic > 0 THEN
      INSERT INTO comision_cargo_movs (cargo_id, liquidacion_id, periodo, monto) VALUES ((m ->> 'cargo_id')::bigint, v_id, v_ini, v_aplic);
      UPDATE comision_cargos SET saldo = saldo - v_aplic, estado = CASE WHEN saldo - v_aplic <= 0.004 THEN 'saldado' ELSE 'activo' END WHERE id = (m ->> 'cargo_id')::bigint;
    END IF;
    -- si se acordó otro monto para este mes, ese pasa a ser la cuota del plan
    IF p_montos ? ('c' || (m ->> 'cargo_id')) THEN
      UPDATE comision_cargos SET cuota_mensual = (m ->> 'cuota')::numeric WHERE id = (m ->> 'cargo_id')::bigint;
    END IF;
  END LOOP;
  DELETE FROM comision_borradores WHERE owner_id = v_owner AND seller_id = p_seller AND periodo = v_ini;
  RETURN v_id;
END $function$;
GRANT EXECUTE ON FUNCTION public.liquidar_comision(date, integer, jsonb, jsonb) TO authenticated;
