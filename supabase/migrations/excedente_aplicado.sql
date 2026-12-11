-- Excedente de un pago que se aplica solo a otra factura del cliente: ya no se muestra como "Saldo a favor".
-- Cada abono automático queda ligado al pago de origen (source_pago_id) y se muestra como "Excedente de pago", indicando a qué pedido fue.
-- "Saldo a favor" queda solo para lo que realmente sobra (crédito que espera al siguiente pedido).
ALTER TABLE public.cobranza_pagos ADD COLUMN IF NOT EXISTS source_pago_id bigint;

DROP FUNCTION IF EXISTS public.apply_client_credit(bigint);
CREATE OR REPLACE FUNCTION public.apply_client_credit(p_client bigint, p_source bigint DEFAULT NULL)
 RETURNS numeric
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
       DECLARE v_cid bigint; cu record; v_uid uuid; v_credit numeric; v_pend numeric; v_bal numeric; v_take numeric; v_total numeric := 0;
       BEGIN
         SELECT target_user_id INTO v_uid FROM role_ctx WHERE account_id = auth.uid() AND active;
         IF v_uid IS NULL OR p_client IS NULL THEN RETURN 0; END IF;
         FOR cu IN SELECT * FROM cuentas_por_cobrar WHERE user_id = v_uid AND client_id = p_client AND status IN ('pendiente', 'parcial') ORDER BY issue_date, id LOOP
           SELECT COALESCE(sum(amount_usd), 0) INTO v_credit FROM client_credits WHERE user_id = v_uid AND client_id = p_client;
           EXIT WHEN v_credit <= 0.004;
           SELECT COALESCE(sum(a.amount_usd), 0) INTO v_pend FROM cobranza_pago_aplicaciones a JOIN cobranza_pagos p ON p.id = a.pago_id
            WHERE a.cuenta_id = cu.id AND p.status = 'por_confirmar';
           v_bal := (cu.total_amount - cu.paid_amount) - v_pend;
           v_take := round(least(v_credit, v_bal), 2);
           IF v_take > 0.004 THEN
             v_cid := register_cobranza_office(ARRAY[cu.id], jsonb_build_array(jsonb_build_object('method', 'saldo_favor', 'currency', 'USD', 'amount', v_take, 'photos', '[]'::jsonb)), 'Saldo a favor aplicado automáticamente');
             IF p_source IS NOT NULL THEN UPDATE cobranza_pagos SET source_pago_id = p_source WHERE cobranza_id = v_cid AND method = 'saldo_favor'; END IF;
             v_total := v_total + v_take;
           END IF;
         END LOOP;
         RETURN v_total;
       END; $function$;

CREATE OR REPLACE FUNCTION public.trg_apply_credit_on_exceso() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
BEGIN
  IF NEW.kind = 'exceso' THEN
    BEGIN PERFORM apply_client_credit(NEW.client_id, NEW.pago_id); EXCEPTION WHEN OTHERS THEN NULL; END;
  END IF;
  RETURN NEW;
END $$;

-- los abonos automáticos que ya existían (nota "Saldo a favor aplicado automáticamente") se ligan al último excedente del cliente anterior a ellos
UPDATE public.cobranza_pagos p SET source_pago_id = (
    SELECT c.pago_id FROM client_credits c JOIN cobranzas bb ON bb.id = p.cobranza_id
     WHERE c.kind = 'exceso' AND c.client_id = bb.client_id AND c.user_id = p.user_id AND c.pago_id IS NOT NULL AND c.pago_id <> p.id AND c.created_at <= p.created_at
     ORDER BY c.created_at DESC LIMIT 1)
 WHERE p.method = 'saldo_favor' AND p.source_pago_id IS NULL
   AND EXISTS (SELECT 1 FROM cobranzas b WHERE b.id = p.cobranza_id AND b.note = 'Saldo a favor aplicado automáticamente');

DROP FUNCTION IF EXISTS public.get_role_cobranzas();
CREATE OR REPLACE FUNCTION public.get_role_cobranzas()
 RETURNS TABLE(pago_id bigint, cobranza_id bigint, cuenta_id bigint, sale_number integer, client_id bigint, client_name text, seller_id bigint, seller_name text, method text, currency text, amount numeric, rate numeric, amount_usd numeric, photos text[], status text, note text, created_at timestamp with time zone, reviewed_at timestamp with time zone, reject_reason text, invoice_total numeric, invoice_paid numeric, reference text, proof_date date, detected_amount numeric, mismatch boolean, authorized_note text, invoices jsonb, credit_usd numeric, sender_name text, method_id integer, method_label text, account_id integer, account_label text, source_pago_id bigint, excess_applied jsonb)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
#variable_conflict use_column
DECLARE ctx record; manage boolean;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.seller_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RETURN; END IF;
  manage := ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['cxc']::text[]);
  IF NOT manage AND ctx.role <> 'vendedor' THEN RETURN; END IF;
  RETURN QUERY
  SELECT p.id, b.id, b.cuenta_id, x.sale_number, b.client_id, COALESCE(cl.name, x.client_name), b.seller_id, s.name,
         p.method, p.currency, p.amount, p.rate, p.amount_usd, p.photos, p.status, b.note, p.created_at, p.reviewed_at, p.reject_reason,
         x.total_amount, x.paid_amount, p.reference, p.proof_date, p.detected_amount, p.mismatch, p.authorized_note,
         (SELECT jsonb_agg(jsonb_build_object('cuenta_id', a.cuenta_id, 'sale_number', x2.sale_number, 'usd', a.amount_usd) ORDER BY a.id)
            FROM cobranza_pago_aplicaciones a JOIN cuentas_por_cobrar x2 ON x2.id = a.cuenta_id WHERE a.pago_id = p.id AND a.cuenta_id IS NOT NULL),
         GREATEST(COALESCE((SELECT sum(a.amount_usd) FROM cobranza_pago_aplicaciones a WHERE a.pago_id = p.id AND a.cuenta_id IS NULL), 0)
           - COALESCE((SELECT sum(c2.amount_usd) FROM cobranza_pagos c2 WHERE c2.source_pago_id = p.id), 0), 0),
         p.sender_name, p.method_id, CASE WHEN p.source_pago_id IS NOT NULL THEN 'Excedente de pago' ELSE pm.label END, p.account_id, pa.label,
         p.source_pago_id,
         (SELECT jsonb_agg(jsonb_build_object('cuenta_id', b3.cuenta_id, 'sale_number', x3.sale_number, 'usd', c3.amount_usd) ORDER BY c3.id)
            FROM cobranza_pagos c3 JOIN cobranzas b3 ON b3.id = c3.cobranza_id JOIN cuentas_por_cobrar x3 ON x3.id = b3.cuenta_id WHERE c3.source_pago_id = p.id)
  FROM cobranza_pagos p
  LEFT JOIN payment_methods pm ON pm.id = p.method_id
  LEFT JOIN payment_accounts pa ON pa.id = p.account_id
  JOIN cobranzas b ON b.id = p.cobranza_id
  JOIN cuentas_por_cobrar x ON x.id = b.cuenta_id
  LEFT JOIN clients cl ON cl.id = b.client_id
  LEFT JOIN sellers s ON s.id = b.seller_id
  WHERE p.user_id = ctx.target_user_id AND (manage OR b.seller_id = ctx.seller_id)
  ORDER BY p.created_at DESC
  LIMIT 800;
END; $function$;
GRANT EXECUTE ON FUNCTION public.get_role_cobranzas() TO authenticated;
