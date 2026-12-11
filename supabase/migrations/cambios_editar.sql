-- Cambios: para poder "editar" uno (por ejemplo, cuando se equivocaron al escribir la tasa), la pantalla
-- necesita saber exactamente de dónde salía y a dónde entraba el dinero (kind + account_id), no solo la
-- etiqueta ya armada. get_cambios ahora también devuelve from_kind/from_account_id/to_kind/to_account_id.
-- La corrección en sí no necesita una función nueva: se anula el cambio original (void_cambio, que ya existía)
-- y se registra uno nuevo con los datos corregidos (create_cambio, que ya existía) — igual que el patrón que
-- ya se usa en Compras/Importaciones para corregir un pago.

CREATE OR REPLACE FUNCTION public.get_cambios()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
       DECLARE ctx record;
       BEGIN
         SELECT ra.role, ra.target_user_id, ra.display_name INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
         IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
         IF NOT (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['cajachica']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;
         RETURN COALESCE((SELECT jsonb_agg(jsonb_build_object('id', k.id, 'created_at', k.created_at, 'movement_date', k.movement_date,
                   'from_label', cambio_leg_label(k.from_kind, k.from_account_id, k.from_currency), 'from_kind', k.from_kind, 'from_account_id', k.from_account_id, 'from_currency', k.from_currency, 'from_amount', k.from_amount,
                   'to_label', cambio_leg_label(k.to_kind, k.to_account_id, k.to_currency), 'to_kind', k.to_kind, 'to_account_id', k.to_account_id, 'to_currency', k.to_currency, 'to_amount', k.to_amount,
                   'rate', k.rate, 'commission', k.commission, 'commission_side', k.commission_side, 'note', k.note, 'voided', k.voided, 'by', k.created_by_name, 'delivered_by', k.delivered_by, 'received_by', k.received_by, 'approved_by', k.approved_by)
                   ORDER BY k.id DESC)
                 FROM (SELECT * FROM cambios WHERE user_id = ctx.target_user_id ORDER BY id DESC LIMIT 1000) k), '[]'::jsonb);
       END; $function$
;
