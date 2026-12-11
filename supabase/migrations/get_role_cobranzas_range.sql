-- get_role_cobranzas() trae como máximo las 800 cobranzas más recientes (ORDER BY created_at DESC LIMIT 800),
-- para que las pantallas que solo necesitan "lo reciente" (dashboards, reportes, etc.) no se vuelvan lentas.
-- Pero cuando ya hay más de 800 cobros desde el inicio del rango elegido, Cobranza filtrando por fecha en la
-- pestaña "Todos"/"Aprobados" no ve nada antes del corte de esas 800 -- ni siquiera llegan a la app, así que el
-- filtro de fecha no tiene nada que mostrar. Esta función trae un rango de fechas específico, sin ese límite,
-- para que la pantalla la use solo cuando hay un filtro de fecha activo (el resto de la app sigue usando la de siempre).
CREATE OR REPLACE FUNCTION public.get_role_cobranzas_range(p_from date, p_to date)
 RETURNS TABLE(pago_id bigint, cobranza_id bigint, cuenta_id bigint, sale_number integer, client_id bigint, client_name text, seller_id bigint, seller_name text, method text, currency text, amount numeric, rate numeric, amount_usd numeric, photos text[], status text, note text, created_at timestamp with time zone, reviewed_at timestamp with time zone, reject_reason text, invoice_total numeric, invoice_paid numeric, reference text, proof_date date, detected_amount numeric, mismatch boolean, authorized_note text, invoices jsonb, credit_usd numeric, sender_name text, method_id integer, method_label text, account_id integer, account_label text, source_pago_id bigint, excess_applied jsonb, payment_type text)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
#variable_conflict use_column
DECLARE ctx record; manage boolean;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.seller_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RETURN; END IF;
  manage := ctx.role <> 'vendedor' AND (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['cxc']::text[]));
  IF NOT manage AND ctx.role <> 'vendedor' THEN RETURN; END IF;
  RETURN QUERY
  SELECT p.id, b.id, COALESCE(b.cuenta_id, 0), x.sale_number, b.client_id, COALESCE(cl.name, x.client_name), b.seller_id, s.name,
         p.method, p.currency, p.amount, p.rate, p.amount_usd, p.photos, p.status, b.note, p.created_at, p.reviewed_at, p.reject_reason,
         x.total_amount, x.paid_amount, p.reference, p.proof_date, p.detected_amount, p.mismatch, p.authorized_note,
         (SELECT jsonb_agg(jsonb_build_object('cuenta_id', a.cuenta_id, 'sale_number', x2.sale_number, 'usd', a.amount_usd) ORDER BY a.id)
            FROM cobranza_pago_aplicaciones a JOIN cuentas_por_cobrar x2 ON x2.id = a.cuenta_id WHERE a.pago_id = p.id AND a.cuenta_id IS NOT NULL),
         GREATEST(COALESCE((SELECT sum(a.amount_usd) FROM cobranza_pago_aplicaciones a WHERE a.pago_id = p.id AND a.cuenta_id IS NULL), 0)
           - COALESCE((SELECT sum(c2.amount_usd) FROM cobranza_pagos c2 WHERE c2.source_pago_id = p.id), 0), 0),
         p.sender_name, p.method_id, CASE WHEN p.source_pago_id IS NOT NULL THEN 'Excedente de pago' ELSE pm.label END, p.account_id, pa.label,
         p.source_pago_id,
         (SELECT jsonb_agg(jsonb_build_object('cuenta_id', b3.cuenta_id, 'sale_number', x3.sale_number, 'usd', c3.amount_usd) ORDER BY c3.id)
            FROM cobranza_pagos c3 JOIN cobranzas b3 ON b3.id = c3.cobranza_id JOIN cuentas_por_cobrar x3 ON x3.id = b3.cuenta_id WHERE c3.source_pago_id = p.id),
         COALESCE(x.payment_type, 'credito')
  FROM cobranza_pagos p
  LEFT JOIN payment_methods pm ON pm.id = p.method_id
  LEFT JOIN payment_accounts pa ON pa.id = p.account_id
  JOIN cobranzas b ON b.id = p.cobranza_id
  LEFT JOIN cuentas_por_cobrar x ON x.id = b.cuenta_id
  LEFT JOIN clients cl ON cl.id = b.client_id
  LEFT JOIN sellers s ON s.id = b.seller_id
  WHERE p.user_id = ctx.target_user_id AND (manage OR b.seller_id = ctx.seller_id OR b.client_id IN (SELECT c.id FROM clients c WHERE c.user_id = ctx.target_user_id AND c.seller_id = ctx.seller_id))
    AND p.created_at >= p_from AND p.created_at < (p_to + 1)
  ORDER BY p.created_at DESC;
END; $function$
;
GRANT EXECUTE ON FUNCTION public.get_role_cobranzas_range(date, date) TO authenticated;
