-- Aviso de posibles pagos duplicados en los cobros POR CONFIRMAR (solo avisa; quien confirma decide):
--  · el comprobante es anterior a la fecha en que se importaron las facturas: el saldo importado pudo haber descontado ya ese pago en el otro sistema;
--  · el mismo cliente ya tiene otro cobro (no rechazado) por el mismo monto en los 45 días de alrededor.
CREATE OR REPLACE FUNCTION public.cobranza_pago_warnings()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; manage boolean;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RETURN '{}'::jsonb; END IF;
  manage := ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['cxc']::text[]);
  IF NOT manage THEN RETURN '{}'::jsonb; END IF;
  RETURN COALESCE((
    SELECT jsonb_object_agg(w.id::text, w.msgs) FROM (
      SELECT p.id, to_jsonb(array_remove(ARRAY[
          CASE WHEN p.proof_date IS NOT NULL AND imp.imported_at IS NOT NULL AND p.proof_date < (imp.imported_at AT TIME ZONE 'America/Caracas')::date THEN
            'El comprobante es del ' || to_char(p.proof_date, 'DD/MM/YYYY') || ', anterior a la importación de las facturas (' || to_char(imp.imported_at AT TIME ZONE 'America/Caracas', 'DD/MM/YYYY')
            || '): el saldo importado pudo haber descontado ya este pago en el otro sistema. Verifica allá antes de confirmar.' END,
          CASE WHEN dup.n > 0 THEN
            'Este cliente ya tiene ' || dup.n || ' cobro' || CASE WHEN dup.n = 1 THEN '' ELSE 's' END || ' por $' || trim(to_char(p.amount_usd, 'FM999999990.00')) || ' en esas fechas (' || dup.detail || '). Confirma que no es el mismo pago.' END
        ], NULL)) AS msgs
      FROM cobranza_pagos p
      JOIN cobranzas b ON b.id = p.cobranza_id
      LEFT JOIN LATERAL (
        SELECT min(x.created_at) AS imported_at FROM cuentas_por_cobrar x
         WHERE x.purchase_id LIKE 'IMPORT%'
           AND x.id IN (SELECT a.cuenta_id FROM cobranza_pago_aplicaciones a WHERE a.pago_id = p.id AND a.cuenta_id IS NOT NULL UNION SELECT b.cuenta_id)
      ) imp ON true
      LEFT JOIN LATERAL (
        SELECT count(*) AS n, string_agg(to_char(o.created_at AT TIME ZONE 'America/Caracas', 'DD/MM') || ' ' || o.status, ', ' ORDER BY o.created_at) AS detail
          FROM cobranza_pagos o JOIN cobranzas ob ON ob.id = o.cobranza_id
         WHERE b.client_id IS NOT NULL AND ob.client_id = b.client_id AND o.id <> p.id AND o.status <> 'rechazado'
           AND o.method NOT IN ('efectivo', 'saldo_favor') AND abs(o.amount_usd - p.amount_usd) < 0.01
           AND o.created_at BETWEEN p.created_at - interval '45 days' AND p.created_at + interval '45 days'
      ) dup ON true
      WHERE p.user_id = ctx.target_user_id AND p.status = 'por_confirmar' AND p.method NOT IN ('efectivo', 'saldo_favor')
    ) w WHERE jsonb_array_length(w.msgs) > 0), '{}'::jsonb);
END $function$;
REVOKE ALL ON FUNCTION public.cobranza_pago_warnings() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.cobranza_pago_warnings() TO authenticated;
