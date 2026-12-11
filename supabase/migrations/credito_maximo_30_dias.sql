-- Los días de crédito no pueden pasar de 30 para nadie, salvo un administrador (que puede ampliarlos). Aplica al alta y a la edición de pedidos y a la ficha del cliente; en la edición solo se exige si los días CAMBIAN (un valor ya guardado de más de 30 no bloquea otros cambios).
CREATE OR REPLACE FUNCTION public.create_role_pedido(p_client_id bigint, p_client_name text, p_client_rif text, p_client_phone text, p_notes text, p_items jsonb, p_payment_type text DEFAULT 'credito'::text, p_credit_days integer DEFAULT 30, p_client_ref uuid DEFAULT NULL::uuid)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  ctx record;
  new_id integer;
  total_calc numeric := 0;
  item jsonb;
  existing integer;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.seller_id INTO ctx
  FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('vendedor', 'admin') THEN
    RAISE EXCEPTION 'No autorizado';
  END IF;

  IF p_client_ref IS NOT NULL THEN
    SELECT id INTO existing FROM pedidos WHERE user_id = ctx.target_user_id AND client_ref = p_client_ref;
    IF existing IS NOT NULL THEN RETURN existing; END IF;
  END IF;

  IF p_client_id IS NULL THEN RAISE EXCEPTION 'Elige un cliente de tu lista'; END IF;
  IF p_payment_type <> 'contado' AND COALESCE(p_credit_days, 30) > 30 AND ctx.role <> 'admin' THEN RAISE EXCEPTION 'Solo hasta 30 días de crédito. Un administrador puede ampliarlo.'; END IF;
  IF p_payment_type <> 'contado' AND (COALESCE(p_credit_days, 30) < 1 OR COALESCE(p_credit_days, 30) > 365) THEN
    RAISE EXCEPTION 'Los días de crédito deben ser de 1 a 30';
  END IF;
  PERFORM 1 FROM clients c WHERE c.id = p_client_id AND c.user_id = ctx.target_user_id
    AND c.status = 'aprobado' AND c.active AND (ctx.role = 'admin' OR c.seller_id = ctx.seller_id);
  IF NOT FOUND THEN RAISE EXCEPTION 'Ese cliente no está aprobado o no es tuyo'; END IF;

  SELECT COALESCE(sum((i->>'quantity')::numeric * (i->>'unit_price')::numeric), 0)
  INTO total_calc FROM jsonb_array_elements(p_items) i;

  INSERT INTO pedidos (user_id, client_id, client_name, client_rif, client_phone, seller_id, status, total, notes, payment_type, credit_days, client_ref)
  VALUES (ctx.target_user_id, p_client_id, p_client_name, p_client_rif, p_client_phone, ctx.seller_id, 'nuevo', total_calc, p_notes,
    CASE WHEN p_payment_type = 'contado' THEN 'contado' ELSE 'credito' END,
    CASE WHEN p_payment_type = 'contado' THEN NULL ELSE COALESCE(p_credit_days, 30) END, p_client_ref)
  RETURNING id INTO new_id;

  FOR item IN SELECT * FROM jsonb_array_elements(p_items) LOOP
    INSERT INTO pedido_items (pedido_id, product_id, product_name, product_sku, quantity, unit_price)
    VALUES (
      new_id,
      (item->>'product_id')::bigint,
      item->>'product_name',
      item->>'product_sku',
      (item->>'quantity')::integer,
      (item->>'unit_price')::numeric
    );
  END LOOP;

  RETURN new_id;
