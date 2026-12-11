
-- Solo un administrador o quien tenga Cuentas por Cobrar completo (Cobranza) puede cambiar el límite y los días de crédito de un cliente; Oficina no.
CREATE OR REPLACE FUNCTION public.can_edit_client_credit() RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public' AS $f$
  SELECT EXISTS (SELECT 1 FROM role_ctx c WHERE c.account_id = auth.uid() AND c.active AND c.role = 'admin')
      OR EXISTS (SELECT 1 FROM role_accounts r
                 LEFT JOIN role_templates t ON t.target_user_id = r.target_user_id AND t.role = r.role
                 WHERE r.account_id = auth.uid() AND r.active AND 'cxc' = ANY(COALESCE(r.modules, t.modules)))
$f$;
GRANT EXECUTE ON FUNCTION public.can_edit_client_credit() TO authenticated;


-- Regla de crédito (definición del 21/10/2026):
--  * Cliente SIN límite de monto: se restringe por cantidad de facturas pendientes (máximo de las reglas de crédito, hoy 2).
--  * Cliente CON límite de monto: solo se factura hasta lo disponible del límite más lo que tenga en tránsito / por confirmar.
--  * Excepción: si el dinero del cliente en tránsito (cobros en efectivo que el vendedor no ha entregado) + por confirmar (Zelle, Binance...)
--    cubre el pedido, se puede aprobar, pero con autorización por código OTP al correo de un autorizador (los mismos de Bancos > Cambios).
--  * Sin esa excepción, el pedido no pasa a Almacén.

DROP FUNCTION IF EXISTS public.credit_check_reasons(uuid, bigint, numeric, boolean, boolean);
DROP FUNCTION IF EXISTS public.credit_check_reasons(uuid, bigint, numeric, boolean);
CREATE OR REPLACE FUNCTION public.credit_check_reasons(p_owner uuid, p_client_id bigint, p_total numeric, p_is_credit boolean)
RETURNS text[] LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE r record; cl record; v_open integer; v_over integer; v_pending numeric; res text[] := ARRAY[]::text[];
BEGIN
  IF NOT COALESCE(p_is_credit, true) OR p_client_id IS NULL THEN RETURN res; END IF;
  SELECT * INTO r FROM credit_rules_for(p_owner);
  SELECT * INTO cl FROM clients WHERE id = p_client_id AND user_id = p_owner;
  IF cl IS NULL THEN RETURN res; END IF;
  SELECT count(*), COALESCE(sum(x.total_amount - x.paid_amount), 0), count(*) FILTER (WHERE x.due_date < now())
    INTO v_open, v_pending, v_over
  FROM cuentas_por_cobrar x
  WHERE x.user_id = p_owner AND x.client_id = p_client_id AND x.status IN ('pendiente', 'parcial');
  -- sin límite de monto: manda la cantidad de facturas pendientes
  IF cl.credit_limit IS NULL AND r.max_open_invoices IS NOT NULL AND v_open >= r.max_open_invoices THEN
    res := res || format('Tiene %s factura%s pendiente%s (máximo permitido: %s)', v_open, CASE WHEN v_open = 1 THEN '' ELSE 's' END, CASE WHEN v_open = 1 THEN '' ELSE 's' END, r.max_open_invoices);
  END IF;
  IF r.block_on_overdue AND v_over > 0 THEN
    res := res || format('Tiene %s factura%s vencida%s', v_over, CASE WHEN v_over = 1 THEN '' ELSE 's' END, CASE WHEN v_over = 1 THEN '' ELSE 's' END);
  END IF;
  -- con límite de monto: el pedido no puede pasar de lo disponible
  IF r.block_over_limit AND cl.credit_limit IS NOT NULL AND (v_pending + COALESCE(p_total, 0)) > cl.credit_limit THEN
    res := res || 'El pedido supera el crédito disponible';
  END IF;
  RETURN res;
END $$;

