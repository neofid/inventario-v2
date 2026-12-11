-- Mostrario por vendedor: para manejar las muestras que Oficina le entrega a un
-- vendedor (se las deja al cliente y luego se facturan, o las devuelve sin vender)
-- sin crear nunca una cuenta por cobrar a nombre del vendedor. Reutiliza el
-- mostrario que ya existe (unidades sueltas), solo le agrega de quién es cada
-- lote: seller_id NULL sigue siendo el mostrario general de siempre (sin cambios
-- para las pantallas que ya lo usan).

ALTER TABLE public.mostrario_stock ADD COLUMN IF NOT EXISTS seller_id bigint REFERENCES public.sellers(id);

-- antes product_id era la llave primaria (un solo montón por producto); ahora puede
-- haber una fila general (seller_id NULL) y una fila por cada vendedor con ese producto
ALTER TABLE public.mostrario_stock DROP CONSTRAINT IF EXISTS mostrario_stock_pkey;
DROP INDEX IF EXISTS mostrario_stock_general_uq;
DROP INDEX IF EXISTS mostrario_stock_seller_uq;
CREATE UNIQUE INDEX mostrario_stock_general_uq ON public.mostrario_stock (product_id) WHERE seller_id IS NULL;
CREATE UNIQUE INDEX mostrario_stock_seller_uq ON public.mostrario_stock (product_id, seller_id) WHERE seller_id IS NOT NULL;

-- Mueve unidades entre el almacén principal y el mostrario (general o de un vendedor).
-- En los dos sentidos solo se mueven cajas completas (múltiplos de las unidades por
-- caja): antes esto solo se exigía al pasar hacia el mostrario; devolver 3 unidades
-- sueltas al principal también descuadraba el conteo de cajas del almacén.
-- Cambia de 4 a 5 parámetros (se agrega p_seller_id): hay que tumbar la versión
-- vieja primero, si no PostgREST deja las dos y las llamadas quedan ambiguas.
DROP FUNCTION IF EXISTS public.mostrario_transfer(bigint, integer, text, text);

