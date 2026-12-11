-- Moneda de la factura de importación: dólares o pesos (COP). Si es en pesos, queda anclada a la tasa de ese día (pesos por dólar).
-- Los costos de los productos se guardan siempre en dólares (costo en pesos ÷ tasa); aquí queda la moneda original y su tasa.
ALTER TABLE imports ADD COLUMN IF NOT EXISTS invoice_currency text NOT NULL DEFAULT 'USD';
ALTER TABLE imports ADD COLUMN IF NOT EXISTS invoice_rate numeric;
ALTER TABLE imports DROP CONSTRAINT IF EXISTS imports_invoice_currency_check;
ALTER TABLE imports ADD CONSTRAINT imports_invoice_currency_check CHECK (invoice_currency IN ('USD', 'COP'));

CREATE OR REPLACE FUNCTION public.set_import_invoice_currency(p_id bigint, p_currency text, p_rate numeric)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; im record;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.display_name INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF NOT (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['compras']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;
  SELECT * INTO im FROM imports WHERE id = p_id AND user_id = ctx.target_user_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Importación no encontrada'; END IF;
  IF p_currency NOT IN ('USD', 'COP') THEN RAISE EXCEPTION 'Moneda no válida'; END IF;
  IF p_currency = 'COP' AND (p_rate IS NULL OR p_rate < 100 OR p_rate > 100000) THEN RAISE EXCEPTION 'Escribe la tasa de la factura (entre 100 y 100.000 pesos por dólar)'; END IF;
  UPDATE imports SET invoice_currency = p_currency, invoice_rate = CASE WHEN p_currency = 'COP' THEN p_rate ELSE NULL END,
         cop_rate = CASE WHEN p_currency = 'COP' THEN p_rate ELSE cop_rate END
   WHERE id = p_id;
  INSERT INTO import_log (import_id, kind, detail, by_name)
  VALUES (p_id, 'invoice_currency', jsonb_build_object('old', im.invoice_currency, 'old_rate', im.invoice_rate, 'new', p_currency, 'new_rate', p_rate), COALESCE(ctx.display_name, 'Usuario'));
END $function$;
GRANT EXECUTE ON FUNCTION public.set_import_invoice_currency(bigint, text, numeric) TO authenticated;
