-- "Por deterioro" también se puede elegir en "Facturar con" (como Mayor 1/Mayor 2/Gran mayor/PDV), para cuando
-- se factura de una vez un lote grande de productos dañados: todos los artículos de esa venta pasan a este
-- precio. Sigue existiendo, además, la opción de elegirlo solo en una línea del carrito (para cuando nada más
-- unos pocos productos de la venta están dañados).

-- RETURNS TABLE cambia (se agrega la columna deterioro): hay que eliminar la función para poder recrearla.
DROP FUNCTION IF EXISTS public.get_product_tier_prices();
CREATE OR REPLACE FUNCTION public.get_product_tier_prices()
 RETURNS TABLE(id bigint, mayor2 double precision, gran_mayor double precision, pdv double precision, deterioro double precision)
 LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $f$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role <> 'admin' THEN RETURN; END IF;
  RETURN QUERY
  SELECT p.id, p.price_mayor2::double precision, p.price_gran_mayor::double precision, p.price_pdv::double precision, p.price_deterioro::double precision
  FROM products p WHERE p.user_id = ctx.target_user_id AND p.active = true;
END; $f$;
GRANT EXECUTE ON FUNCTION public.get_product_tier_prices() TO authenticated;

CREATE OR REPLACE FUNCTION public.set_default_price_list(p_list text) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $f$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role <> 'admin' THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF p_list NOT IN ('mayor1','mayor2','gran','pdv','deterioro') THEN RAISE EXCEPTION 'Lista no válida'; END IF;
  INSERT INTO cambio_settings (target_user_id) VALUES (ctx.target_user_id) ON CONFLICT (target_user_id) DO NOTHING;
  UPDATE cambio_settings SET default_price_list = p_list WHERE target_user_id = ctx.target_user_id;
END $f$;
