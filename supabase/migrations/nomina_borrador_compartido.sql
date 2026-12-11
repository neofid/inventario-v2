-- Borrador de nómina COMPARTIDO por período (no por dispositivo): si dos personas abren la misma quincena en
-- pantallas distintas, ambas ven y siguen sobre lo mismo (lo último que se escribió, de cualquiera de las dos),
-- en vez de que cada una tenga su propio borrador local y una le "borre" a la otra lo que puso al guardar.
CREATE TABLE IF NOT EXISTS public.nomina_borradores (
  owner_id uuid NOT NULL,
  periodo text NOT NULL,
  periodicidad text NOT NULL DEFAULT 'quincenal',
  payload jsonb NOT NULL,
  updated_by text,
  updated_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (owner_id, periodo, periodicidad)
);
ALTER TABLE public.nomina_borradores ENABLE ROW LEVEL SECURITY;
CREATE TABLE IF NOT EXISTS nomina_prueba.nomina_borradores (LIKE public.nomina_borradores INCLUDING ALL);

CREATE OR REPLACE FUNCTION public.save_nomina_borrador(p_periodo text, p_periodicidad text, p_payload jsonb)
 RETURNS void LANGUAGE plpgsql VOLATILE SECURITY DEFINER
AS $function$
DECLARE v_owner uuid := nomina_owner();
BEGIN
  IF btrim(COALESCE(p_periodo, '')) = '' THEN RETURN; END IF;
  INSERT INTO nomina_borradores (owner_id, periodo, periodicidad, payload, updated_by, updated_at)
  VALUES (v_owner, btrim(p_periodo), COALESCE(NULLIF(p_periodicidad, ''), 'quincenal'), p_payload, actor_name(), now())
  ON CONFLICT (owner_id, periodo, periodicidad) DO UPDATE SET payload = excluded.payload, updated_by = excluded.updated_by, updated_at = excluded.updated_at;
END $function$;
GRANT EXECUTE ON FUNCTION public.save_nomina_borrador(text, text, jsonb) TO authenticated;

CREATE OR REPLACE FUNCTION public.get_nomina_borrador(p_periodo text, p_periodicidad text)
 RETURNS jsonb LANGUAGE plpgsql VOLATILE SECURITY DEFINER
AS $function$
DECLARE v_owner uuid := nomina_owner(); r record;
BEGIN
  SELECT * INTO r FROM nomina_borradores WHERE owner_id = v_owner AND periodo = btrim(p_periodo) AND periodicidad = COALESCE(NULLIF(p_periodicidad, ''), 'quincenal');
  IF NOT FOUND THEN RETURN NULL; END IF;
  RETURN r.payload || jsonb_build_object('_updated_by', r.updated_by, '_updated_at', r.updated_at);
END $function$;
GRANT EXECUTE ON FUNCTION public.get_nomina_borrador(text, text) TO authenticated;

CREATE OR REPLACE FUNCTION public.clear_nomina_borrador(p_periodo text, p_periodicidad text)
 RETURNS void LANGUAGE plpgsql VOLATILE SECURITY DEFINER
AS $function$
DECLARE v_owner uuid := nomina_owner();
BEGIN
  DELETE FROM nomina_borradores WHERE owner_id = v_owner AND periodo = btrim(p_periodo) AND periodicidad = COALESCE(NULLIF(p_periodicidad, ''), 'quincenal');
END $function$;
GRANT EXECUTE ON FUNCTION public.clear_nomina_borrador(text, text) TO authenticated;
