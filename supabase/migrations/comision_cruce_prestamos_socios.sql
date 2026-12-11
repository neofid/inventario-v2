-- Un préstamo a un socio o empleado (Caja chica -> Retiro, concepto "Préstamos socios y tipo de personal")
-- se puede cruzar contra la comisión del mismo aliado cuando se liquida, igual que ya se hacía con los
-- cargos por facturas vencidas: se descuenta de la comisión a pagar hasta donde alcance (lo que sobra del
-- préstamo queda pendiente para el mes siguiente). Se identifica al aliado por su nombre (sellers.name)
-- contra cxc_internas.person, sin acentos ni mayúsculas, porque ahí no hay un id en común.
CREATE OR REPLACE FUNCTION public.comision_calcular_aliado(p_user uuid, p_seller integer, p_periodo date, p_cuotas jsonb DEFAULT '{}'::jsonb, p_montos jsonb DEFAULT '{}'::jsonb, p_forzados jsonb DEFAULT '[]'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
DECLARE
  v_ini date := date_trunc('month', p_periodo)::date;
  v_fin date := (date_trunc('month', p_periodo) + interval '1 month' - interval '1 day')::date;
  g record; s record; v_pct numeric; v_dsin int; v_dcargo int; v_fdesde date; v_name text; v_crit_sin text; v_crit_cargo text;
  v_forzados bigint[] := ARRAY(SELECT jsonb_array_elements_text(COALESCE(p_forzados, '[]'::jsonb)))::bigint[];
  v_cobros jsonb; v_devs jsonb; v_nuevos jsonb; v_exist jsonb; v_cruce jsonb := '[]'::jsonb; v_prestamos jsonb := '[]'::jsonb;
  v_cobrado numeric := 0; v_gen numeric := 0; v_ret numeric := 0; v_pagable numeric := 0; v_n int := 0;
  v_leg_n int := 0; v_leg_m numeric := 0; v_dev_n int := 0; v_dev_m numeric := 0;
  v_rest numeric; v_aplic numeric := 0; v_aplic_prestamos numeric := 0; v_saldo_prestamos numeric := 0;
  x record; v_cuota numeric; v_ap numeric; v_cu int;
BEGIN
  SELECT * INTO g FROM comision_reglas WHERE user_id = p_user AND seller_id IS NULL AND vigente_desde <= v_fin ORDER BY vigente_desde DESC, id DESC LIMIT 1;
  IF NOT FOUND THEN RAISE EXCEPTION 'Configura primero las reglas de comisión (porcentaje y plazos)'; END IF;
  SELECT * INTO s FROM comision_reglas WHERE user_id = p_user AND seller_id = p_seller AND vigente_desde <= v_fin ORDER BY vigente_desde DESC, id DESC LIMIT 1;
  v_pct := COALESCE(s.porcentaje, g.porcentaje); v_dsin := g.dias_sin_comision; v_dcargo := g.dias_cargo; v_fdesde := g.cargos_facturas_desde;
  v_crit_sin := COALESCE(g.criterio_sin_comision, 'entrega'); v_crit_cargo := COALESCE(g.criterio_cargo, 'entrega');
  SELECT name INTO v_name FROM sellers WHERE id = p_seller;

  -- cobros del mes (kind 'pago'; las devoluciones aplicadas como crédito no son cobros)
  CREATE TEMP TABLE IF NOT EXISTS _cob (abono_id bigint, cuenta_id bigint, sale_number int, client_name text, issue date, entrega date, origen text, cd int, vence date,
                                         amount numeric, fecha date, legacy boolean, mora int, mora_retenida boolean, forzado boolean, estado text, comision numeric, devuelto numeric,
                                         total numeric, saldo numeric) ON COMMIT DROP;
  TRUNCATE _cob;
  INSERT INTO _cob
  SELECT a.id, e.cuenta_id, e.sale_number, e.client_name, e.issue, e.entrega, e.origen, e.cd,
         CASE WHEN v_crit_sin = 'facturacion' THEN e.issue ELSE e.entrega END, a.amount,
         COALESCE(a.real_date, (a.payment_date AT TIME ZONE 'America/Caracas')::date),
         (a.real_date IS NULL AND COALESCE(a.notes, '') ILIKE '%otro sistema%'),
         0, false, false, '', 0, COALESCE((SELECT sum(d.total_amount) FROM devoluciones d WHERE d.user_id = p_user AND d.sale_number = e.sale_number), 0),
         e.total, round(e.total - e.pagado, 2)
    FROM cpc_abonos a JOIN comision_entregas(p_user, p_seller) e ON e.cuenta_id = a.cuenta_id
   WHERE a.kind = 'pago' AND COALESCE(a.real_date, (a.payment_date AT TIME ZONE 'America/Caracas')::date) BETWEEN v_ini AND v_fin;
  SELECT count(*), COALESCE(sum(amount), 0) INTO v_leg_n, v_leg_m FROM _cob WHERE legacy;
  DELETE FROM _cob WHERE legacy;
  UPDATE _cob SET mora = GREATEST(0, fecha - vence) WHERE true;
  UPDATE _cob SET mora_retenida = (v_dsin IS NOT NULL AND mora > v_dsin), forzado = (abono_id = ANY(v_forzados)) WHERE true;
  UPDATE _cob SET estado = CASE WHEN mora_retenida AND NOT forzado THEN 'retenida' ELSE 'paga' END, comision = round(amount * v_pct / 100, 2) WHERE true;
  SELECT count(*), COALESCE(sum(amount), 0), COALESCE(sum(comision), 0), COALESCE(sum(comision) FILTER (WHERE estado = 'retenida'), 0), COALESCE(sum(comision) FILTER (WHERE estado = 'paga'), 0)
    INTO v_n, v_cobrado, v_gen, v_ret, v_pagable FROM _cob;
  SELECT COALESCE(jsonb_agg(jsonb_build_object('abono_id', abono_id, 'cuenta_id', cuenta_id, 'factura', sale_number, 'cliente', client_name, 'emision', issue, 'entrega', entrega,
         'origen', origen, 'credito', cd, 'vence', vence, 'fecha_cobro', fecha, 'cobrado', amount, 'mora', mora, 'mora_retenida', mora_retenida, 'forzado', forzado,
         'estado', estado, 'comision', comision, 'devuelto', devuelto, 'total_factura', total, 'saldo_factura', saldo) ORDER BY fecha, abono_id), '[]'::jsonb)
    INTO v_cobros FROM _cob;

  -- devoluciones del mes de facturas de este aliado
  SELECT COALESCE(jsonb_agg(jsonb_build_object('numero', d.devolucion_number, 'factura', d.sale_number, 'cliente', d.client_name, 'monto', d.total_amount,
         'fecha', (d.created_at AT TIME ZONE 'America/Caracas')::date) ORDER BY d.created_at), '[]'::jsonb), count(*), COALESCE(sum(d.total_amount), 0)
    INTO v_devs, v_dev_n, v_dev_m
    FROM devoluciones d JOIN cuentas_por_cobrar c ON c.user_id = d.user_id AND c.sale_number = d.sale_number AND c.seller_id = p_seller
   WHERE d.user_id = p_user AND (d.created_at AT TIME ZONE 'America/Caracas')::date BETWEEN v_ini AND v_fin;

  -- facturas que pasan a cargo del vendedor: con saldo, de crédito, con mora mayor al segundo plazo al cierre del mes y sin cargo previo.
  -- El monto a descontar puede escribirse a mano (incluso $0, un acuerdo verbal de no descontar este mes): si no se escribe nada,
  -- se reparte el saldo entre las cuotas elegidas en el menú (o en 1 sola si no se eligió nada).
  SELECT COALESCE(jsonb_agg(jsonb_build_object('cuenta_id', e.cuenta_id, 'factura', e.sale_number, 'cliente', e.client_name, 'emision', e.issue, 'entrega', e.entrega, 'origen', e.origen,
         'credito', e.cd, 'vence', CASE WHEN v_crit_cargo = 'facturacion' THEN e.issue ELSE e.entrega END,
         'mora', v_fin - (CASE WHEN v_crit_cargo = 'facturacion' THEN e.issue ELSE e.entrega END), 'total', e.total, 'saldo', round(e.total - e.pagado, 2),
         'cuota', CASE WHEN (p_montos ? e.cuenta_id::text) THEN LEAST(round(e.total - e.pagado, 2), GREATEST((p_montos ->> e.cuenta_id::text)::numeric, 0))
                       ELSE round((e.total - e.pagado) / GREATEST(COALESCE((p_cuotas ->> e.cuenta_id::text)::int, 1), 1), 2) END,
         'cuotas', CASE WHEN (p_montos ? e.cuenta_id::text) AND (p_montos ->> e.cuenta_id::text)::numeric > 0
                        THEN GREATEST(ceil((e.total - e.pagado) / (p_montos ->> e.cuenta_id::text)::numeric)::int, 1)
                        ELSE GREATEST(COALESCE((p_cuotas ->> e.cuenta_id::text)::int, 1), 1) END) ORDER BY e.entrega), '[]'::jsonb)
    INTO v_nuevos
    FROM comision_entregas(p_user, p_seller) e
   WHERE v_dcargo IS NOT NULL AND e.payment_type <> 'contado' AND e.status <> 'pagado' AND e.total - e.pagado > 0.5
     AND (v_fin - (CASE WHEN v_crit_cargo = 'facturacion' THEN e.issue ELSE e.entrega END)) > v_dcargo AND (v_fdesde IS NULL OR e.issue >= v_fdesde)
     AND NOT EXISTS (SELECT 1 FROM comision_cargos cg WHERE cg.cuenta_id = e.cuenta_id AND cg.estado <> 'cancelado');

  -- cargos ya existentes con saldo (de meses anteriores) que descuentan su cuota este mes (también puede ponerse en $0)
  SELECT COALESCE(jsonb_agg(jsonb_build_object('cargo_id', cg.id, 'cuenta_id', cg.cuenta_id, 'factura', cg.sale_number, 'cliente', cg.client_name, 'monto', cg.monto, 'saldo', cg.saldo,
         'cuotas', cg.cuotas, 'cuota_mensual', cg.cuota_mensual,
         'cuota_mes', LEAST(CASE WHEN (p_montos ? ('c' || cg.id::text)) THEN GREATEST((p_montos ->> ('c' || cg.id::text))::numeric, 0) ELSE cg.cuota_mensual END, cg.saldo),
         'desde', cg.periodo_origen) ORDER BY cg.created_at), '[]'::jsonb)
    INTO v_exist
    FROM comision_cargos cg
   WHERE cg.user_id = p_user AND cg.seller_id = p_seller AND cg.estado = 'activo' AND cg.saldo > 0.004 AND cg.periodo_origen < v_ini
     AND NOT EXISTS (SELECT 1 FROM comision_cargo_movs m WHERE m.cargo_id = cg.id AND m.periodo = v_ini);

  -- cruce de cuentas: la cuota de cada cargo se descuenta de la comisión a pagar (hasta donde alcance; lo que no alcanza sigue en el saldo)
  v_rest := v_pagable;
  FOR x IN SELECT 'existente'::text AS tipo, (e ->> 'cargo_id')::bigint AS id, (e ->> 'cuenta_id')::bigint AS cuenta_id, (e ->> 'factura')::int AS factura,
                  LEAST((e ->> 'cuota_mes')::numeric, (e ->> 'saldo')::numeric) AS cuota
             FROM jsonb_array_elements(v_exist) e
           UNION ALL
           SELECT 'nuevo', NULL, (n ->> 'cuenta_id')::bigint, (n ->> 'factura')::int, (n ->> 'cuota')::numeric
             FROM jsonb_array_elements(v_nuevos) n LOOP
    v_ap := LEAST(x.cuota, GREATEST(v_rest, 0));
    v_rest := v_rest - v_ap; v_aplic := v_aplic + v_ap;
    v_cruce := v_cruce || jsonb_build_object('tipo', x.tipo, 'cargo_id', x.id, 'cuenta_id', x.cuenta_id, 'factura', x.factura, 'cuota', x.cuota, 'descontado', v_ap, 'pendiente', x.cuota - v_ap);
  END LOOP;

  -- préstamos a socios/personal (Caja chica -> Retiro "Préstamos socios y tipo de personal") que este mismo aliado tenga
  -- pendientes: se descuentan de lo que quede de la comisión, del más antiguo al más nuevo (mismo criterio de
  -- nombre, sin mayúsculas, que ya usa el disparador que crea estos préstamos desde Caja chica)
  FOR x IN SELECT i.id, i.person, round(i.amount - i.paid_amount, 2) AS saldo
             FROM cxc_internas i
            WHERE i.user_id = p_user AND i.kind IN ('prestamo_socio', 'prestamo_empleado') AND i.status IN ('abierta', 'parcial')
              AND v_name IS NOT NULL AND lower(trim(i.person)) = lower(trim(v_name))
            ORDER BY i.issue_date, i.id LOOP
    v_ap := round(LEAST(x.saldo, GREATEST(v_rest, 0)), 2);
    v_rest := v_rest - v_ap; v_aplic_prestamos := v_aplic_prestamos + v_ap; v_saldo_prestamos := v_saldo_prestamos + x.saldo;
    v_prestamos := v_prestamos || jsonb_build_object('interna_id', x.id, 'persona', x.person, 'saldo', x.saldo, 'descontado', v_ap, 'pendiente', x.saldo - v_ap);
  END LOOP;

  RETURN jsonb_build_object(
    'periodo', v_ini, 'seller_id', p_seller, 'seller_name', v_name,
    'regla', jsonb_build_object('porcentaje', v_pct, 'dias_sin_comision', v_dsin, 'dias_cargo', v_dcargo, 'criterio_sin_comision', v_crit_sin, 'criterio_cargo', v_crit_cargo,
               'cargos_facturas_desde', v_fdesde, 'vigente_desde', g.vigente_desde, 'por_aliado', s.id IS NOT NULL),
    'resumen', jsonb_build_object('cobros', v_n, 'cobrado', v_cobrado, 'comision_generada', v_gen, 'retenida', v_ret, 'comision_a_pagar', v_pagable, 'cruce', v_aplic,
               'cruce_prestamos', v_aplic_prestamos, 'prestamos_saldo', v_saldo_prestamos, 'neto', v_pagable - v_aplic - v_aplic_prestamos,
               'sin_fecha_real_n', v_leg_n, 'sin_fecha_real_monto', v_leg_m, 'devoluciones_n', v_dev_n, 'devoluciones_monto', v_dev_m,
               'cargos_nuevos_n', jsonb_array_length(v_nuevos), 'cargos_nuevos_monto', COALESCE((SELECT sum((n ->> 'saldo')::numeric) FROM jsonb_array_elements(v_nuevos) n), 0),
               'cargos_existentes_n', jsonb_array_length(v_exist)),
    'cobros', v_cobros, 'devoluciones', v_devs, 'cargos_nuevos', v_nuevos, 'cargos_existentes', v_exist, 'cruce', v_cruce, 'prestamos_cruce', v_prestamos);
END $function$;

-- Al liquidar: además de los cargos, registra en cxc_internas_mov (kind 'descuento_nomina') lo que se haya
-- descontado de préstamos a socios/personal, y actualiza el saldo de esa cuenta por cobrar interna.
CREATE OR REPLACE FUNCTION public.liquidar_comision(p_periodo date, p_seller integer, p_cuotas jsonb DEFAULT '{}'::jsonb, p_montos jsonb DEFAULT '{}'::jsonb, p_forzados jsonb DEFAULT '[]'::jsonb)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
DECLARE v_owner uuid := comision_owner(); v_ini date := date_trunc('month', p_periodo)::date; r jsonb; v_id bigint; c jsonb; cg bigint; m jsonb; v_cu int; v_monto numeric; v_aplic numeric;
BEGIN
  IF v_ini >= date_trunc('month', (now() AT TIME ZONE 'America/Caracas'))::date THEN RAISE EXCEPTION 'Solo se puede liquidar un mes ya terminado'; END IF;
  IF EXISTS (SELECT 1 FROM comision_liquidaciones WHERE user_id = v_owner AND seller_id = p_seller AND periodo = v_ini) THEN RAISE EXCEPTION 'Ese mes ya está liquidado para este aliado'; END IF;
  r := comision_calcular_aliado(v_owner, p_seller, v_ini, p_cuotas, p_montos, p_forzados);
  INSERT INTO comision_liquidaciones (user_id, seller_id, periodo, cobrado, comision_generada, retenida, comision_a_pagar, cruce, neto, snapshot, by_name)
  VALUES (v_owner, p_seller, v_ini, (r -> 'resumen' ->> 'cobrado')::numeric, (r -> 'resumen' ->> 'comision_generada')::numeric, (r -> 'resumen' ->> 'retenida')::numeric,
          (r -> 'resumen' ->> 'comision_a_pagar')::numeric, (r -> 'resumen' ->> 'cruce')::numeric + (r -> 'resumen' ->> 'cruce_prestamos')::numeric, (r -> 'resumen' ->> 'neto')::numeric, r, actor_name()) RETURNING id INTO v_id;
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
  -- préstamos a socios/personal: lo descontado este mes queda registrado contra esa cuenta por cobrar interna
  FOR m IN SELECT * FROM jsonb_array_elements(r -> 'prestamos_cruce') LOOP
    v_aplic := (m ->> 'descontado')::numeric;
    IF v_aplic > 0 THEN
      INSERT INTO cxc_internas_mov (cuenta_id, kind, amount, mov_date, notes)
      VALUES ((m ->> 'interna_id')::bigint, 'descuento_nomina', v_aplic, current_date, 'Descontado de la comisión de ' || to_char(v_ini, 'TMMonth YYYY'));
      UPDATE cxc_internas SET paid_amount = paid_amount + v_aplic, status = CASE WHEN paid_amount + v_aplic >= amount - 0.005 THEN 'cerrada' ELSE 'parcial' END WHERE id = (m ->> 'interna_id')::bigint;
    END IF;
  END LOOP;
  RETURN v_id;
END $function$;

GRANT EXECUTE ON FUNCTION public.detalle_comision_aliado(integer, date, jsonb, jsonb, jsonb), public.liquidar_comision(date, integer, jsonb, jsonb, jsonb) TO authenticated;
