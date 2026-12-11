-- Los administradores registran devoluciones sin pedir código (el código es para vendedores, almacén y oficina).
-- Solo cambia el criterio 'devolucion'; el resto de las autorizaciones queda igual.
CREATE OR REPLACE FUNCTION public._otp_needs_code(p_criterion text)
 RETURNS boolean
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; v_req boolean;
BEGIN
  SELECT ra.target_user_id, ra.role INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RETURN false; END IF;
  IF p_criterion = 'devolucion' AND ctx.role = 'admin' THEN RETURN false; END IF;
  v_req := CASE p_criterion WHEN 'void' THEN void_code_required(ctx.target_user_id) WHEN 'pedido_credito' THEN pedido_code_required(ctx.target_user_id)
                            WHEN 'devolucion' THEN devolucion_code_required(ctx.target_user_id) WHEN 'precio' THEN precio_code_required(ctx.target_user_id) WHEN 'ajuste' THEN ajuste_code_required(ctx.target_user_id) ELSE cambio_code_required(ctx.target_user_id) END;
  IF NOT v_req THEN RETURN false; END IF;
  IF p_criterion = 'cambio' THEN
    RETURN EXISTS (SELECT 1 FROM cambio_approvers a WHERE a.target_user_id = ctx.target_user_id AND a.account_id <> auth.uid());
  END IF;
  RETURN EXISTS (SELECT 1 FROM otp_approvers a WHERE a.target_user_id = ctx.target_user_id AND a.criterion = p_criterion AND a.account_id <> auth.uid());
END $function$;

-- la lista de a quién pedirle el código queda vacía para un administrador
CREATE OR REPLACE FUNCTION public.get_devolucion_approvers()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('admin', 'oficina', 'almacen', 'vendedor') THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF ctx.role = 'admin' THEN RETURN '[]'::jsonb; END IF;
  RETURN COALESCE((SELECT jsonb_agg(jsonb_build_object('account_id', a.account_id,
           'name', COALESCE((SELECT r.display_name FROM role_ctx r WHERE r.account_id = a.account_id AND r.target_user_id = ctx.target_user_id LIMIT 1), 'Usuario')) ORDER BY a.created_at)
           FROM otp_approvers a WHERE devolucion_code_required(ctx.target_user_id) AND a.target_user_id = ctx.target_user_id AND a.criterion = 'devolucion' AND a.account_id <> auth.uid()), '[]'::jsonb);
END $function$;
