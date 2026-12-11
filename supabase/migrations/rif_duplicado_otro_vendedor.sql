-- Un mismo RIF no puede estar dos veces aunque se escriba distinto (con o sin puntos y guiones).
-- · norm_rif: el RIF sin puntos, guiones ni espacios, en mayúsculas (para comparar).
-- · raise_if_rif_taken: si el RIF ya es de otro cliente, avisa de quién es (si es de otro vendedor, lo dice claro).
-- · check_client_rif: la misma comprobación para el formulario, apenas se termina de escribir el RIF (sin esperar a guardar).
CREATE OR REPLACE FUNCTION public.norm_rif(p text) RETURNS text LANGUAGE sql IMMUTABLE AS $$ SELECT upper(regexp_replace(COALESCE(p, ''), '[^A-Za-z0-9]', '', 'g')) $$;

CREATE OR REPLACE FUNCTION public.raise_if_rif_taken(p_owner uuid, p_rif text, p_exclude bigint, p_role text, p_seller bigint)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE c record; sname text;
BEGIN
  SELECT cl.id, cl.name, cl.seller_id INTO c FROM clients cl
   WHERE cl.user_id = p_owner AND (p_exclude IS NULL OR cl.id <> p_exclude) AND public.norm_rif(cl.rif) = public.norm_rif(p_rif) AND public.norm_rif(p_rif) <> '' LIMIT 1;
  IF c.id IS NULL THEN RETURN; END IF;
  SELECT s.name INTO sname FROM sellers s WHERE s.id = c.seller_id;
  IF p_role = 'vendedor' AND c.seller_id IS DISTINCT FROM p_seller THEN
    RAISE EXCEPTION 'Este RIF ya pertenece a otro vendedor%: %', CASE WHEN sname IS NULL THEN '' ELSE ' (' || sname || ')' END, c.name;
  ELSIF p_role = 'vendedor' THEN
    RAISE EXCEPTION 'Ya tienes un cliente con ese RIF: %', c.name;
  END IF;
  RAISE EXCEPTION 'Ya existe un cliente con ese RIF: %', c.name || CASE WHEN sname IS NULL THEN '' ELSE ' (vendedor ' || sname || ')' END;
END $$;
REVOKE ALL ON FUNCTION public.raise_if_rif_taken(uuid, text, bigint, text, bigint) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.check_client_rif(p_rif text, p_exclude_id bigint DEFAULT NULL)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE ctx record; c record; sname text;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.seller_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('vendedor', 'oficina', 'admin') THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF public.norm_rif(p_rif) = '' THEN RETURN jsonb_build_object('exists', false); END IF;
  SELECT cl.id, cl.name, cl.seller_id, cl.status INTO c FROM clients cl
   WHERE cl.user_id = ctx.target_user_id AND (p_exclude_id IS NULL OR cl.id <> p_exclude_id) AND public.norm_rif(cl.rif) = public.norm_rif(p_rif) LIMIT 1;
  IF c.id IS NULL THEN RETURN jsonb_build_object('exists', false); END IF;
  SELECT s.name INTO sname FROM sellers s WHERE s.id = c.seller_id;
  RETURN jsonb_build_object('exists', true, 'client_name', c.name, 'seller_name', sname, 'status', c.status,
                            'mine', ctx.role = 'vendedor' AND c.seller_id IS NOT DISTINCT FROM ctx.seller_id);
END $$;
REVOKE ALL ON FUNCTION public.check_client_rif(text, bigint) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.check_client_rif(text, bigint) TO authenticated;

