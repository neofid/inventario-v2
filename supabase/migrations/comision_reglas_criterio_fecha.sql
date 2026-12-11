-- Permite elegir, en la regla general, si la mora de cada plazo (sin comisión / cargo al vendedor) se cuenta
-- desde la fecha de entrega o desde la fecha de facturación (emisión), por separado para cada plazo.
-- También permite que el monto a descontar de un cargo nuevo sea $0 (acuerdo verbal con el vendedor: este mes
-- no se descuenta nada), sin que eso rompa el cálculo de en cuántas cuotas queda el resto.

ALTER TABLE public.comision_reglas ADD COLUMN IF NOT EXISTS criterio_sin_comision text NOT NULL DEFAULT 'entrega' CHECK (criterio_sin_comision IN ('entrega', 'facturacion'));
ALTER TABLE public.comision_reglas ADD COLUMN IF NOT EXISTS criterio_cargo text NOT NULL DEFAULT 'entrega' CHECK (criterio_cargo IN ('entrega', 'facturacion'));
-- modo de prueba (ver comisiones_modo_prueba.sql): misma tabla aparte, necesita las mismas columnas nuevas.
ALTER TABLE comision_prueba.comision_reglas ADD COLUMN IF NOT EXISTS criterio_sin_comision text NOT NULL DEFAULT 'entrega' CHECK (criterio_sin_comision IN ('entrega', 'facturacion'));
ALTER TABLE comision_prueba.comision_reglas ADD COLUMN IF NOT EXISTS criterio_cargo text NOT NULL DEFAULT 'entrega' CHECK (criterio_cargo IN ('entrega', 'facturacion'));

-- Sin «SET search_path»: así comision_owner() puede apuntarla a comision_prueba (modo de prueba) cuando aplique.
CREATE OR REPLACE FUNCTION public.get_comision_reglas()
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER
AS $function$
DECLARE v_owner uuid := comision_owner();
BEGIN
  RETURN jsonb_build_object('reglas', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', r.id, 'seller_id', r.seller_id, 'seller_name', s.name, 'vigente_desde', r.vigente_desde, 'porcentaje', r.porcentaje,
           'dias_sin_comision', r.dias_sin_comision, 'dias_cargo', r.dias_cargo, 'criterio_sin_comision', r.criterio_sin_comision, 'criterio_cargo', r.criterio_cargo,
           'cargos_facturas_desde', r.cargos_facturas_desde, 'nota', r.nota, 'by_name', r.by_name, 'created_at', r.created_at)
           ORDER BY r.vigente_desde DESC, r.id DESC) FROM comision_reglas r LEFT JOIN sellers s ON s.id = r.seller_id WHERE r.user_id = v_owner), '[]'::jsonb));
END $function$;

-- Se agregan parámetros al final (con default): como eso cambia el número de argumentos, Postgres no la
-- reemplaza sola, crea una función aparte sobrecargada. Se elimina primero la firma anterior.
DROP FUNCTION IF EXISTS public.save_comision_regla(date, numeric, integer, integer, date, text, integer);
CREATE OR REPLACE FUNCTION public.save_comision_regla(p_vigente_desde date, p_porcentaje numeric, p_dias_sin integer, p_dias_cargo integer, p_facturas_desde date, p_nota text,
  p_seller integer DEFAULT NULL, p_criterio_sin text DEFAULT 'entrega', p_criterio_cargo text DEFAULT 'entrega')
 RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER
