-- Acciones hechas sin señal que se envían al volver la conexión: cada una lleva un identificador propio (ref)
-- y el servidor la ejecuta una sola vez aunque la app la reintente (si se cortó la respuesta, p. ej.).
CREATE TABLE IF NOT EXISTS public.offline_refs (
  ref text PRIMARY KEY,
  user_id uuid NOT NULL,
  kind text NOT NULL,
  result bigint,
  created_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE public.offline_refs ENABLE ROW LEVEL SECURITY;

-- Cobranza con identificador: registra una sola vez.
CREATE OR REPLACE FUNCTION public.register_cobranza_idem(p_ref text, p_immediate boolean, p_cuenta_ids bigint[], p_pagos jsonb, p_note text DEFAULT NULL, p_client_id bigint DEFAULT NULL)
 RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE v_prev bigint; v_new bigint;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
  PERFORM pg_advisory_xact_lock(hashtext('offline:' || p_ref));
  SELECT result INTO v_prev FROM offline_refs WHERE ref = p_ref AND user_id = auth.uid();
  IF FOUND THEN RETURN v_prev; END IF;
  IF p_immediate THEN v_new := register_cobranza_office(p_cuenta_ids, p_pagos, p_note, p_client_id);
  ELSE v_new := register_cobranza_multi(p_cuenta_ids, p_pagos, p_note, p_client_id); END IF;
  INSERT INTO offline_refs (ref, user_id, kind, result) VALUES (p_ref, auth.uid(), 'cobro', v_new);
  RETURN v_new;
END $function$;
REVOKE ALL ON FUNCTION public.register_cobranza_idem(text, boolean, bigint[], jsonb, text, bigint) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.register_cobranza_idem(text, boolean, bigint[], jsonb, text, bigint) TO authenticated;

-- Cliente nuevo con identificador: se crea una sola vez.
CREATE OR REPLACE FUNCTION public.create_role_client_idem(p_ref text, p jsonb)
 RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE v_prev bigint; v_new bigint;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
  PERFORM pg_advisory_xact_lock(hashtext('offline:' || p_ref));
  SELECT result INTO v_prev FROM offline_refs WHERE ref = p_ref AND user_id = auth.uid();
  IF FOUND THEN RETURN v_prev; END IF;
  v_new := create_role_client(
    p_name => p->>'name', p_rif => p->>'rif', p_phone => p->>'phone', p_address => p->>'address',
    p_lat => (p->>'lat')::double precision, p_lng => (p->>'lng')::double precision, p_contact => p->>'contact',
    p_seller_id => (p->>'seller_id')::bigint, p_photo_url => p->>'photo_url', p_zone_id => (p->>'zone_id')::bigint,
    p_delivery_address => p->>'delivery_address', p_email => p->>'email', p_rif_doc_url => p->>'rif_doc_url',
    p_commercial_ref => p->>'commercial_ref', p_credit_limit => (p->>'credit_limit')::numeric, p_phone2 => p->>'phone2');
  INSERT INTO offline_refs (ref, user_id, kind, result) VALUES (p_ref, auth.uid(), 'cliente', v_new);
  RETURN v_new;
END $function$;
REVOKE ALL ON FUNCTION public.create_role_client_idem(text, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_role_client_idem(text, jsonb) TO authenticated;
