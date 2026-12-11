-- "Por deterioro" deja de ser un precio manual por producto (son demasiados para escribirlos uno por uno) y pasa
-- a ser un PORCENTAJE sobre Mayor 1, igual que Mayor 2 y Gran mayor: se configura en Ajuste de precios y se
-- aplica a todos los productos visibles de una vez. products.price_deterioro sigue guardando el resultado por
-- producto (lo sigue usando Ventas al elegir "Por deterioro"), solo cambia CÓMO se calcula y se guarda.
--
-- apply_product_prices (igual firma, no hace falta DROP): ahora también guarda price_deterioro cuando el
-- llamador manda la clave "deterioro". Si no la manda (p. ej. el análisis de costos de importación, que no
-- toca este precio), se deja tal como estaba guardado.
CREATE OR REPLACE FUNCTION public.apply_product_prices(p_rows jsonb, p_source text DEFAULT 'manual'::text, p_import_id bigint DEFAULT NULL::bigint)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; el jsonb; pr record; n int := 0; v_det numeric;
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
    v_det := CASE WHEN el ? 'deterioro' THEN (el->>'deterioro')::numeric ELSE pr.price_deterioro END;
    INSERT INTO product_price_log (user_id, product_id, old_price, new_price, old_mayor2, new_mayor2, old_gran_mayor, new_gran_mayor, old_pdv, new_pdv, old_deterioro, new_deterioro, source, import_id)
    VALUES (ctx.target_user_id, pr.id, pr.price, (el->>'price')::numeric, pr.price_mayor2, (el->>'mayor2')::numeric,
            pr.price_gran_mayor, (el->>'gran')::numeric, pr.price_pdv, (el->>'pdv')::numeric, pr.price_deterioro, v_det, COALESCE(p_source, 'manual'), p_import_id);
    UPDATE products SET price = (el->>'price')::numeric, price_mayor2 = (el->>'mayor2')::numeric,
           price_gran_mayor = (el->>'gran')::numeric, price_pdv = (el->>'pdv')::numeric, price_deterioro = v_det, updated_at = now()
     WHERE id = pr.id;
    n := n + 1;
  END LOOP;
  RETURN n;
END $function$;

-- ya no se usa (el precio por deterioro no se escribe a mano por producto)
DROP FUNCTION IF EXISTS public.set_product_deterioro_price(bigint, numeric);
