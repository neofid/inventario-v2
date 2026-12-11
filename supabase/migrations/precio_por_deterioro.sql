-- Precio especial "Por deterioro": para productos que llegaron con envases partidos, doblados, sin caja o con
-- algún defecto de fábrica. A diferencia de Mayor 2/Gran mayor/PDV (que se calculan con una fórmula), este precio
-- no tiene fórmula: cada producto lo tiene o no, y se escribe a mano. Se aplica por LÍNEA al vender (no a toda
-- la factura), porque normalmente solo algunas unidades de la venta están dañadas, no todo el pedido.
ALTER TABLE public.products ADD COLUMN IF NOT EXISTS price_deterioro numeric;

ALTER TABLE public.product_price_log ADD COLUMN IF NOT EXISTS old_deterioro numeric;
ALTER TABLE public.product_price_log ADD COLUMN IF NOT EXISTS new_deterioro numeric;

-- Pone o quita (null) el precio por deterioro de un producto. Solo administrador, igual que el resto de precios.
CREATE OR REPLACE FUNCTION public.set_product_deterioro_price(p_product_id bigint, p_price numeric)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE ctx record; pr record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role <> 'admin' THEN RAISE EXCEPTION 'Solo un administrador puede cambiar precios'; END IF;
  IF p_price IS NOT NULL AND p_price < 0 THEN RAISE EXCEPTION 'Precio no válido'; END IF;
  SELECT * INTO pr FROM products WHERE id = p_product_id AND user_id = ctx.target_user_id FOR UPDATE;
  IF pr.id IS NULL THEN RAISE EXCEPTION 'Producto no encontrado'; END IF;
  INSERT INTO product_price_log (user_id, product_id, old_deterioro, new_deterioro, source) VALUES (ctx.target_user_id, pr.id, pr.price_deterioro, p_price, 'deterioro');
  UPDATE products SET price_deterioro = p_price, updated_at = now() WHERE id = pr.id;
END $function$;
GRANT EXECUTE ON FUNCTION public.set_product_deterioro_price(bigint, numeric) TO authenticated;

-- apply_product_prices (Ajuste de precios, bulk) no toca el deterioro: no es parte de esa fórmula y no debe
-- borrarse cada vez que se hace un ajuste masivo de Mayor 1/2/Gran mayor/PDV.
