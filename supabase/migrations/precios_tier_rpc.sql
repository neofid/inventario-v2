CREATE OR REPLACE FUNCTION public.get_product_tier_prices()
 RETURNS TABLE(id bigint, mayor2 double precision, gran_mayor double precision, pdv double precision)
 LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $f$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role <> 'admin' THEN RETURN; END IF;
  RETURN QUERY
  SELECT p.id, p.price_mayor2::double precision, p.price_gran_mayor::double precision, p.price_pdv::double precision
  FROM products p WHERE p.user_id = ctx.target_user_id AND p.active = true;
END; $f$;
GRANT EXECUTE ON FUNCTION public.get_product_tier_prices() TO authenticated;