AS $function$
DECLARE v_owner uuid := comision_owner(); v_id bigint;
BEGIN
  IF p_porcentaje IS NULL OR p_porcentaje < 0 OR p_porcentaje > 100 THEN RAISE EXCEPTION 'El porcentaje debe estar entre 0 y 100'; END IF;
  IF p_seller IS NULL AND (p_dias_sin IS NULL OR p_dias_sin < 0) THEN RAISE EXCEPTION 'Indica los días de mora desde los cuales no se paga comisión'; END IF;
  IF p_dias_sin IS NOT NULL AND p_dias_cargo IS NOT NULL AND p_dias_cargo < p_dias_sin THEN RAISE EXCEPTION 'Los días para cargar la factura al vendedor no pueden ser menos que los de «sin comisión»'; END IF;
  IF COALESCE(p_criterio_sin, 'entrega') NOT IN ('entrega', 'facturacion') OR COALESCE(p_criterio_cargo, 'entrega') NOT IN ('entrega', 'facturacion') THEN RAISE EXCEPTION 'Criterio de fecha inválido'; END IF;
  INSERT INTO comision_reglas (user_id, seller_id, vigente_desde, porcentaje, dias_sin_comision, dias_cargo, criterio_sin_comision, criterio_cargo, cargos_facturas_desde, nota, by_name)
  VALUES (v_owner, p_seller, COALESCE(p_vigente_desde, current_date), p_porcentaje, p_dias_sin, p_dias_cargo, COALESCE(p_criterio_sin, 'entrega'), COALESCE(p_criterio_cargo, 'entrega'), p_facturas_desde, NULLIF(btrim(COALESCE(p_nota, '')), ''), actor_name())
  RETURNING id INTO v_id;
  RETURN v_id;
END $function$;

DROP FUNCTION IF EXISTS public.update_comision_regla(bigint, date, numeric, integer, integer, date, text);
CREATE OR REPLACE FUNCTION public.update_comision_regla(p_id bigint, p_vigente_desde date, p_porcentaje numeric, p_dias_sin integer, p_dias_cargo integer, p_facturas_desde date, p_nota text,
  p_criterio_sin text DEFAULT 'entrega', p_criterio_cargo text DEFAULT 'entrega')
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER
AS $function$
DECLARE v_owner uuid := comision_owner(); r record;
BEGIN
  SELECT * INTO r FROM comision_reglas WHERE id = p_id AND user_id = v_owner FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Regla no encontrada'; END IF;
  IF p_porcentaje IS NULL OR p_porcentaje < 0 OR p_porcentaje > 100 THEN RAISE EXCEPTION 'El porcentaje debe estar entre 0 y 100'; END IF;
  IF r.seller_id IS NULL AND (p_dias_sin IS NULL OR p_dias_sin < 0) THEN RAISE EXCEPTION 'Indica los días de mora desde los cuales no se paga comisión'; END IF;
  IF p_dias_sin IS NOT NULL AND p_dias_cargo IS NOT NULL AND p_dias_cargo < p_dias_sin THEN RAISE EXCEPTION 'Los días para cargar la factura al vendedor no pueden ser menos que los de «sin comisión»'; END IF;
  IF COALESCE(p_criterio_sin, 'entrega') NOT IN ('entrega', 'facturacion') OR COALESCE(p_criterio_cargo, 'entrega') NOT IN ('entrega', 'facturacion') THEN RAISE EXCEPTION 'Criterio de fecha inválido'; END IF;
  UPDATE comision_reglas SET vigente_desde = COALESCE(p_vigente_desde, vigente_desde), porcentaje = p_porcentaje,
         dias_sin_comision = CASE WHEN r.seller_id IS NULL THEN p_dias_sin ELSE NULL END,
         dias_cargo = CASE WHEN r.seller_id IS NULL THEN p_dias_cargo ELSE NULL END,
         criterio_sin_comision = CASE WHEN r.seller_id IS NULL THEN COALESCE(p_criterio_sin, 'entrega') ELSE 'entrega' END,
         criterio_cargo = CASE WHEN r.seller_id IS NULL THEN COALESCE(p_criterio_cargo, 'entrega') ELSE 'entrega' END,
         cargos_facturas_desde = CASE WHEN r.seller_id IS NULL THEN p_facturas_desde ELSE NULL END,
         nota = NULLIF(btrim(COALESCE(p_nota, '')), '')
   WHERE id = p_id;
END $function$;