CREATE OR REPLACE FUNCTION public.mostrario_transfer(p_product bigint, p_units integer, p_dir text, p_note text DEFAULT NULL::text, p_seller_id bigint DEFAULT NULL::bigint)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE v_owner uuid; v_main integer; v_mos integer; v_note text; v_box integer; v_seller_name text;
BEGIN
  SELECT ra.target_user_id INTO v_owner FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active AND ra.role IN ('oficina', 'admin');
  IF v_owner IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF p_units IS NULL OR p_units <= 0 THEN RAISE EXCEPTION 'Escribe cuántas unidades'; END IF;
  IF p_dir NOT IN ('to_mostrario', 'to_principal') THEN RAISE EXCEPTION 'Dirección no válida'; END IF;
  IF p_seller_id IS NOT NULL THEN
    SELECT name INTO v_seller_name FROM sellers WHERE id = p_seller_id AND user_id = v_owner;
    IF v_seller_name IS NULL THEN RAISE EXCEPTION 'Vendedor no encontrado'; END IF;
  END IF;

  -- en los dos sentidos solo se mueven cajas completas, para no descuadrar el inventario de cajas del almacén principal
  SELECT GREATEST(COALESCE(units_per_box, 1), 1) INTO v_box FROM products WHERE id = p_product AND user_id = v_owner;
  IF v_box > 1 AND p_units % v_box <> 0 THEN
    RAISE EXCEPTION 'Solo se pasan cajas completas: múltiplos de % unidades', v_box;
  END IF;

  SELECT quantity INTO v_main FROM products WHERE id = p_product AND user_id = v_owner FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Producto no encontrado'; END IF;

  IF p_seller_id IS NULL THEN
    INSERT INTO mostrario_stock (product_id, user_id, quantity, seller_id) VALUES (p_product, v_owner, 0, NULL)
      ON CONFLICT (product_id) WHERE seller_id IS NULL DO NOTHING;
    SELECT quantity INTO v_mos FROM mostrario_stock WHERE product_id = p_product AND seller_id IS NULL FOR UPDATE;
  ELSE
    INSERT INTO mostrario_stock (product_id, user_id, quantity, seller_id) VALUES (p_product, v_owner, 0, p_seller_id)
      ON CONFLICT (product_id, seller_id) WHERE seller_id IS NOT NULL DO NOTHING;
    SELECT quantity INTO v_mos FROM mostrario_stock WHERE product_id = p_product AND seller_id = p_seller_id FOR UPDATE;
  END IF;

  v_note := COALESCE(NULLIF(btrim(COALESCE(p_note, '')), ''),
    CASE WHEN p_dir = 'to_mostrario'
      THEN 'Transferencia del almacén principal al mostrario' || CASE WHEN v_seller_name IS NOT NULL THEN ' de ' || v_seller_name ELSE '' END
      ELSE 'Transferencia del mostrario' || CASE WHEN v_seller_name IS NOT NULL THEN ' de ' || v_seller_name ELSE '' END || ' al almacén principal'
    END);

  IF p_dir = 'to_mostrario' THEN
    IF v_main < p_units THEN RAISE EXCEPTION 'En el almacén principal solo hay % unidades', v_main; END IF;
    UPDATE products SET quantity = quantity - p_units, updated_at = now() WHERE id = p_product;
    IF p_seller_id IS NULL THEN
      UPDATE mostrario_stock SET quantity = quantity + p_units WHERE product_id = p_product AND seller_id IS NULL;
    ELSE
      UPDATE mostrario_stock SET quantity = quantity + p_units WHERE product_id = p_product AND seller_id = p_seller_id;
    END IF;
    INSERT INTO stock_movements (product_id, quantity_change, type, notes, user_id, seller_id) VALUES (p_product, -p_units, 'Ajuste', v_note, v_owner, p_seller_id);
    INSERT INTO stock_movements (product_id, quantity_change, type, notes, user_id, warehouse, seller_id) VALUES (p_product, p_units, 'Ajuste', v_note, v_owner, 'mostrario', p_seller_id);
  ELSE
    IF COALESCE(v_mos, 0) < p_units THEN RAISE EXCEPTION 'En el mostrario solo hay % unidades', COALESCE(v_mos, 0); END IF;
    IF p_seller_id IS NULL THEN
      UPDATE mostrario_stock SET quantity = quantity - p_units WHERE product_id = p_product AND seller_id IS NULL;
    ELSE
      UPDATE mostrario_stock SET quantity = quantity - p_units WHERE product_id = p_product AND seller_id = p_seller_id;
    END IF;
    UPDATE products SET quantity = quantity + p_units, updated_at = now() WHERE id = p_product;
    INSERT INTO stock_movements (product_id, quantity_change, type, notes, user_id, warehouse, seller_id) VALUES (p_product, -p_units, 'Ajuste', v_note, v_owner, 'mostrario', p_seller_id);
    INSERT INTO stock_movements (product_id, quantity_change, type, notes, user_id, seller_id) VALUES (p_product, p_units, 'Ajuste', v_note, v_owner, p_seller_id);
  END IF;
END $$;

GRANT EXECUTE ON FUNCTION public.mostrario_transfer(bigint, integer, text, text, bigint) TO authenticated;

-- Mostrario general (sin vendedor) o el de un vendedor puntual, según p_seller_id:
-- lo usa la pantalla de Ventas para armar el carrito ("Mostrario" / muestra de un
-- vendedor) y la de transferencias. Antes no tenía parámetros; al agregarle uno
-- opcional hay que tumbar la versión vieja primero (si no, PostgREST deja las dos
-- y las llamadas sin ese parámetro quedan ambiguas).
DROP FUNCTION IF EXISTS public.get_mostrario();

CREATE OR REPLACE FUNCTION public.get_mostrario(p_seller_id bigint DEFAULT NULL::bigint) RETURNS TABLE(product_id bigint, sku text, name text, marca text, units_per_box integer, price numeric, average_cost numeric, active boolean, principal integer, mostrario integer)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE v_owner uuid;
BEGIN
  SELECT ra.target_user_id INTO v_owner FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active AND ra.role IN ('oficina', 'admin');
  IF v_owner IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
  RETURN QUERY SELECT p.id::bigint, p.sku, p.name, p.marca, COALESCE(p.units_per_box, 1), p.price::numeric, p.average_cost::numeric, p.active, p.quantity::integer, COALESCE(m.quantity, 0)
    FROM products p LEFT JOIN mostrario_stock m ON m.product_id = p.id AND m.seller_id IS NOT DISTINCT FROM p_seller_id
    WHERE p.user_id = v_owner ORDER BY p.sku;
