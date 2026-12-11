-- Consultar las correcciones hechas a un pago mientras estaba en tránsito o por confirmar (motivo, quién, cuándo, antes y después).
CREATE OR REPLACE FUNCTION public.get_pago_edits(p_pago_ids bigint[])
RETURNS TABLE(pago_id bigint, reason text, edited_by_name text, edited_at timestamptz, old_amount numeric, new_amount numeric, currency text)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE ctx record; manage boolean;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.seller_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RETURN; END IF;
  manage := ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['cxc']::text[]);
  IF NOT manage AND ctx.role <> 'vendedor' THEN RETURN; END IF;
  RETURN QUERY
  SELECT e.pago_id, e.reason,
         COALESCE((SELECT r.display_name FROM role_ctx r WHERE r.account_id = e.edited_by AND r.target_user_id = ctx.target_user_id LIMIT 1), 'Usuario'),
         e.edited_at, (e.before->>'amount')::numeric, (e.after->>'amount')::numeric, p.currency
    FROM cobranza_pago_edits e
    JOIN cobranza_pagos p ON p.id = e.pago_id
    JOIN cobranzas b ON b.id = p.cobranza_id
   WHERE e.pago_id = ANY(p_pago_ids) AND p.user_id = ctx.target_user_id AND (manage OR b.seller_id = ctx.seller_id)
   ORDER BY e.edited_at;
END $$;
REVOKE ALL ON FUNCTION public.get_pago_edits(bigint[]) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_pago_edits(bigint[]) TO authenticated;
