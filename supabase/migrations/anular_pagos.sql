
-- Anular un pago o un abono registrado por error (a otra factura, a otro vendedor, con otro monto...). Solo administrador o quien tenga el permiso
-- "cobranza_anular" (el rol Cobranza lo tiene). No se borra nada: el pago queda marcado como anulado, en Caja el ingreso se compensa con un retiro
-- y cada anulación guarda un registro completo (quién, cuándo, por qué y cómo estaba).
ALTER TABLE public.cobranza_pagos ADD COLUMN IF NOT EXISTS voided_at timestamptz;
ALTER TABLE public.cobranza_pagos ADD COLUMN IF NOT EXISTS voided_by uuid;

CREATE TABLE IF NOT EXISTS public.cobranza_anulaciones (
  id bigserial PRIMARY KEY,
  user_id uuid NOT NULL,
  pago_id bigint,
  abono_id bigint,
  reason text NOT NULL,
  voided_by uuid,
  voided_by_name text,
  voided_at timestamptz NOT NULL DEFAULT now(),
  snapshot jsonb NOT NULL
);
ALTER TABLE public.cobranza_anulaciones ENABLE ROW LEVEL SECURITY;

CREATE OR REPLACE FUNCTION public.can_void_pagos()
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
  SELECT EXISTS (SELECT 1 FROM role_ctx c WHERE c.account_id = auth.uid() AND c.active AND c.role = 'admin')
      OR EXISTS (SELECT 1 FROM role_accounts r
                 LEFT JOIN role_templates t ON t.target_user_id = r.target_user_id AND t.role = r.role
                 WHERE r.account_id = auth.uid() AND r.active AND 'cobranza_anular' = ANY(COALESCE(r.modules, t.modules)))
$function$;

CREATE OR REPLACE FUNCTION public.void_cobranza_pago(p_pago_id bigint, p_reason text)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE ctx record; pg record; b record; cm record; snap jsonb; v_name text; exc numeric; bal numeric; v_receipt integer;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.display_name INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR NOT can_void_pagos() THEN RAISE EXCEPTION 'No tienes permiso para anular pagos'; END IF;
  IF COALESCE(btrim(p_reason), '') = '' THEN RAISE EXCEPTION 'Escribe el motivo de la anulación'; END IF;
  SELECT * INTO pg FROM cobranza_pagos WHERE id = p_pago_id AND user_id = ctx.target_user_id;
  IF pg IS NULL THEN RAISE EXCEPTION 'Pago no encontrado'; END IF;
  IF pg.status = 'rechazado' THEN RAISE EXCEPTION 'Este pago ya está anulado o rechazado'; END IF;
  SELECT * INTO b FROM cobranzas WHERE id = pg.cobranza_id;
  v_name := COALESCE(ctx.display_name, 'Administrador');

  snap := jsonb_build_object(
    'pago', to_jsonb(pg), 'cobranza', to_jsonb(b),
    'aplicaciones', COALESCE((SELECT jsonb_agg(to_jsonb(a)) FROM cobranza_pago_aplicaciones a WHERE a.pago_id = pg.id), '[]'::jsonb),
    'abonos', COALESCE((SELECT jsonb_agg(to_jsonb(x)) FROM cpc_abonos x
                         WHERE x.id IN (SELECT abono_id FROM cobranza_pago_aplicaciones WHERE pago_id = pg.id AND abono_id IS NOT NULL
                                        UNION SELECT pg.abono_id WHERE pg.abono_id IS NOT NULL)), '[]'::jsonb),
    'creditos', COALESCE((SELECT jsonb_agg(to_jsonb(c)) FROM client_credits c WHERE c.pago_id = pg.id), '[]'::jsonb),
    'caja_movimiento', (SELECT to_jsonb(m) FROM petty_cash_movements m WHERE m.id = pg.caja_movement_id),
    'facturas', COALESCE((SELECT jsonb_agg(jsonb_build_object('cuenta_id', x.id, 'pedido', x.sale_number, 'pagado_antes', x.paid_amount, 'estado_antes', x.status))
                           FROM cuentas_por_cobrar x WHERE x.id IN (SELECT cuenta_id FROM cobranza_pago_aplicaciones WHERE pago_id = pg.id AND cuenta_id IS NOT NULL) OR x.id = b.cuenta_id), '[]'::jsonb));

  -- si el excedente de este pago ya se usó en otro cobro, primero hay que anular ese cobro
  SELECT COALESCE(sum(amount_usd), 0) INTO exc FROM client_credits WHERE pago_id = pg.id AND kind = 'exceso';
  IF exc > 0 THEN
    SELECT COALESCE(sum(amount_usd), 0) INTO bal FROM client_credits WHERE client_id = b.client_id AND user_id = pg.user_id;
    IF bal < exc - 0.005 THEN RAISE EXCEPTION 'El saldo a favor que dejó este pago ya se usó en otro cobro. Anula primero ese cobro'; END IF;
  END IF;

  PERFORM cobranza_reverse_pago(pg.id);                 -- se quitan los abonos y las facturas recuperan su saldo
  DELETE FROM client_credits WHERE pago_id = pg.id;     -- excedente que dejó o saldo a favor que usó este pago

  -- efectivo ya recibido en Caja: el ingreso se compensa con un retiro (no se borra el ingreso)
  IF pg.caja_movement_id IS NOT NULL THEN
    SELECT * INTO cm FROM petty_cash_movements WHERE id = pg.caja_movement_id;
    IF cm.id IS NOT NULL THEN
      INSERT INTO petty_cash_receipt_counters (user_id, last_number) VALUES (pg.user_id, 1)
        ON CONFLICT (user_id) DO UPDATE SET last_number = petty_cash_receipt_counters.last_number + 1 RETURNING last_number INTO v_receipt;
      INSERT INTO petty_cash_movements (user_id, type, currency, amount, concept, seller_id, delivered_by, received_by, exchange_rate, receipt_number, movement_date)
      VALUES (pg.user_id, 'retiro', cm.currency, cm.amount,
              'Anulación del ingreso N° ' || lpad(COALESCE(cm.receipt_number, 0)::text, 4, '0') || ' (cobro anulado por ' || v_name || ': ' || btrim(p_reason) || ')',
              cm.seller_id, v_name, COALESCE(cm.delivered_by, 'Vendedor'), cm.exchange_rate, v_receipt, current_date);
    END IF;
  END IF;

  -- el movimiento en Bancos (si lo hay) pasa solo a "rechazado" con el estado del pago
  UPDATE cobranza_pagos SET status = 'rechazado', abono_id = NULL, reject_reason = 'ANULADO por ' || v_name || ': ' || btrim(p_reason),
         voided_at = now(), voided_by = auth.uid(), reviewed_by = auth.uid(), reviewed_at = now() WHERE id = pg.id;
  INSERT INTO cobranza_anulaciones (user_id, pago_id, reason, voided_by, voided_by_name, snapshot)
  VALUES (pg.user_id, pg.id, btrim(p_reason), auth.uid(), v_name, snap);
  RETURN jsonb_build_object('ok', true, 'pago_id', pg.id);