END $$;

GRANT EXECUTE ON FUNCTION public.get_mostrario(bigint) TO authenticated;

-- Qué tiene cada vendedor en su mostrario (muestras entregadas), para que Oficina
-- le haga seguimiento: cuánto tiempo lleva sin venderse ni devolverse.
CREATE OR REPLACE FUNCTION public.get_mostrario_por_vendedor() RETURNS TABLE(
  seller_id bigint, seller_name text, product_id bigint, sku text, name text, units_per_box integer, quantity integer, delivered_at timestamp with time zone
)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE v_owner uuid;
BEGIN
  SELECT ra.target_user_id INTO v_owner FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active AND ra.role IN ('oficina', 'admin');
  IF v_owner IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
  RETURN QUERY
  SELECT m.seller_id, s.name, p.id::bigint, p.sku, p.name, COALESCE(p.units_per_box, 1), m.quantity,
    (SELECT max(sm.created_at) FROM stock_movements sm
      WHERE sm.product_id = p.id AND sm.user_id = v_owner AND sm.seller_id = m.seller_id
        AND sm.warehouse = 'mostrario' AND sm.quantity_change > 0)
  FROM mostrario_stock m
  JOIN products p ON p.id = m.product_id AND p.user_id = v_owner
  JOIN sellers s ON s.id = m.seller_id AND s.user_id = v_owner
  WHERE m.seller_id IS NOT NULL AND m.quantity > 0
  ORDER BY s.name, p.sku;
END $$;

GRANT EXECUTE ON FUNCTION public.get_mostrario_por_vendedor() TO authenticated;

-- Al facturar desde el mostrario de un vendedor (las muestras que tenía en la calle),
-- se descuenta de SU lote, no del mostrario general; la cuenta por cobrar sigue
-- naciendo a nombre del cliente real, nunca del vendedor. El resto (chequeo de
-- crédito, código OTP si aplica) queda igual que la versión vigente.
--
-- p_source_seller_id es NUEVO y es un parámetro aparte de p_seller_id a propósito:
-- p_seller_id ya existía y es de quién se acredita la venta (comisión); de dónde
-- sale el inventario (general o la muestra de un vendedor puntual) es otra cosa,
-- y no se pueden mezclar: con muchas ventas ya en producción, p_seller_id casi
-- siempre va con el vendedor del cliente aunque la venta sea del mostrario
-- general, así que si p_source_seller_id tomara ese mismo valor por defecto,
-- esas ventas normales empezarían a fallar buscando una muestra que no existe.
-- Cambia de 7 a 8 parámetros: hay que tumbar la versión vieja primero.
DROP FUNCTION IF EXISTS public.mostrario_sale(bigint, jsonb, boolean, integer, text, bigint, uuid);

