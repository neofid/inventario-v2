-- Hoy no hay forma de dejar una nota en un movimiento de Bancos ya registrado (p. ej. para aclarar que una
-- comisión cargada tarde en realidad pertenece a un mes anterior, antes de sincronizarla en Contabilidad).
-- Esta función deja editar la nota de cualquier movimiento propio, sin tocar nada más del movimiento.
CREATE OR REPLACE FUNCTION public.update_bank_movement_note(p_id bigint, p_note text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR NOT (ctx.role IN ('admin', 'oficina') OR can_access_owner(ctx.target_user_id, ARRAY['cajachica']::text[])) THEN
    RAISE EXCEPTION 'No autorizado';
  END IF;
  UPDATE bank_movements SET notes = NULLIF(btrim(COALESCE(p_note, '')), '') WHERE id = p_id AND user_id = ctx.target_user_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Movimiento no encontrado'; END IF;
END; $function$;
REVOKE ALL ON FUNCTION public.update_bank_movement_note(bigint, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.update_bank_movement_note(bigint, text) TO authenticated;
