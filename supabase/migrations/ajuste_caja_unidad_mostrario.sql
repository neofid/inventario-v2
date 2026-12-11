-- Ajustes de inventario: ahora cada línea de una descarga o carga dice si la cantidad es en cajas o en
-- unidades sueltas ("mode": 'caja' | 'unidad'). Antes, cualquier cantidad se restaba/sumaba tal cual a
-- products.quantity (el Almacén Principal) -- si alguien descargaba, por ejemplo, 3 unidades dañadas de
-- una caja de 12, el Almacén quedaba en una cantidad que ya no era múltiplo de 12: una "caja huérfana"
-- invisible, el mismo problema que ya tuvimos con las devoluciones.
--
-- Ahora, cuando la línea es "unidad" en un producto que se vende por caja:
--  - Descarga: se abre (sale del Almacén) la caja completa que haga falta, y las unidades buenas que
--    sobran de esa caja pasan al Mostrario (detallados), no se pierden ni quedan invisibles.
--  - Carga: las unidades sueltas entran directo al Mostrario -- el Almacén Principal nunca llega a tener
--    menos de una caja completa.
-- Cuando la línea es "caja" (o el producto no se vende por caja), se comporta igual que antes: la
-- cantidad escrita son cajas (se convierte a unidades) y todo se mueve en el Almacén Principal.

ALTER TABLE inventory_adjustment_lines ADD COLUMN IF NOT EXISTS mode text;
ALTER TABLE inventory_adjustment_lines ADD COLUMN IF NOT EXISTS box_units integer;
ALTER TABLE inventory_adjustment_lines ADD COLUMN IF NOT EXISTS mostrario_units integer NOT NULL DEFAULT 0;

CREATE OR REPLACE FUNCTION public.create_inventory_adjustment(p_kind text, p_reason_code text, p_reason text, p_lines jsonb, p_code_id uuid DEFAULT NULL::uuid, p_ref text DEFAULT NULL::text, p_truck bigint DEFAULT NULL::bigint, p_expense_type text DEFAULT NULL::text)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; k record; v_n int; v_id bigint; el jsonb; pr record; v_qty_raw int; v_qty int; v_mode text; v_box int;
        v_change int; v_mostrario_units int; v_new int; v_label text; v_by_name text; v_appr uuid; v_appr_name text;
        v_pos int := 0; v_neg int := 0; v_note text; v_boxes int;
