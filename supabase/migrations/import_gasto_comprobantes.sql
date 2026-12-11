-- Comprobantes (fotos o PDF) adjuntos a cada gasto de una importación.
ALTER TABLE import_expenses ADD COLUMN IF NOT EXISTS receipts text[] NOT NULL DEFAULT '{}';

CREATE OR REPLACE FUNCTION public.set_import_expense_receipts(p_expense bigint, p_receipts text[])
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; v_owner uuid;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF NOT (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['compras']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;
  SELECT i.user_id INTO v_owner FROM import_expenses e JOIN imports i ON i.id = e.import_id WHERE e.id = p_expense;
  IF v_owner IS NULL OR v_owner <> ctx.target_user_id THEN RAISE EXCEPTION 'Gasto no encontrado'; END IF;
  UPDATE import_expenses SET receipts = COALESCE((SELECT array_agg(x) FROM unnest(p_receipts) x WHERE btrim(x) <> ''), '{}') WHERE id = p_expense;
END $function$;
GRANT EXECUTE ON FUNCTION public.set_import_expense_receipts(bigint, text[]) TO authenticated;