-- ¿cuánto se puede facturar con la excepción del dinero en tránsito / por confirmar?
CREATE OR REPLACE FUNCTION public.credit_cover(p_owner uuid, p_client_id bigint, p_total numeric)
RETURNS TABLE(held numeric, max_cover numeric, covered boolean) LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE cl record; u record; v_pending numeric; v_held numeric; v_max numeric;
BEGIN
  SELECT * INTO cl FROM clients WHERE id = p_client_id AND user_id = p_owner;
  SELECT * INTO u FROM client_unremitted(p_owner, p_client_id);
  SELECT COALESCE(sum(x.total_amount - x.paid_amount), 0) INTO v_pending FROM cuentas_por_cobrar x
   WHERE x.user_id = p_owner AND x.client_id = p_client_id AND x.status IN ('pendiente', 'parcial');
  v_held := COALESCE(u.in_transit, 0) + COALESCE(u.por_confirmar, 0);
  v_max := CASE WHEN cl.credit_limit IS NOT NULL THEN GREATEST(cl.credit_limit - v_pending, 0) + v_held ELSE v_held END;
  RETURN QUERY SELECT v_held, v_max, (COALESCE(p_total, 0) > 0 AND p_total <= v_max + 0.004);
END $$;
REVOKE ALL ON FUNCTION public.credit_cover(uuid, bigint, numeric) FROM PUBLIC, anon, authenticated;

DROP FUNCTION IF EXISTS public.get_role_client_credit(bigint, numeric, boolean);
CREATE OR REPLACE FUNCTION public.get_role_client_credit(p_client_id bigint, p_total numeric DEFAULT 0, p_is_credit boolean DEFAULT true)
RETURNS TABLE(credit_limit numeric, pending numeric, overdue_count integer, overdue_amount numeric, credit_days integer, open_invoices integer, max_open_invoices integer,
              blocked boolean, reasons text[], can_override boolean, in_transit numeric, por_confirmar numeric, max_cover numeric, covered boolean)
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE ctx record; rl record; rs text[]; u record; cv record;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.seller_id INTO ctx
  FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('vendedor', 'oficina', 'admin') AND NOT EXISTS (
       SELECT 1 FROM credit_rules_for(ctx.target_user_id) q WHERE ctx.role = ANY(q.override_roles)) THEN RETURN; END IF;
  SELECT * INTO rl FROM credit_rules_for(ctx.target_user_id);
  rs := credit_check_reasons(ctx.target_user_id, p_client_id, p_total, p_is_credit);
  SELECT * INTO u FROM client_unremitted(ctx.target_user_id, p_client_id);
  SELECT * INTO cv FROM credit_cover(ctx.target_user_id, p_client_id, p_total);
  RETURN QUERY
  SELECT c.credit_limit,
         COALESCE((SELECT sum(x.total_amount - x.paid_amount) FROM cuentas_por_cobrar x
                   WHERE x.user_id = ctx.target_user_id AND x.client_id = c.id AND x.status IN ('pendiente', 'parcial')), 0),
         COALESCE((SELECT count(*) FROM cuentas_por_cobrar x
                   WHERE x.user_id = ctx.target_user_id AND x.client_id = c.id AND x.status IN ('pendiente', 'parcial')
                     AND x.due_date < now()), 0)::integer,
         COALESCE((SELECT sum(x.total_amount - x.paid_amount) FROM cuentas_por_cobrar x
                   WHERE x.user_id = ctx.target_user_id AND x.client_id = c.id AND x.status IN ('pendiente', 'parcial')
                     AND x.due_date < now()), 0),
         COALESCE(c.credit_days, 30),
         COALESCE((SELECT count(*) FROM cuentas_por_cobrar x
                   WHERE x.user_id = ctx.target_user_id AND x.client_id = c.id AND x.status IN ('pendiente', 'parcial')), 0)::integer,
         rl.max_open_invoices,
         COALESCE(array_length(rs, 1), 0) > 0,
         rs,
         false,
         COALESCE(u.in_transit, 0),
         COALESCE(u.por_confirmar, 0),
         COALESCE(cv.max_cover, 0),
         (COALESCE(array_length(rs, 1), 0) > 0 AND COALESCE(cv.covered, false))
  FROM clients c
  WHERE c.id = p_client_id AND c.user_id = ctx.target_user_id
    AND (ctx.role <> 'vendedor' OR c.seller_id = ctx.seller_id);