BEGIN
  SELECT ra.role, ra.target_user_id, ra.display_name INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('admin', 'oficina', 'almacen') THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF p_kind NOT IN ('ajuste', 'cambio') THEN RAISE EXCEPTION 'Tipo de ajuste inválido'; END IF;
  v_label := CASE p_reason_code
    WHEN 'deterioro' THEN 'Deterioro o producto dañado' WHEN 'vencido' THEN 'Producto vencido' WHEN 'perdida' THEN 'Pérdida o robo'
    WHEN 'consumo' THEN 'Consumo interno' WHEN 'conteo' THEN 'Diferencia de conteo' WHEN 'error_factura' THEN 'Error de facturación o de carga'
    WHEN 'proveedor' THEN 'Devolución al proveedor' WHEN 'otro' THEN 'Otro motivo' ELSE NULL END;
  IF v_label IS NULL THEN RAISE EXCEPTION 'Elige el motivo del ajuste'; END IF;
  IF p_reason_code IN ('otro', 'error_factura') AND btrim(COALESCE(p_reason, '')) = '' THEN RAISE EXCEPTION 'Escribe la razón o causa del ajuste'; END IF;
  IF p_lines IS NULL OR jsonb_array_length(p_lines) = 0 THEN RAISE EXCEPTION 'Agrega al menos un producto'; END IF;
  -- solo un administrador lo realiza; los demás necesitan que un administrador lo autorice con su código
  IF ctx.role <> 'admin' THEN
    IF p_code_id IS NULL THEN RAISE EXCEPTION 'Un ajuste de inventario necesita la autorización de un administrador'; END IF;
    SELECT * INTO k FROM cambio_codes WHERE id = p_code_id AND requester = auth.uid() AND target_user_id = ctx.target_user_id FOR UPDATE;
    IF NOT FOUND OR k.used_at IS NOT NULL OR k.verified_at IS NULL OR k.verified_at < now() - interval '5 minutes' THEN RAISE EXCEPTION 'Falta la autorización con código para este ajuste'; END IF;
    IF (k.payload->>'kind') IS DISTINCT FROM 'ajuste' OR (k.payload->>'ref') IS DISTINCT FROM p_ref THEN RAISE EXCEPTION 'El código es de otro ajuste'; END IF;
    IF NOT EXISTS (SELECT 1 FROM role_ctx rc WHERE rc.account_id = k.approver AND rc.target_user_id = ctx.target_user_id AND rc.role = 'admin' AND rc.active) THEN RAISE EXCEPTION 'Solo un administrador puede autorizar'; END IF;
    UPDATE cambio_codes SET used_at = now() WHERE id = k.id;
    v_appr := k.approver;
    SELECT display_name INTO v_appr_name FROM role_ctx WHERE account_id = k.approver AND target_user_id = ctx.target_user_id LIMIT 1;
  END IF;
  v_by_name := COALESCE(ctx.display_name, 'Usuario');
  PERFORM pg_advisory_xact_lock(hashtext('adj:' || ctx.target_user_id::text));
  SELECT COALESCE(max(adj_number), 0) + 1 INTO v_n FROM inventory_adjustments WHERE user_id = ctx.target_user_id;
  INSERT INTO inventory_adjustments (user_id, adj_number, kind, reason_code, reason_label, reason_text, created_by, created_by_name, approved_by, approved_by_name, truck_id, expense_type)
  VALUES (ctx.target_user_id, v_n, p_kind, p_reason_code, v_label, NULLIF(btrim(COALESCE(p_reason, '')), ''), auth.uid(), v_by_name, v_appr, v_appr_name, CASE WHEN p_reason_code = 'consumo' THEN p_truck END, CASE WHEN p_reason_code = 'consumo' AND p_truck IS NOT NULL THEN COALESCE(NULLIF(btrim(COALESCE(p_expense_type, '')), ''), 'Aceite y filtros') END) RETURNING id INTO v_id;
  v_note := 'AJUSTE N° ' || lpad(v_n::text, 4, '0') || ' · ' || v_label || COALESCE(' · ' || NULLIF(btrim(COALESCE(p_reason, '')), ''), '');
  FOR el IN SELECT * FROM jsonb_array_elements(p_lines) LOOP
    v_qty_raw := (el->>'qty')::int;
    IF v_qty_raw IS NULL OR v_qty_raw = 0 THEN RAISE EXCEPTION 'La cantidad de cada producto no puede ser cero'; END IF;
    v_mode := NULLIF(el->>'mode', '');
    IF v_mode IS NOT NULL AND v_mode NOT IN ('caja', 'unidad') THEN RAISE EXCEPTION 'Modo de cantidad no válido'; END IF;
    SELECT * INTO pr FROM products WHERE id = (el->>'product_id')::bigint AND user_id = ctx.target_user_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Producto no encontrado'; END IF;
    v_box := COALESCE(pr.units_per_box, 1);

    -- "caja": lo escrito son cajas, se convierte a unidades. "unidad" o sin modo: ya son unidades.
    v_qty := CASE WHEN v_mode = 'caja' AND v_box > 1 THEN v_qty_raw * v_box ELSE v_qty_raw END;

    v_mostrario_units := 0;
    IF v_mode = 'unidad' AND v_box > 1 AND p_kind = 'ajuste' THEN
      IF v_qty < 0 THEN
        -- se descargan unidades sueltas de un producto que se maneja por caja: se abre la(s) caja(s)
        -- completas que haga falta en el Almacén Principal, y lo que sobra de esa caja (lo que no se
        -- dañó/perdió) pasa al Mostrario, en vez de quedar como una caja incompleta invisible.
        v_boxes := ceil(abs(v_qty)::numeric / v_box)::int;
        v_change := -(v_boxes * v_box);
        v_mostrario_units := v_boxes * v_box + v_qty; -- v_qty es negativo: boxes*box - abs(v_qty)
      ELSE
        -- se cargan unidades sueltas encontradas: entran directo al Mostrario, no abren caja en el Almacén
        v_change := 0;
        v_mostrario_units := v_qty;
      END IF;
    ELSE
      v_change := v_qty;
    END IF;

    v_new := COALESCE(pr.quantity, 0) + v_change;
    IF v_new < 0 THEN RAISE EXCEPTION 'No hay existencia suficiente de % (hay %)', pr.name, COALESCE(pr.quantity, 0); END IF;
    IF v_change <> 0 THEN UPDATE products SET quantity = v_new WHERE id = pr.id; END IF;

    INSERT INTO inventory_adjustment_lines (adj_id, product_id, product_name, product_sku, qty_change, unit_cost, qty_before, qty_after, mode, box_units, mostrario_units)
    VALUES (v_id, pr.id, pr.name, pr.sku, v_change, COALESCE(pr.average_cost, 0), COALESCE(pr.quantity, 0), v_new, v_mode, CASE WHEN v_mode IS NOT NULL THEN v_box END, v_mostrario_units);

    IF v_change <> 0 THEN
      INSERT INTO stock_movements (user_id, product_id, quantity_change, type, notes, unit_price, cost_at_sale, timestamp, seller_id, adjustment_id)
      VALUES (ctx.target_user_id, pr.id, v_change, 'Ajuste',
              v_note || (CASE WHEN v_mode = 'caja' THEN '|mode:caja|box:' || v_box WHEN v_mode = 'unidad' THEN '|mode:unidad' ELSE '' END),
              COALESCE(pr.average_cost, 0), CASE WHEN v_change < 0 THEN COALESCE(pr.average_cost, 0) END, now(), NULL, v_id);
    END IF;

    IF v_mostrario_units <> 0 THEN
      INSERT INTO mostrario_stock (product_id, user_id, quantity, seller_id) VALUES (pr.id, ctx.target_user_id, 0, NULL)
        ON CONFLICT (product_id) WHERE seller_id IS NULL DO NOTHING;
      UPDATE mostrario_stock SET quantity = quantity + v_mostrario_units WHERE product_id = pr.id AND seller_id IS NULL;
      INSERT INTO stock_movements (user_id, product_id, quantity_change, type, notes, warehouse, timestamp, adjustment_id)
      VALUES (ctx.target_user_id, pr.id, v_mostrario_units,
              CASE WHEN v_mostrario_units > 0 THEN 'Entrada' ELSE 'Salida' END,
              v_note || ' · unidades buenas que pasan al mostrario', 'mostrario', now(), v_id);
    END IF;

    IF v_change > 0 THEN v_pos := v_pos + 1; ELSIF v_change < 0 THEN v_neg := v_neg + 1; END IF;
  END LOOP;
  IF p_kind = 'cambio' AND (v_pos = 0 OR v_neg = 0) THEN RAISE EXCEPTION 'Un cambio de producto necesita uno que sale y otro que entra'; END IF;
  RETURN v_id;
END $function$;

GRANT EXECUTE ON FUNCTION public.create_inventory_adjustment(text, text, text, jsonb, uuid, text, bigint, text) TO authenticated;
