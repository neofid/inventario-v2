-- Rendimiento de RLS (pendiente desde el 2026-11-20): auth.uid() suelto en una politica se vuelve a evaluar
-- en CADA fila; envuelto como (select auth.uid()) Postgres lo calcula una sola vez por consulta. Ya se habia
-- arreglado en stock_movements, products, clients y suppliers -- este script completa el resto del proyecto:
-- 1) las dos funciones STABLE (can_access_owner, can_see_test_seller) que casi todas las politicas usan, y
-- 2) las 59 politicas restantes que todavia tienen auth.uid() suelto, encontradas y corregidas automaticamente
--    (sin tener que transcribir cada una a mano).
BEGIN;

CREATE OR REPLACE FUNCTION public.can_access_owner(owner uuid, mods text[])
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT (select auth.uid()) = owner
   OR EXISTS (SELECT 1 FROM viewer_accounts v WHERE v.viewer_id = (select auth.uid()) AND v.target_user_id = owner AND v.full_access AND v.active)
   OR EXISTS (SELECT 1 FROM role_accounts r
              LEFT JOIN role_templates t ON t.target_user_id = r.target_user_id AND t.role = r.role
              WHERE r.account_id = (select auth.uid()) AND r.target_user_id = owner AND r.active
                AND COALESCE(r.modules, t.modules) && mods)
$function$;

CREATE OR REPLACE FUNCTION public.can_see_test_seller(p_owner uuid, p_seller bigint)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT (select auth.uid()) = p_owner
      OR EXISTS (SELECT 1 FROM role_ctx ra WHERE ra.account_id = (select auth.uid()) AND ra.active AND ra.target_user_id = p_owner AND (ra.role = 'admin' OR ra.seller_id = p_seller));
$function$;

-- recorre todas las politicas de este proyecto y, en la que todavia tenga auth.uid() suelto (no envuelto en
-- un select), reescribe esa clausula -- qual (USING) y/o with_check (WITH CHECK), cada una por separado, sin
-- tocar la otra si ya estaba bien o si esa politica no la tiene.
DO $$
DECLARE
  r RECORD;
  stmt text;
BEGIN
  FOR r IN
    SELECT tablename, policyname, qual, with_check
    FROM pg_policies
    WHERE schemaname = 'public'
  LOOP
    stmt := format('ALTER POLICY %I ON public.%I', r.policyname, r.tablename);
    IF r.qual IS NOT NULL AND r.qual LIKE '%auth.uid()%' AND r.qual NOT LIKE '%SELECT auth.uid()%' THEN
      stmt := stmt || format(' USING (%s)', replace(r.qual, 'auth.uid()', '(select auth.uid())'));
    END IF;
    IF r.with_check IS NOT NULL AND r.with_check LIKE '%auth.uid()%' AND r.with_check NOT LIKE '%SELECT auth.uid()%' THEN
      stmt := stmt || format(' WITH CHECK (%s)', replace(r.with_check, 'auth.uid()', '(select auth.uid())'));
    END IF;
    IF stmt <> format('ALTER POLICY %I ON public.%I', r.policyname, r.tablename) THEN
      EXECUTE stmt;
    END IF;
  END LOOP;
END $$;

COMMIT;
