-- Balance General (reporte en Módulo de Reportes). Junta en vivo lo que el usuario llevaba a mano en un
-- Excel: efectivo, bancos, cuentas por cobrar/pagar, inventario valorizado y mercancía en tránsito.
-- Cuatro cifras de patrimonio (Capital Social, Resultados Acumulados, Retenciones/IVA/Comisiones y
-- Sueldos y Salarios por Pagar) no tienen todavía una tabla que las lleve en el sistema -- quedan como
-- campos editables que el usuario actualiza desde el propio reporte.

CREATE TABLE IF NOT EXISTS balance_general_manual (
  user_id uuid NOT NULL,
  key text NOT NULL,
  amount numeric NOT NULL DEFAULT 0,
  updated_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id, key)
);
ALTER TABLE balance_general_manual ENABLE ROW LEVEL SECURITY;

CREATE OR REPLACE FUNCTION public.set_balance_general_manual(p_key text, p_amount numeric)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('admin', 'oficina') THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF p_key NOT IN ('capital_social', 'resultados_acumulados', 'retenciones_iva_comisiones', 'sueldos_salarios_por_pagar') THEN
    RAISE EXCEPTION 'Campo no válido';
  END IF;
  INSERT INTO balance_general_manual (user_id, key, amount, updated_at) VALUES (ctx.target_user_id, p_key, COALESCE(p_amount, 0), now())
    ON CONFLICT (user_id, key) DO UPDATE SET amount = COALESCE(p_amount, 0), updated_at = now();
END $function$;

CREATE OR REPLACE FUNCTION public.get_balance_general()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_owner uuid; tz text := 'America/Caracas'; v_hoy date;
        v_caja numeric; v_bancos_nac numeric; v_bancos_int numeric;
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

  -- Inventario valorizado: mercancía física disponible (almacén principal + mostrario), a costo promedio
  SELECT COALESCE(SUM((p.quantity + COALESCE(ms.quantity, 0)) * COALESCE(p.average_cost, 0)), 0)
    INTO v_fisica
    FROM products p LEFT JOIN mostrario_stock ms ON ms.product_id = p.id
   WHERE p.user_id = v_owner;

  -- Mercancía en tránsito: por proveedor (Grupo Paters y Parkim), lo facturado de importaciones que aún no se han recibido
  SELECT COALESCE(SUM(cpp.total_amount) FILTER (WHERE i.supplier_name ILIKE '%paters%'), 0),
         COALESCE(SUM(cpp.total_amount) FILTER (WHERE i.supplier_name ILIKE '%parkim%'), 0)
    INTO v_transito_paters, v_transito_parkim
    FROM imports i JOIN cuentas_por_pagar cpp ON cpp.id = i.cpp_id
   WHERE i.user_id = v_owner AND i.status IN ('facturada', 'en_transito');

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
GRANT EXECUTE ON FUNCTION public.set_balance_general_manual(text, numeric) TO authenticated;
