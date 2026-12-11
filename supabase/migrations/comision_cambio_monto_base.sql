-- La comisión de un cambio solo decía de qué cuenta a cuál era (p. ej. "Comisión del cambio N°25 · Zelle →
-- Binance"), sin decir sobre qué monto se cobró ni qué porcentaje representaba -- para saber el porqué de
-- ese monto había que ir a buscar el cambio mismo. Ahora se le agrega, al final: "· sobre $43.397,64 (1.8%)".
CREATE OR REPLACE FUNCTION public.create_cambio(p_from_kind text, p_from_account integer, p_from_currency text, p_from_amount numeric, p_to_kind text, p_to_account integer, p_to_currency text, p_to_amount numeric, p_rate numeric, p_commission numeric, p_commission_side text, p_date date, p_note text, p_delivered_by text DEFAULT NULL::text, p_received_by text DEFAULT NULL::text, p_code_id uuid DEFAULT NULL::uuid)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
      DECLARE ctx record; v_id bigint; v_rate numeric; v_comm numeric := COALESCE(p_commission, 0); v_side text; v_date date := COALESCE(p_date, current_date);
              v_from text; v_to text; v_name text; v_ccur text; v_appr text; v_k record; v_base numeric; v_base_cur text; v_pct numeric; v_comm_detalle text;
      BEGIN
        SELECT ra.role, ra.target_user_id, ra.display_name INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
        IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
        IF NOT (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['cajachica']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;
        v_name := COALESCE(ctx.display_name, 'Oficina');
        IF btrim(COALESCE(p_delivered_by, '')) = '' OR btrim(COALESCE(p_received_by, '')) = '' THEN RAISE EXCEPTION 'Escribe quién entrega y quién recibe'; END IF;
        IF cambio_code_required(ctx.target_user_id) AND EXISTS (SELECT 1 FROM cambio_approvers a WHERE a.target_user_id = ctx.target_user_id AND a.account_id <> auth.uid()) THEN
          SELECT * INTO v_k FROM cambio_codes WHERE id = p_code_id AND requester = auth.uid() AND target_user_id = ctx.target_user_id FOR UPDATE;
          IF NOT FOUND OR v_k.used_at IS NOT NULL OR v_k.verified_at IS NULL OR v_k.verified_at < now() - interval '5 minutes' THEN RAISE EXCEPTION 'Falta la autorización de este cambio'; END IF;
          IF (v_k.payload->>'from_kind') IS DISTINCT FROM p_from_kind OR COALESCE((v_k.payload->>'from_account')::int, 0) <> COALESCE(p_from_account, 0)
             OR (v_k.payload->>'from_currency') IS DISTINCT FROM p_from_currency OR (v_k.payload->>'from_amount')::numeric <> p_from_amount
             OR (v_k.payload->>'to_kind') IS DISTINCT FROM p_to_kind OR COALESCE((v_k.payload->>'to_account')::int, 0) <> COALESCE(p_to_account, 0)
             OR (v_k.payload->>'to_currency') IS DISTINCT FROM p_to_currency OR (v_k.payload->>'to_amount')::numeric <> p_to_amount THEN
            RAISE EXCEPTION 'La autorización no corresponde a este cambio';
          END IF;
          SELECT COALESCE(r.display_name, 'Usuario') INTO v_appr FROM role_ctx r WHERE r.account_id = v_k.approver AND r.target_user_id = ctx.target_user_id LIMIT 1;
          UPDATE cambio_codes SET used_at = now() WHERE id = v_k.id;
        END IF;
        IF p_from_kind NOT IN ('caja', 'caja_mayor', 'bank') OR p_to_kind NOT IN ('caja', 'caja_mayor', 'bank') THEN RAISE EXCEPTION 'Elige el origen y el destino'; END IF;
        IF p_from_amount IS NULL OR p_from_amount <= 0 OR p_to_amount IS NULL OR p_to_amount <= 0 THEN RAISE EXCEPTION 'Escribe cuánto sale y cuánto entra'; END IF;
        IF p_from_kind = p_to_kind AND COALESCE(p_from_account, 0) = COALESCE(p_to_account, 0) AND p_from_currency = p_to_currency THEN
          RAISE EXCEPTION 'El origen y el destino son la misma cuenta';
        END IF;
        IF p_from_kind <> 'bank' AND p_to_kind <> 'bank' AND p_from_currency = p_to_currency THEN
          RAISE EXCEPTION 'Entre la Caja principal y la Caja mayor en la misma moneda usa un Retiro o un Ingreso, no un cambio';
        END IF;
        IF p_from_currency = p_to_currency THEN
          v_rate := NULL;
        ELSE
          IF NOT (p_from_currency = 'USD' OR p_to_currency = 'USD') THEN RAISE EXCEPTION 'Un lado del cambio debe ser en dólares'; END IF;
          IF p_rate IS NULL OR p_rate <= 0 THEN RAISE EXCEPTION 'Escribe la tasa de cambio'; END IF;
          v_rate := p_rate;
        END IF;
        v_side := CASE WHEN v_comm > 0 THEN COALESCE(p_commission_side, 'origen') END;
        IF v_comm > 0 AND v_side NOT IN ('origen', 'destino') THEN RAISE EXCEPTION 'Elige de dónde sale la comisión'; END IF;
        INSERT INTO cambios (user_id, created_by, created_by_name, movement_date, from_kind, from_account_id, from_currency, from_amount,
                             to_kind, to_account_id, to_currency, to_amount, rate, commission, commission_side, note, delivered_by, received_by)
        VALUES (ctx.target_user_id, auth.uid(), v_name, v_date, p_from_kind, p_from_account, p_from_currency, p_from_amount,
                p_to_kind, p_to_account, p_to_currency, p_to_amount, v_rate, v_comm, v_side, NULLIF(btrim(COALESCE(p_note, '')), ''), NULLIF(btrim(COALESCE(p_delivered_by, '')), ''), NULLIF(btrim(COALESCE(p_received_by, '')), '')) RETURNING id INTO v_id;
        UPDATE cambios SET approved_by = v_appr WHERE id = v_id;
        v_from := cambio_leg_label(p_from_kind, p_from_account, p_from_currency);
        v_to := cambio_leg_label(p_to_kind, p_to_account, p_to_currency);
        PERFORM cambio_leg(ctx.target_user_id, auth.uid(), v_name, v_id, p_from_kind, p_from_account, p_from_currency, 'egreso', p_from_amount, v_rate,
                           'Cambio N°' || v_id || ' · ' || v_from || ' → ' || v_to, v_date);
        PERFORM cambio_leg(ctx.target_user_id, auth.uid(), v_name, v_id, p_to_kind, p_to_account, p_to_currency, 'ingreso', p_to_amount, v_rate,
                           'Cambio N°' || v_id || ' · ' || v_from || ' → ' || v_to, v_date);
        IF v_comm > 0 THEN
          v_base := CASE WHEN v_side = 'origen' THEN p_from_amount ELSE p_to_amount END;
          v_base_cur := CASE WHEN v_side = 'origen' THEN p_from_currency ELSE p_to_currency END;
          v_pct := CASE WHEN v_base > 0 THEN round(v_comm / v_base * 100, 2) END;
          v_comm_detalle := 'Comisión del cambio N°' || v_id || ' · ' || v_from || ' → ' || v_to
                            || ' · sobre ' || trim(to_char(v_base, 'FM999,999,990.00')) || ' ' || v_base_cur
                            || CASE WHEN v_pct IS NOT NULL THEN ' (' || trim(to_char(v_pct, 'FM990.00')) || '%)' ELSE '' END;
          IF v_side = 'origen' THEN
            PERFORM cambio_leg(ctx.target_user_id, auth.uid(), v_name, v_id, p_from_kind, p_from_account, p_from_currency, 'egreso', v_comm, v_rate, v_comm_detalle, v_date);
          ELSE
            PERFORM cambio_leg(ctx.target_user_id, auth.uid(), v_name, v_id, p_to_kind, p_to_account, p_to_currency, 'egreso', v_comm, v_rate, v_comm_detalle, v_date);
          END IF;
        END IF;
        RETURN v_id;
      END; $function$
;
