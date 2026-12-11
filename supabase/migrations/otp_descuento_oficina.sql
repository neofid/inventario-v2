-- Oficina puede aplicar un descuento a un pedido, pero debe quedar aprobado por Administración o
-- Cobranza con código OTP (igual que las demás autorizaciones: Traspasos, Anulaciones, Pedido con
-- restricción de crédito, Devoluciones, Cambiar lista de precios) antes de que surta efecto. Un
-- administrador lo aplica directo. Solo se pide código si el descuento es nuevo o cambió de monto
-- (no se vuelve a pedir si se guarda el pedido sin tocar un descuento ya aprobado).

ALTER TABLE cambio_settings ADD COLUMN IF NOT EXISTS require_code_descuento boolean NOT NULL DEFAULT true;
ALTER TABLE otp_approvers DROP CONSTRAINT IF EXISTS otp_approvers_criterion_check;
ALTER TABLE otp_approvers ADD CONSTRAINT otp_approvers_criterion_check CHECK (criterion IN ('void','pedido_credito','devolucion','precio','descuento'));

CREATE OR REPLACE FUNCTION public.descuento_code_required(p_owner uuid) RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public' AS $f$
  SELECT COALESCE((SELECT require_code_descuento FROM cambio_settings WHERE target_user_id = p_owner), true) $f$;

CREATE OR REPLACE FUNCTION public._otp_needs_code(p_criterion text)
 RETURNS boolean
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; v_req boolean;
BEGIN
  SELECT ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RETURN false; END IF;
  v_req := CASE p_criterion WHEN 'void' THEN void_code_required(ctx.target_user_id) WHEN 'pedido_credito' THEN pedido_code_required(ctx.target_user_id)
                            WHEN 'devolucion' THEN devolucion_code_required(ctx.target_user_id) WHEN 'precio' THEN precio_code_required(ctx.target_user_id)
                            WHEN 'descuento' THEN descuento_code_required(ctx.target_user_id) ELSE cambio_code_required(ctx.target_user_id) END;
  IF NOT v_req THEN RETURN false; END IF;
  IF p_criterion = 'cambio' THEN
    RETURN EXISTS (SELECT 1 FROM cambio_approvers a WHERE a.target_user_id = ctx.target_user_id AND a.account_id <> auth.uid());
  END IF;
  RETURN EXISTS (SELECT 1 FROM otp_approvers a WHERE a.target_user_id = ctx.target_user_id AND a.criterion = p_criterion AND a.account_id <> auth.uid());
END $function$
;

CREATE OR REPLACE FUNCTION public.get_descuento_approvers()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('oficina', 'admin') THEN RAISE EXCEPTION 'No autorizado'; END IF;
  RETURN COALESCE((SELECT jsonb_agg(jsonb_build_object('account_id', a.account_id,
           'name', COALESCE((SELECT r.display_name FROM role_ctx r WHERE r.account_id = a.account_id AND r.target_user_id = ctx.target_user_id LIMIT 1), 'Usuario')) ORDER BY a.created_at)
           FROM otp_approvers a WHERE descuento_code_required(ctx.target_user_id) AND a.target_user_id = ctx.target_user_id AND a.criterion = 'descuento' AND a.account_id <> auth.uid()), '[]'::jsonb);
END $function$
;

