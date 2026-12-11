-- Un abono a una factura de importación puede salir en dólares (Zelle, Trading Group LLC, etc.) aunque el
-- proveedor lleve su propia cuenta en pesos colombianos. Esto no cambia el pago en sí (sigue siendo el monto
-- real en dólares que salió), pero permite anotar, solo como dato informativo para reconciliar con el
-- proveedor, a cuántos pesos y a qué tasa equivalía ese abono (la tasa puede variar de un abono a otro, a
-- diferencia de la tasa única de la factura).

ALTER TABLE public.import_payments ADD COLUMN IF NOT EXISTS cop_note_amount numeric;
ALTER TABLE public.import_payments ADD COLUMN IF NOT EXISTS cop_note_rate numeric;

CREATE OR REPLACE FUNCTION public.set_import_payment_cop_note(p_id bigint, p_cop_amount numeric, p_cop_rate numeric)
 RETURNS void LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR NOT (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['compras']::text[])) THEN
    RAISE EXCEPTION 'No autorizado';
  END IF;
  UPDATE import_payments p SET cop_note_amount = p_cop_amount, cop_note_rate = p_cop_rate
   FROM imports i WHERE p.import_id = i.id AND p.id = p_id AND i.user_id = ctx.target_user_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Pago no encontrado'; END IF;
END $function$;
GRANT EXECUTE ON FUNCTION public.set_import_payment_cop_note(bigint, numeric, numeric) TO authenticated;
