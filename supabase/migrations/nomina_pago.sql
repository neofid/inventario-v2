-- Nómina: pago de la nómina (sueldos en Bs a tasa Binance, el resto en dólares o pesos), archivo del banco y recibos.
-- Cada pago queda guardado (con las tasas y el reparto usados) para poder reimprimir los recibos y volver a generar el archivo.

CREATE TABLE IF NOT EXISTS public.nomina_corridas (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  user_id uuid NOT NULL,
  periodo text NOT NULL,
  fecha_pago date NOT NULL DEFAULT current_date,
  periodicidad text,
  tasa_ves numeric NOT NULL,
  tasa_ves_fuente text,
  tasa_cop numeric NOT NULL,
  bs_pct numeric NOT NULL DEFAULT 60,
  banco_cuenta_id integer,
  banco_label text,
  total_neto_usd numeric NOT NULL DEFAULT 0,
  total_bs numeric NOT NULL DEFAULT 0,
  total_usd numeric NOT NULL DEFAULT 0,
  total_cop numeric NOT NULL DEFAULT 0,
  detalle jsonb NOT NULL DEFAULT '[]'::jsonb,
  nota text,
  created_by text,
  created_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE public.nomina_corridas ENABLE ROW LEVEL SECURITY;
CREATE TABLE IF NOT EXISTS nomina_prueba.nomina_corridas (LIKE public.nomina_corridas INCLUDING ALL);

-- Tasas para elegir al pagar: la del día que tiene configurada la empresa, la de Binance en este momento y la de pesos.
CREATE OR REPLACE FUNCTION public.get_nomina_tasas()
 RETURNS jsonb LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path TO 'public', 'extensions'
AS $function$
DECLARE ctx record; v_owner uuid; r record; b record; v_cop numeric;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR NOT (ctx.role = 'admin' OR can_access_owner(ctx.target_user_id, ARRAY['nomina']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;
  v_owner := ctx.target_user_id;
  SELECT * INTO r FROM cobranza_rates_for(v_owner);
  SELECT * INTO b FROM binance_rates ORDER BY fetched_at DESC LIMIT 1;
  IF b IS NULL OR b.fetched_at < now() - interval '5 minutes' THEN
    BEGIN PERFORM refresh_binance_rate(); EXCEPTION WHEN OTHERS THEN NULL; END;
    SELECT * INTO b FROM binance_rates ORDER BY fetched_at DESC LIMIT 1;
  END IF;
  SELECT us.cop_rate INTO v_cop FROM user_settings us WHERE us.user_id = v_owner;
  RETURN jsonb_build_object('ves_dia', r.ves_rate, 'ves_dia_fuente', r.ves_source, 'ves_dia_at', r.ves_fetched_at,
                            'binance', b.rate, 'binance_at', b.fetched_at, 'cop', COALESCE(r.cop_rate, v_cop));
END $function$;
GRANT EXECUTE ON FUNCTION public.get_nomina_tasas() TO authenticated;

CREATE OR REPLACE FUNCTION public.save_nomina_corrida(p jsonb)
 RETURNS bigint LANGUAGE plpgsql VOLATILE SECURITY DEFINER
AS $function$
DECLARE v_owner uuid := nomina_owner(); v_id bigint; v_det jsonb := COALESCE(p -> 'detalle', '[]'::jsonb);
BEGIN
  IF btrim(COALESCE(p ->> 'periodo', '')) = '' THEN RAISE EXCEPTION 'Indica el periodo que se paga'; END IF;
  IF jsonb_typeof(v_det) <> 'array' OR jsonb_array_length(v_det) = 0 THEN RAISE EXCEPTION 'No hay empleados en este pago'; END IF;
  IF COALESCE((p ->> 'tasa_ves')::numeric, 0) <= 0 OR COALESCE((p ->> 'tasa_cop')::numeric, 0) <= 0 THEN RAISE EXCEPTION 'Las tasas deben ser mayores que cero'; END IF;
  INSERT INTO nomina_corridas (user_id, periodo, fecha_pago, periodicidad, tasa_ves, tasa_ves_fuente, tasa_cop, bs_pct, banco_cuenta_id, banco_label,
                               total_neto_usd, total_bs, total_usd, total_cop, detalle, nota, created_by)
  VALUES (v_owner, btrim(p ->> 'periodo'), COALESCE(NULLIF(p ->> 'fecha_pago', '')::date, current_date), NULLIF(p ->> 'periodicidad', ''),
          (p ->> 'tasa_ves')::numeric, NULLIF(p ->> 'tasa_ves_fuente', ''), (p ->> 'tasa_cop')::numeric, COALESCE((p ->> 'bs_pct')::numeric, 60),
          NULLIF(p ->> 'banco_cuenta_id', '')::integer, NULLIF(p ->> 'banco_label', ''),
          COALESCE((p ->> 'total_neto_usd')::numeric, 0), COALESCE((p ->> 'total_bs')::numeric, 0), COALESCE((p ->> 'total_usd')::numeric, 0), COALESCE((p ->> 'total_cop')::numeric, 0),
          v_det, NULLIF(btrim(COALESCE(p ->> 'nota', '')), ''), actor_name())
  RETURNING id INTO v_id;
  RETURN v_id;
END $function$;
GRANT EXECUTE ON FUNCTION public.save_nomina_corrida(jsonb) TO authenticated;

CREATE OR REPLACE FUNCTION public.get_nomina_corridas()
 RETURNS jsonb LANGUAGE plpgsql VOLATILE SECURITY DEFINER
AS $function$
DECLARE v_owner uuid := nomina_owner();
BEGIN
  RETURN COALESCE((SELECT jsonb_agg(to_jsonb(c) - 'user_id' - 'detalle' || jsonb_build_object('n_empleados', jsonb_array_length(c.detalle)) ORDER BY c.created_at DESC)
                     FROM nomina_corridas c WHERE c.user_id = v_owner), '[]'::jsonb);
END $function$;
GRANT EXECUTE ON FUNCTION public.get_nomina_corridas() TO authenticated;

CREATE OR REPLACE FUNCTION public.get_nomina_corrida(p_id bigint)
 RETURNS jsonb LANGUAGE plpgsql VOLATILE SECURITY DEFINER
AS $function$
DECLARE v_owner uuid := nomina_owner(); r jsonb;
BEGIN
  SELECT to_jsonb(c) - 'user_id' INTO r FROM nomina_corridas c WHERE c.id = p_id AND c.user_id = v_owner;
  IF r IS NULL THEN RAISE EXCEPTION 'Pago no encontrado'; END IF;
  RETURN r;
END $function$;
GRANT EXECUTE ON FUNCTION public.get_nomina_corrida(bigint) TO authenticated;