CREATE OR REPLACE FUNCTION public.descuento_code_check(p_approver uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.display_name INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('oficina', 'admin') THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF p_approver = auth.uid() THEN RAISE EXCEPTION 'Elige a otra persona para que autorice'; END IF;
  IF NOT EXISTS (SELECT 1 FROM otp_approvers a WHERE a.target_user_id = ctx.target_user_id AND a.criterion = 'descuento' AND a.account_id = p_approver) THEN RAISE EXCEPTION 'Esa persona no autoriza'; END IF;
  RETURN jsonb_build_object('target_user_id', ctx.target_user_id, 'requester_name', COALESCE(ctx.display_name, 'Usuario'),
    'approver_name', COALESCE((SELECT r.display_name FROM role_ctx r WHERE r.account_id = p_approver AND r.target_user_id = ctx.target_user_id LIMIT 1), 'Usuario'));
END $function$
;

-- consume el código verificado para ESTE pedido (si falla el guardado, todo se deshace y el código sigue sin usar)
CREATE OR REPLACE FUNCTION public._descuento_use_code(p_code_id uuid, p_pedido bigint) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE ctx record; k record;
BEGIN
  IF NOT public._otp_needs_code('descuento') THEN RETURN; END IF; -- sin autorizadores configurados no hace falta código
  SELECT ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  SELECT * INTO k FROM cambio_codes WHERE id = p_code_id AND requester = auth.uid() AND target_user_id = ctx.target_user_id FOR UPDATE;
  IF NOT FOUND OR k.used_at IS NOT NULL OR k.verified_at IS NULL OR k.verified_at < now() - interval '5 minutes' THEN RAISE EXCEPTION 'Falta la autorización con código para aplicar este descuento'; END IF;
  IF (k.payload->>'kind') IS DISTINCT FROM 'descuento' OR (k.payload->>'ref')::bigint IS DISTINCT FROM p_pedido THEN RAISE EXCEPTION 'El código es de otro pedido'; END IF;
  UPDATE cambio_codes SET used_at = now() WHERE id = k.id;
END $$;
REVOKE ALL ON FUNCTION public._descuento_use_code(uuid, bigint) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.get_descuento_approvers(), public.descuento_code_check(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_descuento_approvers(), public.descuento_code_check(uuid) TO authenticated;

-- Oficina: si cambia el descuento a un monto nuevo (distinto del que ya tenía guardado el pedido) hace
-- falta el código OTP de un autorizador; un administrador lo aplica directo, sin código.
CREATE OR REPLACE FUNCTION public.update_role_pedido(p_pedido_id integer, p_client_id integer, p_client_name text, p_client_rif text, p_client_phone text, p_discount numeric, p_items jsonb, p_payment_type text DEFAULT NULL::text, p_credit_days integer DEFAULT NULL::integer, p_payment_method text DEFAULT NULL::text, p_receipt_url text DEFAULT NULL::text, p_code_id uuid DEFAULT NULL::uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  ctx record; ped record; item jsonb;
  subtotal numeric := 0;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx
  FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('oficina', 'admin') THEN RAISE EXCEPTION 'No autorizado'; END IF;

  SELECT * INTO ped FROM pedidos WHERE id = p_pedido_id AND user_id = ctx.target_user_id;
  IF ped IS NULL THEN RAISE EXCEPTION 'Pedido no encontrado';
  IF p_payment_type IS DISTINCT FROM 'contado' AND p_credit_days IS NOT NULL AND p_credit_days > 30 AND p_credit_days IS DISTINCT FROM ped.credit_days AND ctx.role <> 'admin' THEN RAISE EXCEPTION 'Solo hasta 30 días de crédito. Un administrador puede ampliarlo.'; END IF; END IF;
  IF ped.status NOT IN ('nuevo', 'aprobado', 'listo_despacho') THEN
    RAISE EXCEPTION 'Este pedido ya salio a ruta, no se puede editar';
  END IF;

  IF ctx.role = 'oficina' AND COALESCE(p_discount, 0) > 0 AND COALESCE(p_discount, 0) IS DISTINCT FROM COALESCE(ped.discount_amount, 0) THEN
    PERFORM public._descuento_use_code(p_code_id, p_pedido_id);
  END IF;

  DELETE FROM pedido_items WHERE pedido_id = p_pedido_id;

  SELECT COALESCE(sum((i->>'quantity')::numeric * (i->>'unit_price')::numeric), 0)
  INTO subtotal FROM jsonb_array_elements(p_items) i;

  FOR item IN SELECT * FROM jsonb_array_elements(p_items) LOOP
    INSERT INTO pedido_items (pedido_id, product_id, product_name, product_sku, quantity, unit_price)
    VALUES (
      p_pedido_id,
      (item->>'product_id')::integer,
      item->>'product_name',
      item->>'product_sku',
      (item->>'quantity')::integer,
      (item->>'unit_price')::numeric
    );
  END LOOP;

  UPDATE pedidos SET
    client_id = p_client_id,
    client_name = p_client_name,
    client_rif = p_client_rif,
    client_phone = p_client_phone,
    total = GREATEST(subtotal - COALESCE(p_discount, 0), 0),
    discount_amount = COALESCE(p_discount, 0),
    discount_percent = CASE WHEN subtotal > 0 THEN LEAST(COALESCE(p_discount, 0) / subtotal * 100, 100) ELSE 0 END,
    payment_type = COALESCE(p_payment_type, payment_type),
    credit_days = CASE WHEN p_payment_type = 'contado' THEN NULL ELSE COALESCE(p_credit_days, credit_days) END,
    payment_method = CASE WHEN p_payment_type = 'credito' THEN NULL ELSE COALESCE(p_payment_method, payment_method) END,
    payment_receipt_url = CASE WHEN p_payment_type = 'credito' THEN NULL ELSE COALESCE(p_receipt_url, payment_receipt_url) END
  WHERE id = p_pedido_id;
END;
$function$
;

-- Configuración > Seguridad > Autorizaciones con código OTP: agrega "descuento" a la lista de criterios.
CREATE OR REPLACE FUNCTION public.admin_set_otp_rule(p_criterion text, p_require boolean, p_approvers uuid[])
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; v_id uuid;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role <> 'admin' THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF p_criterion NOT IN ('cambio', 'void', 'pedido_credito', 'devolucion', 'precio', 'descuento') THEN RAISE EXCEPTION 'Criterio no válido'; END IF;
  -- solo cuentas de esta empresa pueden autorizar
  FOREACH v_id IN ARRAY COALESCE(p_approvers, ARRAY[]::uuid[]) LOOP
    IF v_id <> ctx.target_user_id
       AND NOT EXISTS (SELECT 1 FROM role_accounts r WHERE r.account_id = v_id AND r.target_user_id = ctx.target_user_id AND r.active)
       AND NOT EXISTS (SELECT 1 FROM viewer_accounts w WHERE w.viewer_id = v_id AND w.target_user_id = ctx.target_user_id AND w.active AND w.full_access) THEN
      RAISE EXCEPTION 'Una de las personas elegidas no pertenece a esta empresa';
    END IF;
  END LOOP;
  INSERT INTO cambio_settings (target_user_id) VALUES (ctx.target_user_id) ON CONFLICT (target_user_id) DO NOTHING;
  IF p_criterion = 'cambio' THEN
    UPDATE cambio_settings SET require_code = COALESCE(p_require, true) WHERE target_user_id = ctx.target_user_id;
    DELETE FROM cambio_approvers WHERE target_user_id = ctx.target_user_id;
    INSERT INTO cambio_approvers (target_user_id, account_id) SELECT ctx.target_user_id, x FROM unnest(COALESCE(p_approvers, ARRAY[]::uuid[])) x ON CONFLICT DO NOTHING;
  ELSE
    IF p_criterion = 'void' THEN
      UPDATE cambio_settings SET require_code_void = COALESCE(p_require, true) WHERE target_user_id = ctx.target_user_id;
    ELSIF p_criterion = 'devolucion' THEN
      UPDATE cambio_settings SET require_code_devolucion = COALESCE(p_require, true) WHERE target_user_id = ctx.target_user_id;
    ELSIF p_criterion = 'precio' THEN
      UPDATE cambio_settings SET require_code_precio = COALESCE(p_require, true) WHERE target_user_id = ctx.target_user_id;
    ELSIF p_criterion = 'descuento' THEN
      UPDATE cambio_settings SET require_code_descuento = COALESCE(p_require, true) WHERE target_user_id = ctx.target_user_id;
    ELSE
      UPDATE cambio_settings SET require_code_pedido = COALESCE(p_require, true) WHERE target_user_id = ctx.target_user_id;
    END IF;
    DELETE FROM otp_approvers WHERE target_user_id = ctx.target_user_id AND criterion = p_criterion;
    INSERT INTO otp_approvers (target_user_id, criterion, account_id) SELECT ctx.target_user_id, p_criterion, x FROM unnest(COALESCE(p_approvers, ARRAY[]::uuid[])) x ON CONFLICT DO NOTHING;
  END IF;
END $function$
;

CREATE OR REPLACE FUNCTION public.admin_get_otp_config()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role <> 'admin' THEN RAISE EXCEPTION 'No autorizado'; END IF;
  RETURN jsonb_build_object(
    'cambio', jsonb_build_object('require', cambio_code_required(ctx.target_user_id),
       'approvers', COALESCE((SELECT jsonb_agg(a.account_id ORDER BY a.created_at) FROM cambio_approvers a WHERE a.target_user_id = ctx.target_user_id), '[]'::jsonb)),
    'void', jsonb_build_object('require', void_code_required(ctx.target_user_id),
       'approvers', COALESCE((SELECT jsonb_agg(a.account_id ORDER BY a.created_at) FROM otp_approvers a WHERE a.target_user_id = ctx.target_user_id AND a.criterion = 'void'), '[]'::jsonb)),
    'pedido_credito', jsonb_build_object('require', pedido_code_required(ctx.target_user_id),
       'approvers', COALESCE((SELECT jsonb_agg(a.account_id ORDER BY a.created_at) FROM otp_approvers a WHERE a.target_user_id = ctx.target_user_id AND a.criterion = 'pedido_credito'), '[]'::jsonb)),
    'devolucion', jsonb_build_object('require', devolucion_code_required(ctx.target_user_id),
       'approvers', COALESCE((SELECT jsonb_agg(a.account_id ORDER BY a.created_at) FROM otp_approvers a WHERE a.target_user_id = ctx.target_user_id AND a.criterion = 'devolucion'), '[]'::jsonb)),
    'precio', jsonb_build_object('require', precio_code_required(ctx.target_user_id),
       'approvers', COALESCE((SELECT jsonb_agg(a.account_id ORDER BY a.created_at) FROM otp_approvers a WHERE a.target_user_id = ctx.target_user_id AND a.criterion = 'precio'), '[]'::jsonb)),
    'descuento', jsonb_build_object('require', descuento_code_required(ctx.target_user_id),
       'approvers', COALESCE((SELECT jsonb_agg(a.account_id ORDER BY a.created_at) FROM otp_approvers a WHERE a.target_user_id = ctx.target_user_id AND a.criterion = 'descuento'), '[]'::jsonb)),
    'push', COALESCE((SELECT s.otp_push FROM cambio_settings s WHERE s.target_user_id = ctx.target_user_id), false));
END $function$
;
