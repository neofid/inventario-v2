-- Caja mayor: segunda caja de efectivo (USD y COP). La Caja chica es la principal. Se mueve dinero entre ellas y hacia/desde Bancos con «Cambios».
create table if not exists caja_mayor_movements (
  id bigserial primary key,
  user_id uuid not null,
  type text not null check (type in ('ingreso', 'retiro')),
  currency text not null check (currency in ('USD', 'COP')),
  amount numeric not null check (amount > 0),
  concept text,
  delivered_by text,
  received_by text,
  exchange_rate numeric,
  movement_date date not null default current_date,
  cambio_id bigint,
  created_at timestamptz not null default now()
);
create index if not exists caja_mayor_movements_user_idx on caja_mayor_movements (user_id, currency);
alter table caja_mayor_movements enable row level security;


CREATE OR REPLACE FUNCTION public.cambio_available(p_user uuid, p_kind text, p_account integer, p_currency text)
 RETURNS numeric
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
         SELECT CASE WHEN p_kind = 'caja_mayor' THEN
                  COALESCE((SELECT sum(CASE WHEN type = 'ingreso' THEN amount ELSE -amount END) FROM caja_mayor_movements WHERE user_id = p_user AND currency = p_currency), 0)
                WHEN p_kind = 'caja' THEN
                  COALESCE((SELECT sum(CASE WHEN type = 'ingreso' THEN amount ELSE -amount END) FROM petty_cash_movements WHERE user_id = p_user AND currency = p_currency), 0)
                ELSE
                  COALESCE((SELECT sum(CASE WHEN bm.type = 'ingreso' THEN bm.amount ELSE -bm.amount END) FROM bank_movements bm
                             WHERE bm.user_id = p_user AND bm.status = 'confirmado' AND bm.currency = p_currency
                               AND bm.account = (SELECT COALESCE(pm.bank_key, CASE pm.base WHEN 'zelle' THEN 'zelle' WHEN 'binance_pay' THEN 'binance_pay' WHEN 'transferencia_ves' THEN 'bs' WHEN 'bancolombia' THEN 'bancolombia' ELSE 'otro' END)
                                                   FROM payment_accounts pa JOIN payment_methods pm ON pm.id = pa.method_id WHERE pa.id = p_account)), 0)
                END
       $function$
;

