-- Cliente con restricción de crédito: a crédito no se factura; de contado solo con autorización por código OTP.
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
  rules record; reasons text[]; v_override boolean := false;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx
  FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
  SELECT * INTO rules FROM credit_rules_for(ctx.target_user_id);
  IF ctx.role NOT IN ('oficina', 'admin') AND NOT (ctx.role = ANY(rules.override_roles)) THEN RAISE EXCEPTION 'No autorizado'; END IF;

  SELECT * INTO cur FROM pedidos WHERE id = p_pedido_id AND user_id = ctx.target_user_id;
  IF cur IS NULL THEN RAISE EXCEPTION 'Pedido no encontrado'; END IF;
  IF cur.status != 'nuevo' THEN RAISE EXCEPTION 'El pedido ya no esta en estado Nuevo'; END IF;

  -- si el RIF ya pertenece a un cliente de esta empresa, se usa ese cliente (no se crea otro: el RIF es único)
  IF final_client_id IS NULL AND norm_rif(p_client_rif) <> '' THEN
    SELECT c.id INTO final_client_id FROM clients c
     WHERE c.user_id = ctx.target_user_id AND norm_rif(c.rif) = norm_rif(p_client_rif)
       AND (c.seller_id IS NOT DISTINCT FROM cur.seller_id OR ctx.role IN ('oficina', 'admin')) LIMIT 1;
  END IF;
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

  -- Cliente con restricción de crédito (facturas pendientes de más, vencidas, muy antiguas o sobre su límite):
  --  * a crédito NO se aprueba (no hay excepción);
  --  * de contado SÍ, pero solo con la autorización por código OTP de uno de los autorizadores (Configuración > Seguridad).
  reasons := credit_check_reasons(ctx.target_user_id, final_client_id, cur.total, true);
  IF COALESCE(array_length(reasons, 1), 0) > 0 THEN
    IF COALESCE(cur.payment_type, 'credito') = 'credito' THEN
      RAISE EXCEPTION 'Crédito bloqueado: %. Con restricción de crédito no se factura a crédito: pásalo a contado (requiere autorización con código)', array_to_string(reasons, ' · ');
    END IF;
    PERFORM public._pedido_use_code(p_code_id, p_pedido_id);
    v_override := true;
    p_override_note := COALESCE(NULLIF(btrim(COALESCE(p_override_note, '')), ''), 'Contado autorizado con código') || ' (restricción: ' || array_to_string(reasons, ' · ') || ')';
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
