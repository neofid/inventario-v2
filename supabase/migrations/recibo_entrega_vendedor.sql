-- El vendedor puede ver y reimprimir los recibos de SUS propias entregas de efectivo (Oficina/Caja siguen viendo todas).
-- Recibo de la entrega de efectivo de un vendedor a Cobranza: cliente, facturas que abona, dólares y pesos entregados (solo monto),
-- saldo que le queda por pagar al cliente y el número de ingreso de Caja de cada cobro. Se imprime al recibir o después.
CREATE OR REPLACE FUNCTION public.get_entrega_receipt(p_entrega_id bigint)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE ctx record; manage boolean; e record; v_sname text; v_rname text; v_lines jsonb;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.seller_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
  manage := ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['cxc', 'cajachica']::text[]);
  IF NOT manage AND NOT (ctx.role = 'vendedor' AND ctx.seller_id IS NOT NULL) THEN RAISE EXCEPTION 'No autorizado'; END IF;
  SELECT * INTO e FROM cobranza_entregas WHERE id = p_entrega_id AND user_id = ctx.target_user_id;
  IF e IS NULL OR (NOT manage AND e.seller_id IS DISTINCT FROM ctx.seller_id) THEN RAISE EXCEPTION 'Entrega no encontrada'; END IF;
  SELECT name INTO v_sname FROM sellers WHERE id = e.seller_id;
  SELECT display_name INTO v_rname FROM role_ctx WHERE account_id = e.received_by AND target_user_id = ctx.target_user_id LIMIT 1;

  SELECT COALESCE(jsonb_agg(l ORDER BY l->>'client_name', (l->>'pago_id')::bigint), '[]'::jsonb) INTO v_lines FROM (
    SELECT jsonb_build_object(
      'pago_id', p.id,
      'client_id', b.client_id,
      'client_name', COALESCE(cl.name, x0.client_name, 'Cliente'),
      'currency', p.currency,
      'amount', p.amount,
      'ingreso', m.receipt_number,
      'facturas', COALESCE((SELECT jsonb_agg(jsonb_build_object('sale_number', x.sale_number, 'aplicado_usd', a.amount_usd,
                                                              'saldo', GREATEST(x.total_amount - x.paid_amount, 0)) ORDER BY a.id)
                              FROM cobranza_pago_aplicaciones a JOIN cuentas_por_cobrar x ON x.id = a.cuenta_id
                             WHERE a.pago_id = p.id AND a.cuenta_id IS NOT NULL), '[]'::jsonb),
      'saldo_cliente', COALESCE((SELECT sum(GREATEST(c.total_amount - c.paid_amount, 0)) FROM cuentas_por_cobrar c
                                   WHERE c.user_id = p.user_id AND c.client_id IS NOT NULL AND c.client_id = b.client_id), 0)
    ) AS l
    FROM cobranza_pagos p
    JOIN cobranzas b ON b.id = p.cobranza_id
    LEFT JOIN clients cl ON cl.id = b.client_id
    LEFT JOIN cuentas_por_cobrar x0 ON x0.id = b.cuenta_id
    LEFT JOIN petty_cash_movements m ON m.id = p.caja_movement_id
    WHERE p.entrega_id = e.id AND p.user_id = ctx.target_user_id
  ) q;

  RETURN jsonb_build_object(
    'entrega_id', e.id, 'created_at', e.created_at, 'seller', COALESCE(v_sname, 'Vendedor'), 'received_by', COALESCE(v_rname, 'Cobranza'),
    'expected', e.expected, 'counted', e.counted, 'change_cop', e.change_cop, 'change_usd', e.change_usd, 'note', e.note,
    'lines', v_lines,
    'vuelto_ingresos', COALESCE((SELECT jsonb_agg(jsonb_build_object('type', mm.type, 'currency', mm.currency, 'amount', mm.amount, 'ingreso', mm.receipt_number) ORDER BY mm.id)
                                   FROM petty_cash_movements mm WHERE mm.entrega_id = e.id AND mm.id NOT IN (SELECT caja_movement_id FROM cobranza_pagos WHERE entrega_id = e.id AND caja_movement_id IS NOT NULL)), '[]'::jsonb));
END $$;
REVOKE ALL ON FUNCTION public.get_entrega_receipt(bigint) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_entrega_receipt(bigint) TO authenticated;

-- lista de las últimas entregas (para reimprimir el recibo)
CREATE OR REPLACE FUNCTION public.get_entregas_recientes(p_limit int DEFAULT 40)
RETURNS TABLE(entrega_id bigint, created_at timestamptz, seller text, received_by text, expected jsonb, counted jsonb, cobros bigint)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE ctx record; manage boolean;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.seller_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RETURN; END IF;
  manage := ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['cxc', 'cajachica']::text[]);
  IF NOT manage AND NOT (ctx.role = 'vendedor' AND ctx.seller_id IS NOT NULL) THEN RETURN; END IF;
  RETURN QUERY
  SELECT e.id, e.created_at, COALESCE(s.name, 'Vendedor'),
         COALESCE((SELECT r.display_name FROM role_ctx r WHERE r.account_id = e.received_by AND r.target_user_id = ctx.target_user_id LIMIT 1), 'Cobranza'),
         e.expected, e.counted, (SELECT count(*) FROM cobranza_pagos p WHERE p.entrega_id = e.id)
    FROM cobranza_entregas e LEFT JOIN sellers s ON s.id = e.seller_id
   WHERE e.user_id = ctx.target_user_id AND (manage OR e.seller_id = ctx.seller_id)
   ORDER BY e.id DESC LIMIT GREATEST(1, LEAST(COALESCE(p_limit, 40), 200));
END $$;
REVOKE ALL ON FUNCTION public.get_entregas_recientes(int) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_entregas_recientes(int) TO authenticated;