END $function$;

-- Anular un abono: si viene de un pago, se anula el pago completo; si es un abono manual, se quita con su registro.
CREATE OR REPLACE FUNCTION public.void_cpc_abono(p_abono_id bigint, p_reason text)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE ctx record; v_pago bigint; ab record; v_name text;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.display_name INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR NOT can_void_pagos() THEN RAISE EXCEPTION 'No tienes permiso para anular abonos'; END IF;
  IF COALESCE(btrim(p_reason), '') = '' THEN RAISE EXCEPTION 'Escribe el motivo de la anulación'; END IF;
  SELECT a.* INTO ab FROM cpc_abonos a JOIN cuentas_por_cobrar x ON x.id = a.cuenta_id WHERE a.id = p_abono_id AND x.user_id = ctx.target_user_id;
  IF ab IS NULL THEN RAISE EXCEPTION 'Abono no encontrado'; END IF;
  SELECT pago_id INTO v_pago FROM cobranza_pago_aplicaciones WHERE abono_id = p_abono_id LIMIT 1;
  IF v_pago IS NULL THEN SELECT id INTO v_pago FROM cobranza_pagos WHERE abono_id = p_abono_id LIMIT 1; END IF;
  IF v_pago IS NOT NULL THEN RETURN void_cobranza_pago(v_pago, p_reason); END IF;
  v_name := COALESCE(ctx.display_name, 'Administrador');
  INSERT INTO cobranza_anulaciones (user_id, abono_id, reason, voided_by, voided_by_name, snapshot)
  VALUES (ctx.target_user_id, p_abono_id, btrim(p_reason), auth.uid(), v_name,
          jsonb_build_object('abono', to_jsonb(ab), 'factura', (SELECT jsonb_build_object('cuenta_id', x.id, 'pedido', x.sale_number, 'pagado_antes', x.paid_amount, 'estado_antes', x.status)
                                                                 FROM cuentas_por_cobrar x WHERE x.id = ab.cuenta_id)));
  PERFORM reverse_cpc_abono(p_abono_id);
  RETURN jsonb_build_object('ok', true, 'abono_id', p_abono_id);
END $function$;

-- El rol Cobranza puede anular (con respaldo de cómo estaba).
CREATE TABLE IF NOT EXISTS public.role_templates_bak_anular AS SELECT *, now() AS saved_at FROM public.role_templates;
UPDATE public.role_templates SET modules = array_append(modules, 'cobranza_anular')
 WHERE label = 'Cobranza' AND custom AND NOT ('cobranza_anular' = ANY(modules));