GRANT EXECUTE ON FUNCTION public.save_comision_regla(date, numeric, integer, integer, date, text, integer, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.update_comision_regla(bigint, date, numeric, integer, integer, date, text, text, text) TO authenticated;

-- Cálculo de un aliado en un mes: ahora la mora de cada plazo (sin comisión / cargo al vendedor) se cuenta
-- desde la fecha que diga la regla general (entrega o facturación), cada una por separado. Y el monto a
-- descontar de una factura nueva puede ser $0 (no se divide entre cuotas: el saldo sigue entero y las cuotas
-- quedan como se hayan elegido en el menú, o en 1 por defecto).
CREATE OR REPLACE FUNCTION public.comision_calcular_aliado(p_user uuid, p_seller integer, p_periodo date, p_cuotas jsonb DEFAULT '{}'::jsonb, p_montos jsonb DEFAULT '{}'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
DECLARE
  v_ini date := date_trunc('month', p_periodo)::date;
  v_fin date := (date_trunc('month', p_periodo) + interval '1 month' - interval '1 day')::date;
  g record; s record; v_pct numeric; v_dsin int; v_dcargo int; v_fdesde date; v_name text; v_crit_sin text; v_crit_cargo text;
  v_cobros jsonb; v_devs jsonb; v_nuevos jsonb; v_exist jsonb; v_cruce jsonb := '[]'::jsonb;
  v_cobrado numeric := 0; v_gen numeric := 0; v_ret numeric := 0; v_pagable numeric := 0; v_n int := 0;
  v_leg_n int := 0; v_leg_m numeric := 0; v_dev_n int := 0; v_dev_m numeric := 0;
  v_rest numeric; v_aplic numeric := 0; x record; v_cuota numeric; v_ap numeric; v_cu int;
BEGIN
  SELECT * INTO g FROM comision_reglas WHERE user_id = p_user AND seller_id IS NULL AND vigente_desde <= v_fin ORDER BY vigente_desde DESC, id DESC LIMIT 1;
  IF NOT FOUND THEN RAISE EXCEPTION 'Configura primero las reglas de comisión (porcentaje y plazos)'; END IF;
  SELECT * INTO s FROM comision_reglas WHERE user_id = p_user AND seller_id = p_seller AND vigente_desde <= v_fin ORDER BY vigente_desde DESC, id DESC LIMIT 1;
  v_pct := COALESCE(s.porcentaje, g.porcentaje); v_dsin := g.dias_sin_comision; v_dcargo := g.dias_cargo; v_fdesde := g.cargos_facturas_desde;
  v_crit_sin := COALESCE(g.criterio_sin_comision, 'entrega'); v_crit_cargo := COALESCE(g.criterio_cargo, 'entrega');
  SELECT name INTO v_name FROM sellers WHERE id = p_seller;

  -- cobros del mes (kind 'pago'; las devoluciones aplicadas como crédito no son cobros)
  CREATE TEMP TABLE IF NOT EXISTS _cob (abono_id bigint, cuenta_id bigint, sale_number int, client_name text, issue date, entrega date, origen text, cd int, vence date,
                                         amount numeric, fecha date, legacy boolean, mora int, estado text, comision numeric, devuelto numeric, total numeric, saldo numeric) ON COMMIT DROP;
  TRUNCATE _cob;
  INSERT INTO _cob
  SELECT a.id, e.cuenta_id, e.sale_number, e.client_name, e.issue, e.entrega, e.origen, e.cd,
         (CASE WHEN v_crit_sin = 'facturacion' THEN e.issue ELSE e.entrega END) + e.cd, a.amount,
         COALESCE(a.real_date, (a.payment_date AT TIME ZONE 'America/Caracas')::date),
         (a.real_date IS NULL AND COALESCE(a.notes, '') ILIKE '%otro sistema%'),
         0, '', 0, COALESCE((SELECT sum(d.total_amount) FROM devoluciones d WHERE d.user_id = p_user AND d.sale_number = e.sale_number), 0),
         e.total, round(e.total - e.pagado, 2)
    FROM cpc_abonos a JOIN comision_entregas(p_user, p_seller) e ON e.cuenta_id = a.cuenta_id
   WHERE a.kind = 'pago' AND COALESCE(a.real_date, (a.payment_date AT TIME ZONE 'America/Caracas')::date) BETWEEN v_ini AND v_fin;
  SELECT count(*), COALESCE(sum(amount), 0) INTO v_leg_n, v_leg_m FROM _cob WHERE legacy;
  DELETE FROM _cob WHERE legacy;
  UPDATE _cob SET mora = GREATEST(0, fecha - vence) WHERE true;
  UPDATE _cob SET estado = CASE WHEN v_dsin IS NOT NULL AND mora > v_dsin THEN 'retenida' ELSE 'paga' END, comision = round(amount * v_pct / 100, 2) WHERE true;
  SELECT count(*), COALESCE(sum(amount), 0), COALESCE(sum(comision), 0), COALESCE(sum(comision) FILTER (WHERE estado = 'retenida'), 0), COALESCE(sum(comision) FILTER (WHERE estado = 'paga'), 0)
    INTO v_n, v_cobrado, v_gen, v_ret, v_pagable FROM _cob;
  SELECT COALESCE(jsonb_agg(jsonb_build_object('abono_id', abono_id, 'cuenta_id', cuenta_id, 'factura', sale_number, 'cliente', client_name, 'emision', issue, 'entrega', entrega,
         'origen', origen, 'credito', cd, 'vence', vence, 'fecha_cobro', fecha, 'cobrado', amount, 'mora', mora, 'estado', estado, 'comision', comision, 'devuelto', devuelto,
         'total_factura', total, 'saldo_factura', saldo) ORDER BY fecha, abono_id), '[]'::jsonb)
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
         'credito', e.cd, 'vence', (CASE WHEN v_crit_cargo = 'facturacion' THEN e.issue ELSE e.entrega END) + e.cd,
         'mora', v_fin - ((CASE WHEN v_crit_cargo = 'facturacion' THEN e.issue ELSE e.entrega END) + e.cd), 'total', e.total, 'saldo', round(e.total - e.pagado, 2),
         'cuota', CASE WHEN (p_montos ? e.cuenta_id::text) THEN LEAST(round(e.total - e.pagado, 2), GREATEST((p_montos ->> e.cuenta_id::text)::numeric, 0))
                       ELSE round((e.total - e.pagado) / GREATEST(COALESCE((p_cuotas ->> e.cuenta_id::text)::int, 1), 1), 2) END,
         'cuotas', CASE WHEN (p_montos ? e.cuenta_id::text) AND (p_montos ->> e.cuenta_id::text)::numeric > 0
                        THEN GREATEST(ceil((e.total - e.pagado) / (p_montos ->> e.cuenta_id::text)::numeric)::int, 1)
                        ELSE GREATEST(COALESCE((p_cuotas ->> e.cuenta_id::text)::int, 1), 1) END) ORDER BY e.entrega), '[]'::jsonb)
    INTO v_nuevos
    FROM comision_entregas(p_user, p_seller) e
   WHERE v_dcargo IS NOT NULL AND e.payment_type <> 'contado' AND e.status <> 'pagado' AND e.total - e.pagado > 0.5
     AND (v_fin - ((CASE WHEN v_crit_cargo = 'facturacion' THEN e.issue ELSE e.entrega END) + e.cd)) > v_dcargo AND (v_fdesde IS NULL OR e.issue >= v_fdesde)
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

  RETURN jsonb_build_object(
    'periodo', v_ini, 'seller_id', p_seller, 'seller_name', v_name,
    'regla', jsonb_build_object('porcentaje', v_pct, 'dias_sin_comision', v_dsin, 'dias_cargo', v_dcargo, 'criterio_sin_comision', v_crit_sin, 'criterio_cargo', v_crit_cargo,
               'cargos_facturas_desde', v_fdesde, 'vigente_desde', g.vigente_desde, 'por_aliado', s.id IS NOT NULL),
    'resumen', jsonb_build_object('cobros', v_n, 'cobrado', v_cobrado, 'comision_generada', v_gen, 'retenida', v_ret, 'comision_a_pagar', v_pagable, 'cruce', v_aplic, 'neto', v_pagable - v_aplic,
               'sin_fecha_real_n', v_leg_n, 'sin_fecha_real_monto', v_leg_m, 'devoluciones_n', v_dev_n, 'devoluciones_monto', v_dev_m,
               'cargos_nuevos_n', jsonb_array_length(v_nuevos), 'cargos_nuevos_monto', COALESCE((SELECT sum((n ->> 'saldo')::numeric) FROM jsonb_array_elements(v_nuevos) n), 0),
               'cargos_existentes_n', jsonb_array_length(v_exist)),
    'cobros', v_cobros, 'devoluciones', v_devs, 'cargos_nuevos', v_nuevos, 'cargos_existentes', v_exist, 'cruce', v_cruce);
