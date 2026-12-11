-- Conciliación del estado de cuenta con la cobranza: la comisión que el banco cobra por recibir
-- (COMIS. CR.I OB REC, COM. PAGO MOVIL) se asigna al cobro correspondiente.
-- Solo Cobranza (cxc / cobranza) y administradores.

CREATE TABLE IF NOT EXISTS public.banco_extracto_lineas (
  id bigserial PRIMARY KEY,
  user_id uuid NOT NULL,
  banco text NOT NULL,
  referencia text NOT NULL,
  fecha date NOT NULL,
  descripcion text,
  importe numeric NOT NULL,
  saldo numeric,
  tipo text NOT NULL,                -- 'ingreso' | 'comision'
  pago_id bigint,
  par_referencia text,
  by_name text,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (user_id, banco, referencia)
);
ALTER TABLE public.banco_extracto_lineas ENABLE ROW LEVEL SECURITY;

CREATE OR REPLACE FUNCTION public.conciliacion_owner()
 RETURNS uuid LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR NOT (ctx.role = 'admin' OR can_access_owner(ctx.target_user_id, ARRAY['cobranza', 'cxc']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;
  RETURN ctx.target_user_id;
END $function$;

-- p_lines: [{fecha 'YYYY-MM-DD', ref, desc, importe, saldo}] del estado de cuenta; p_accounts: cuentas de Pagos del mismo banco.
-- Devuelve, por cada ingreso que trae su línea de comisión, con qué cobro se empareja y en qué estado queda.
CREATE OR REPLACE FUNCTION public.conciliar_extracto_preview(p_banco text, p_accounts integer[], p_lines jsonb)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE v_owner uuid := conciliacion_owner(); res jsonb := '[]'::jsonb; i record; c record; cand jsonb; n int; same int; pg record; st text; nota text; pct numeric;
BEGIN
  FOR i IN
    SELECT (l ->> 'ref') AS ref, (l ->> 'fecha')::date AS fecha, l ->> 'desc' AS descr, (l ->> 'importe')::numeric AS importe
      FROM jsonb_array_elements(p_lines) l
     WHERE (l ->> 'importe')::numeric > 0 AND btrim(l ->> 'desc') ~* '^(CR\.I/REC|DR OB)'
     ORDER BY (l ->> 'fecha')::date, (l ->> 'ref')::bigint
  LOOP
    SELECT (l ->> 'ref') AS ref, l ->> 'desc' AS descr, -(l ->> 'importe')::numeric AS monto INTO c
      FROM jsonb_array_elements(p_lines) l
     WHERE (l ->> 'ref')::bigint = i.ref::bigint + 1 AND (l ->> 'fecha')::date = i.fecha
       AND btrim(l ->> 'desc') ~* '^(COMIS\. CR\.I OB REC|COM\. PAGO MOVIL)' AND (l ->> 'importe')::numeric < 0
     LIMIT 1;
    CONTINUE WHEN c IS NULL;
    pct := round(c.monto / NULLIF(i.importe, 0) * 100, 3);
    nota := CASE WHEN pct < 1.4 OR pct > 1.6 THEN 'La comisión es ' || pct || ' % del ingreso (lo normal es 1,5 %)' END;

    SELECT count(*) INTO same FROM jsonb_array_elements(p_lines) l WHERE (l ->> 'importe')::numeric = i.importe AND btrim(l ->> 'desc') ~* '^(CR\.I/REC|DR OB)';
    SELECT COALESCE(jsonb_agg(jsonb_build_object('pago_id', p.id, 'cliente', COALESCE(m.client_name, ''), 'factura', m.sale_number, 'fecha', m.movement_date, 'comision', p.commission, 'monto', p.amount) ORDER BY m.movement_date), '[]'::jsonb), count(*)
      INTO cand, n
      FROM cobranza_pagos p JOIN bank_movements m ON m.pago_id = p.id AND m.type = 'ingreso'
     WHERE p.user_id = v_owner AND m.payment_account_id = ANY (p_accounts) AND m.currency = 'VES'
       AND p.voided_at IS NULL AND p.status <> 'rechazado' AND m.status <> 'rechazado'
       AND abs(p.amount - i.importe) < 0.01 AND m.movement_date BETWEEN i.fecha - 3 AND i.fecha + 3;

    IF EXISTS (SELECT 1 FROM banco_extracto_lineas WHERE user_id = v_owner AND banco = p_banco AND referencia = i.ref) THEN
      st := 'ya_importada';
    ELSIF n = 0 THEN st := 'sin_cobro';
    ELSIF n = 1 AND same = 1 THEN
      SELECT * INTO pg FROM cobranza_pagos WHERE id = (cand -> 0 ->> 'pago_id')::bigint;
      IF COALESCE(pg.commission, 0) = 0 THEN st := 'listo';
      ELSIF abs(pg.commission - c.monto) < 0.01 THEN st := 'ya_aplicada';
      ELSE st := 'dudoso'; nota := COALESCE(nota || '. ', '') || 'El cobro ya tiene una comisión distinta (Bs ' || pg.commission || ')'; END IF;
    ELSE st := 'dudoso'; nota := COALESCE(nota || '. ', '') || 'Hay más de un cobro posible para este monto: elige cuál es';
    END IF;

    res := res || jsonb_build_object('ref', i.ref, 'fecha', i.fecha, 'descripcion', btrim(i.descr), 'importe', i.importe, 'comision_ref', c.ref, 'comision_desc', btrim(c.descr),
                                     'comision', c.monto, 'pct', pct, 'estado', st, 'nota', nota, 'candidatos', cand);
  END LOOP;
  RETURN jsonb_build_object('items', res);
END $function$;

-- p_items: [{pago_id, ref, fecha, descripcion, importe, comision_ref, comision_desc, comision}]. Guarda la comisión en el cobro y descuenta el movimiento del banco.
CREATE OR REPLACE FUNCTION public.aplicar_comisiones_extracto(p_banco text, p_items jsonb)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE v_owner uuid := conciliacion_owner(); e jsonb; p record; m record; v_c numeric; ok int := 0; skip int := 0; v_net numeric;
BEGIN
  FOR e IN SELECT * FROM jsonb_array_elements(COALESCE(p_items, '[]'::jsonb)) LOOP
    v_c := (e ->> 'comision')::numeric;
    SELECT * INTO p FROM cobranza_pagos WHERE id = (e ->> 'pago_id')::bigint AND user_id = v_owner FOR UPDATE;
    IF NOT FOUND OR p.voided_at IS NOT NULL OR p.currency <> 'VES' OR v_c IS NULL OR v_c <= 0 OR v_c >= p.amount OR COALESCE(p.commission, 0) > 0 THEN skip := skip + 1; CONTINUE; END IF;
    SELECT * INTO m FROM bank_movements WHERE pago_id = p.id AND type = 'ingreso' AND user_id = v_owner FOR UPDATE;
    IF NOT FOUND THEN skip := skip + 1; CONTINUE; END IF;
    v_net := p.amount - v_c;
    UPDATE cobranza_pagos SET commission = v_c WHERE id = p.id;
    UPDATE bank_movements SET amount = v_net,
           amount_usd = CASE WHEN COALESCE(m.rate, 0) > 0 THEN round(v_net / m.rate, 2) ELSE m.amount_usd END,
           concept = COALESCE(m.concept, '') || ' · neto de comisión del banco (Bs ' || to_char(v_c, 'FM999G999G999D00') || ')'
     WHERE id = m.id;
    INSERT INTO banco_extracto_lineas (user_id, banco, referencia, fecha, descripcion, importe, tipo, pago_id, par_referencia, by_name)
    VALUES (v_owner, p_banco, e ->> 'ref', (e ->> 'fecha')::date, e ->> 'descripcion', (e ->> 'importe')::numeric, 'ingreso', p.id, e ->> 'comision_ref', actor_name())
    ON CONFLICT (user_id, banco, referencia) DO NOTHING;
    INSERT INTO banco_extracto_lineas (user_id, banco, referencia, fecha, descripcion, importe, tipo, pago_id, par_referencia, by_name)
    VALUES (v_owner, p_banco, e ->> 'comision_ref', (e ->> 'fecha')::date, e ->> 'comision_desc', -v_c, 'comision', p.id, e ->> 'ref', actor_name())
    ON CONFLICT (user_id, banco, referencia) DO NOTHING;
    ok := ok + 1;
  END LOOP;
  RETURN jsonb_build_object('aplicadas', ok, 'omitidas', skip);
END $function$;

GRANT EXECUTE ON FUNCTION public.conciliar_extracto_preview(text, integer[], jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.aplicar_comisiones_extracto(text, jsonb) TO authenticated;
