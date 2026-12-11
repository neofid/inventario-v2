-- Cuando el vendedor edita un cliente ya aprobado, la direccion y las coordenadas se corrigen directo (no quedan
-- por aprobar), pero Oficina no se enteraba de que las toco. Ahora, si las agrega o las cambia, queda una marca
-- informativa en pending_changes ('coords': 'added'/'changed') junto a los demas cambios por aprobar (si los hay),
-- para que se vea en el mismo aviso. No bloquea nada: se aplican igual de inmediato.
CREATE OR REPLACE FUNCTION public.update_role_client(p_id bigint, p_name text, p_rif text, p_phone text, p_email text, p_contact text, p_address text, p_lat double precision, p_lng double precision, p_credit_limit numeric, p_seller_id bigint, p_approve boolean, p_photo_url text DEFAULT NULL::text, p_zone_id bigint DEFAULT NULL::bigint, p_credit_days integer DEFAULT NULL::integer, p_delivery_address text DEFAULT NULL::text, p_rif_doc_url text DEFAULT NULL::text, p_commercial_ref text DEFAULT NULL::text, p_phone2 text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; cur record; v_rif text; v_name text; v_phone text; v_contact text; v_pend jsonb; v_coords text;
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
  -- el RIF solo se valida si CAMBIA: un cliente con un RIF viejo mal escrito (119 en el sistema) debe poder editarse (foto, dirección, teléfono...) sin tocarlo
  IF v_rif IS NOT NULL AND v_rif IS DISTINCT FROM cur.rif AND NOT valid_rif(v_rif) THEN RAISE EXCEPTION 'El RIF no es válido: revisa la letra, los números y el dígito verificador'; END IF;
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
      v_pend := COALESCE(cur.pending_changes, '{}'::jsonb) - 'name' - 'rif' - 'phone' - 'contact_name' - 'coords';
      IF v_name IS DISTINCT FROM cur.name THEN v_pend := v_pend || jsonb_build_object('name', v_name); END IF;
      IF v_rif IS DISTINCT FROM cur.rif THEN v_pend := v_pend || jsonb_build_object('rif', v_rif); END IF;
      IF v_phone IS DISTINCT FROM cur.phone THEN v_pend := v_pend || jsonb_build_object('phone', v_phone); END IF;
      IF v_contact IS DISTINCT FROM cur.contact_name THEN v_pend := v_pend || jsonb_build_object('contact_name', v_contact); END IF;
      -- solo informativo (no requiere aprobación: ya se aplica abajo): si agregó coordenadas que no tenía, o las cambió
      IF p_lat IS NOT NULL AND p_lng IS NOT NULL AND (p_lat IS DISTINCT FROM cur.lat OR p_lng IS DISTINCT FROM cur.lng) THEN
        v_coords := CASE WHEN cur.lat IS NULL OR cur.lng IS NULL THEN 'added' ELSE 'changed' END;
        v_pend := v_pend || jsonb_build_object('coords', v_coords);
      END IF;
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
