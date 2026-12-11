-- La lista de aliados (Neto a pagar) no tomaba en cuenta el borrador guardado (autoguardado) antes de
-- liquidar: siempre calculaba con el plan por defecto (1 cuota). Ahora usa lo último guardado por mes/aliado.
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
  RETURN jsonb_build_object('periodo', v_ini, 'sin_reglas', false, 'regla', jsonb_build_object('porcentaje', g.porcentaje, 'dias_sin_comision', g.dias_sin_comision, 'dias_cargo', g.dias_cargo, 'cargos_facturas_desde', g.cargos_facturas_desde, 'vigente_desde', g.vigente_desde), 'aliados', out);
END $function$;
