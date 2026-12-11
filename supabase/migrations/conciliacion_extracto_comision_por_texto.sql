-- El emparejamiento ingreso+comisión (misma fecha, referencia siguiente, monto menor al 10%) podía agarrar
-- un egreso que NO es una comisión sino una transacción totalmente distinta que por coincidencia calzó esos
-- criterios (p. ej. un traspaso a otra persona justo después de la transferencia, con un monto pequeño).
-- Caso real: operación 3535 (TPBW, Bs 339.840,00) no tenía ninguna comisión ese día; lo que se tomó como
-- "comisión" (Bs 27.710,00) era en realidad un traspaso aparte a "ANA MERCEDES MEDINA", sin relación alguna.
-- Ahora, además de esos criterios, se exige que la línea candidata diga explícitamente que es una comisión
-- ("Comis..." o "MOVI", que es como la describen ambos bancos) -- así no se confunde con otro movimiento.
-- Si no hay ninguna línea así, el ingreso no se da por "con comisión": queda disponible en "Otros movimientos"
-- para registrarlo solo, en vez de forzar un emparejamiento equivocado.
CREATE OR REPLACE FUNCTION public.conciliar_extracto_preview(p_banco text, p_accounts integer[], p_lines jsonb)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE v_owner uuid := conciliacion_owner(); res jsonb := '[]'::jsonb; otros jsonb := '[]'::jsonb;
        i record; c record; cand jsonb; cand2 jsonb; n int; n2 int; same int; pg record; st text; nota text; pct numeric;
        usados text[] := '{}'; v_rif_letra text; v_rif_digitos text; v_rif_txt text; v_rif_resuelto boolean;
BEGIN
  FOR i IN
    SELECT (l ->> 'ref') AS ref, (l ->> 'fecha')::date AS fecha, l ->> 'desc' AS descr, (l ->> 'importe')::numeric AS importe
      FROM jsonb_array_elements(p_lines) l
     WHERE COALESCE(l ->> 'tipo', 'ingreso') = 'ingreso' AND (l ->> 'importe')::numeric > 0
     ORDER BY (l ->> 'fecha')::date, (l ->> 'ref')::bigint
  LOOP
    -- comisión candidata: misma fecha, egreso, referencia igual o la siguiente, monto menor al ingreso y no más
    -- del 10%, Y que su descripción diga que es una comisión (si no, no es una comisión, es otro movimiento).
    SELECT (l ->> 'ref') AS ref, l ->> 'desc' AS descr, (l ->> 'importe')::numeric AS monto INTO c
      FROM jsonb_array_elements(p_lines) l
     WHERE (l ->> 'fecha')::date = i.fecha AND COALESCE(l ->> 'tipo', 'egreso') = 'egreso'
       AND (l ->> 'ref') IN (i.ref, (i.ref::bigint + 1)::text)
       AND (l ->> 'importe')::numeric > 0 AND (l ->> 'importe')::numeric < i.importe * 0.1
       AND (upper(l ->> 'desc') LIKE '%COMIS%' OR upper(l ->> 'desc') LIKE '%MOVI%')
     ORDER BY (l ->> 'ref') = i.ref DESC
     LIMIT 1;
    CONTINUE WHEN c IS NULL;
    usados := usados || i.ref || c.ref;
    pct := round(c.monto / NULLIF(i.importe, 0) * 100, 3);
    nota := CASE WHEN pct < 1.4 OR pct > 1.6 THEN 'La comisión es ' || pct || ' % del ingreso (lo normal es 1,5 %)' END;

    SELECT count(*) INTO same FROM jsonb_array_elements(p_lines) l WHERE (l ->> 'importe')::numeric = i.importe AND COALESCE(l ->> 'tipo', 'ingreso') = 'ingreso';
    SELECT COALESCE(jsonb_agg(jsonb_build_object('pago_id', p.id, 'cliente', COALESCE(m.client_name, ''), 'factura', m.sale_number, 'fecha', m.movement_date,
                                                  'comision', p.commission, 'monto', p.amount, 'rif', cl.rif) ORDER BY m.movement_date), '[]'::jsonb), count(*)
      INTO cand, n
      FROM cobranza_pagos p JOIN bank_movements m ON m.pago_id = p.id AND m.type = 'ingreso'
      LEFT JOIN clients cl ON cl.id = m.client_id
     WHERE p.user_id = v_owner AND m.payment_account_id = ANY (p_accounts) AND m.currency = 'VES'
       AND p.voided_at IS NULL AND p.status <> 'rechazado' AND m.status <> 'rechazado'
       AND abs(p.amount - i.importe) < 0.01 AND m.movement_date BETWEEN i.fecha - 3 AND i.fecha + 3;

    v_rif_letra := NULL; v_rif_digitos := NULL;
    SELECT m2[1], ltrim(m2[2], '0') INTO v_rif_letra, v_rif_digitos
      FROM regexp_match(upper(i.descr), '\m([VEJGP])0*([0-9]{5,9})\M') m2;
    v_rif_txt := CASE WHEN v_rif_letra IS NOT NULL THEN v_rif_letra || '-' || v_rif_digitos END;

    v_rif_resuelto := false;
    IF n > 1 AND v_rif_letra IS NOT NULL THEN
      SELECT jsonb_agg(elem), count(*) INTO cand2, n2
        FROM jsonb_array_elements(cand) elem
       WHERE left(regexp_replace(upper(COALESCE(elem ->> 'rif', '')), '[^A-Z0-9]', '', 'g'), 1) = v_rif_letra
         AND ltrim(substr(regexp_replace(upper(COALESCE(elem ->> 'rif', '')), '[^A-Z0-9]', '', 'g'), 2, 8), '0') = v_rif_digitos;
      IF n2 = 1 THEN
        cand := cand2; n := n2; v_rif_resuelto := true;
        nota := COALESCE(nota || '. ', '') || 'Identificado por la cédula/RIF del ordenante (' || v_rif_txt || ')';
      END IF;
    END IF;

    IF EXISTS (SELECT 1 FROM banco_extracto_lineas WHERE user_id = v_owner AND banco = p_banco AND referencia = i.ref) THEN
      st := 'ya_importada';
    ELSIF n = 0 THEN st := 'sin_cobro';
    ELSIF n = 1 AND (same = 1 OR v_rif_resuelto) THEN
      SELECT * INTO pg FROM cobranza_pagos WHERE id = (cand -> 0 ->> 'pago_id')::bigint;
      IF COALESCE(pg.commission, 0) = 0 THEN st := 'listo';
      ELSIF abs(pg.commission - c.monto) < 0.01 THEN st := 'ya_aplicada';
      ELSE st := 'dudoso'; nota := COALESCE(nota || '. ', '') || 'El cobro ya tiene una comisión distinta (Bs ' || to_char(pg.commission, 'FM999G999G999D00') || ')'; END IF;
    ELSE st := 'dudoso'; nota := COALESCE(nota || '. ', '') || 'Hay más de un cobro posible para este monto: elige cuál es';
    END IF;

    res := res || jsonb_build_object('ref', i.ref, 'fecha', i.fecha, 'descripcion', btrim(i.descr), 'importe', i.importe, 'comision_ref', c.ref, 'comision_desc', btrim(c.descr),
                                     'comision', c.monto, 'pct', pct, 'estado', st, 'nota', nota, 'candidatos', cand, 'rif_extracto', v_rif_txt);
  END LOOP;

  -- Todo lo demás del extracto que no quedó emparejado arriba, que todavía no se había registrado, y que
  -- tampoco corresponde ya a un pago de cliente (cobranza_pagos) conciliado por el otro mecanismo.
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
