-- Vendedores de uso interno para pruebas: solo los ve el dueño, los administradores (y su propia cuenta de vendedor); Oficina y demás roles no.
ALTER TABLE public.sellers ADD COLUMN IF NOT EXISTS test_only boolean NOT NULL DEFAULT false;
UPDATE public.sellers SET test_only = true WHERE id = 26 AND name = 'VENDEDOR DE PRUEBA';

CREATE OR REPLACE FUNCTION public.can_see_test_seller(p_owner uuid, p_seller bigint)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
  SELECT auth.uid() = p_owner
      OR EXISTS (SELECT 1 FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active AND ra.target_user_id = p_owner AND (ra.role = 'admin' OR ra.seller_id = p_seller));
$function$;
GRANT EXECUTE ON FUNCTION public.can_see_test_seller(uuid, bigint) TO authenticated;

DROP POLICY IF EXISTS sellers_hide_test ON public.sellers;
CREATE POLICY sellers_hide_test ON public.sellers AS RESTRICTIVE FOR SELECT TO authenticated USING (NOT test_only OR can_see_test_seller(user_id, id));

CREATE OR REPLACE FUNCTION public.get_role_sellers()
 RETURNS TABLE(id bigint, name text)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx
  FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('vendedor', 'oficina', 'admin') THEN RETURN; END IF;
  RETURN QUERY SELECT s.id, s.name FROM sellers s
  WHERE s.user_id = ctx.target_user_id AND s.active AND (NOT s.test_only OR can_see_test_seller(s.user_id, s.id)) ORDER BY s.name;
END; $function$;
CREATE OR REPLACE FUNCTION public.get_public_sellers(p_user uuid)
 RETURNS TABLE(id bigint, name text)
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select s.id, s.name
  from sellers s
  where s.user_id = p_user and s.active = true and not s.test_only
  order by s.name;
$function$;
CREATE OR REPLACE FUNCTION public.get_email_lookups()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
       DECLARE ctx record;
       BEGIN
         SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
         IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
         IF NOT (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['correos']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;
         RETURN jsonb_build_object(
           'categories', COALESCE((SELECT jsonb_agg(DISTINCT category ORDER BY category) FROM products WHERE user_id = ctx.target_user_id AND COALESCE(category, '') <> ''), '[]'::jsonb),
           'marcas', COALESCE((SELECT jsonb_agg(DISTINCT marca ORDER BY marca) FROM products WHERE user_id = ctx.target_user_id AND COALESCE(marca, '') <> ''), '[]'::jsonb),
           'zones', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', z.id, 'name', z.name) ORDER BY z.name) FROM zones z WHERE z.user_id = ctx.target_user_id), '[]'::jsonb),
           'sellers', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name) ORDER BY s.name) FROM sellers s WHERE s.user_id = ctx.target_user_id AND COALESCE(s.active, true) AND (NOT s.test_only OR can_see_test_seller(s.user_id, s.id))), '[]'::jsonb),
           'products', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', p.id, 'name', p.name, 'sku', p.sku) ORDER BY p.name) FROM (SELECT * FROM products WHERE user_id = ctx.target_user_id AND COALESCE(active, true) ORDER BY name LIMIT 400) p), '[]'::jsonb),
           'clients', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', cl.id, 'name', cl.name, 'email', cl.email, 'optout', cl.email_optout) ORDER BY cl.name) FROM clients cl WHERE cl.user_id = ctx.target_user_id AND COALESCE(cl.active, true)), '[]'::jsonb),
           'owner_id', ctx.target_user_id);
       END; $function$;