CREATE OR REPLACE FUNCTION public.create_role_client(p_name text, p_rif text, p_phone text, p_address text, p_lat double precision, p_lng double precision, p_contact text, p_seller_id bigint DEFAULT NULL::bigint, p_photo_url text DEFAULT NULL::text, p_zone_id bigint DEFAULT NULL::bigint, p_delivery_address text DEFAULT NULL::text, p_email text DEFAULT NULL::text, p_rif_doc_url text DEFAULT NULL::text, p_commercial_ref text DEFAULT NULL::text, p_credit_limit numeric DEFAULT NULL::numeric, p_phone2 text DEFAULT NULL::text)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; new_id bigint; v_seller bigint; v_status text; v_rif text;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.seller_id INTO ctx
  FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('vendedor', 'oficina', 'admin') THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF p_name IS NULL OR btrim(p_name) = '' THEN RAISE EXCEPTION 'El nombre del cliente es obligatorio'; END IF;
  IF p_credit_limit IS NOT NULL AND p_credit_limit < 0 THEN RAISE EXCEPTION 'El límite de crédito no puede ser negativo'; END IF;
  v_rif := NULLIF(btrim(p_rif), '');
  IF v_rif IS NULL THEN RAISE EXCEPTION 'El RIF es obligatorio'; END IF;
  IF NOT valid_rif(v_rif) THEN RAISE EXCEPTION 'El RIF no es válido: revisa la letra, los números y el dígito verificador'; END IF;
  IF NULLIF(btrim(COALESCE(p_delivery_address, '')), '') IS NULL THEN RAISE EXCEPTION 'La dirección de despacho es obligatoria'; END IF;
  PERFORM public.raise_if_rif_taken(ctx.target_user_id, v_rif, NULL, ctx.role, ctx.seller_id);
  IF ctx.role = 'vendedor' THEN
    IF ctx.seller_id IS NULL THEN RAISE EXCEPTION 'Tu cuenta no tiene un vendedor asignado'; END IF;
    v_seller := ctx.seller_id; v_status := 'pendiente';
  ELSE
    v_seller := p_seller_id; v_status := 'aprobado';
  END IF;
  INSERT INTO clients (user_id, name, email, rif, phone, phone2, address, delivery_address, lat, lng, contact_name, seller_id, status, photo_url, zone_id, rif_doc_url, commercial_ref, requested_credit_limit, credit_limit)
  VALUES (ctx.target_user_id, upper(btrim(p_name)), NULLIF(lower(btrim(p_email)), ''), v_rif, NULLIF(btrim(p_phone), ''), NULLIF(btrim(p_phone2), ''), NULLIF(btrim(p_address), ''),
          COALESCE(NULLIF(btrim(p_delivery_address), ''), NULLIF(btrim(p_address), '')), p_lat, p_lng, NULLIF(btrim(p_contact), ''), v_seller, v_status, NULLIF(btrim(p_photo_url), ''), p_zone_id, NULLIF(btrim(p_rif_doc_url), ''), NULLIF(btrim(p_commercial_ref), ''), CASE WHEN ctx.role = 'vendedor' THEN p_credit_limit END, CASE WHEN ctx.role <> 'vendedor' THEN p_credit_limit END)
  RETURNING id INTO new_id;
  RETURN new_id;
END; $function$;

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
  IF p_credit_days IS NOT NULL AND p_credit_days > 30 AND p_credit_days IS DISTINCT FROM cur.credit_days AND ctx.role <> 'admin' THEN RAISE EXCEPTION 'Solo hasta 30 días de crédito. Un administrador puede ampliarlo.'; END IF;
  IF p_name IS NULL OR btrim(p_name) = '' THEN RAISE EXCEPTION 'El nombre del cliente es obligatorio'; END IF;
  v_name := upper(btrim(p_name));
  v_rif := NULLIF(btrim(p_rif), '');
  v_phone := NULLIF(btrim(p_phone), '');
  v_contact := NULLIF(btrim(p_contact), '');
  -- el RIF solo se valida si CAMBIA: un cliente con un RIF viejo mal escrito (119 en el sistema) debe poder editarse (foto, dirección, teléfono...) sin tocarlo
  IF v_rif IS NOT NULL AND v_rif IS DISTINCT FROM cur.rif AND NOT valid_rif(v_rif) THEN RAISE EXCEPTION 'El RIF no es válido: revisa la letra, los números y el dígito verificador'; END IF;
  IF p_approve AND ctx.role <> 'vendedor' THEN
    IF v_rif IS NULL THEN RAISE EXCEPTION 'El RIF es obligatorio para aprobar el cliente'; END IF;
    IF NULLIF(btrim(COALESCE(p_delivery_address, cur.delivery_address, '')), '') IS NULL THEN RAISE EXCEPTION 'La dirección de despacho es obligatoria para aprobar el cliente'; END IF;
  END IF;
  IF v_rif IS NOT NULL AND public.norm_rif(v_rif) IS DISTINCT FROM public.norm_rif(cur.rif) THEN
    PERFORM public.raise_if_rif_taken(ctx.target_user_id, v_rif, p_id, ctx.role, ctx.seller_id);
  END IF;

  IF ctx.role = 'vendedor' THEN
    IF cur.seller_id IS DISTINCT FROM ctx.seller_id THEN RAISE EXCEPTION 'Ese cliente no es tuyo'; END IF;
    IF cur.status = 'pendiente' THEN
      UPDATE clients SET requested_credit_limit = COALESCE(p_credit_limit, requested_credit_limit), name = v_name, rif = v_rif, phone = v_phone, email = NULLIF(btrim(p_email), ''), phone2 = CASE WHEN p_phone2 IS NULL THEN phone2 ELSE NULLIF(btrim(p_phone2), '') END, contact_name = v_contact,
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
      UPDATE clients SET email = NULLIF(btrim(p_email), ''), phone2 = CASE WHEN p_phone2 IS NULL THEN phone2 ELSE NULLIF(btrim(p_phone2), '') END, address = NULLIF(btrim(p_address), ''), delivery_address = CASE WHEN p_delivery_address IS NULL THEN delivery_address ELSE NULLIF(btrim(p_delivery_address), '') END, lat = p_lat, lng = p_lng,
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
END; $function$;
