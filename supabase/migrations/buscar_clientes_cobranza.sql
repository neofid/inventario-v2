-- Búsqueda de clientes en el servidor para el pago adelantado: trae solo los que coinciden (máximo 30) en vez de toda la lista.
-- Cada palabra escrita debe estar en el nombre (sin importar mayúsculas ni acentos) o el texto debe estar en el RIF (con o sin letra, puntos y guiones).
CREATE OR REPLACE FUNCTION public.search_clients_cobranza(p_q text, p_limit integer DEFAULT 30)
 RETURNS TABLE(id bigint, name text, rif text)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; q text; w text; qd text; ws text[];
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR NOT (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['cxc']::text[])) THEN RETURN; END IF;
  q := btrim(translate(lower(COALESCE(p_q, '')), 'áàäâéèëêíìïîóòöôúùüûñ', 'aaaaeeeeiiiioooouuuun'));
  IF char_length(q) < 2 THEN RETURN; END IF;
  ws := string_to_array(regexp_replace(q, '\s+', ' ', 'g'), ' ');
  qd := regexp_replace(q, '[^a-z0-9]', '', 'g');
  RETURN QUERY
  SELECT c.id, c.name::text, c.rif::text
    FROM clients c
   WHERE c.user_id = ctx.target_user_id AND c.active
     AND ( (SELECT bool_and(translate(lower(c.name), 'áàäâéèëêíìïîóòöôúùüûñ', 'aaaaeeeeiiiioooouuuun') LIKE '%' || x || '%') FROM unnest(ws) x WHERE x <> '')
           OR (char_length(qd) >= 3 AND regexp_replace(lower(COALESCE(c.rif, '')), '[^a-z0-9]', '', 'g') LIKE '%' || qd || '%') )
   ORDER BY c.name, c.id
   LIMIT LEAST(GREATEST(COALESCE(p_limit, 30), 1), 50);
END $function$;
GRANT EXECUTE ON FUNCTION public.search_clients_cobranza(text, integer) TO authenticated;
