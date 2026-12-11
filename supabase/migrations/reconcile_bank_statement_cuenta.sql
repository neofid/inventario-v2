-- Conciliar estado de cuenta: ahora se puede elegir una cuenta bancaria concreta (p. ej. solo Provincial, no
-- todas las cuentas en Bs a la vez), para no mezclar pagos de otra cuenta como "sin aparecer" ni arriesgar un
-- cruce por monto con un pago de otra cuenta. Si no se indica cuenta, se concilian todas (como antes).
-- Se agrega un parámetro al final: como eso cambia el número de argumentos, Postgres no la reemplaza sola,
-- crea una función aparte sobrecargada. Se elimina primero la firma anterior.
DROP FUNCTION IF EXISTS public.reconcile_bank_statement(text, text, text[]);
CREATE OR REPLACE FUNCTION public.reconcile_bank_statement(p_kind text, p_file_name text, p_lines text[], p_account_id integer DEFAULT NULL)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
       #variable_conflict use_column
       DECLARE ctx record; manage boolean; v_method text; sid bigint; ln text; v_n int := 0; v_conf int := 0;
               pg record; v_ref text; v_line record; v_info record; v_confirmed jsonb := '[]'::jsonb; v_pending jsonb := '[]'::jsonb;
               v_cands jsonb; v_found boolean; v_err text; v_already jsonb := '[]'::jsonb; v_conf_ids bigint[] := '{}'; v_ln text;
       BEGIN
         SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
         IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
         manage := ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['cxc']::text[]);
         IF NOT manage THEN RAISE EXCEPTION 'No autorizado'; END IF;
         IF p_kind NOT IN ('zelle', 'bs', 'bancolombia') THEN RAISE EXCEPTION 'Tipo de estado de cuenta no válido'; END IF;
         IF p_account_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM payment_accounts pa WHERE pa.id = p_account_id AND pa.user_id = ctx.target_user_id) THEN
           RAISE EXCEPTION 'Cuenta no encontrada';
         END IF;
         v_method := CASE p_kind WHEN 'zelle' THEN 'zelle' WHEN 'bancolombia' THEN 'bancolombia' ELSE 'transferencia_ves' END;
         INSERT INTO bank_statements (user_id, kind, file_name, imported_by) VALUES (ctx.target_user_id, p_kind, left(p_file_name, 200), auth.uid()) RETURNING id INTO sid;
         FOREACH ln IN ARRAY p_lines LOOP
           ln := btrim(regexp_replace(ln, '\s+', ' ', 'g'));
           IF length(ln) < 6 THEN CONTINUE; END IF;
           INSERT INTO bank_statement_lines (statement_id, user_id, kind, line_text, line_norm, line_hash)
           VALUES (sid, ctx.target_user_id, p_kind, left(ln, 500), regexp_replace(upper(ln), '[^A-Z0-9]', '', 'g'), md5(ln))
           ON CONFLICT (user_id, kind, line_hash) DO NOTHING;
           v_n := v_n + 1;
         END LOOP;
         -- 1) coincidencia exacta: la referencia del pago aparece en la línea y el monto es el mismo
         FOR pg IN SELECT * FROM cobranza_pagos WHERE user_id = ctx.target_user_id AND method = v_method AND status = 'por_confirmar' AND (p_account_id IS NULL OR account_id = p_account_id) ORDER BY id LOOP
           v_ref := regexp_replace(upper(COALESCE(pg.reference, '')), '[^A-Z0-9]', '', 'g');
           v_found := false;
           IF length(v_ref) >= 4 AND NOT pg.mismatch THEN
             SELECT * INTO v_line FROM bank_statement_lines l
              WHERE l.user_id = ctx.target_user_id AND l.kind = p_kind AND l.used_pago_id IS NULL
                AND position(v_ref IN l.line_norm) > 0
                AND EXISTS (SELECT 1 FROM unnest(statement_amounts(l.line_text, p_kind = 'bancolombia')) a WHERE abs(a - pg.amount) < 0.005)
              ORDER BY l.id LIMIT 1;
             IF FOUND THEN
               BEGIN
                 PERFORM confirm_cobranza_pago(pg.id, 'Conciliado con estado de cuenta');
                 UPDATE bank_statement_lines SET used_pago_id = pg.id WHERE id = v_line.id;
                 v_conf := v_conf + 1; v_conf_ids := v_conf_ids || pg.id;
                 v_found := true;
                 SELECT COALESCE(cu.client_name, (SELECT c0.name FROM clients c0 WHERE c0.id = b.client_id)) AS client_name, cu.sale_number INTO v_info FROM cobranzas b LEFT JOIN cuentas_por_cobrar cu ON cu.id = b.cuenta_id WHERE b.id = pg.cobranza_id;
                 v_confirmed := v_confirmed || jsonb_build_object('pago_id', pg.id, 'client', v_info.client_name, 'sale', v_info.sale_number,
                                  'amount', pg.amount, 'currency', pg.currency, 'reference', pg.reference, 'line', v_line.line_text, 'commission', pg.commission);
               EXCEPTION WHEN OTHERS THEN
                 GET STACKED DIAGNOSTICS v_err = MESSAGE_TEXT;
                 v_found := false;
               END;
             END IF;
           END IF;
         END LOOP;
         UPDATE bank_statements SET lines_count = v_n, confirmed_count = v_conf WHERE id = sid;
         -- 2) lo que sigue por confirmar, con las líneas del extracto que podrían ser (mismo monto, o misma referencia con otro monto)
         FOR pg IN SELECT * FROM cobranza_pagos WHERE user_id = ctx.target_user_id AND method = v_method AND status = 'por_confirmar' AND (p_account_id IS NULL OR account_id = p_account_id) ORDER BY id LOOP
           v_ref := regexp_replace(upper(COALESCE(pg.reference, '')), '[^A-Z0-9]', '', 'g');
           SELECT COALESCE(jsonb_agg(jsonb_build_object('line_id', x.id, 'line', x.line_text, 'reason', x.reason) ORDER BY x.rank, x.id), '[]'::jsonb) INTO v_cands FROM (
             SELECT l.id, l.line_text,
                    CASE WHEN length(v_ref) >= 4 AND position(v_ref IN l.line_norm) > 0 THEN 'misma referencia, distinto monto' ELSE 'mismo monto' END AS reason,
                    CASE WHEN length(v_ref) >= 4 AND position(v_ref IN l.line_norm) > 0 THEN 0 ELSE 1 END AS rank
               FROM bank_statement_lines l
              WHERE l.user_id = ctx.target_user_id AND l.kind = p_kind AND l.used_pago_id IS NULL
                AND ((length(v_ref) >= 4 AND position(v_ref IN l.line_norm) > 0)
                     OR EXISTS (SELECT 1 FROM unnest(statement_amounts(l.line_text, p_kind = 'bancolombia')) a WHERE abs(a - pg.amount) < 0.005))
              ORDER BY rank, l.id LIMIT 4) x;
           SELECT COALESCE(cu.client_name, (SELECT c0.name FROM clients c0 WHERE c0.id = b.client_id)) AS client_name, cu.sale_number INTO v_info FROM cobranzas b LEFT JOIN cuentas_por_cobrar cu ON cu.id = b.cuenta_id WHERE b.id = pg.cobranza_id;
           v_pending := v_pending || jsonb_build_object('pago_id', pg.id, 'client', v_info.client_name, 'sale', v_info.sale_number,
                          'amount', pg.amount, 'currency', pg.currency, 'reference', pg.reference, 'sender', pg.sender_name,
                          'mismatch', pg.mismatch, 'created_at', pg.created_at, 'candidates', v_cands);
         END LOOP;
         FOR pg IN SELECT * FROM cobranza_pagos WHERE user_id = ctx.target_user_id AND method = v_method AND status = 'confirmado' AND NOT (id = ANY(v_conf_ids)) AND (p_account_id IS NULL OR account_id = p_account_id) ORDER BY id LOOP
           v_ref := regexp_replace(upper(COALESCE(pg.reference, '')), '[^A-Z0-9]', '', 'g');
           CONTINUE WHEN length(v_ref) < 4;
           v_ln := NULL;
           FOREACH ln IN ARRAY p_lines LOOP
             IF position(v_ref IN regexp_replace(upper(ln), '[^A-Z0-9]', '', 'g')) > 0
                AND EXISTS (SELECT 1 FROM unnest(statement_amounts(ln, p_kind = 'bancolombia')) a WHERE abs(a - pg.amount) < 0.005) THEN
               v_ln := btrim(regexp_replace(ln, '\s+', ' ', 'g'));
               EXIT;
             END IF;
           END LOOP;
           IF v_ln IS NOT NULL THEN
             SELECT COALESCE(cu.client_name, (SELECT c0.name FROM clients c0 WHERE c0.id = b.client_id)) AS client_name, cu.sale_number INTO v_info FROM cobranzas b LEFT JOIN cuentas_por_cobrar cu ON cu.id = b.cuenta_id WHERE b.id = pg.cobranza_id;
             v_already := v_already || jsonb_build_object('pago_id', pg.id, 'client', v_info.client_name, 'sale', v_info.sale_number,
                            'amount', pg.amount, 'currency', pg.currency, 'reference', pg.reference, 'line', v_ln, 'commission', pg.commission);
           END IF;
         END LOOP;
         RETURN jsonb_build_object('statement_id', sid, 'lines', v_n, 'confirmed', v_confirmed, 'pending', v_pending, 'already', v_already);
       END; $function$;

GRANT EXECUTE ON FUNCTION public.reconcile_bank_statement(text, text, text[], integer) TO authenticated;
