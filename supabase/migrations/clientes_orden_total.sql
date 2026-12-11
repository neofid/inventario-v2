-- La lista de clientes se pide por páginas de 1.000 (el servidor no entrega más por consulta): el orden debe ser total (sin empates)
-- para que ninguna fila se repita ni se salte entre páginas. Se añade c.id al final del ORDER BY.
CREATE OR REPLACE FUNCTION public.get_role_clients()
 RETURNS TABLE(id bigint, name text, rif text, phone text, address text, credit_limit numeric, contact_name text, email text, lat double precision, lng double precision, seller_id bigint, seller_name text, status text, photo_url text, pending_changes jsonb, zone_id bigint, zone_name text, created_at timestamp with time zone, active boolean, credit_days integer, delivery_address text, rif_doc_url text, commercial_ref text, requested_credit_limit numeric, phone2 text)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.seller_id INTO ctx
  FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('vendedor', 'oficina', 'admin') THEN RETURN; END IF;
  RETURN QUERY
  SELECT c.id, c.name, c.rif, c.phone, c.address, c.credit_limit,
         c.contact_name, c.email, c.lat, c.lng, c.seller_id, s.name, c.status, c.photo_url, c.pending_changes,
         c.zone_id, z.name, c.created_at, c.active, c.credit_days, c.delivery_address, c.rif_doc_url, c.commercial_ref, c.requested_credit_limit, c.phone2
  FROM clients c LEFT JOIN sellers s ON s.id = c.seller_id LEFT JOIN zones z ON z.id = c.zone_id
  WHERE c.user_id = ctx.target_user_id
    AND (c.active OR ctx.role <> 'vendedor')
    AND (ctx.role <> 'vendedor' OR c.seller_id = ctx.seller_id)
  ORDER BY (c.status = 'pendiente') DESC, (c.pending_changes IS NOT NULL) DESC, c.name, c.id;
END; $function$;