END $$;

-- ---- autorización por código OTP para aprobar un pedido con restricción de crédito (mismos autorizadores que Bancos > Cambios) ----
CREATE OR REPLACE FUNCTION public.get_pedido_approvers() RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('oficina', 'admin') THEN RAISE EXCEPTION 'No autorizado'; END IF;
  RETURN COALESCE((SELECT jsonb_agg(jsonb_build_object('account_id', a.account_id,
           'name', COALESCE((SELECT r.display_name FROM role_ctx r WHERE r.account_id = a.account_id AND r.target_user_id = ctx.target_user_id LIMIT 1), 'Usuario')) ORDER BY a.created_at)
           FROM cambio_approvers a WHERE cambio_code_required(ctx.target_user_id) AND a.target_user_id = ctx.target_user_id AND a.account_id <> auth.uid()), '[]'::jsonb);
END $$;

CREATE OR REPLACE FUNCTION public.pedido_code_check(p_approver uuid) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.display_name INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('oficina', 'admin') THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF p_approver = auth.uid() THEN RAISE EXCEPTION 'Elige a otra persona para que autorice'; END IF;
  IF NOT EXISTS (SELECT 1 FROM cambio_approvers a WHERE a.target_user_id = ctx.target_user_id AND a.account_id = p_approver) THEN RAISE EXCEPTION 'Esa persona no autoriza'; END IF;
  RETURN jsonb_build_object('target_user_id', ctx.target_user_id, 'requester_name', COALESCE(ctx.display_name, 'Usuario'),
    'approver_name', COALESCE((SELECT r.display_name FROM role_ctx r WHERE r.account_id = p_approver AND r.target_user_id = ctx.target_user_id LIMIT 1), 'Usuario'));
END $$;

CREATE OR REPLACE FUNCTION public.verify_pedido_code(p_code_id uuid, p_code text) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public', 'extensions' AS $$
DECLARE ctx record; k record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('oficina', 'admin') THEN RAISE EXCEPTION 'No autorizado'; END IF;
  SELECT * INTO k FROM cambio_codes WHERE id = p_code_id AND requester = auth.uid() AND target_user_id = ctx.target_user_id FOR UPDATE;
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'reason', 'invalid'); END IF;
  IF k.used_at IS NOT NULL THEN RETURN jsonb_build_object('ok', false, 'reason', 'used'); END IF;
  IF k.expires_at <= now() THEN RETURN jsonb_build_object('ok', false, 'reason', 'expired'); END IF;
  IF k.attempts >= 5 THEN RETURN jsonb_build_object('ok', false, 'reason', 'locked'); END IF;
  IF encode(digest(convert_to(btrim(COALESCE(p_code, '')) || k.id::text, 'UTF8'), 'sha256'), 'hex') <> k.code_hash THEN
    UPDATE cambio_codes SET attempts = attempts + 1 WHERE id = k.id;
    RETURN jsonb_build_object('ok', false, 'reason', 'wrong', 'left', 4 - k.attempts);
  END IF;
  UPDATE cambio_codes SET verified_at = now() WHERE id = k.id;
  RETURN jsonb_build_object('ok', true);
END $$;

