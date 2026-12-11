ALTER TABLE products ADD COLUMN IF NOT EXISTS price_mayor2 numeric;
ALTER TABLE products ADD COLUMN IF NOT EXISTS price_gran_mayor numeric;
ALTER TABLE products ADD COLUMN IF NOT EXISTS price_pdv numeric;

UPDATE products SET price_mayor2 = round((price * (1 - 0.045))::numeric, 2), price_gran_mayor = round((price / 1.1)::numeric, 2)
 WHERE price_mayor2 IS NULL AND price IS NOT NULL;

CREATE TABLE IF NOT EXISTS product_price_log (
  id bigserial PRIMARY KEY,
  user_id uuid NOT NULL,
  product_id bigint NOT NULL,
  old_price numeric, new_price numeric,
  old_mayor2 numeric, new_mayor2 numeric,
  old_gran_mayor numeric, new_gran_mayor numeric,
  old_pdv numeric, new_pdv numeric,
  source text, import_id bigint,
  changed_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE product_price_log ENABLE ROW LEVEL SECURITY;

CREATE OR REPLACE FUNCTION public.apply_product_prices(p_rows jsonb, p_source text DEFAULT 'manual', p_import_id bigint DEFAULT NULL)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; el jsonb; pr record; n int := 0;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('oficina', 'admin') THEN RAISE EXCEPTION 'No autorizado'; END IF;
  FOR el IN SELECT * FROM jsonb_array_elements(COALESCE(p_rows, '[]'::jsonb)) LOOP
    SELECT * INTO pr FROM products WHERE id = (el->>'product_id')::bigint AND user_id = ctx.target_user_id FOR UPDATE;
    IF pr.id IS NULL THEN CONTINUE; END IF;
    IF (el->>'price') IS NULL OR (el->>'price')::numeric < 0 THEN RAISE EXCEPTION 'Precio no valido'; END IF;
    INSERT INTO product_price_log (user_id, product_id, old_price, new_price, old_mayor2, new_mayor2, old_gran_mayor, new_gran_mayor, old_pdv, new_pdv, source, import_id)
    VALUES (ctx.target_user_id, pr.id, pr.price, (el->>'price')::numeric, pr.price_mayor2, (el->>'mayor2')::numeric,
            pr.price_gran_mayor, (el->>'gran')::numeric, pr.price_pdv, (el->>'pdv')::numeric, COALESCE(p_source, 'manual'), p_import_id);
    UPDATE products SET price = (el->>'price')::numeric, price_mayor2 = (el->>'mayor2')::numeric,
           price_gran_mayor = (el->>'gran')::numeric, price_pdv = (el->>'pdv')::numeric, updated_at = now()
     WHERE id = pr.id;
    n := n + 1;
  END LOOP;
  RETURN n;
END $function$;