CREATE OR REPLACE FUNCTION public.mostrario_sale(p_client_id bigint, p_items jsonb, p_credit boolean, p_credit_days integer DEFAULT 30, p_payment_method text DEFAULT NULL::text, p_seller_id bigint DEFAULT NULL::bigint, p_code_id uuid DEFAULT NULL::uuid, p_source_seller_id bigint DEFAULT NULL::bigint) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE ctx record; cl record; el jsonb; pr record; v_qty integer; v_price numeric; v_mos integer; v_num integer; v_pid text; v_total numeric := 0; v_days integer; v_seller bigint; v_office bigint; v_n integer := 0; v_reasons text[];
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active AND ra.role IN ('oficina', 'admin');
  IF ctx IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
  SELECT * INTO cl FROM clients WHERE id = p_client_id AND user_id = ctx.target_user_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Elige un cliente'; END IF;
  IF p_items IS NULL OR jsonb_array_length(p_items) = 0 THEN RAISE EXCEPTION 'Agrega al menos un producto'; END IF;
  v_days := CASE WHEN p_credit THEN COALESCE(p_credit_days, 30) ELSE 0 END;
  IF p_credit AND (v_days < 1 OR v_days > 365) THEN RAISE EXCEPTION 'Los días de crédito deben estar entre 1 y 365'; END IF;
  IF p_credit AND v_days > 30 AND ctx.role <> 'admin' THEN RAISE EXCEPTION 'Solo hasta 30 días de crédito. Un administrador puede ampliarlo.'; END IF;
  v_seller := COALESCE(p_seller_id, cl.seller_id);
  v_reasons := credit_check_reasons(ctx.target_user_id, p_client_id,
                 (SELECT COALESCE(sum((e.value->>'quantity')::numeric * (e.value->>'unit_price')::numeric), 0) FROM jsonb_array_elements(p_items) e), true);
  IF COALESCE(array_length(v_reasons, 1), 0) > 0 THEN
    PERFORM public._pedido_use_code(p_code_id, p_client_id);
  END IF;
  -- las unidades detalladas del mostrario solo las factura Oficina o un administrador (arriba); el vendedor de la venta puede ser el del cliente
  PERFORM pg_advisory_xact_lock(hashtext('sale_number:' || ctx.target_user_id::text));
  SELECT COALESCE(max(sale_number), 0) + 1 INTO v_num FROM stock_movements WHERE user_id = ctx.target_user_id AND type = 'Salida' AND sale_number IS NOT NULL;
  v_pid := (floor(extract(epoch FROM clock_timestamp()) * 1000))::bigint::text;
  FOR el IN SELECT * FROM jsonb_array_elements(p_items) LOOP
    v_qty := (el->>'quantity')::integer;
    v_price := (el->>'unit_price')::numeric;
    IF v_qty IS NULL OR v_qty <= 0 THEN RAISE EXCEPTION 'Cantidad no válida'; END IF;
    IF v_price IS NULL OR v_price < 0 THEN RAISE EXCEPTION 'Precio no válido'; END IF;
    SELECT * INTO pr FROM products WHERE id = (el->>'product_id')::bigint AND user_id = ctx.target_user_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Producto no encontrado'; END IF;
    -- las muestras que tenía un vendedor se descuentan de SU lote (p_source_seller_id);
    -- si no se indica (venta de mostrador normal), se descuenta del mostrario general
    IF p_source_seller_id IS NOT NULL THEN
      SELECT quantity INTO v_mos FROM mostrario_stock WHERE product_id = pr.id AND seller_id = p_source_seller_id FOR UPDATE;
      IF COALESCE(v_mos, 0) < v_qty THEN RAISE EXCEPTION 'Ese vendedor solo tiene % unidades de % en su mostrario', COALESCE(v_mos, 0), pr.name; END IF;
      UPDATE mostrario_stock SET quantity = quantity - v_qty WHERE product_id = pr.id AND seller_id = p_source_seller_id;
    ELSE
      SELECT quantity INTO v_mos FROM mostrario_stock WHERE product_id = pr.id AND seller_id IS NULL FOR UPDATE;
      IF COALESCE(v_mos, 0) < v_qty THEN RAISE EXCEPTION 'En el mostrario solo hay % unidades de %', COALESCE(v_mos, 0), pr.name; END IF;
      UPDATE mostrario_stock SET quantity = quantity - v_qty WHERE product_id = pr.id AND seller_id IS NULL;
    END IF;
    INSERT INTO stock_movements (product_id, quantity_change, type, notes, timestamp, client_id, unit_price, cost_at_sale, purchase_id, sale_number, payment_method, seller_id, user_id, warehouse)
    VALUES (pr.id, -v_qty, 'Salida', 'Venta|mode:unidad|mostrario', now(), p_client_id, v_price, pr.average_cost, v_pid, v_num, NULLIF(btrim(COALESCE(p_payment_method, '')), ''), v_seller, ctx.target_user_id, 'mostrario');
    v_total := v_total + v_qty * v_price;
    v_n := v_n + 1;
  END LOOP;
  INSERT INTO cuentas_por_cobrar (user_id, purchase_id, sale_number, client_id, client_name, client_rif, total_amount, paid_amount, credit_days, issue_date, due_date, status, seller_id, payment_type)
  VALUES (ctx.target_user_id, v_pid, v_num, p_client_id, cl.name, cl.rif, round(v_total, 2), 0, v_days, now(), now() + make_interval(days => v_days), 'pendiente', v_seller, CASE WHEN p_credit THEN 'credito' ELSE 'contado' END);
  RETURN jsonb_build_object('sale_number', v_num, 'purchase_id', v_pid, 'total', round(v_total, 2), 'lines', v_n);
END $$;
