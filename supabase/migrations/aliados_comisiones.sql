-- Módulo «Aliados comerciales · Comisiones».
-- La comisión se calcula sobre lo COBRADO en el mes. La mora cuenta desde la fecha de entrega (despachador → cuando Oficina pasó el pedido a «Entregado»
-- → emisión de la factura) más los días de crédito. Pasado el primer plazo no se paga la comisión de ese cobro; pasado el segundo, la factura se carga al
-- aliado y se descuenta de su comisión según un plan de pagos (en una o varias cuotas mensuales).

-- Fecha real de un cobro cuando la guardada no es la verdadera (p. ej. los pagos cargados en bloque del otro sistema con fecha 31/10).
ALTER TABLE public.cpc_abonos ADD COLUMN IF NOT EXISTS real_date date;

CREATE TABLE IF NOT EXISTS public.comision_reglas (
  id bigserial PRIMARY KEY,
  user_id uuid NOT NULL,
  seller_id integer,                      -- null = regla general; con valor, solo el porcentaje de ese aliado
  vigente_desde date NOT NULL,
  porcentaje numeric NOT NULL CHECK (porcentaje >= 0 AND porcentaje <= 100),
  dias_sin_comision integer,              -- mora (días) a partir de la cual el cobro no genera comisión
  dias_cargo integer,                     -- mora (días) a partir de la cual la factura se carga al aliado
  cargos_facturas_desde date,             -- opcional: solo se cargan facturas emitidas desde esta fecha
  nota text,
  by_name text,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS comision_reglas_idx ON public.comision_reglas (user_id, seller_id, vigente_desde DESC);

CREATE TABLE IF NOT EXISTS public.comision_liquidaciones (
  id bigserial PRIMARY KEY,
  user_id uuid NOT NULL,
  seller_id integer NOT NULL,
  periodo date NOT NULL,                  -- primer día del mes liquidado
  estado text NOT NULL DEFAULT 'liquidada' CHECK (estado IN ('liquidada', 'pagada')),
  cobrado numeric NOT NULL DEFAULT 0,
  comision_generada numeric NOT NULL DEFAULT 0,
  retenida numeric NOT NULL DEFAULT 0,
  comision_a_pagar numeric NOT NULL DEFAULT 0,
  cruce numeric NOT NULL DEFAULT 0,
  neto numeric NOT NULL DEFAULT 0,
  snapshot jsonb,                         -- el cálculo completo tal como se liquidó (no cambia aunque cambien las reglas)
  by_name text,
  created_at timestamptz NOT NULL DEFAULT now(),
  pagada_at timestamptz,
  pago jsonb,                             -- de dónde salió el pago
  UNIQUE (user_id, seller_id, periodo)
);

CREATE TABLE IF NOT EXISTS public.comision_cargos (
  id bigserial PRIMARY KEY,
  user_id uuid NOT NULL,
  seller_id integer NOT NULL,
  cuenta_id bigint NOT NULL,              -- la factura que se carga al aliado
  sale_number integer,
  client_name text,
  monto numeric NOT NULL CHECK (monto > 0),
  saldo numeric NOT NULL CHECK (saldo >= 0),
  cuotas integer NOT NULL DEFAULT 1 CHECK (cuotas >= 1),
  cuota_mensual numeric NOT NULL,
  periodo_origen date NOT NULL,
  estado text NOT NULL DEFAULT 'activo' CHECK (estado IN ('activo', 'saldado', 'cancelado')),
  nota text,
  by_name text,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS comision_cargos_cuenta_idx ON public.comision_cargos (cuenta_id) WHERE estado <> 'cancelado';

CREATE TABLE IF NOT EXISTS public.comision_cargo_movs (
  id bigserial PRIMARY KEY,
  cargo_id bigint NOT NULL REFERENCES public.comision_cargos(id) ON DELETE CASCADE,
  liquidacion_id bigint,
  periodo date NOT NULL,
  monto numeric NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.comision_reglas ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.comision_liquidaciones ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.comision_cargos ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.comision_cargo_movs ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS owner_all ON public.comision_reglas;
DROP POLICY IF EXISTS owner_all ON public.comision_liquidaciones;
DROP POLICY IF EXISTS owner_all ON public.comision_cargos;
CREATE POLICY owner_all ON public.comision_reglas FOR ALL USING (auth.uid() = user_id) WITH CHECK (auth.uid() = user_id);
CREATE POLICY owner_all ON public.comision_liquidaciones FOR ALL USING (auth.uid() = user_id) WITH CHECK (auth.uid() = user_id);
CREATE POLICY owner_all ON public.comision_cargos FOR ALL USING (auth.uid() = user_id) WITH CHECK (auth.uid() = user_id);

-- Quién puede usar el módulo: administradores y quien tenga el permiso «comisiones». Devuelve el dueño de los datos.
CREATE OR REPLACE FUNCTION public.comision_owner()
 RETURNS uuid LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR NOT (ctx.role = 'admin' OR can_access_owner(ctx.target_user_id, ARRAY['comisiones']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;
  RETURN ctx.target_user_id;
END $function$;

-- Fecha de entrega de cada factura de un aliado: la del despachador; si no hay, cuando Oficina pasó el pedido a Entregado; si no hay, la emisión.
CREATE OR REPLACE FUNCTION public.comision_entregas(p_user uuid, p_seller integer)
 RETURNS TABLE(cuenta_id bigint, sale_number integer, client_name text, issue date, cd integer, entrega date, origen text, total numeric, pagado numeric, payment_type text, status text)
 LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
  SELECT c.id, c.sale_number, c.client_name, (c.issue_date AT TIME ZONE 'America/Caracas')::date, COALESCE(c.credit_days, 0),
         COALESCE((p.delivered_at AT TIME ZONE 'America/Caracas')::date,
                  (SELECT min((l.at AT TIME ZONE 'America/Caracas')::date) FROM pedido_status_log l WHERE l.pedido_id = p.id AND l.status = 'entregado'),
                  (c.issue_date AT TIME ZONE 'America/Caracas')::date),
         CASE WHEN p.delivered_at IS NOT NULL THEN 'despachador'
              WHEN EXISTS (SELECT 1 FROM pedido_status_log l WHERE l.pedido_id = p.id AND l.status = 'entregado') THEN 'oficina'
              ELSE 'emision' END,
         c.total_amount, c.paid_amount, c.payment_type, c.status
    FROM cuentas_por_cobrar c
    LEFT JOIN LATERAL (SELECT pp.id, pp.delivered_at FROM pedidos pp WHERE pp.user_id = c.user_id AND pp.sale_number = c.sale_number ORDER BY pp.id DESC LIMIT 1) p ON true
   WHERE c.user_id = p_user AND c.seller_id = p_seller
$function$;

-- Cálculo de un aliado en un mes (sin guardar nada). p_cuotas: {"<cuenta_id>": n} en cuántas cuotas mensuales se carga cada factura nueva (por defecto 1).
CREATE OR REPLACE FUNCTION public.comision_calcular_aliado(p_user uuid, p_seller integer, p_periodo date, p_cuotas jsonb DEFAULT '{}'::jsonb)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE
  v_ini date := date_trunc('month', p_periodo)::date;
  v_fin date := (date_trunc('month', p_periodo) + interval '1 month' - interval '1 day')::date;
  g record; s record; v_pct numeric; v_dsin int; v_dcargo int; v_fdesde date; v_name text;
  v_cobros jsonb; v_devs jsonb; v_nuevos jsonb; v_exist jsonb; v_cruce jsonb := '[]'::jsonb;
  v_cobrado numeric := 0; v_gen numeric := 0; v_ret numeric := 0; v_pagable numeric := 0; v_n int := 0;
  v_leg_n int := 0; v_leg_m numeric := 0; v_dev_n int := 0; v_dev_m numeric := 0;
  v_rest numeric; v_aplic numeric := 0; x record; v_cuota numeric; v_ap numeric; v_cu int;
BEGIN
  SELECT * INTO g FROM comision_reglas WHERE user_id = p_user AND seller_id IS NULL AND vigente_desde <= v_fin ORDER BY vigente_desde DESC, id DESC LIMIT 1;
  IF NOT FOUND THEN RAISE EXCEPTION 'Configura primero las reglas de comisión (porcentaje y plazos)'; END IF;
  SELECT * INTO s FROM comision_reglas WHERE user_id = p_user AND seller_id = p_seller AND vigente_desde <= v_fin ORDER BY vigente_desde DESC, id DESC LIMIT 1;
  v_pct := COALESCE(s.porcentaje, g.porcentaje); v_dsin := g.dias_sin_comision; v_dcargo := g.dias_cargo; v_fdesde := g.cargos_facturas_desde;
  SELECT name INTO v_name FROM sellers WHERE id = p_seller;

  -- cobros del mes (kind 'pago'; las devoluciones aplicadas como crédito no son cobros)
  CREATE TEMP TABLE IF NOT EXISTS _cob (abono_id bigint, cuenta_id bigint, sale_number int, client_name text, issue date, entrega date, origen text, cd int, vence date,
                                         amount numeric, fecha date, legacy boolean, mora int, estado text, comision numeric, devuelto numeric) ON COMMIT DROP;
  TRUNCATE _cob;
  INSERT INTO _cob
  SELECT a.id, e.cuenta_id, e.sale_number, e.client_name, e.issue, e.entrega, e.origen, e.cd, e.entrega + e.cd, a.amount,
         COALESCE(a.real_date, (a.payment_date AT TIME ZONE 'America/Caracas')::date),
         (a.real_date IS NULL AND COALESCE(a.notes, '') ILIKE '%otro sistema%'),
         0, '', 0, COALESCE((SELECT sum(d.total_amount) FROM devoluciones d WHERE d.user_id = p_user AND d.sale_number = e.sale_number), 0)
    FROM cpc_abonos a JOIN comision_entregas(p_user, p_seller) e ON e.cuenta_id = a.cuenta_id
   WHERE a.kind = 'pago' AND COALESCE(a.real_date, (a.payment_date AT TIME ZONE 'America/Caracas')::date) BETWEEN v_ini AND v_fin;
  SELECT count(*), COALESCE(sum(amount), 0) INTO v_leg_n, v_leg_m FROM _cob WHERE legacy;
  DELETE FROM _cob WHERE legacy;
  UPDATE _cob SET mora = GREATEST(0, fecha - vence) WHERE true;
  UPDATE _cob SET estado = CASE WHEN v_dsin IS NOT NULL AND mora > v_dsin THEN 'retenida' ELSE 'paga' END, comision = round(amount * v_pct / 100, 2) WHERE true;
  SELECT count(*), COALESCE(sum(amount), 0), COALESCE(sum(comision), 0), COALESCE(sum(comision) FILTER (WHERE estado = 'retenida'), 0), COALESCE(sum(comision) FILTER (WHERE estado = 'paga'), 0)
    INTO v_n, v_cobrado, v_gen, v_ret, v_pagable FROM _cob;
  SELECT COALESCE(jsonb_agg(jsonb_build_object('abono_id', abono_id, 'cuenta_id', cuenta_id, 'factura', sale_number, 'cliente', client_name, 'emision', issue, 'entrega', entrega,
         'origen', origen, 'credito', cd, 'vence', vence, 'fecha_cobro', fecha, 'cobrado', amount, 'mora', mora, 'estado', estado, 'comision', comision, 'devuelto', devuelto) ORDER BY fecha, abono_id), '[]'::jsonb)
    INTO v_cobros FROM _cob;

  -- devoluciones del mes de facturas de este aliado
  SELECT COALESCE(jsonb_agg(jsonb_build_object('numero', d.devolucion_number, 'factura', d.sale_number, 'cliente', d.client_name, 'monto', d.total_amount,
         'fecha', (d.created_at AT TIME ZONE 'America/Caracas')::date) ORDER BY d.created_at), '[]'::jsonb), count(*), COALESCE(sum(d.total_amount), 0)
    INTO v_devs, v_dev_n, v_dev_m
    FROM devoluciones d JOIN cuentas_por_cobrar c ON c.user_id = d.user_id AND c.sale_number = d.sale_number AND c.seller_id = p_seller
   WHERE d.user_id = p_user AND (d.created_at AT TIME ZONE 'America/Caracas')::date BETWEEN v_ini AND v_fin;

  -- facturas que pasan a cargo del aliado: con saldo, de crédito, con mora mayor al segundo plazo al cierre del mes y sin cargo previo
  SELECT COALESCE(jsonb_agg(jsonb_build_object('cuenta_id', e.cuenta_id, 'factura', e.sale_number, 'cliente', e.client_name, 'emision', e.issue, 'entrega', e.entrega, 'origen', e.origen,
         'credito', e.cd, 'vence', e.entrega + e.cd, 'mora', v_fin - (e.entrega + e.cd), 'total', e.total, 'saldo', round(e.total - e.pagado, 2),
         'cuotas', GREATEST(COALESCE((p_cuotas ->> e.cuenta_id::text)::int, 1), 1)) ORDER BY e.entrega), '[]'::jsonb)
    INTO v_nuevos
    FROM comision_entregas(p_user, p_seller) e
   WHERE v_dcargo IS NOT NULL AND e.payment_type <> 'contado' AND e.status <> 'pagado' AND e.total - e.pagado > 0.5
     AND (v_fin - (e.entrega + e.cd)) > v_dcargo AND (v_fdesde IS NULL OR e.issue >= v_fdesde)
     AND NOT EXISTS (SELECT 1 FROM comision_cargos cg WHERE cg.cuenta_id = e.cuenta_id AND cg.estado <> 'cancelado');

  -- cargos ya existentes con saldo (de meses anteriores) que descuentan su cuota este mes
  SELECT COALESCE(jsonb_agg(jsonb_build_object('cargo_id', cg.id, 'cuenta_id', cg.cuenta_id, 'factura', cg.sale_number, 'cliente', cg.client_name, 'monto', cg.monto, 'saldo', cg.saldo,
         'cuotas', cg.cuotas, 'cuota_mensual', cg.cuota_mensual, 'desde', cg.periodo_origen) ORDER BY cg.created_at), '[]'::jsonb)
    INTO v_exist
    FROM comision_cargos cg
   WHERE cg.user_id = p_user AND cg.seller_id = p_seller AND cg.estado = 'activo' AND cg.saldo > 0.004 AND cg.periodo_origen < v_ini
     AND NOT EXISTS (SELECT 1 FROM comision_cargo_movs m WHERE m.cargo_id = cg.id AND m.periodo = v_ini);

  -- cruce de cuentas: la cuota de cada cargo se descuenta de la comisión a pagar (hasta donde alcance; lo que no alcanza sigue en el saldo)
  v_rest := v_pagable;
  FOR x IN SELECT 'existente'::text AS tipo, (e ->> 'cargo_id')::bigint AS id, (e ->> 'cuenta_id')::bigint AS cuenta_id, (e ->> 'factura')::int AS factura,
                  LEAST((e ->> 'cuota_mensual')::numeric, (e ->> 'saldo')::numeric) AS cuota
             FROM jsonb_array_elements(v_exist) e
           UNION ALL
           SELECT 'nuevo', NULL, (n ->> 'cuenta_id')::bigint, (n ->> 'factura')::int, round((n ->> 'saldo')::numeric / (n ->> 'cuotas')::int, 2)
             FROM jsonb_array_elements(v_nuevos) n LOOP
    v_ap := LEAST(x.cuota, GREATEST(v_rest, 0));
    v_rest := v_rest - v_ap; v_aplic := v_aplic + v_ap;
    v_cruce := v_cruce || jsonb_build_object('tipo', x.tipo, 'cargo_id', x.id, 'cuenta_id', x.cuenta_id, 'factura', x.factura, 'cuota', x.cuota, 'descontado', v_ap, 'pendiente', x.cuota - v_ap);
  END LOOP;

  RETURN jsonb_build_object(
    'periodo', v_ini, 'seller_id', p_seller, 'seller_name', v_name,
    'regla', jsonb_build_object('porcentaje', v_pct, 'dias_sin_comision', v_dsin, 'dias_cargo', v_dcargo, 'cargos_facturas_desde', v_fdesde, 'vigente_desde', g.vigente_desde, 'por_aliado', s.id IS NOT NULL),
    'resumen', jsonb_build_object('cobros', v_n, 'cobrado', v_cobrado, 'comision_generada', v_gen, 'retenida', v_ret, 'comision_a_pagar', v_pagable, 'cruce', v_aplic, 'neto', v_pagable - v_aplic,
               'sin_fecha_real_n', v_leg_n, 'sin_fecha_real_monto', v_leg_m, 'devoluciones_n', v_dev_n, 'devoluciones_monto', v_dev_m,
               'cargos_nuevos_n', jsonb_array_length(v_nuevos), 'cargos_nuevos_monto', COALESCE((SELECT sum((n ->> 'saldo')::numeric) FROM jsonb_array_elements(v_nuevos) n), 0),
               'cargos_existentes_n', jsonb_array_length(v_exist)),
    'cobros', v_cobros, 'devoluciones', v_devs, 'cargos_nuevos', v_nuevos, 'cargos_existentes', v_exist, 'cruce', v_cruce);
END $function$;

-- Resumen del mes de todos los aliados (lo ya liquidado se muestra tal como se liquidó).
CREATE OR REPLACE FUNCTION public.calcular_comisiones(p_periodo date)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE v_owner uuid := comision_owner(); v_ini date := date_trunc('month', p_periodo)::date; sl record; r jsonb; liq record; out jsonb := '[]'::jsonb; g record;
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
      r := comision_calcular_aliado(v_owner, sl.id::int, v_ini);
      IF (r -> 'resumen' ->> 'cobros')::int > 0 OR (r -> 'resumen' ->> 'cargos_nuevos_n')::int > 0 OR (r -> 'resumen' ->> 'cargos_existentes_n')::int > 0 OR (r -> 'resumen' ->> 'sin_fecha_real_n')::int > 0 THEN
        out := out || jsonb_build_object('seller_id', sl.id, 'seller_name', sl.name, 'estado', 'calculo', 'liquidacion_id', NULL, 'resumen', r -> 'resumen');
      END IF;
    END IF;
  END LOOP;
  RETURN jsonb_build_object('periodo', v_ini, 'sin_reglas', false, 'regla', jsonb_build_object('porcentaje', g.porcentaje, 'dias_sin_comision', g.dias_sin_comision, 'dias_cargo', g.dias_cargo, 'cargos_facturas_desde', g.cargos_facturas_desde, 'vigente_desde', g.vigente_desde), 'aliados', out);
END $function$;

-- Detalle de un aliado (calculado, o tal como se liquidó).
CREATE OR REPLACE FUNCTION public.detalle_comision_aliado(p_seller integer, p_periodo date, p_cuotas jsonb DEFAULT '{}'::jsonb)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE v_owner uuid := comision_owner(); v_ini date := date_trunc('month', p_periodo)::date; liq record;
BEGIN
  SELECT * INTO liq FROM comision_liquidaciones WHERE user_id = v_owner AND seller_id = p_seller AND periodo = v_ini;
  IF FOUND THEN RETURN liq.snapshot || jsonb_build_object('estado', liq.estado, 'liquidacion_id', liq.id, 'pagada_at', liq.pagada_at, 'pago', liq.pago, 'liquidada_por', liq.by_name, 'liquidada_at', liq.created_at); END IF;
  RETURN comision_calcular_aliado(v_owner, p_seller, v_ini, p_cuotas) || jsonb_build_object('estado', 'calculo');
END $function$;

CREATE OR REPLACE FUNCTION public.get_comision_reglas()
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE v_owner uuid := comision_owner();
BEGIN
  RETURN jsonb_build_object('reglas', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', r.id, 'seller_id', r.seller_id, 'seller_name', s.name, 'vigente_desde', r.vigente_desde, 'porcentaje', r.porcentaje,
           'dias_sin_comision', r.dias_sin_comision, 'dias_cargo', r.dias_cargo, 'cargos_facturas_desde', r.cargos_facturas_desde, 'nota', r.nota, 'by_name', r.by_name, 'created_at', r.created_at)
           ORDER BY r.vigente_desde DESC, r.id DESC) FROM comision_reglas r LEFT JOIN sellers s ON s.id = r.seller_id WHERE r.user_id = v_owner), '[]'::jsonb));
END $function$;

CREATE OR REPLACE FUNCTION public.save_comision_regla(p_vigente_desde date, p_porcentaje numeric, p_dias_sin integer, p_dias_cargo integer, p_facturas_desde date, p_nota text, p_seller integer DEFAULT NULL)
 RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE v_owner uuid := comision_owner(); v_id bigint;
BEGIN
  IF p_porcentaje IS NULL OR p_porcentaje < 0 OR p_porcentaje > 100 THEN RAISE EXCEPTION 'El porcentaje debe estar entre 0 y 100'; END IF;
  IF p_seller IS NULL AND (p_dias_sin IS NULL OR p_dias_sin < 0) THEN RAISE EXCEPTION 'Indica los días de mora desde los cuales no se paga comisión'; END IF;
  IF p_dias_sin IS NOT NULL AND p_dias_cargo IS NOT NULL AND p_dias_cargo < p_dias_sin THEN RAISE EXCEPTION 'Los días para cargar la factura al aliado no pueden ser menos que los de «sin comisión»'; END IF;
  INSERT INTO comision_reglas (user_id, seller_id, vigente_desde, porcentaje, dias_sin_comision, dias_cargo, cargos_facturas_desde, nota, by_name)
  VALUES (v_owner, p_seller, COALESCE(p_vigente_desde, current_date), p_porcentaje, p_dias_sin, p_dias_cargo, p_facturas_desde, NULLIF(btrim(COALESCE(p_nota, '')), ''), actor_name()) RETURNING id INTO v_id;
  RETURN v_id;
END $function$;

-- Corrige la fecha real de uno o varios cobros: p_rows = [{"abono_id": n, "fecha": "2026-10-12"}, ...]
CREATE OR REPLACE FUNCTION public.set_cobros_fecha_real(p_rows jsonb)
 RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE v_owner uuid := comision_owner(); e jsonb; n int := 0;
BEGIN
  FOR e IN SELECT * FROM jsonb_array_elements(COALESCE(p_rows, '[]'::jsonb)) LOOP
    UPDATE cpc_abonos a SET real_date = NULLIF(e ->> 'fecha', '')::date
     WHERE a.id = (e ->> 'abono_id')::bigint AND EXISTS (SELECT 1 FROM cuentas_por_cobrar c WHERE c.id = a.cuenta_id AND c.user_id = v_owner);
    n := n + 1;
  END LOOP;
  RETURN n;
END $function$;

-- Liquida el mes de un aliado: guarda el cálculo tal cual, crea los cargos nuevos (con su plan de cuotas) y descuenta las cuotas de la comisión.
CREATE OR REPLACE FUNCTION public.liquidar_comision(p_periodo date, p_seller integer, p_cuotas jsonb DEFAULT '{}'::jsonb)
 RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE v_owner uuid := comision_owner(); v_ini date := date_trunc('month', p_periodo)::date; r jsonb; v_id bigint; c jsonb; cg bigint; m jsonb; v_cu int; v_monto numeric; v_aplic numeric;
BEGIN
  IF v_ini >= date_trunc('month', (now() AT TIME ZONE 'America/Caracas'))::date THEN RAISE EXCEPTION 'Solo se puede liquidar un mes ya terminado'; END IF;
  IF EXISTS (SELECT 1 FROM comision_liquidaciones WHERE user_id = v_owner AND seller_id = p_seller AND periodo = v_ini) THEN RAISE EXCEPTION 'Ese mes ya está liquidado para este aliado'; END IF;
  r := comision_calcular_aliado(v_owner, p_seller, v_ini, p_cuotas);
  INSERT INTO comision_liquidaciones (user_id, seller_id, periodo, cobrado, comision_generada, retenida, comision_a_pagar, cruce, neto, snapshot, by_name)
  VALUES (v_owner, p_seller, v_ini, (r -> 'resumen' ->> 'cobrado')::numeric, (r -> 'resumen' ->> 'comision_generada')::numeric, (r -> 'resumen' ->> 'retenida')::numeric,
          (r -> 'resumen' ->> 'comision_a_pagar')::numeric, (r -> 'resumen' ->> 'cruce')::numeric, (r -> 'resumen' ->> 'neto')::numeric, r, actor_name()) RETURNING id INTO v_id;
  -- cargos nuevos
  FOR c IN SELECT * FROM jsonb_array_elements(r -> 'cargos_nuevos') LOOP
    v_cu := GREATEST((c ->> 'cuotas')::int, 1); v_monto := (c ->> 'saldo')::numeric;
    INSERT INTO comision_cargos (user_id, seller_id, cuenta_id, sale_number, client_name, monto, saldo, cuotas, cuota_mensual, periodo_origen, by_name)
    VALUES (v_owner, p_seller, (c ->> 'cuenta_id')::bigint, (c ->> 'factura')::int, c ->> 'cliente', v_monto, v_monto, v_cu, round(v_monto / v_cu, 2), v_ini, actor_name()) RETURNING id INTO cg;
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
  END LOOP;
  RETURN v_id;
END $function$;

-- Estado de cuenta de cargos de un aliado (todo lo que debe y lo que ha ido descontando).
CREATE OR REPLACE FUNCTION public.get_comision_cargos(p_seller integer DEFAULT NULL)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE v_owner uuid := comision_owner();
BEGIN
  RETURN COALESCE((SELECT jsonb_agg(jsonb_build_object('id', cg.id, 'seller_id', cg.seller_id, 'seller_name', s.name, 'factura', cg.sale_number, 'cliente', cg.client_name, 'monto', cg.monto, 'saldo', cg.saldo,
          'cuotas', cg.cuotas, 'cuota_mensual', cg.cuota_mensual, 'periodo_origen', cg.periodo_origen, 'estado', cg.estado,
          'descuentos', COALESCE((SELECT jsonb_agg(jsonb_build_object('periodo', m.periodo, 'monto', m.monto) ORDER BY m.periodo) FROM comision_cargo_movs m WHERE m.cargo_id = cg.id), '[]'::jsonb))
          ORDER BY cg.created_at DESC) FROM comision_cargos cg JOIN sellers s ON s.id = cg.seller_id WHERE cg.user_id = v_owner AND (p_seller IS NULL OR cg.seller_id = p_seller)), '[]'::jsonb);
END $function$;

-- Paga el neto de una liquidación desde cualquier caja o cuenta con saldo.
-- p_kind: 'caja' (caja chica) | 'caja_mayor' | 'bank' (cuenta de Bancos, p_account = id de la cuenta). p_currency: moneda de la que sale el dinero. p_rate: tasa (moneda por dólar) si no es USD.
CREATE OR REPLACE FUNCTION public.pagar_comision(p_liq bigint, p_kind text, p_account integer, p_currency text, p_rate numeric, p_note text)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE v_owner uuid := comision_owner(); liq record; v_amt numeric; v_usd numeric; v_concept text; v_name text; v_num int; v_pc bigint; v_bm bigint; v_cm bigint; v_acct text; v_label text; v_today date := (now() AT TIME ZONE 'America/Caracas')::date;
BEGIN
  SELECT * INTO liq FROM comision_liquidaciones WHERE id = p_liq AND user_id = v_owner FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Liquidación no encontrada'; END IF;
  IF liq.estado = 'pagada' THEN RAISE EXCEPTION 'Esta liquidación ya está pagada'; END IF;
  SELECT name INTO v_name FROM sellers WHERE id = liq.seller_id;
  v_usd := liq.neto;
  IF v_usd <= 0.004 THEN
    UPDATE comision_liquidaciones SET estado = 'pagada', pagada_at = now(), pago = jsonb_build_object('tipo', 'sin_pago', 'nota', 'El neto fue cero: la comisión se cruzó con cargos') WHERE id = liq.id;
    RETURN jsonb_build_object('pagada', true, 'monto', 0);
  END IF;
  IF p_currency NOT IN ('USD', 'COP', 'VES') THEN RAISE EXCEPTION 'Moneda no válida'; END IF;
  IF p_currency <> 'USD' AND (p_rate IS NULL OR p_rate <= 0) THEN RAISE EXCEPTION 'Escribe la tasa de cambio'; END IF;
  v_amt := CASE WHEN p_currency = 'USD' THEN v_usd ELSE round(v_usd * p_rate, 2) END;
  v_concept := 'Comisión ' || (ARRAY['enero','febrero','marzo','abril','mayo','junio','julio','agosto','septiembre','octubre','noviembre','diciembre'])[extract(month FROM liq.periodo)::int] || ' ' || extract(year FROM liq.periodo)::int || ' · ' || COALESCE(v_name, 'aliado');
  IF p_kind IN ('caja', 'caja_mayor') AND p_currency NOT IN ('USD', 'COP') THEN RAISE EXCEPTION 'Las cajas solo manejan dólares y pesos'; END IF;
  IF cambio_available(v_owner, CASE p_kind WHEN 'bank' THEN 'bank' ELSE p_kind END, CASE WHEN p_kind = 'bank' THEN p_account ELSE NULL END, p_currency) < v_amt - 0.005 THEN
    RAISE EXCEPTION 'No hay suficiente saldo en esa caja o cuenta';
  END IF;
  IF p_kind = 'caja' THEN
    INSERT INTO petty_cash_receipt_counters (user_id, last_number) VALUES (v_owner, 1) ON CONFLICT (user_id) DO UPDATE SET last_number = petty_cash_receipt_counters.last_number + 1 RETURNING last_number INTO v_num;
    INSERT INTO petty_cash_movements (user_id, type, currency, amount, concept, notes, delivered_by, received_by, exchange_rate, movement_date, receipt_number)
    VALUES (v_owner, 'retiro', p_currency, v_amt, v_concept, NULLIF(btrim(COALESCE(p_note, '')), ''), actor_name(), v_name, CASE WHEN p_currency = 'USD' THEN NULL ELSE p_rate END, v_today, v_num) RETURNING id INTO v_pc;
    v_label := 'Caja chica';
  ELSIF p_kind = 'caja_mayor' THEN
    INSERT INTO caja_mayor_movements (user_id, type, currency, amount, concept, delivered_by, received_by, exchange_rate, movement_date, created_by_name)
    VALUES (v_owner, 'retiro', p_currency, v_amt, v_concept, actor_name(), v_name, CASE WHEN p_currency = 'USD' THEN NULL ELSE p_rate END, v_today, actor_name()) RETURNING id INTO v_cm;
    v_label := 'Caja mayor';
  ELSIF p_kind = 'bank' THEN
    SELECT COALESCE(pm.bank_key, CASE pm.base WHEN 'zelle' THEN 'zelle' WHEN 'binance_pay' THEN 'binance_pay' WHEN 'transferencia_ves' THEN 'bs' WHEN 'bancolombia' THEN 'bancolombia' ELSE 'otro' END), pa.label
      INTO v_acct, v_label FROM payment_accounts pa JOIN payment_methods pm ON pm.id = pa.method_id WHERE pa.id = p_account AND pa.user_id = v_owner;
    IF v_acct IS NULL THEN RAISE EXCEPTION 'Cuenta no encontrada'; END IF;
    INSERT INTO bank_movements (user_id, account, type, currency, amount, rate, amount_usd, concept, payment_account_id, movement_date, created_by, status, notes)
    VALUES (v_owner, v_acct, 'egreso', p_currency, v_amt, CASE WHEN p_currency = 'USD' THEN NULL ELSE p_rate END, v_usd, v_concept, p_account, v_today, auth.uid(), 'confirmado', NULLIF(btrim(COALESCE(p_note, '')), '')) RETURNING id INTO v_bm;
  ELSE
    RAISE EXCEPTION 'Elige de dónde sale el pago';
  END IF;
  UPDATE comision_liquidaciones SET estado = 'pagada', pagada_at = now(),
         pago = jsonb_build_object('tipo', p_kind, 'cuenta', v_label, 'cuenta_id', p_account, 'moneda', p_currency, 'monto', v_amt, 'tasa', p_rate, 'monto_usd', v_usd, 'petty_cash_id', v_pc, 'bank_movement_id', v_bm, 'caja_mayor_id', v_cm, 'por', actor_name(), 'nota', NULLIF(btrim(COALESCE(p_note, '')), ''))
   WHERE id = liq.id;
  RETURN jsonb_build_object('pagada', true, 'monto', v_amt, 'moneda', p_currency, 'desde', v_label);
END $function$;

GRANT EXECUTE ON FUNCTION public.calcular_comisiones(date), public.detalle_comision_aliado(integer, date, jsonb), public.get_comision_reglas(),
  public.save_comision_regla(date, numeric, integer, integer, date, text, integer), public.set_cobros_fecha_real(jsonb), public.liquidar_comision(date, integer, jsonb),
  public.get_comision_cargos(integer), public.pagar_comision(bigint, text, integer, text, numeric, text) TO authenticated;
