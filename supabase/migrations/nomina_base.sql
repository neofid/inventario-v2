-- Módulo Nómina (etapa 1): empleados, conceptos (asignaciones, deducciones y aportes) y parámetros, todo configurable.
-- Modo de prueba: las mismas tablas viven vacías en el esquema nomina_prueba; con el modo activo las funciones usan ese esquema.

ALTER TABLE public.comision_modo ADD COLUMN IF NOT EXISTS nomina_prueba boolean NOT NULL DEFAULT false;

CREATE TABLE IF NOT EXISTS public.nomina_empleados (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  user_id uuid NOT NULL,
  nombre text NOT NULL,
  cedula text,
  cargo text,
  departamento text,
  telefono text,
  email text,
  fecha_ingreso date,
  fecha_egreso date,
  estado text NOT NULL DEFAULT 'activo' CHECK (estado IN ('activo', 'vacaciones', 'suspendido', 'retirado')),
  periodicidad text CHECK (periodicidad IS NULL OR periodicidad IN ('semanal', 'quincenal', 'mensual')),
  sueldo_moneda text NOT NULL DEFAULT 'USD' CHECK (sueldo_moneda IN ('USD', 'VES', 'MIXTO')),
  sueldo_usd numeric NOT NULL DEFAULT 0,
  sueldo_ves numeric NOT NULL DEFAULT 0,
  esquema_pago jsonb,            -- ej. {"USD": 60, "VES": 40} (porcentajes) o null = se decide en cada pago
  banco text,
  cuenta text,
  pago_movil text,
  nota text,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.nomina_conceptos (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  user_id uuid NOT NULL,
  codigo text NOT NULL,
  nombre text NOT NULL,
  tipo text NOT NULL CHECK (tipo IN ('asignacion', 'deduccion', 'aporte_patronal')),
  calculo text NOT NULL DEFAULT 'fijo' CHECK (calculo IN ('fijo', 'porcentaje', 'por_unidad', 'manual', 'automatico')),
  valor numeric NOT NULL DEFAULT 0,          -- monto fijo, % o valor por unidad
  moneda text NOT NULL DEFAULT 'USD' CHECK (moneda IN ('USD', 'VES', 'COP')),
  base text,                                  -- para porcentajes: sueldo | asignaciones | sueldo_ves
  tope numeric,                               -- tope opcional de la base (en la moneda de la base)
  aplica_a_todos boolean NOT NULL DEFAULT false,
  imponible boolean NOT NULL DEFAULT true,    -- cuenta para prestaciones, vacaciones y utilidades
  activo boolean NOT NULL DEFAULT true,
  orden integer NOT NULL DEFAULT 100,
  plantilla boolean NOT NULL DEFAULT false,   -- viene de las plantillas de ley (editable)
  nota text,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (user_id, codigo)
);

CREATE TABLE IF NOT EXISTS public.nomina_empleado_conceptos (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  user_id uuid NOT NULL,
  empleado_id bigint NOT NULL,
  concepto_id bigint NOT NULL,
  valor numeric,                              -- null = usa el valor del concepto
  desde date,
  hasta date,
  activo boolean NOT NULL DEFAULT true,
  UNIQUE (empleado_id, concepto_id)
);

CREATE TABLE IF NOT EXISTS public.nomina_parametros (
  user_id uuid NOT NULL,
  clave text NOT NULL,
  valor text,
  tipo text NOT NULL DEFAULT 'numero' CHECK (tipo IN ('numero', 'texto', 'opcion', 'booleano')),
  opciones text[],
  grupo text NOT NULL DEFAULT 'General',
  descripcion text,
  orden integer NOT NULL DEFAULT 100,
  PRIMARY KEY (user_id, clave)
);

ALTER TABLE public.nomina_empleados ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.nomina_conceptos ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.nomina_empleado_conceptos ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.nomina_parametros ENABLE ROW LEVEL SECURITY;

CREATE SCHEMA IF NOT EXISTS nomina_prueba;
CREATE TABLE IF NOT EXISTS nomina_prueba.nomina_empleados (LIKE public.nomina_empleados INCLUDING ALL);
CREATE TABLE IF NOT EXISTS nomina_prueba.nomina_conceptos (LIKE public.nomina_conceptos INCLUDING ALL);
CREATE TABLE IF NOT EXISTS nomina_prueba.nomina_empleado_conceptos (LIKE public.nomina_empleado_conceptos INCLUDING ALL);
CREATE TABLE IF NOT EXISTS nomina_prueba.nomina_parametros (LIKE public.nomina_parametros INCLUDING ALL);

-- Acceso: administradores y quien tenga el permiso "nomina". Con el modo de prueba, las tablas se buscan primero en nomina_prueba.
CREATE OR REPLACE FUNCTION public.nomina_owner()
 RETURNS uuid LANGUAGE plpgsql VOLATILE SECURITY DEFINER
AS $function$
DECLARE ctx record; v_prueba boolean;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM public.role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR NOT (ctx.role = 'admin' OR public.can_access_owner(ctx.target_user_id, ARRAY['nomina']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;
  SELECT COALESCE((SELECT m.nomina_prueba FROM public.comision_modo m WHERE m.user_id = auth.uid()), false) INTO v_prueba;
  PERFORM set_config('search_path', CASE WHEN v_prueba THEN 'nomina_prueba, public' ELSE 'public' END, true);
  RETURN ctx.target_user_id;
END $function$;

CREATE OR REPLACE FUNCTION public.get_nomina_modo()
 RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR NOT (ctx.role = 'admin' OR can_access_owner(ctx.target_user_id, ARRAY['nomina']::text[])) THEN RETURN false; END IF;
  RETURN COALESCE((SELECT m.nomina_prueba FROM comision_modo m WHERE m.user_id = auth.uid()), false);
END $function$;

CREATE OR REPLACE FUNCTION public.set_nomina_modo(p_prueba boolean)
 RETURNS boolean LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR NOT (ctx.role = 'admin' OR can_access_owner(ctx.target_user_id, ARRAY['nomina']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;
  INSERT INTO comision_modo (user_id, prueba, nomina_prueba) VALUES (auth.uid(), false, COALESCE(p_prueba, false))
  ON CONFLICT (user_id) DO UPDATE SET nomina_prueba = EXCLUDED.nomina_prueba;
  RETURN COALESCE(p_prueba, false);
END $function$;

-- ───────── Empleados ─────────
CREATE OR REPLACE FUNCTION public.get_nomina_empleados()
 RETURNS jsonb LANGUAGE plpgsql VOLATILE SECURITY DEFINER
AS $function$
DECLARE v_owner uuid := nomina_owner();
BEGIN
  RETURN COALESCE((SELECT jsonb_agg(to_jsonb(e) || jsonb_build_object('n_conceptos', (SELECT count(*) FROM nomina_empleado_conceptos c WHERE c.empleado_id = e.id AND c.activo)) ORDER BY e.estado = 'retirado', e.nombre)
                     FROM nomina_empleados e WHERE e.user_id = v_owner), '[]'::jsonb);
END $function$;

CREATE OR REPLACE FUNCTION public.save_nomina_empleado(p jsonb)
 RETURNS bigint LANGUAGE plpgsql VOLATILE SECURITY DEFINER
AS $function$
DECLARE v_owner uuid := nomina_owner(); v_id bigint := NULLIF(p ->> 'id', '')::bigint; v_nombre text := btrim(COALESCE(p ->> 'nombre', ''));
BEGIN
  IF v_nombre = '' THEN RAISE EXCEPTION 'Escribe el nombre del empleado'; END IF;
  IF v_id IS NULL THEN
    INSERT INTO nomina_empleados (user_id, nombre, cedula, cargo, departamento, telefono, email, fecha_ingreso, fecha_egreso, estado, periodicidad, sueldo_moneda, sueldo_usd, sueldo_ves, esquema_pago, banco, cuenta, pago_movil, nota)
    VALUES (v_owner, v_nombre, NULLIF(btrim(p ->> 'cedula'), ''), NULLIF(btrim(p ->> 'cargo'), ''), NULLIF(btrim(p ->> 'departamento'), ''), NULLIF(btrim(p ->> 'telefono'), ''), NULLIF(btrim(p ->> 'email'), ''),
            NULLIF(p ->> 'fecha_ingreso', '')::date, NULLIF(p ->> 'fecha_egreso', '')::date, COALESCE(NULLIF(p ->> 'estado', ''), 'activo'), NULLIF(p ->> 'periodicidad', ''),
            COALESCE(NULLIF(p ->> 'sueldo_moneda', ''), 'USD'), COALESCE(NULLIF(p ->> 'sueldo_usd', '')::numeric, 0), COALESCE(NULLIF(p ->> 'sueldo_ves', '')::numeric, 0),
            CASE WHEN jsonb_typeof(p -> 'esquema_pago') = 'object' THEN p -> 'esquema_pago' END,
            NULLIF(btrim(p ->> 'banco'), ''), NULLIF(btrim(p ->> 'cuenta'), ''), NULLIF(btrim(p ->> 'pago_movil'), ''), NULLIF(btrim(p ->> 'nota'), ''))
    RETURNING id INTO v_id;
  ELSE
    UPDATE nomina_empleados SET nombre = v_nombre, cedula = NULLIF(btrim(p ->> 'cedula'), ''), cargo = NULLIF(btrim(p ->> 'cargo'), ''), departamento = NULLIF(btrim(p ->> 'departamento'), ''),
           telefono = NULLIF(btrim(p ->> 'telefono'), ''), email = NULLIF(btrim(p ->> 'email'), ''), fecha_ingreso = NULLIF(p ->> 'fecha_ingreso', '')::date, fecha_egreso = NULLIF(p ->> 'fecha_egreso', '')::date,
           estado = COALESCE(NULLIF(p ->> 'estado', ''), estado), periodicidad = NULLIF(p ->> 'periodicidad', ''), sueldo_moneda = COALESCE(NULLIF(p ->> 'sueldo_moneda', ''), sueldo_moneda),
           sueldo_usd = COALESCE(NULLIF(p ->> 'sueldo_usd', '')::numeric, 0), sueldo_ves = COALESCE(NULLIF(p ->> 'sueldo_ves', '')::numeric, 0),
           esquema_pago = CASE WHEN jsonb_typeof(p -> 'esquema_pago') = 'object' THEN p -> 'esquema_pago' END,
           banco = NULLIF(btrim(p ->> 'banco'), ''), cuenta = NULLIF(btrim(p ->> 'cuenta'), ''), pago_movil = NULLIF(btrim(p ->> 'pago_movil'), ''), nota = NULLIF(btrim(p ->> 'nota'), '')
     WHERE id = v_id AND user_id = v_owner;
    IF NOT FOUND THEN RAISE EXCEPTION 'Empleado no encontrado'; END IF;
  END IF;
  RETURN v_id;
END $function$;

CREATE OR REPLACE FUNCTION public.delete_nomina_empleado(p_id bigint)
 RETURNS void LANGUAGE plpgsql VOLATILE SECURITY DEFINER
AS $function$
DECLARE v_owner uuid := nomina_owner();
BEGIN
  DELETE FROM nomina_empleado_conceptos WHERE empleado_id = p_id AND user_id = v_owner;
  DELETE FROM nomina_empleados WHERE id = p_id AND user_id = v_owner;
  IF NOT FOUND THEN RAISE EXCEPTION 'Empleado no encontrado'; END IF;
END $function$;

-- ───────── Conceptos ─────────
CREATE OR REPLACE FUNCTION public.get_nomina_conceptos()
 RETURNS jsonb LANGUAGE plpgsql VOLATILE SECURITY DEFINER
AS $function$
DECLARE v_owner uuid := nomina_owner();
BEGIN
  RETURN COALESCE((SELECT jsonb_agg(to_jsonb(c) || jsonb_build_object('n_empleados', (SELECT count(*) FROM nomina_empleado_conceptos x WHERE x.concepto_id = c.id AND x.activo)) ORDER BY c.tipo, c.orden, c.nombre)
                     FROM nomina_conceptos c WHERE c.user_id = v_owner), '[]'::jsonb);
END $function$;

CREATE OR REPLACE FUNCTION public.save_nomina_concepto(p jsonb)
 RETURNS bigint LANGUAGE plpgsql VOLATILE SECURITY DEFINER
AS $function$
DECLARE v_owner uuid := nomina_owner(); v_id bigint := NULLIF(p ->> 'id', '')::bigint; v_nombre text := btrim(COALESCE(p ->> 'nombre', '')); v_cod text := btrim(COALESCE(p ->> 'codigo', ''));
BEGIN
  IF v_nombre = '' THEN RAISE EXCEPTION 'Escribe el nombre del concepto'; END IF;
  IF v_cod = '' THEN v_cod := upper(regexp_replace(v_nombre, '[^A-Za-z0-9]+', '_', 'g')); END IF;
  IF v_id IS NULL THEN
    INSERT INTO nomina_conceptos (user_id, codigo, nombre, tipo, calculo, valor, moneda, base, tope, aplica_a_todos, imponible, activo, orden, nota)
    VALUES (v_owner, v_cod, v_nombre, p ->> 'tipo', COALESCE(NULLIF(p ->> 'calculo', ''), 'fijo'), COALESCE(NULLIF(p ->> 'valor', '')::numeric, 0), COALESCE(NULLIF(p ->> 'moneda', ''), 'USD'),
            NULLIF(p ->> 'base', ''), NULLIF(p ->> 'tope', '')::numeric, COALESCE((p ->> 'aplica_a_todos')::boolean, false), COALESCE((p ->> 'imponible')::boolean, true), COALESCE((p ->> 'activo')::boolean, true),
            COALESCE(NULLIF(p ->> 'orden', '')::int, 100), NULLIF(btrim(p ->> 'nota'), ''))
    RETURNING id INTO v_id;
  ELSE
    UPDATE nomina_conceptos SET codigo = v_cod, nombre = v_nombre, tipo = COALESCE(p ->> 'tipo', tipo), calculo = COALESCE(NULLIF(p ->> 'calculo', ''), calculo), valor = COALESCE(NULLIF(p ->> 'valor', '')::numeric, 0),
           moneda = COALESCE(NULLIF(p ->> 'moneda', ''), moneda), base = NULLIF(p ->> 'base', ''), tope = NULLIF(p ->> 'tope', '')::numeric, aplica_a_todos = COALESCE((p ->> 'aplica_a_todos')::boolean, aplica_a_todos),
           imponible = COALESCE((p ->> 'imponible')::boolean, imponible), activo = COALESCE((p ->> 'activo')::boolean, activo), orden = COALESCE(NULLIF(p ->> 'orden', '')::int, orden), nota = NULLIF(btrim(p ->> 'nota'), '')
     WHERE id = v_id AND user_id = v_owner;
    IF NOT FOUND THEN RAISE EXCEPTION 'Concepto no encontrado'; END IF;
  END IF;
  RETURN v_id;
END $function$;

CREATE OR REPLACE FUNCTION public.delete_nomina_concepto(p_id bigint)
 RETURNS void LANGUAGE plpgsql VOLATILE SECURITY DEFINER
AS $function$
DECLARE v_owner uuid := nomina_owner();
BEGIN
  DELETE FROM nomina_empleado_conceptos WHERE concepto_id = p_id AND user_id = v_owner;
  DELETE FROM nomina_conceptos WHERE id = p_id AND user_id = v_owner;
  IF NOT FOUND THEN RAISE EXCEPTION 'Concepto no encontrado'; END IF;
END $function$;

-- Plantillas de uso común (todas editables y desactivadas hasta que se activen; los porcentajes de ley hay que confirmarlos con el contador).
CREATE OR REPLACE FUNCTION public.nomina_sembrar_plantillas()
 RETURNS integer LANGUAGE plpgsql VOLATILE SECURITY DEFINER
AS $function$
DECLARE v_owner uuid := nomina_owner(); n int;
BEGIN
  INSERT INTO nomina_conceptos (user_id, codigo, nombre, tipo, calculo, valor, moneda, base, aplica_a_todos, imponible, activo, orden, plantilla, nota)
  SELECT v_owner, t.codigo, t.nombre, t.tipo, t.calculo, t.valor, t.moneda, t.base, t.todos, t.imponible, false, t.orden, true, t.nota
    FROM (VALUES
      ('SUELDO', 'Sueldo base', 'asignacion', 'automatico', 0::numeric, 'USD', NULL, true, true, 10, 'Sale de la ficha del empleado, según su periodicidad'),
      ('CESTATICKET', 'Cestaticket', 'asignacion', 'fijo', 0::numeric, 'USD', NULL, false, false, 20, NULL),
      ('BONO_PRODUCTIVIDAD', 'Bono de productividad', 'asignacion', 'manual', 0::numeric, 'USD', NULL, false, true, 30, 'Se escribe en cada corrida'),
      ('HORAS_EXTRA', 'Horas extra', 'asignacion', 'por_unidad', 0::numeric, 'USD', NULL, false, true, 40, 'Valor por hora; las horas se escriben en cada corrida'),
      ('BONO_TRANSPORTE', 'Bono de transporte', 'asignacion', 'fijo', 0::numeric, 'USD', NULL, false, false, 50, NULL),
      ('IVSS', 'Seguro Social (IVSS)', 'deduccion', 'porcentaje', 4::numeric, 'VES', 'sueldo_ves', false, false, 110, 'Porcentaje del trabajador; confirma el valor y el tope con tu contador'),
      ('FAOV', 'Vivienda y Hábitat (FAOV)', 'deduccion', 'porcentaje', 1::numeric, 'VES', 'sueldo_ves', false, false, 120, 'Confirma el porcentaje con tu contador'),
      ('INCES', 'INCES', 'deduccion', 'porcentaje', 0.5::numeric, 'VES', 'sueldo_ves', false, false, 130, 'Confirma el porcentaje y sobre qué se aplica con tu contador'),
      ('ISLR', 'Retención de ISLR', 'deduccion', 'manual', 0::numeric, 'USD', NULL, false, false, 140, 'Solo si aplica; se escribe en cada corrida'),
      ('FALTAS', 'Faltas o permisos sin pago', 'deduccion', 'por_unidad', 0::numeric, 'USD', NULL, false, false, 150, 'Valor por día; los días se escriben en cada corrida'),
      ('PRESTAMO', 'Cuota de préstamo (cuentas por cobrar)', 'deduccion', 'automatico', 0::numeric, 'USD', NULL, true, false, 160, 'Se descuenta sola desde Cuentas por cobrar de empleados'),
      ('CONSUMO', 'Consumo interno', 'deduccion', 'automatico', 0::numeric, 'USD', NULL, true, false, 170, 'Se descuenta sola desde Cuentas por cobrar de empleados'),
      ('ANTICIPO', 'Anticipo de sueldo', 'deduccion', 'automatico', 0::numeric, 'USD', NULL, true, false, 180, 'Se descuenta solo desde Cuentas por cobrar de empleados'),
      ('IVSS_PATRONAL', 'Seguro Social, aporte patronal', 'aporte_patronal', 'porcentaje', 9::numeric, 'VES', 'sueldo_ves', false, false, 210, 'Confirma el porcentaje con tu contador'),
      ('FAOV_PATRONAL', 'FAOV, aporte patronal', 'aporte_patronal', 'porcentaje', 2::numeric, 'VES', 'sueldo_ves', false, false, 220, 'Confirma el porcentaje con tu contador'),
      ('INCES_PATRONAL', 'INCES, aporte patronal', 'aporte_patronal', 'porcentaje', 2::numeric, 'VES', 'sueldo_ves', false, false, 230, 'Confirma el porcentaje con tu contador')
    ) AS t(codigo, nombre, tipo, calculo, valor, moneda, base, todos, imponible, orden, nota)
  ON CONFLICT (user_id, codigo) DO NOTHING;
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
END $function$;

CREATE OR REPLACE FUNCTION public.get_nomina_empleado_conceptos(p_empleado bigint)
 RETURNS jsonb LANGUAGE plpgsql VOLATILE SECURITY DEFINER
AS $function$
DECLARE v_owner uuid := nomina_owner();
BEGIN
  RETURN COALESCE((SELECT jsonb_agg(jsonb_build_object('concepto_id', c.id, 'codigo', c.codigo, 'nombre', c.nombre, 'tipo', c.tipo, 'calculo', c.calculo, 'valor_concepto', c.valor, 'moneda', c.moneda, 'activo_concepto', c.activo,
                                                       'aplica_a_todos', c.aplica_a_todos, 'asignado', COALESCE(x.activo, false), 'valor', x.valor, 'desde', x.desde, 'hasta', x.hasta) ORDER BY c.tipo, c.orden, c.nombre)
                     FROM nomina_conceptos c LEFT JOIN nomina_empleado_conceptos x ON x.concepto_id = c.id AND x.empleado_id = p_empleado
                    WHERE c.user_id = v_owner), '[]'::jsonb);
END $function$;

CREATE OR REPLACE FUNCTION public.set_nomina_empleado_concepto(p_empleado bigint, p_concepto bigint, p_activo boolean, p_valor numeric DEFAULT NULL, p_desde date DEFAULT NULL, p_hasta date DEFAULT NULL)
 RETURNS void LANGUAGE plpgsql VOLATILE SECURITY DEFINER
AS $function$
DECLARE v_owner uuid := nomina_owner();
BEGIN
  IF NOT EXISTS (SELECT 1 FROM nomina_empleados WHERE id = p_empleado AND user_id = v_owner) THEN RAISE EXCEPTION 'Empleado no encontrado'; END IF;
  IF NOT EXISTS (SELECT 1 FROM nomina_conceptos WHERE id = p_concepto AND user_id = v_owner) THEN RAISE EXCEPTION 'Concepto no encontrado'; END IF;
  INSERT INTO nomina_empleado_conceptos (user_id, empleado_id, concepto_id, valor, desde, hasta, activo) VALUES (v_owner, p_empleado, p_concepto, p_valor, p_desde, p_hasta, COALESCE(p_activo, true))
  ON CONFLICT (empleado_id, concepto_id) DO UPDATE SET valor = EXCLUDED.valor, desde = EXCLUDED.desde, hasta = EXCLUDED.hasta, activo = EXCLUDED.activo;
END $function$;

-- ───────── Parámetros ─────────
CREATE OR REPLACE FUNCTION public.get_nomina_parametros()
 RETURNS jsonb LANGUAGE plpgsql VOLATILE SECURITY DEFINER
AS $function$
DECLARE v_owner uuid := nomina_owner();
BEGIN
  INSERT INTO nomina_parametros (user_id, clave, valor, tipo, opciones, grupo, descripcion, orden)
  SELECT v_owner, t.clave, t.valor, t.tipo, t.opciones, t.grupo, t.descripcion, t.orden FROM (VALUES
    ('periodicidad', 'quincenal', 'opcion', ARRAY['semanal', 'quincenal', 'mensual'], 'General', 'Cada cuánto se paga la nómina (cada empleado puede tener la suya)', 10),
    ('dias_mes', '30', 'numero', NULL::text[], 'General', 'Días que se toman por mes para calcular el valor de un día de sueldo', 20),
    ('tope_descuento_prestamos_pct', '30', 'numero', NULL, 'Cuentas por cobrar de empleados', 'Máximo del neto que se puede descontar en cuotas de préstamos, consumos y anticipos (%). 0 = sin tope', 30),
    ('vacaciones_dias_base', '15', 'numero', NULL, 'Vacaciones', 'Días de vacaciones por año de servicio', 100),
    ('vacaciones_dias_extra_por_anio', '1', 'numero', NULL, 'Vacaciones', 'Días adicionales por cada año de antigüedad después del primero', 110),
    ('vacaciones_dias_extra_max', '15', 'numero', NULL, 'Vacaciones', 'Máximo de días adicionales', 120),
    ('bono_vacacional_dias_base', '15', 'numero', NULL, 'Vacaciones', 'Días de sueldo del bono vacacional', 130),
    ('bono_vacacional_dias_extra_por_anio', '1', 'numero', NULL, 'Vacaciones', 'Días adicionales de bono por cada año de antigüedad después del primero', 140),
    ('bono_vacacional_dias_extra_max', '15', 'numero', NULL, 'Vacaciones', 'Máximo de días adicionales de bono', 150),
    ('utilidades_dias', '30', 'numero', NULL, 'Utilidades', 'Días de sueldo que se reparten como utilidades por año (parámetro anual)', 200),
    ('utilidades_dias_max', '120', 'numero', NULL, 'Utilidades', 'Máximo de días de sueldo por utilidades', 210),
    ('utilidades_mes_pago', '12', 'numero', NULL, 'Utilidades', 'Mes en que se pagan las utilidades (1 a 12)', 220),
    ('antiguedad_dias_trimestre', '15', 'numero', NULL, 'Prestaciones sociales', 'Días de sueldo que se acumulan por cada trimestre', 300),
    ('antiguedad_dias_extra_por_anio', '2', 'numero', NULL, 'Prestaciones sociales', 'Días adicionales por cada año de antigüedad después del primero', 310),
    ('antiguedad_dias_extra_max', '30', 'numero', NULL, 'Prestaciones sociales', 'Máximo de días adicionales por año', 320),
    ('prestaciones_interes_anual_pct', '0', 'numero', NULL, 'Prestaciones sociales', 'Interés anual que se abona sobre lo acumulado (%). 0 = no se calcula', 330)
  ) AS t(clave, valor, tipo, opciones, grupo, descripcion, orden)
  ON CONFLICT (user_id, clave) DO NOTHING;
  RETURN COALESCE((SELECT jsonb_agg(to_jsonb(p) - 'user_id' ORDER BY p.orden) FROM nomina_parametros p WHERE p.user_id = v_owner), '[]'::jsonb);
END $function$;

CREATE OR REPLACE FUNCTION public.set_nomina_parametro(p_clave text, p_valor text)
 RETURNS void LANGUAGE plpgsql VOLATILE SECURITY DEFINER
AS $function$
DECLARE v_owner uuid := nomina_owner(); p record;
BEGIN
  SELECT * INTO p FROM nomina_parametros WHERE user_id = v_owner AND clave = p_clave;
  IF NOT FOUND THEN RAISE EXCEPTION 'Parámetro no encontrado'; END IF;
  IF p.tipo = 'numero' AND NULLIF(btrim(p_valor), '') IS NOT NULL AND btrim(p_valor) !~ '^-?[0-9]+([.,][0-9]+)?$' THEN RAISE EXCEPTION 'Escribe un número'; END IF;
  IF p.tipo = 'opcion' AND NOT (p_valor = ANY (p.opciones)) THEN RAISE EXCEPTION 'Opción no válida'; END IF;
  UPDATE nomina_parametros SET valor = replace(btrim(p_valor), ',', '.') WHERE user_id = v_owner AND clave = p_clave;
END $function$;

GRANT EXECUTE ON FUNCTION public.get_nomina_modo(), public.set_nomina_modo(boolean), public.get_nomina_empleados(), public.save_nomina_empleado(jsonb), public.delete_nomina_empleado(bigint),
  public.get_nomina_conceptos(), public.save_nomina_concepto(jsonb), public.delete_nomina_concepto(bigint), public.nomina_sembrar_plantillas(), public.get_nomina_empleado_conceptos(bigint),
  public.set_nomina_empleado_concepto(bigint, bigint, boolean, numeric, date, date), public.get_nomina_parametros(), public.set_nomina_parametro(text, text) TO authenticated;
