-- Nómina: listas configurables de cargos y departamentos (el cargo ya no se escribe a mano en cada empleado).
CREATE TABLE IF NOT EXISTS public.nomina_catalogo (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  user_id uuid NOT NULL,
  tipo text NOT NULL CHECK (tipo IN ('cargo', 'departamento')),
  nombre text NOT NULL,
  activo boolean NOT NULL DEFAULT true,
  orden integer NOT NULL DEFAULT 100,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS nomina_catalogo_uq ON public.nomina_catalogo (user_id, tipo, lower(nombre));
ALTER TABLE public.nomina_catalogo ENABLE ROW LEVEL SECURITY;
CREATE TABLE IF NOT EXISTS nomina_prueba.nomina_catalogo (LIKE public.nomina_catalogo INCLUDING ALL);

-- La primera vez se cargan unos valores comunes (todos editables); un parámetro interno recuerda que ya se hizo.
CREATE OR REPLACE FUNCTION public.get_nomina_catalogo()
 RETURNS jsonb LANGUAGE plpgsql VOLATILE SECURITY DEFINER
AS $function$
DECLARE v_owner uuid := nomina_owner();
BEGIN
  IF NOT EXISTS (SELECT 1 FROM nomina_parametros WHERE user_id = v_owner AND clave = 'catalogo_sembrado') THEN
    INSERT INTO nomina_catalogo (user_id, tipo, nombre, orden)
    SELECT v_owner, t.tipo, t.nombre, t.orden FROM (VALUES
      ('cargo', 'Gerente', 10), ('cargo', 'Administrador', 20), ('cargo', 'Contador', 30), ('cargo', 'Asistente administrativo', 40), ('cargo', 'Almacenista', 50),
      ('cargo', 'Jefe de almacén', 60), ('cargo', 'Despachador', 70), ('cargo', 'Chofer', 80), ('cargo', 'Vendedor interno', 90), ('cargo', 'Servicios generales', 100),
      ('departamento', 'Administración', 10), ('departamento', 'Almacén', 20), ('departamento', 'Despacho y logística', 30), ('departamento', 'Ventas', 40), ('departamento', 'Contabilidad', 50)
    ) AS t(tipo, nombre, orden)
    ON CONFLICT DO NOTHING;
    INSERT INTO nomina_parametros (user_id, clave, valor, tipo, grupo, descripcion, orden) VALUES (v_owner, 'catalogo_sembrado', '1', 'texto', '_interno', 'Marca interna', 9999)
    ON CONFLICT (user_id, clave) DO NOTHING;
  END IF;
  RETURN COALESCE((SELECT jsonb_agg(to_jsonb(c) - 'user_id' ORDER BY c.tipo, c.orden, c.nombre) FROM nomina_catalogo c WHERE c.user_id = v_owner), '[]'::jsonb);
END $function$;

CREATE OR REPLACE FUNCTION public.save_nomina_catalogo_item(p jsonb)
 RETURNS bigint LANGUAGE plpgsql VOLATILE SECURITY DEFINER
AS $function$
DECLARE v_owner uuid := nomina_owner(); v_id bigint := NULLIF(p ->> 'id', '')::bigint; v_tipo text := p ->> 'tipo'; v_nombre text := btrim(COALESCE(p ->> 'nombre', '')); old record;
BEGIN
  IF v_nombre = '' THEN RAISE EXCEPTION 'Escribe el nombre'; END IF;
  IF v_id IS NULL THEN
    IF v_tipo NOT IN ('cargo', 'departamento') THEN RAISE EXCEPTION 'Tipo no válido'; END IF;
    IF EXISTS (SELECT 1 FROM nomina_catalogo WHERE user_id = v_owner AND tipo = v_tipo AND lower(nombre) = lower(v_nombre)) THEN RAISE EXCEPTION 'Ya existe «%» en la lista', v_nombre; END IF;
    INSERT INTO nomina_catalogo (user_id, tipo, nombre, activo, orden) VALUES (v_owner, v_tipo, v_nombre, COALESCE((p ->> 'activo')::boolean, true), COALESCE(NULLIF(p ->> 'orden', '')::int, 100)) RETURNING id INTO v_id;
  ELSE
    SELECT * INTO old FROM nomina_catalogo WHERE id = v_id AND user_id = v_owner;
    IF NOT FOUND THEN RAISE EXCEPTION 'Elemento no encontrado'; END IF;
    IF EXISTS (SELECT 1 FROM nomina_catalogo WHERE user_id = v_owner AND tipo = old.tipo AND lower(nombre) = lower(v_nombre) AND id <> v_id) THEN RAISE EXCEPTION 'Ya existe «%» en la lista', v_nombre; END IF;
    UPDATE nomina_catalogo SET nombre = v_nombre, activo = COALESCE((p ->> 'activo')::boolean, activo), orden = COALESCE(NULLIF(p ->> 'orden', '')::int, orden) WHERE id = v_id;
    -- si se cambia el nombre, los empleados que lo tenían lo siguen teniendo
    IF old.nombre <> v_nombre THEN
      IF old.tipo = 'cargo' THEN UPDATE nomina_empleados SET cargo = v_nombre WHERE user_id = v_owner AND cargo = old.nombre;
      ELSE UPDATE nomina_empleados SET departamento = v_nombre WHERE user_id = v_owner AND departamento = old.nombre; END IF;
    END IF;
  END IF;
  RETURN v_id;
END $function$;

CREATE OR REPLACE FUNCTION public.delete_nomina_catalogo_item(p_id bigint)
 RETURNS void LANGUAGE plpgsql VOLATILE SECURITY DEFINER
AS $function$
DECLARE v_owner uuid := nomina_owner();
BEGIN
  DELETE FROM nomina_catalogo WHERE id = p_id AND user_id = v_owner;
  IF NOT FOUND THEN RAISE EXCEPTION 'Elemento no encontrado'; END IF;
END $function$;

GRANT EXECUTE ON FUNCTION public.get_nomina_catalogo(), public.save_nomina_catalogo_item(jsonb), public.delete_nomina_catalogo_item(bigint) TO authenticated;

-- los parámetros internos no se muestran
CREATE OR REPLACE FUNCTION public.get_nomina_parametros()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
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
  RETURN COALESCE((SELECT jsonb_agg(to_jsonb(p) - 'user_id' ORDER BY p.orden) FROM nomina_parametros p WHERE p.user_id = v_owner AND p.grupo <> '_interno'), '[]'::jsonb);
END $function$;
