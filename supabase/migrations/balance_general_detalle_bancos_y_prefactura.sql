-- Balance General: dos ajustes pedidos por el usuario.
-- 1) "Bancos Nacionales" era un solo monto; ahora se desglosa por banco real (payment_accounts.bank),
--    uniendo en un mismo renglón la cuenta y el Pago móvil de un mismo banco (comparten el mismo "bank").
-- 2) "Mercancía en tránsito" solo contaba imports en 'facturada'/'en_transito' (con cuentas_por_pagar ya
--    creada); se le olvidaba lo que sigue en 'prefactura' (factura del proveedor aún no registrada como CxP).
--    Ahora se valora directo desde import_items (cantidad x costo unitario), igual que get_inventario_en_transito().
CREATE OR REPLACE FUNCTION public.get_balance_general()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_owner uuid; tz text := 'America/Caracas'; v_hoy date;
        v_caja numeric; v_bancos_nac numeric; v_bancos_int numeric; v_bancos_nac_detalle jsonb;
        v_fisica numeric; v_transito_paters numeric; v_transito_parkim numeric;
        v_rev_dia numeric; v_costo_dia numeric; v_gastos_dia numeric;
        v_manual jsonb;
BEGIN
  SELECT ra.target_user_id INTO v_owner FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF v_owner IS NULL THEN RAISE EXCEPTION 'No autorizado'; END IF;
  v_hoy := (now() AT TIME ZONE tz)::date;

  -- Caja General: caja chica + caja mayor, en USD
  SELECT COALESCE(SUM(CASE WHEN p.type = 'ingreso' THEN 1 ELSE -1 END *
                       ROUND(CASE p.currency WHEN 'USD' THEN p.amount ELSE p.amount / NULLIF(p.exchange_rate, 0) END, 2)), 0)
    INTO v_caja
    FROM petty_cash_movements p WHERE p.user_id = v_owner AND p.currency IN ('USD', 'COP');
  v_caja := v_caja + COALESCE((
    SELECT SUM(CASE WHEN m.type = 'ingreso' THEN 1 ELSE -1 END *
               ROUND(CASE m.currency WHEN 'USD' THEN m.amount ELSE m.amount / NULLIF(m.exchange_rate, 0) END, 2))
      FROM caja_mayor_movements m WHERE m.user_id = v_owner AND m.currency IN ('USD', 'COP')), 0);

  -- Bancos: Nacionales = todo lo que está en Bolívares; Internacionales/USDT = pesos colombianos, Zelle, USDT/Binance
  SELECT COALESCE(SUM(CASE WHEN b.type = 'ingreso' THEN 1 ELSE -1 END *
                       ROUND(COALESCE(b.amount_usd, CASE WHEN b.currency = 'USD' THEN b.amount END), 2))
                  FILTER (WHERE b.currency = 'VES'), 0),
         COALESCE(SUM(CASE WHEN b.type = 'ingreso' THEN 1 ELSE -1 END *
                       ROUND(COALESCE(b.amount_usd, CASE WHEN b.currency = 'USD' THEN b.amount END), 2))
                  FILTER (WHERE b.currency <> 'VES'), 0)
    INTO v_bancos_nac, v_bancos_int
    FROM bank_movements b WHERE b.user_id = v_owner AND COALESCE(b.status, 'confirmado') = 'confirmado';

  -- Bancos Nacionales por banco: cuenta y Pago móvil del mismo banco comparten "bank" y quedan en un solo renglón.
  -- Se incluye también el monto en Bs (sin convertir) para mostrar la tasa efectiva (Bs / USD) junto al equivalente en dólares.
  SELECT COALESCE(jsonb_agg(jsonb_build_object('label', x.bank, 'amount', x.amount, 'bs', x.bs) ORDER BY x.bank), '[]'::jsonb)
    INTO v_bancos_nac_detalle
    FROM (
      SELECT COALESCE(NULLIF(regexp_replace(pa.bank, '^\d{4} · ', ''), ''), 'Sin banco asignado') AS bank,
             COALESCE(SUM(CASE WHEN b.type = 'ingreso' THEN 1 ELSE -1 END *
                          ROUND(COALESCE(b.amount_usd, CASE WHEN b.currency = 'USD' THEN b.amount END), 2)), 0) AS amount,
             COALESCE(SUM(CASE WHEN b.type = 'ingreso' THEN 1 ELSE -1 END * b.amount), 0) AS bs
        FROM bank_movements b LEFT JOIN payment_accounts pa ON pa.id = b.payment_account_id
       WHERE b.user_id = v_owner AND COALESCE(b.status, 'confirmado') = 'confirmado' AND b.currency = 'VES'
       GROUP BY COALESCE(NULLIF(regexp_replace(pa.bank, '^\d{4} · ', ''), ''), 'Sin banco asignado')
    ) x;

  -- Inventario valorizado: mercancía física disponible (almacén principal + mostrario), a costo promedio
  SELECT COALESCE(SUM((p.quantity + COALESCE(ms.quantity, 0)) * COALESCE(p.average_cost, 0)), 0)
    INTO v_fisica
    FROM products p LEFT JOIN mostrario_stock ms ON ms.product_id = p.id
   WHERE p.user_id = v_owner;

  -- Mercancía en tránsito: por proveedor (Grupo Paters id=5 y Parkim id=1), a costo (cantidad x costo
  -- unitario) de import_items, incluyendo lo que todavía está en 'prefactura' (factura del proveedor aún
  -- sin registrar como cuenta por pagar), no solo lo ya facturado/en tránsito.
  -- Se compara por supplier_id, no por el nombre: "PARKİM" trae una İ turca que rompía el ILIKE por nombre.
  SELECT COALESCE(SUM(it.quantity * it.unit_cost) FILTER (WHERE i.supplier_id = 5), 0),
         COALESCE(SUM(it.quantity * it.unit_cost) FILTER (WHERE i.supplier_id = 1), 0)
    INTO v_transito_paters, v_transito_parkim
    FROM imports i JOIN import_items it ON it.import_id = i.id
   WHERE i.user_id = v_owner AND i.status IN ('prefactura', 'facturada', 'en_transito');

  -- Resultado neto del día: ventas - costo de ventas - gastos reales del día (sin traspasos, pagos a
  -- proveedores/importaciones ni cambios, que no son gasto sino movimiento de otra cuenta)
  SELECT COALESCE(SUM(-m.quantity_change * COALESCE(m.unit_price, 0)), 0), COALESCE(SUM(-m.quantity_change * COALESCE(m.cost_at_sale, 0)), 0)
    INTO v_rev_dia, v_costo_dia
    FROM stock_movements m
   WHERE m.user_id = v_owner AND m.type = 'Salida' AND m.purchase_id IS NOT NULL AND m.quantity_change < 0
     AND (m.timestamp AT TIME ZONE tz)::date = v_hoy;

  SELECT COALESCE(SUM(ROUND(CASE p.currency WHEN 'USD' THEN p.amount ELSE p.amount / NULLIF(p.exchange_rate, 0) END, 2)), 0)
    INTO v_gastos_dia
    FROM petty_cash_movements p
   WHERE p.user_id = v_owner AND p.type = 'retiro' AND p.currency IN ('USD', 'COP') AND p.movement_date = v_hoy
     AND p.cambio_id IS NULL
     AND NOT EXISTS (SELECT 1 FROM caja_mayor_movements mm WHERE mm.petty_cash_id = p.id)
     AND NOT EXISTS (SELECT 1 FROM cpp_abonos ca WHERE ca.caja_movement_id = p.id);
  v_gastos_dia := v_gastos_dia + COALESCE((
    SELECT SUM(ROUND(CASE m.currency WHEN 'USD' THEN m.amount ELSE m.amount / NULLIF(m.exchange_rate, 0) END, 2))
      FROM caja_mayor_movements m
     WHERE m.user_id = v_owner AND m.type = 'retiro' AND m.currency IN ('USD', 'COP') AND m.movement_date = v_hoy
       AND m.cambio_id IS NULL AND m.petty_cash_id IS NULL), 0);
  v_gastos_dia := v_gastos_dia + COALESCE((
    SELECT SUM(ROUND(COALESCE(b.amount_usd, CASE WHEN b.currency = 'USD' THEN b.amount END), 2))
      FROM bank_movements b
     WHERE b.user_id = v_owner AND b.type = 'egreso' AND COALESCE(b.status, 'confirmado') = 'confirmado' AND b.movement_date = v_hoy
       AND b.cambio_id IS NULL AND b.import_id IS NULL AND b.import_payment_id IS NULL
       AND NOT EXISTS (SELECT 1 FROM cpp_abonos ca WHERE ca.bank_movement_id = b.id)), 0);

  SELECT jsonb_object_agg(key, amount) INTO v_manual FROM balance_general_manual WHERE user_id = v_owner;
  v_manual := COALESCE(v_manual, '{}'::jsonb);

  RETURN jsonb_build_object(
    'caja_general', v_caja,
    'bancos_nacionales', v_bancos_nac,
    'bancos_nacionales_detalle', v_bancos_nac_detalle,
    'bancos_internacionales', v_bancos_int,
    'mercancia_fisica', v_fisica,
    'transito_paters', v_transito_paters,
    'transito_parkim', v_transito_parkim,
    'resultado_neto_dia', v_rev_dia - v_costo_dia - v_gastos_dia,
    'capital_social', COALESCE(v_manual->>'capital_social', '0')::numeric,
    'resultados_acumulados', COALESCE(v_manual->>'resultados_acumulados', '0')::numeric,
    'retenciones_iva_comisiones', COALESCE(v_manual->>'retenciones_iva_comisiones', '0')::numeric,
    'sueldos_salarios_por_pagar', COALESCE(v_manual->>'sueldos_salarios_por_pagar', '0')::numeric
  );
END $function$;

GRANT EXECUTE ON FUNCTION public.get_balance_general() TO authenticated;