END $function$;

-- Resumen del mes de todos los aliados (usa el último borrador guardado por aliado/mes, igual que antes) y
-- ahora también muestra el criterio de fecha de cada plazo.
CREATE OR REPLACE FUNCTION public.calcular_comisiones(p_periodo date)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE v_owner uuid := comision_owner(); v_ini date := date_trunc('month', p_periodo)::date; sl record; r jsonb; liq record; out jsonb := '[]'::jsonb; g record; b record;
BEGIN
  SELECT * INTO g FROM comision_reglas WHERE user_id = v_owner AND seller_id IS NULL AND vigente_desde <= (v_ini + interval '1 month - 1 day')::date ORDER BY vigente_desde DESC, id DESC LIMIT 1;
  IF NOT FOUND THEN RETURN jsonb_build_object('periodo', v_ini, 'sin_reglas', true, 'aliados', '[]'::jsonb); END IF;
  FOR sl IN SELECT s.id, s.name FROM sellers s WHERE s.user_id = v_owner AND (s.active OR EXISTS (SELECT 1 FROM cuentas_por_cobrar c WHERE c.seller_id = s.id AND c.user_id = v_owner)) ORDER BY s.name LOOP
    SELECT * INTO liq FROM comision_liquidaciones WHERE user_id = v_owner AND seller_id = sl.id AND periodo = v_ini;
    IF FOUND THEN
      out := out || jsonb_build_object('seller_id', sl.id, 'seller_name', sl.name, 'estado', liq.estado, 'liquidacion_id', liq.id,
              'resumen', jsonb_build_object('cobros', jsonb_array_length(COALESCE(liq.snapshot -> 'cobros', '[]'::jsonb)), 'cobrado', liq.cobrado, 'comision_generada', liq.comision_generada, 'retenida', liq.retenida,
                          'comision_a_pagar', liq.comision_a_pagar, 'cruce', liq.cruce, 'neto', liq.neto,
                          'sin_fecha_real_n', COALESCE((liq.snapshot -> 'resumen' ->> 'sin_fecha_real_n')::int, 0), 'sin_fecha_real_monto', COALESCE((liq.snapshot -> 'resumen' ->> 'sin_fecha_real_monto')::numeric, 0),
                          'cargos_nuevos_n', 0, 'cargos_nuevos_monto', 0));
    ELSE
      SELECT * INTO b FROM comision_borradores WHERE owner_id = v_owner AND seller_id = sl.id AND periodo = v_ini;
      r := comision_calcular_aliado(v_owner, sl.id::int, v_ini, COALESCE(b.payload -> 'cuotas', '{}'::jsonb), COALESCE(b.payload -> 'montos', '{}'::jsonb));
      IF (r -> 'resumen' ->> 'cobros')::int > 0 OR (r -> 'resumen' ->> 'cargos_nuevos_n')::int > 0 OR (r -> 'resumen' ->> 'cargos_existentes_n')::int > 0 OR (r -> 'resumen' ->> 'sin_fecha_real_n')::int > 0 THEN
        out := out || jsonb_build_object('seller_id', sl.id, 'seller_name', sl.name, 'estado', 'calculo', 'liquidacion_id', NULL, 'resumen', r -> 'resumen');
      END IF;
    END IF;
  END LOOP;
  RETURN jsonb_build_object('periodo', v_ini, 'sin_reglas', false,
    'regla', jsonb_build_object('porcentaje', g.porcentaje, 'dias_sin_comision', g.dias_sin_comision, 'dias_cargo', g.dias_cargo,
              'criterio_sin_comision', COALESCE(g.criterio_sin_comision, 'entrega'), 'criterio_cargo', COALESCE(g.criterio_cargo, 'entrega'), 'cargos_facturas_desde', g.cargos_facturas_desde, 'vigente_desde', g.vigente_desde),
    'aliados', out);
END $function$;