END;
$function$
;
CREATE OR REPLACE FUNCTION public.create_oficina_pedido(p_client_id bigint, p_seller_id bigint, p_notes text, p_items jsonb, p_payment_type text DEFAULT 'credito'::text, p_credit_days integer DEFAULT 30, p_client_ref uuid DEFAULT NULL::uuid, p_send boolean DEFAULT false, p_override boolean DEFAULT false, p_override_note text DEFAULT NULL::text)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  ctx record; cl record; new_id integer; total_calc numeric := 0; item jsonb; existing integer;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('oficina', 'admin') THEN RAISE EXCEPTION 'No autorizado'; END IF;

  IF p_client_ref IS NOT NULL THEN
    SELECT id INTO existing FROM pedidos WHERE user_id = ctx.target_user_id AND client_ref = p_client_ref;
    IF existing IS NOT NULL THEN RETURN existing; END IF;
  END IF;

  IF p_client_id IS NULL THEN RAISE EXCEPTION 'Elige un cliente'; END IF;
  IF p_items IS NULL OR jsonb_array_length(p_items) = 0 THEN RAISE EXCEPTION 'El pedido no tiene productos'; END IF;
  IF p_payment_type <> 'contado' AND COALESCE(p_credit_days, 30) > 30 AND ctx.role <> 'admin' THEN RAISE EXCEPTION 'Solo hasta 30 días de crédito. Un administrador puede ampliarlo.'; END IF;
  IF p_payment_type <> 'contado' AND (COALESCE(p_credit_days, 30) < 1 OR COALESCE(p_credit_days, 30) > 365) THEN
    RAISE EXCEPTION 'Los días de crédito deben ser de 1 a 30';
  END IF;
  SELECT * INTO cl FROM clients c WHERE c.id = p_client_id AND c.user_id = ctx.target_user_id AND c.status = 'aprobado' AND c.active;
  IF cl IS NULL THEN RAISE EXCEPTION 'Ese cliente no está aprobado'; END IF;
  IF p_seller_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM sellers s WHERE s.id = p_seller_id AND s.user_id = ctx.target_user_id AND s.active) THEN
    RAISE EXCEPTION 'Ese vendedor no existe o está inactivo';
  END IF;

  SELECT COALESCE(sum((i->>'quantity')::numeric * (i->>'unit_price')::numeric), 0) INTO total_calc FROM jsonb_array_elements(p_items) i;

  INSERT INTO pedidos (user_id, client_id, client_name, client_rif, client_phone, seller_id, status, total, notes, payment_type, credit_days, client_ref)
  VALUES (ctx.target_user_id, cl.id, cl.name, cl.rif, cl.phone, p_seller_id, 'nuevo', total_calc, p_notes,
    CASE WHEN p_payment_type = 'contado' THEN 'contado' ELSE 'credito' END,
    CASE WHEN p_payment_type = 'contado' THEN NULL ELSE COALESCE(p_credit_days, 30) END, p_client_ref)
  RETURNING id INTO new_id;

  FOR item IN SELECT * FROM jsonb_array_elements(p_items) LOOP
    INSERT INTO pedido_items (pedido_id, product_id, product_name, product_sku, quantity, unit_price)
    VALUES (new_id, (item->>'product_id')::bigint, item->>'product_name', item->>'product_sku', (item->>'quantity')::integer, (item->>'unit_price')::numeric);
  END LOOP;

  -- el cliente queda a nombre del vendedor elegido
  IF p_seller_id IS NOT NULL AND cl.seller_id IS DISTINCT FROM p_seller_id THEN
    UPDATE clients SET seller_id = p_seller_id WHERE id = cl.id AND user_id = ctx.target_user_id;
  END IF;

  IF p_send THEN
    PERFORM approve_role_pedido(new_id, cl.id, cl.name, cl.rif, cl.phone, cl.address, cl.credit_limit, p_override, p_override_note);
  END IF;
  RETURN new_id;
END;
$function$
;
CREATE OR REPLACE FUNCTION public.update_role_pedido(p_pedido_id integer, p_client_id integer, p_client_name text, p_client_rif text, p_client_phone text, p_discount numeric, p_items jsonb, p_payment_type text DEFAULT NULL::text, p_credit_days integer DEFAULT NULL::integer, p_payment_method text DEFAULT NULL::text, p_receipt_url text DEFAULT NULL::text)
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
    payment_type = COALESCE(p_payment_type, payment_type),
    credit_days = CASE WHEN p_payment_type = 'contado' THEN NULL ELSE COALESCE(p_credit_days, credit_days) END,
    payment_method = CASE WHEN p_payment_type = 'credito' THEN NULL ELSE COALESCE(p_payment_method, payment_method) END,
    payment_receipt_url = CASE WHEN p_payment_type = 'credito' THEN NULL ELSE COALESCE(p_receipt_url, payment_receipt_url) END
  WHERE id = p_pedido_id;
END;
$function$
;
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
  IF v_rif IS NOT NULL AND EXISTS (SELECT 1 FROM clients c WHERE c.user_id = ctx.target_user_id AND c.id <> p_id AND upper(c.rif) = upper(v_rif)) THEN
    RAISE EXCEPTION 'Ya existe otro cliente con ese RIF';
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
END; $function$
;
