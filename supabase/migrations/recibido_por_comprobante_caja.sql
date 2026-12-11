-- Cambiar quién recibe en un movimiento de la Caja (el comprobante de retiro/ingreso). Solo cambia el nombre que sale en el comprobante.
CREATE OR REPLACE FUNCTION public.set_petty_cash_received_by(p_id bigint, p_name text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF NOT (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['cajachica']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF btrim(COALESCE(p_name, '')) = '' THEN RAISE EXCEPTION 'Escribe quién recibe'; END IF;
  UPDATE petty_cash_movements SET received_by = btrim(p_name) WHERE id = p_id AND user_id = ctx.target_user_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Movimiento no encontrado'; END IF;
END $function$;
GRANT EXECUTE ON FUNCTION public.set_petty_cash_received_by(bigint, text) TO authenticated;