-- consume el código verificado para ESTE pedido (si falla la aprobación, todo se deshace y el código sigue sin usar)
CREATE OR REPLACE FUNCTION public._pedido_use_code(p_code_id uuid, p_pedido bigint) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE ctx record; k record;
BEGIN
  IF NOT public._void_needs_code() THEN RETURN; END IF; -- sin autorizadores configurados no hace falta código
  SELECT ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  SELECT * INTO k FROM cambio_codes WHERE id = p_code_id AND requester = auth.uid() AND target_user_id = ctx.target_user_id FOR UPDATE;
  IF NOT FOUND OR k.used_at IS NOT NULL OR k.verified_at IS NULL OR k.verified_at < now() - interval '5 minutes' THEN RAISE EXCEPTION 'Falta la autorización con código para aprobar este pedido'; END IF;
  IF (k.payload->>'kind') IS DISTINCT FROM 'pedido_credito' OR (k.payload->>'ref')::bigint IS DISTINCT FROM p_pedido THEN RAISE EXCEPTION 'El código es de otro pedido'; END IF;
  UPDATE cambio_codes SET used_at = now() WHERE id = k.id;
END $$;
REVOKE ALL ON FUNCTION public._pedido_use_code(uuid, bigint) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.get_pedido_approvers(), public.pedido_code_check(uuid), public.verify_pedido_code(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_pedido_approvers(), public.pedido_code_check(uuid), public.verify_pedido_code(uuid, text) TO authenticated;

DROP FUNCTION IF EXISTS public.approve_role_pedido(integer, bigint, text, text, text, text, numeric, boolean, text);

CREATE OR REPLACE FUNCTION public.update_role_client(p_id bigint, p_name text, p_rif text, p_phone text, p_email text, p_contact text, p_address text, p_lat double precision, p_lng double precision, p_credit_limit numeric, p_seller_id bigint, p_approve boolean, p_photo_url text DEFAULT NULL::text, p_zone_id bigint DEFAULT NULL::bigint, p_credit_days integer DEFAULT NULL::integer, p_delivery_address text DEFAULT NULL::text, p_rif_doc_url text DEFAULT NULL::text, p_commercial_ref text DEFAULT NULL::text, p_phone2 text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; cur record; v_rif text; v_name text; v_phone text; v_contact text; v_pend jsonb;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.seller_id INTO ctx
  FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('vendedor', 'oficina', 'admin') THEN RAISE EXCEPTION 'No autorizado'; END IF;
  SELECT * INTO cur FROM clients c WHERE c.id = p_id AND c.user_id = ctx.target_user_id;
  IF cur IS NULL THEN RAISE EXCEPTION 'Cliente no encontrado'; END IF;
  IF p_name IS NULL OR btrim(p_name) = '' THEN RAISE EXCEPTION 'El nombre del cliente es obligatorio'; END IF;
  v_name := upper(btrim(p_name));
  v_rif := NULLIF(btrim(p_rif), '');
  v_phone := NULLIF(btrim(p_phone), '');
  v_contact := NULLIF(btrim(p_contact), '');
  IF v_rif IS NOT NULL AND NOT valid_rif(v_rif) THEN RAISE EXCEPTION 'El RIF no es válido: revisa la letra, los números y el dígito verificador'; END IF;
  IF p_approve AND ctx.role <> 'vendedor' THEN
    IF v_rif IS NULL THEN RAISE EXCEPTION 'El RIF es obligatorio para aprobar el cliente'; END IF;
    IF NULLIF(btrim(COALESCE(p_delivery_address, cur.delivery_address, '')), '') IS NULL THEN RAISE EXCEPTION 'La dirección de despacho es obligatoria para aprobar el cliente'; END IF;
  END IF;
  IF v_rif IS NOT NULL AND EXISTS (SELECT 1 FROM clients c WHERE c.user_id = ctx.target_user_id AND c.id <> p_id AND upper(c.rif) = upper(v_rif)) THEN
    RAISE EXCEPTION 'Ya existe otro cliente con ese RIF';
  END IF;

  IF ctx.role = 'vendedor' THEN
    IF cur.seller_id IS DISTINCT FROM ctx.seller_id THEN RAISE EXCEPTION 'Ese cliente no es tuyo'; END IF;
    IF cur.status = 'pendiente' THEN
      UPDATE clients SET requested_credit_limit = COALESCE(p_credit_limit, requested_credit_limit), name = v_name, rif = v_rif, phone = v_phone, phone2 = CASE WHEN p_phone2 IS NULL THEN phone2 ELSE NULLIF(btrim(p_phone2), '') END, contact_name = v_contact,
        address = NULLIF(btrim(p_address), ''), delivery_address = CASE WHEN p_delivery_address IS NULL THEN delivery_address ELSE NULLIF(btrim(p_delivery_address), '') END, lat = p_lat, lng = p_lng,
        photo_url = COALESCE(NULLIF(btrim(p_photo_url), ''), photo_url), rif_doc_url = COALESCE(NULLIF(btrim(p_rif_doc_url), ''), rif_doc_url), commercial_ref = CASE WHEN p_commercial_ref IS NULL THEN commercial_ref ELSE NULLIF(btrim(p_commercial_ref), '') END, zone_id = COALESCE(p_zone_id, zone_id)
      WHERE id = p_id;
    ELSE
      -- Cliente ya aprobado: dirección, coordenadas y foto se corrigen directo;
      -- nombre, RIF, teléfono y contacto quedan como cambios por aprobar.
      v_pend := COALESCE(cur.pending_changes, '{}'::jsonb) - 'name' - 'rif' - 'phone' - 'contact_name';
      IF v_name IS DISTINCT FROM cur.name THEN v_pend := v_pend || jsonb_build_object('name', v_name); END IF;
      IF v_rif IS DISTINCT FROM cur.rif THEN v_pend := v_pend || jsonb_build_object('rif', v_rif); END IF;
      IF v_phone IS DISTINCT FROM cur.phone THEN v_pend := v_pend || jsonb_build_object('phone', v_phone); END IF;
      IF v_contact IS DISTINCT FROM cur.contact_name THEN v_pend := v_pend || jsonb_build_object('contact_name', v_contact); END IF;
      UPDATE clients SET phone2 = CASE WHEN p_phone2 IS NULL THEN phone2 ELSE NULLIF(btrim(p_phone2), '') END, address = NULLIF(btrim(p_address), ''), delivery_address = CASE WHEN p_delivery_address IS NULL THEN delivery_address ELSE NULLIF(btrim(p_delivery_address), '') END, lat = p_lat, lng = p_lng,
        photo_url = COALESCE(NULLIF(btrim(p_photo_url), ''), photo_url), rif_doc_url = COALESCE(NULLIF(btrim(p_rif_doc_url), ''), rif_doc_url), commercial_ref = CASE WHEN p_commercial_ref IS NULL THEN commercial_ref ELSE NULLIF(btrim(p_commercial_ref), '') END, zone_id = COALESCE(p_zone_id, zone_id),
        pending_changes = CASE WHEN v_pend = '{}'::jsonb THEN NULL ELSE v_pend END
      WHERE id = p_id;
    END IF;
  ELSE
    UPDATE clients SET name = v_name, rif = v_rif, phone = v_phone, phone2 = CASE WHEN p_phone2 IS NULL THEN phone2 ELSE NULLIF(btrim(p_phone2), '') END, 
      email = NULLIF(btrim(p_email), ''), contact_name = v_contact,
      address = NULLIF(btrim(p_address), ''), delivery_address = CASE WHEN p_delivery_address IS NULL THEN delivery_address ELSE NULLIF(btrim(p_delivery_address), '') END, lat = p_lat, lng = p_lng,
      photo_url = COALESCE(NULLIF(btrim(p_photo_url), ''), photo_url), rif_doc_url = COALESCE(NULLIF(btrim(p_rif_doc_url), ''), rif_doc_url), commercial_ref = CASE WHEN p_commercial_ref IS NULL THEN commercial_ref ELSE NULLIF(btrim(p_commercial_ref), '') END, zone_id = COALESCE(p_zone_id, zone_id),
      credit_limit = CASE WHEN public.can_edit_client_credit() THEN COALESCE(p_credit_limit, credit_limit) ELSE credit_limit END, credit_days = CASE WHEN public.can_edit_client_credit() THEN COALESCE(p_credit_days, credit_days) ELSE credit_days END, seller_id = p_seller_id,
      status = CASE WHEN p_approve THEN 'aprobado' ELSE status END
    WHERE id = p_id;
  END IF;
END; $function$
;

CREATE OR REPLACE FUNCTION public.approve_role_pedido(p_pedido_id integer, p_client_id bigint, p_client_name text, p_client_rif text, p_client_phone text, p_client_address text, p_credit_limit numeric, p_override boolean DEFAULT false, p_override_note text DEFAULT NULL::text, p_code_id uuid DEFAULT NULL::uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  ctx record;
  cur record;
  final_client_id bigint := p_client_id;
  rules record; reasons text[]; v_override boolean := false; v_cov boolean;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx
  FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
  SELECT * INTO rules FROM credit_rules_for(ctx.target_user_id);
  IF ctx.role NOT IN ('oficina', 'admin') AND NOT (ctx.role = ANY(rules.override_roles)) THEN RAISE EXCEPTION 'No autorizado'; END IF;

  SELECT * INTO cur FROM pedidos WHERE id = p_pedido_id AND user_id = ctx.target_user_id;
  IF cur IS NULL THEN RAISE EXCEPTION 'Pedido no encontrado'; END IF;
  IF cur.status != 'nuevo' THEN RAISE EXCEPTION 'El pedido ya no esta en estado Nuevo'; END IF;

  IF final_client_id IS NULL THEN
    INSERT INTO clients (user_id, name, rif, phone, address, delivery_address, credit_limit, seller_id)
    VALUES (ctx.target_user_id, p_client_name, p_client_rif, p_client_phone, p_client_address, p_client_address, p_credit_limit, cur.seller_id)
    RETURNING id INTO final_client_id;
  ELSE
    UPDATE clients SET
      name = COALESCE(p_client_name, name),
      rif = COALESCE(p_client_rif, rif),
      phone = COALESCE(p_client_phone, phone),
      address = COALESCE(p_client_address, address),
      credit_limit = CASE WHEN public.can_edit_client_credit() THEN p_credit_limit ELSE credit_limit END
    WHERE id = final_client_id AND user_id = ctx.target_user_id;
  END IF;

  -- Regla de crédito global: si el pedido es a crédito y el cliente está bloqueado, solo se aprueba con excepción
  IF COALESCE(cur.payment_type, 'credito') = 'credito' THEN
    reasons := credit_check_reasons(ctx.target_user_id, final_client_id, cur.total, true);
    IF COALESCE(array_length(reasons, 1), 0) > 0 THEN
      -- única excepción: el dinero en tránsito + por confirmar del cliente cubre el pedido; entonces hace falta el código OTP de un autorizador
      SELECT cv.covered INTO v_cov FROM credit_cover(ctx.target_user_id, final_client_id, cur.total) cv;
      IF NOT COALESCE(v_cov, false) THEN
        RAISE EXCEPTION 'Crédito bloqueado: %', array_to_string(reasons, ' · ');
      END IF;
      PERFORM public._pedido_use_code(p_code_id, p_pedido_id);
      v_override := true;
      p_override_note := 'Autorizado: el dinero en tránsito / por confirmar del cliente cubre el pedido';
    END IF;
  END IF;

  UPDATE pedidos SET
    credit_override_by = CASE WHEN v_override THEN auth.uid() ELSE credit_override_by END,
    credit_override_note = CASE WHEN v_override THEN btrim(p_override_note) ELSE credit_override_note END,
    credit_override_at = CASE WHEN v_override THEN now() ELSE credit_override_at END,
    status = 'aprobado',
    client_id = final_client_id,
    client_name = p_client_name,
    client_rif = p_client_rif,
    client_phone = p_client_phone,
    approved_by = auth.uid(),
    approved_at = now()
  WHERE id = p_pedido_id;
END;
$function$
;
