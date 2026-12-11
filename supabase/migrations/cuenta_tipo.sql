-- Tipo de cuenta en bolívares: 'cuenta' (número de cuenta) o 'pago_movil' (teléfono), para que el cliente no confunda un número de cuenta con un teléfono.
ALTER TABLE public.payment_accounts ADD COLUMN IF NOT EXISTS account_kind text;
UPDATE public.payment_accounts SET account_kind = CASE WHEN length(regexp_replace(COALESCE(detail, ''), '[^0-9]', '', 'g')) >= 15 THEN 'cuenta' ELSE 'pago_movil' END WHERE bank IS NOT NULL AND account_kind IS NULL;

DROP FUNCTION IF EXISTS public.save_payment_account(integer, integer, text, text, text, text, text, text, text);
CREATE OR REPLACE FUNCTION public.save_payment_account(p_id integer, p_method_id integer, p_label text, p_detail text, p_doc_type text DEFAULT NULL::text, p_doc_number text DEFAULT NULL::text, p_bank text DEFAULT NULL::text, p_notes text DEFAULT NULL::text, p_holder text DEFAULT NULL::text, p_kind text DEFAULT NULL::text)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
       DECLARE ctx record; v_id integer; v_doc text;
       BEGIN
         SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
         IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
         IF NOT (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['cajachica']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;
         IF btrim(COALESCE(p_label, '')) = '' THEN RAISE EXCEPTION 'Escribe el nombre de la cuenta'; END IF;
         v_doc := NULLIF(regexp_replace(COALESCE(p_doc_number, ''), '[^0-9]', '', 'g'), '');
         IF v_doc IS NOT NULL AND (p_doc_type IS NULL OR p_doc_type NOT IN ('V', 'E', 'J', 'G', 'P', 'C')) THEN RAISE EXCEPTION 'Elige el tipo de documento (V, E, J, G, P o C)'; END IF;
         IF p_id IS NULL THEN
           IF NOT EXISTS (SELECT 1 FROM payment_methods WHERE id = p_method_id AND user_id = ctx.target_user_id) THEN RAISE EXCEPTION 'Método no encontrado'; END IF;
           INSERT INTO payment_accounts (user_id, method_id, label, detail, doc_type, doc_number, bank, notes, holder, account_kind)
           VALUES (ctx.target_user_id, p_method_id, btrim(p_label), NULLIF(btrim(COALESCE(p_detail, '')), ''), CASE WHEN v_doc IS NULL THEN NULL ELSE p_doc_type END, v_doc, NULLIF(btrim(COALESCE(p_bank, '')), ''), NULLIF(btrim(COALESCE(p_notes, '')), ''), NULLIF(btrim(COALESCE(p_holder, '')), ''), CASE WHEN p_kind IN ('cuenta', 'pago_movil') THEN p_kind END) RETURNING id INTO v_id;
         ELSE
           UPDATE payment_accounts SET label = btrim(p_label), detail = NULLIF(btrim(COALESCE(p_detail, '')), ''),
                  doc_type = CASE WHEN v_doc IS NULL THEN NULL ELSE p_doc_type END, doc_number = v_doc, bank = NULLIF(btrim(COALESCE(p_bank, '')), ''), notes = NULLIF(btrim(COALESCE(p_notes, '')), ''), holder = NULLIF(btrim(COALESCE(p_holder, '')), ''), account_kind = CASE WHEN p_kind IN ('cuenta', 'pago_movil') THEN p_kind END
            WHERE id = p_id AND user_id = ctx.target_user_id RETURNING id INTO v_id;
         END IF;
         RETURN v_id;
       END; $function$;
REVOKE ALL ON FUNCTION public.save_payment_account(integer, integer, text, text, text, text, text, text, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.save_payment_account(integer, integer, text, text, text, text, text, text, text, text) TO authenticated;

CREATE OR REPLACE FUNCTION public.get_payment_setup()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
       DECLARE ctx record; manage boolean;
       BEGIN
         SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
         IF ctx IS NULL THEN RETURN '[]'::jsonb; END IF;
         PERFORM ensure_payment_methods(ctx.target_user_id);
         manage := ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['cajachica']::text[]);
         RETURN jsonb_build_object('manage', manage, 'methods', COALESCE((
           SELECT jsonb_agg(jsonb_build_object('id', m.id, 'label', m.label, 'base', m.base, 'currencies', to_jsonb(m.currencies), 'cash', m.cash,
                    'active', m.active, 'builtin', m.builtin,
                    'accounts', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'label', a.label, 'detail', a.detail, 'bank', a.bank, 'doc_type', a.doc_type, 'doc_number', a.doc_number, 'holder', a.holder, 'account_kind', a.account_kind, 'notes', a.notes, 'active', a.active) ORDER BY a.sort, a.id)
                                            FROM payment_accounts a WHERE a.method_id = m.id AND (manage OR a.active)), '[]'::jsonb)) ORDER BY m.sort, m.id)
             FROM payment_methods m WHERE m.user_id = ctx.target_user_id AND (manage OR m.active)), '[]'::jsonb));
       END; $function$;
