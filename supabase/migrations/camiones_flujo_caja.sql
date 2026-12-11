-- La lista de camiones del formulario de gastos de flota (Flujo de Caja) también debe llegar a los usuarios con acceso delegado a caja (p. ej. Cobranza).
CREATE OR REPLACE FUNCTION public.get_fleet_trucks()
 RETURNS TABLE(id bigint, name text)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare ctx record;
begin
  select ra.role, ra.target_user_id into ctx from role_ctx ra where ra.account_id = auth.uid() and ra.active;
  if ctx is null or not (ctx.role in ('admin', 'oficina', 'almacen') or can_access_owner(ctx.target_user_id, array['cajachica']::text[])) then return; end if;
  return query select t.id::bigint, t.name::text from trucks t where t.user_id = ctx.target_user_id and t.active order by t.name;
end $function$;
