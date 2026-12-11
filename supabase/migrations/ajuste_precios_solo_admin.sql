-- Aplicar cambios desde «Ajuste de precios» (y los manuales) solo lo puede hacer un administrador.
-- Los precios que se aplican desde el análisis de costos de una importación (source = 'importacion') siguen como estaban.
CREATE OR REPLACE FUNCTION public.apply_product_prices(p_rows jsonb, p_source text DEFAULT 'manual'::text, p_import_id bigint DEFAULT NULL::bigint)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; el jsonb; pr record; n int := 0;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('oficina', 'admin') THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF COALESCE(p_source, 'manual') IN ('ajuste', 'manual') AND ctx.role <> 'admin' THEN
    RAISE EXCEPTION 'Solo un administrador puede aplicar cambios de precios';
  END IF;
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
