CREATE OR REPLACE FUNCTION public.get_cobranza_sig() RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $f$
DECLARE ctx record; manage boolean; v text;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.seller_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RETURN ''; END IF;
  manage := ctx.role <> 'vendedor' AND (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['cxc']::text[]));
  IF NOT manage AND ctx.role <> 'vendedor' THEN RETURN ''; END IF;
  SELECT COALESCE(md5(string_agg(p.id::text || ':' || p.status || ':' || COALESCE(p.reviewed_at::text, ''), '|' ORDER BY p.id)), '') INTO v
    FROM cobranza_pagos p JOIN cobranzas b ON b.id = p.cobranza_id
   WHERE p.user_id = ctx.target_user_id AND (manage OR b.seller_id = ctx.seller_id);
  RETURN COALESCE(v, '');
END $f$;
GRANT EXECUTE ON FUNCTION public.get_cobranza_sig() TO authenticated
