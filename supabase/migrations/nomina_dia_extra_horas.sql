-- Nómina: parámetro «Día extra por horas» = sueldo mensual ÷ días por mes ÷ horas de jornada, × horas trabajadas ese día. Se paga en dólares.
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
    ('hora_extra_usd', '0', 'numero', NULL::text[], 'Horas extras', 'Monto que se paga por cada hora extra trabajada, en dólares (en el Pago se escriben las horas de cada empleado y se desglosa a las tasas del pago)', 40),
    ('dia_extra_horas_jornada', '8', 'numero', NULL::text[], 'Día extra por horas', 'Horas de una jornada normal. El valor de la hora de un día extra es el sueldo mensual entre los días por mes (Parámetros > General) y entre estas horas; se paga por las horas que se escriban en el Pago.', 46),
    ('feriado_base_pct', '60', 'numero', NULL::text[], 'Feriados', 'Porcentaje del sueldo mensual que se toma como base para el valor de un día en feriados trabajados y en descuentos por días no trabajados (valor del día = sueldo mensual × este % ÷ días por mes)', 44),
    ('feriado_pago', 'doble', 'opcion', ARRAY['doble', 'simple'], 'Feriados', 'Cómo se paga cada día feriado trabajado, además del sueldo: doble = 2 veces el valor del día; simple = 1 vez', 45),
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
END $function$
;
