-- "Otros movimientos del extracto" podía repetir una línea que YA es un cobro de cliente: el número de
-- operación del banco coincide muchas veces con la referencia que el cliente puso en su pago (cobranza_pagos),
-- así que esa línea ya se concilió por el otro mecanismo (reconcile_bank_statement / confirmar pago). Si el
-- usuario la "Registraba como ingreso" desde Otros, el dinero quedaba contado dos veces.
-- Ahora "otros" también excluye cualquier línea cuya referencia coincida con un pago de cobranza no anulado
-- ni rechazado (confirmado o aún por confirmar), igual que ya excluye lo que está en banco_extracto_lineas.
CREATE OR REPLACE FUNCTION public.conciliar_extracto_preview(p_banco text, p_accounts integer[], p_lines jsonb)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE v_owner uuid := conciliacion_owner(); res jsonb := '[]'::jsonb; otros jsonb := '[]'::jsonb;
        i record; c record; cand jsonb; n int; same int; pg record; st text; nota text; pct numeric;
        usados text[] := '{}';
BEGIN
  FOR i IN
    SELECT (l ->> 'ref') AS ref, (l ->> 'fecha')::date AS fecha, l ->> 'desc' AS descr, (l ->> 'importe')::numeric AS importe
      FROM jsonb_array_elements(p_lines) l
     WHERE COALESCE(l ->> 'tipo', 'ingreso') = 'ingreso' AND (l ->> 'importe')::numeric > 0
     ORDER BY (l ->> 'fecha')::date, (l ->> 'ref')::bigint
  LOOP
    -- comisión candidata: misma fecha, egreso, referencia igual o la siguiente, monto menor al ingreso y no más del 10%
    SELECT (l ->> 'ref') AS ref, l ->> 'desc' AS descr, -(l ->> 'importe')::numeric AS monto INTO c
      FROM jsonb_array_elements(p_lines) l
     WHERE (l ->> 'fecha')::date = i.fecha AND COALESCE(l ->> 'tipo', 'egreso') = 'egreso'
       AND (l ->> 'ref') IN (i.ref, (i.ref::bigint + 1)::text)
       AND (l ->> 'importe')::numeric > 0 AND (l ->> 'importe')::numeric < i.importe * 0.1
     ORDER BY (l ->> 'ref') = i.ref DESC
     LIMIT 1;
    CONTINUE WHEN c IS NULL;
    usados := usados || i.ref || c.ref;
    pct := round(c.monto / NULLIF(i.importe, 0) * 100, 3);
    nota := CASE WHEN pct < 1.4 OR pct > 1.6 THEN 'La comisión es ' || pct || ' % del ingreso (lo normal es 1,5 %)' END;

    SELECT count(*) INTO same FROM jsonb_array_elements(p_lines) l WHERE (l ->> 'importe')::numeric = i.importe AND COALESCE(l ->> 'tipo', 'ingreso') = 'ingreso';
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

  -- Todo lo demás del extracto que no quedó emparejado arriba, que todavía no se había registrado, y que
  -- tampoco corresponde ya a un pago de cliente (cobranza_pagos) conciliado por el otro mecanismo: si la
  -- referencia de la línea coincide con la referencia que puso el cliente en su pago, es el mismo movimiento.
  SELECT COALESCE(jsonb_agg(jsonb_build_object('ref', l ->> 'ref', 'fecha', (l ->> 'fecha')::date, 'descripcion', btrim(l ->> 'desc'),
                                                'importe', (l ->> 'importe')::numeric, 'tipo', COALESCE(l ->> 'tipo', 'ingreso'))
                             ORDER BY (l ->> 'fecha')::date, (l ->> 'ref')::bigint), '[]'::jsonb)
    INTO otros
    FROM jsonb_array_elements(p_lines) l
   WHERE NOT (l ->> 'ref' = ANY (usados))
     AND NOT EXISTS (SELECT 1 FROM banco_extracto_lineas WHERE user_id = v_owner AND banco = p_banco AND referencia = l ->> 'ref')
     AND NOT EXISTS (
           SELECT 1 FROM cobranza_pagos p
            WHERE p.user_id = v_owner AND p.voided_at IS NULL AND p.status <> 'rechazado'
              AND length(regexp_replace(upper(COALESCE(p.reference, '')), '[^A-Z0-9]', '', 'g')) >= 4
              AND regexp_replace(upper(p.reference), '[^A-Z0-9]', '', 'g') = regexp_replace(upper(l ->> 'ref'), '[^A-Z0-9]', '', 'g')
         );

  RETURN jsonb_build_object('items', res, 'otros', otros);
END $function$;

GRANT EXECUTE ON FUNCTION public.conciliar_extracto_preview(text, integer[], jsonb) TO authenticated;