CREATE OR REPLACE FUNCTION public.get_cambio_available()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
       DECLARE ctx record;
       BEGIN
         SELECT ra.role, ra.target_user_id, ra.display_name INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
         IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
         IF NOT (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['cajachica']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;
         RETURN jsonb_build_array(
           jsonb_build_object('kind', 'caja', 'account_id', NULL, 'currency', 'USD', 'available', cambio_available(ctx.target_user_id, 'caja', NULL, 'USD')),
           jsonb_build_object('kind', 'caja', 'account_id', NULL, 'currency', 'COP', 'available', cambio_available(ctx.target_user_id, 'caja', NULL, 'COP')),
           jsonb_build_object('kind', 'caja_mayor', 'account_id', NULL, 'currency', 'USD', 'available', cambio_available(ctx.target_user_id, 'caja_mayor', NULL, 'USD')),
           jsonb_build_object('kind', 'caja_mayor', 'account_id', NULL, 'currency', 'COP', 'available', cambio_available(ctx.target_user_id, 'caja_mayor', NULL, 'COP'))
         ) || COALESCE((SELECT jsonb_agg(jsonb_build_object('kind', 'bank', 'account_id', pa.id, 'currency', cur, 'available', cambio_available(ctx.target_user_id, 'bank', pa.id, cur)))
                          FROM payment_accounts pa JOIN payment_methods pm ON pm.id = pa.method_id, unnest(pm.currencies) cur
                         WHERE pa.user_id = ctx.target_user_id AND pm.base <> 'efectivo'), '[]'::jsonb);
       END; $function$
;

CREATE OR REPLACE FUNCTION public.cambio_leg(p_user uuid, p_by uuid, p_by_name text, p_cambio bigint, p_kind text, p_account integer, p_currency text, p_type text, p_amount numeric, p_rate numeric, p_concept text, p_date date)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
       DECLARE v_key text; v_cur text[]; v_receipt integer; v_usd numeric;
       BEGIN
         IF p_type = 'egreso' AND cambio_available(p_user, p_kind, p_account, p_currency) < p_amount - 0.005 THEN
           RAISE EXCEPTION 'No hay suficiente disponible: tienes % y necesitas %', cambio_available(p_user, p_kind, p_account, p_currency), p_amount;
         END IF;
         IF p_kind = 'caja' THEN
           IF p_currency NOT IN ('USD', 'COP') THEN RAISE EXCEPTION 'La Caja solo maneja dólares y pesos'; END IF;
           INSERT INTO petty_cash_receipt_counters (user_id, last_number) VALUES (p_user, 1)
             ON CONFLICT (user_id) DO UPDATE SET last_number = petty_cash_receipt_counters.last_number + 1 RETURNING last_number INTO v_receipt;
           INSERT INTO petty_cash_movements (user_id, type, currency, amount, concept, delivered_by, received_by, exchange_rate, receipt_number, movement_date, cambio_id)
           VALUES (p_user, CASE p_type WHEN 'ingreso' THEN 'ingreso' ELSE 'retiro' END, p_currency, p_amount, p_concept,
                   CASE p_type WHEN 'ingreso' THEN 'Cambio' ELSE p_by_name END, CASE p_type WHEN 'ingreso' THEN p_by_name ELSE 'Cambio' END,
                   CASE WHEN p_currency = 'COP' THEN p_rate END, v_receipt, p_date, p_cambio);
         ELSIF p_kind = 'caja_mayor' THEN
           IF p_currency NOT IN ('USD', 'COP') THEN RAISE EXCEPTION 'La Caja mayor solo maneja dólares y pesos'; END IF;
           INSERT INTO caja_mayor_movements (user_id, type, currency, amount, concept, delivered_by, received_by, exchange_rate, movement_date, cambio_id)
           VALUES (p_user, CASE p_type WHEN 'ingreso' THEN 'ingreso' ELSE 'retiro' END, p_currency, p_amount, p_concept,
                   CASE p_type WHEN 'ingreso' THEN 'Cambio' ELSE p_by_name END, CASE p_type WHEN 'ingreso' THEN p_by_name ELSE 'Cambio' END,
                   CASE WHEN p_currency = 'COP' THEN p_rate END, p_date, p_cambio);
         ELSE
           SELECT COALESCE(pm.bank_key, CASE pm.base WHEN 'zelle' THEN 'zelle' WHEN 'binance_pay' THEN 'binance_pay' WHEN 'transferencia_ves' THEN 'bs' WHEN 'bancolombia' THEN 'bancolombia' ELSE 'otro' END), pm.currencies
             INTO v_key, v_cur
             FROM payment_accounts pa JOIN payment_methods pm ON pm.id = pa.method_id
            WHERE pa.id = p_account AND pa.user_id = p_user;
           IF v_key IS NULL THEN RAISE EXCEPTION 'Cuenta no encontrada'; END IF;
           IF NOT (p_currency = ANY (v_cur)) THEN RAISE EXCEPTION 'Esa cuenta no maneja % ', p_currency; END IF;
           v_usd := CASE WHEN p_currency = 'USD' THEN p_amount WHEN p_rate > 0 THEN round(p_amount / p_rate, 2) END;
           INSERT INTO bank_movements (user_id, account, type, currency, amount, rate, amount_usd, concept, movement_date, created_by, status, payment_account_id, cambio_id)
           VALUES (p_user, v_key, CASE p_type WHEN 'ingreso' THEN 'ingreso' ELSE 'egreso' END, p_currency, p_amount,
                   CASE WHEN p_currency = 'USD' THEN NULL ELSE p_rate END, v_usd, p_concept, p_date, p_by, 'confirmado', p_account, p_cambio);
         END IF;
       END; $function$
;

CREATE OR REPLACE FUNCTION public.cambio_leg_label(p_kind text, p_account integer, p_currency text)
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
         SELECT CASE WHEN p_kind = 'caja' THEN 'Caja chica (principal) ' || p_currency
                     WHEN p_kind = 'caja_mayor' THEN 'Caja mayor ' || p_currency
                     ELSE COALESCE((SELECT pm.label || ' · ' || pa.label FROM payment_accounts pa JOIN payment_methods pm ON pm.id = pa.method_id WHERE pa.id = p_account), 'Cuenta') END
       $function$
;

CREATE OR REPLACE FUNCTION public.void_cambio(p_id bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
       DECLARE ctx record;
       BEGIN
         SELECT ra.role, ra.target_user_id, ra.display_name INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
         IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
         IF NOT (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['cajachica']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;
         IF NOT EXISTS (SELECT 1 FROM cambios WHERE id = p_id AND user_id = ctx.target_user_id AND NOT voided) THEN RAISE EXCEPTION 'Cambio no encontrado'; END IF;
         DELETE FROM bank_movements WHERE cambio_id = p_id AND user_id = ctx.target_user_id;
         DELETE FROM petty_cash_movements WHERE cambio_id = p_id AND user_id = ctx.target_user_id;
         DELETE FROM caja_mayor_movements WHERE cambio_id = p_id AND user_id = ctx.target_user_id;
         UPDATE cambios SET voided = true WHERE id = p_id;
       END; $function$
;

CREATE OR REPLACE FUNCTION public.create_cambio(p_from_kind text, p_from_account integer, p_from_currency text, p_from_amount numeric, p_to_kind text, p_to_account integer, p_to_currency text, p_to_amount numeric, p_rate numeric, p_commission numeric, p_commission_side text, p_date date, p_note text, p_delivered_by text DEFAULT NULL::text, p_received_by text DEFAULT NULL::text, p_code_id uuid DEFAULT NULL::uuid)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
       DECLARE ctx record; v_id bigint; v_rate numeric; v_comm numeric := COALESCE(p_commission, 0); v_side text; v_date date := COALESCE(p_date, current_date);
               v_from text; v_to text; v_name text; v_ccur text; v_appr text; v_k record;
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
           IF v_side = 'origen' THEN
             PERFORM cambio_leg(ctx.target_user_id, auth.uid(), v_name, v_id, p_from_kind, p_from_account, p_from_currency, 'egreso', v_comm, v_rate, 'Comisión del cambio N°' || v_id, v_date);
           ELSE
             PERFORM cambio_leg(ctx.target_user_id, auth.uid(), v_name, v_id, p_to_kind, p_to_account, p_to_currency, 'egreso', v_comm, v_rate, 'Comisión del cambio N°' || v_id, v_date);
           END IF;
         END IF;
         RETURN v_id;
       END; $function$
;