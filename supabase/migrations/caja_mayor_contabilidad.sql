-- Caja mayor en la contabilidad: cuentas 1.1.01.03 y 1.1.01.04 (dentro de Caja). Un traspaso entre cajas es Debe en una y Haber en la otra, sin gasto ni ingreso.


DO $$
DECLARE r record; v_parent bigint; v_id bigint;
BEGIN
  FOR r IN SELECT DISTINCT user_id FROM acct_accounts WHERE code = '1.1.01.01' LOOP
    SELECT id INTO v_parent FROM acct_accounts WHERE user_id = r.user_id AND code = '1.1.01';
    IF NOT EXISTS (SELECT 1 FROM acct_accounts WHERE user_id = r.user_id AND code = '1.1.01.03') THEN
      INSERT INTO acct_accounts (user_id, code, name, type, nature, parent_id, postable, active) VALUES (r.user_id, '1.1.01.03', 'Caja mayor USD (efectivo)', 'activo', 'D', v_parent, true, true) RETURNING id INTO v_id;
      INSERT INTO acct_mappings (user_id, key, account_id) VALUES (r.user_id, 'caja_mayor_USD', v_id) ON CONFLICT DO NOTHING;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM acct_accounts WHERE user_id = r.user_id AND code = '1.1.01.04') THEN
      INSERT INTO acct_accounts (user_id, code, name, type, nature, parent_id, postable, active) VALUES (r.user_id, '1.1.01.04', 'Caja mayor COP (efectivo)', 'activo', 'D', v_parent, true, true) RETURNING id INTO v_id;
      INSERT INTO acct_mappings (user_id, key, account_id) VALUES (r.user_id, 'caja_mayor_COP', v_id) ON CONFLICT DO NOTHING;
    END IF;
  END LOOP;
  -- conceptos de traspaso entre cajas (sin cuenta de gasto ni de ingreso: el asiento lo resuelve el traspaso)
  INSERT INTO petty_cash_concepts (user_id, name, kind, active, sort)
  SELECT DISTINCT c.user_id, 'Hacia caja mayor', 'retiro', true, 0 FROM petty_cash_concepts c
   WHERE NOT EXISTS (SELECT 1 FROM petty_cash_concepts x WHERE x.user_id = c.user_id AND x.kind = 'retiro' AND x.name = 'Hacia caja mayor');
END $$;

CREATE OR REPLACE FUNCTION public.acct_sync()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE u uuid; st date; r record; pa record; v_new int := 0; v_rev int := 0; v_nr int := 0; v_id bigint; v_acc bigint; v_n int;
        tz text := 'America/Caracas';
BEGIN
  u := acct_ctx();
  SELECT start_date INTO st FROM acct_settings WHERE user_id = u;
  IF st IS NULL THEN RAISE EXCEPTION 'Primero define la fecha de inicio contable'; END IF;
  -- cada cuenta de cobro nueva tiene su cuenta contable
  FOR pa IN SELECT * FROM payment_accounts WHERE user_id = u AND acct_try(u, 'bank:' || id) IS NULL LOOP
    SELECT COALESCE(max(substring(code from '[0-9]+$')::int), 0) + 1 INTO v_n FROM acct_accounts WHERE user_id = u AND parent_id = (SELECT id FROM acct_accounts WHERE user_id = u AND code = '1.1.02') AND code !~ '\.9[0-9]$';
    INSERT INTO acct_accounts (user_id, code, name, type, nature, parent_id, postable)
    VALUES (u, '1.1.02.' || lpad(v_n::text, 2, '0'), pa.label, 'activo', 'D', (SELECT id FROM acct_accounts WHERE user_id = u AND code = '1.1.02'), true) RETURNING id INTO v_acc;
    INSERT INTO acct_mappings (user_id, key, account_id) VALUES (u, 'bank:' || pa.id, v_acc);
  END LOOP;

  DROP TABLE IF EXISTS _acct_d;
  CREATE TEMP TABLE _acct_d (source_key text PRIMARY KEY, d date, descr text, lines jsonb) ON COMMIT DROP;

  -- ventas (y costo de lo vendido)
  INSERT INTO _acct_d
  SELECT 'venta:' || s.purchase_id, s.d, 'Venta N° ' || s.sale_number || COALESCE(' · ' || s.cname, ''),
         jsonb_build_array(
           jsonb_build_object('a', CASE WHEN s.has_cxc THEN acct_id(u, 'clientes') ELSE acct_id(u, 'contado') END, 'd', s.rev, 'c', 0),
           jsonb_build_object('a', acct_id(u, 'ventas'), 'd', 0, 'c', s.rev),
           jsonb_build_object('a', acct_id(u, 'costo_ventas'), 'd', s.cost, 'c', 0),
           jsonb_build_object('a', acct_id(u, 'inventario'), 'd', 0, 'c', s.cost))
    FROM (SELECT m.purchase_id, min(m.sale_number) AS sale_number, (min(m.timestamp) AT TIME ZONE tz)::date AS d,
                 round(sum(-m.quantity_change * COALESCE(m.unit_price, 0))::numeric, 2) AS rev,
                 round(sum(-m.quantity_change * COALESCE(m.cost_at_sale, 0))::numeric, 2) AS cost,
                 EXISTS (SELECT 1 FROM cuentas_por_cobrar cu WHERE cu.purchase_id = m.purchase_id AND cu.user_id = u) AS has_cxc,
                 (SELECT cl.name FROM clients cl WHERE cl.id = max(m.client_id)) AS cname
            FROM stock_movements m WHERE m.user_id = u AND m.type = 'Salida' AND m.purchase_id IS NOT NULL AND m.quantity_change < 0 GROUP BY m.purchase_id) s
   WHERE s.d >= st AND s.rev > 0;

  -- devoluciones de venta
  INSERT INTO _acct_d
  SELECT 'dev:' || dv.id, (dv.created_at AT TIME ZONE tz)::date,
         'Devolución N° ' || lpad(COALESCE(dv.devolucion_number, 0)::text, 4, '0') || ' · venta N° ' || COALESCE(dv.sale_number::text, '') || COALESCE(' · ' || dv.client_name, ''),
         jsonb_build_array(
           jsonb_build_object('a', acct_id(u, 'devoluciones'), 'd', round(dv.total_amount, 2), 'c', 0),
           jsonb_build_object('a', CASE WHEN EXISTS (SELECT 1 FROM cuentas_por_cobrar cu WHERE cu.purchase_id = dv.sale_purchase_id AND cu.user_id = u) THEN acct_id(u, 'clientes') ELSE acct_id(u, 'contado') END,
                              'd', 0, 'c', round(dv.total_amount, 2)),
           jsonb_build_object('a', acct_id(u, 'inventario'), 'd', x.cost, 'c', 0),
           jsonb_build_object('a', acct_id(u, 'costo_ventas'), 'd', 0, 'c', x.cost))
    FROM devoluciones dv
    CROSS JOIN LATERAL (SELECT COALESCE(round(sum(di.quantity * COALESCE((SELECT avg(sm.cost_at_sale) FROM stock_movements sm WHERE sm.purchase_id = dv.sale_purchase_id AND sm.product_id = di.product_id AND sm.type = 'Salida'), 0))::numeric, 2), 0) AS cost
                          FROM devolucion_items di WHERE di.devolucion_id = dv.id) x
   WHERE dv.user_id = u AND (dv.created_at AT TIME ZONE tz)::date >= st;

  -- ajustes de inventario (mermas, pérdidas, diferencias): su efecto neto en el costo del inventario
  INSERT INTO _acct_d
  SELECT 'ajuste:' || a.id, (a.created_at AT TIME ZONE tz)::date,
         'Ajuste de inventario N° ' || lpad(a.adj_number::text, 4, '0') || ' · ' || a.reason_label,
         CASE WHEN x.net < 0 THEN
           jsonb_build_array(jsonb_build_object('a', CASE WHEN a.truck_id IS NOT NULL THEN acct_id(u, 'gasto_flota') ELSE acct_id(u, 'ajuste_inventario') END, 'd', round(abs(x.net), 2), 'c', 0), jsonb_build_object('a', acct_id(u, 'inventario'), 'd', 0, 'c', round(abs(x.net), 2)))
         ELSE
           jsonb_build_array(jsonb_build_object('a', acct_id(u, 'inventario'), 'd', round(x.net, 2), 'c', 0), jsonb_build_object('a', CASE WHEN a.truck_id IS NOT NULL THEN acct_id(u, 'gasto_flota') ELSE acct_id(u, 'ajuste_inventario') END, 'd', 0, 'c', round(x.net, 2)))
         END
    FROM inventory_adjustments a
    CROSS JOIN LATERAL (SELECT COALESCE(sum(l.qty_change * l.unit_cost), 0) AS net FROM inventory_adjustment_lines l WHERE l.adj_id = a.id) x
   WHERE a.user_id = u AND (a.created_at AT TIME ZONE tz)::date >= st AND abs(x.net) >= 0.005;

  -- movimientos de bancos y plataformas
  INSERT INTO _acct_d
  SELECT 'banco:' || b.id, b.movement_date, COALESCE(left(b.concept, 140), 'Movimiento bancario'),
         CASE WHEN b.type = 'ingreso' THEN
           jsonb_build_array(jsonb_build_object('a', bk.acc, 'd', bk.usd, 'c', 0),
                             jsonb_build_object('a', CASE WHEN b.cuenta_id IS NOT NULL OR b.pago_id IS NOT NULL THEN acct_id(u, 'clientes') WHEN EXISTS (SELECT 1 FROM cxc_internas_mov cm WHERE cm.bank_movement_id = b.id) THEN acct_id(u, 'prestamos') ELSE acct_id(u, 'por_clasificar_ingreso') END, 'd', 0, 'c', bk.usd))
         ELSE
           jsonb_build_array(jsonb_build_object('a', CASE WHEN ip.id IS NOT NULL AND ip.abono_id IS NOT NULL THEN acct_id(u, 'cxp_exterior')
                                                          WHEN ip.id IS NOT NULL OR b.import_id IS NOT NULL THEN acct_id(u, 'imp_gastos')
                                                          WHEN EXISTS (SELECT 1 FROM cpp_abonos ca WHERE ca.bank_movement_id = b.id) THEN acct_id(u, 'cxp_nacional')
                                                          WHEN EXISTS (SELECT 1 FROM cxc_internas ci WHERE ci.bank_movement_id = b.id) THEN acct_id(u, 'prestamos')
                                                          ELSE acct_id(u, 'por_clasificar_gasto') END, 'd', bk.usd, 'c', 0),
                             jsonb_build_object('a', bk.acc, 'd', 0, 'c', bk.usd))
         END
    FROM bank_movements b
    LEFT JOIN import_payments ip ON ip.id = b.import_payment_id AND NOT COALESCE(ip.voided, false)
    CROSS JOIN LATERAL (SELECT COALESCE(acct_try(u, 'bank:' || b.payment_account_id),
                                        acct_id(u, 'bank_default_' || CASE b.account WHEN 'zelle' THEN 'zelle' WHEN 'binance_pay' THEN 'binance' WHEN 'bs' THEN 'bs' ELSE 'otro' END)) AS acc,
                               round(COALESCE(b.amount_usd, CASE WHEN b.currency = 'USD' THEN b.amount END), 2) AS usd) bk
   WHERE b.user_id = u AND COALESCE(b.status, 'confirmado') = 'confirmado' AND b.cambio_id IS NULL AND bk.usd > 0 AND b.movement_date >= st;

  -- movimientos de caja (efectivo)
  INSERT INTO _acct_d
  SELECT 'caja:' || p.id, p.movement_date, COALESCE(left(p.concept, 140), CASE WHEN p.type = 'ingreso' THEN 'Ingreso a caja' ELSE 'Retiro de caja' END),
         CASE WHEN p.type = 'ingreso' THEN
           jsonb_build_array(jsonb_build_object('a', acct_id(u, 'caja_' || p.currency), 'd', pu.usd, 'c', 0),
                             jsonb_build_object('a', CASE WHEN EXISTS (SELECT 1 FROM caja_mayor_movements mm WHERE mm.petty_cash_id = p.id) THEN acct_id(u, 'caja_mayor_' || p.currency)
                                                          WHEN p.entrega_id IS NOT NULL OR EXISTS (SELECT 1 FROM cobranza_pagos cp WHERE cp.caja_movement_id = p.id) THEN acct_id(u, 'clientes')
                                                          WHEN cc.account_id IS NOT NULL THEN cc.account_id
                                                          WHEN p.seller_id IS NOT NULL THEN acct_id(u, 'contado')
                                                          ELSE acct_id(u, 'por_clasificar_ingreso') END, 'd', 0, 'c', pu.usd))
         ELSE
           jsonb_build_array(jsonb_build_object('a', CASE WHEN EXISTS (SELECT 1 FROM caja_mayor_movements mm WHERE mm.petty_cash_id = p.id) THEN acct_id(u, 'caja_mayor_' || p.currency)
                                                          WHEN EXISTS (SELECT 1 FROM cpp_abonos ca WHERE ca.caja_movement_id = p.id) THEN acct_id(u, 'cxp_nacional')
                                                          WHEN cc.account_id IS NOT NULL THEN cc.account_id
                                                          ELSE acct_id(u, 'por_clasificar_gasto') END, 'd', pu.usd, 'c', 0),
                             jsonb_build_object('a', acct_id(u, 'caja_' || p.currency), 'd', 0, 'c', pu.usd))
         END
    FROM petty_cash_movements p
    CROSS JOIN LATERAL (SELECT round(CASE p.currency WHEN 'USD' THEN p.amount ELSE p.amount / NULLIF(p.exchange_rate, 0) END, 2) AS usd) pu
    LEFT JOIN LATERAL (SELECT c.account_id FROM petty_cash_concepts c
                        WHERE c.user_id = u AND c.account_id IS NOT NULL AND c.kind = CASE WHEN p.type = 'ingreso' THEN 'ingreso' ELSE 'retiro' END
                          AND (p.concept = c.name OR p.concept LIKE c.name || ' · %') LIMIT 1) cc ON true
   WHERE p.user_id = u AND p.cambio_id IS NULL AND pu.usd > 0 AND p.movement_date >= st AND p.currency IN ('USD', 'COP');

  -- movimientos propios de la Caja mayor (los traspasos con la Caja principal ya van en el asiento de la principal)
  INSERT INTO _acct_d
  SELECT 'cajamayor:' || m.id, m.movement_date, COALESCE(left(m.concept, 140), CASE WHEN m.type = 'ingreso' THEN 'Ingreso a Caja mayor' ELSE 'Retiro de Caja mayor' END),
         CASE WHEN m.type = 'ingreso' THEN
           jsonb_build_array(jsonb_build_object('a', acct_id(u, 'caja_mayor_' || m.currency), 'd', mu.usd, 'c', 0),
                             jsonb_build_object('a', acct_id(u, 'por_clasificar_ingreso'), 'd', 0, 'c', mu.usd))
         ELSE
           jsonb_build_array(jsonb_build_object('a', acct_id(u, 'por_clasificar_gasto'), 'd', mu.usd, 'c', 0),
                             jsonb_build_object('a', acct_id(u, 'caja_mayor_' || m.currency), 'd', 0, 'c', mu.usd))
         END
    FROM caja_mayor_movements m
    CROSS JOIN LATERAL (SELECT round(CASE m.currency WHEN 'USD' THEN m.amount ELSE m.amount / NULLIF(m.exchange_rate, 0) END, 2) AS usd) mu
   WHERE m.user_id = u AND m.petty_cash_id IS NULL AND m.cambio_id IS NULL AND mu.usd > 0 AND m.movement_date >= st AND m.currency IN ('USD', 'COP');

  -- cambios entre cuentas (con su comisión o diferencia)
  INSERT INTO _acct_d
  SELECT 'cambio:' || cb.id, cb.movement_date,
         'Cambio N°' || cb.id || COALESCE(' · ' || NULLIF(cb.note, ''), ''),
         ag.js || jsonb_build_array(jsonb_build_object('a', acct_id(u, 'comision_cambio'), 'd', GREATEST(-ag.diff, 0), 'c', GREATEST(ag.diff, 0)))
    FROM cambios cb
    JOIN (SELECT mv.cid, jsonb_agg(jsonb_build_object('a', mv.a, 'd', mv.d, 'c', mv.c)) AS js, sum(mv.d) - sum(mv.c) AS diff
            FROM (SELECT b.cambio_id AS cid,
                         COALESCE(acct_try(u, 'bank:' || b.payment_account_id), acct_id(u, 'bank_default_' || CASE b.account WHEN 'zelle' THEN 'zelle' WHEN 'binance_pay' THEN 'binance' WHEN 'bs' THEN 'bs' ELSE 'otro' END)) AS a,
                         CASE WHEN b.type = 'ingreso' THEN round(COALESCE(b.amount_usd, b.amount), 2) ELSE 0 END AS d,
                         CASE WHEN b.type = 'ingreso' THEN 0 ELSE round(COALESCE(b.amount_usd, b.amount), 2) END AS c
                    FROM bank_movements b WHERE b.user_id = u AND b.cambio_id IS NOT NULL AND COALESCE(b.status, 'confirmado') = 'confirmado'
                  UNION ALL
                  SELECT p.cambio_id, acct_id(u, 'caja_' || p.currency),
                         CASE WHEN p.type = 'ingreso' THEN round(CASE p.currency WHEN 'USD' THEN p.amount ELSE p.amount / NULLIF(p.exchange_rate, 0) END, 2) ELSE 0 END,
                         CASE WHEN p.type = 'ingreso' THEN 0 ELSE round(CASE p.currency WHEN 'USD' THEN p.amount ELSE p.amount / NULLIF(p.exchange_rate, 0) END, 2) END
                    FROM petty_cash_movements p WHERE p.user_id = u AND p.cambio_id IS NOT NULL AND p.currency IN ('USD', 'COP')
                  UNION ALL
                  SELECT m.cambio_id, acct_id(u, 'caja_mayor_' || m.currency),
                         CASE WHEN m.type = 'ingreso' THEN round(CASE m.currency WHEN 'USD' THEN m.amount ELSE m.amount / NULLIF(m.exchange_rate, 0) END, 2) ELSE 0 END,
                         CASE WHEN m.type = 'ingreso' THEN 0 ELSE round(CASE m.currency WHEN 'USD' THEN m.amount ELSE m.amount / NULLIF(m.exchange_rate, 0) END, 2) END
                    FROM caja_mayor_movements m WHERE m.user_id = u AND m.cambio_id IS NOT NULL AND m.currency IN ('USD', 'COP')) mv
           GROUP BY mv.cid) ag ON ag.cid = cb.id
   WHERE cb.user_id = u AND NOT COALESCE(cb.voided, false) AND cb.movement_date >= st;

  -- saldo a favor de clientes (se genera y se aplica)
  INSERT INTO _acct_d
  SELECT 'credito:' || cc.id, (cc.created_at AT TIME ZONE tz)::date,
         CASE cc.kind WHEN 'exceso' THEN 'Saldo a favor generado' ELSE 'Saldo a favor aplicado' END || COALESCE(' · ' || cl.name, ''),
         CASE cc.kind WHEN 'exceso' THEN
           jsonb_build_array(jsonb_build_object('a', acct_id(u, 'clientes'), 'd', round(abs(cc.amount_usd), 2), 'c', 0), jsonb_build_object('a', acct_id(u, 'saldo_favor'), 'd', 0, 'c', round(abs(cc.amount_usd), 2)))
         ELSE
           jsonb_build_array(jsonb_build_object('a', acct_id(u, 'saldo_favor'), 'd', round(abs(cc.amount_usd), 2), 'c', 0), jsonb_build_object('a', acct_id(u, 'clientes'), 'd', 0, 'c', round(abs(cc.amount_usd), 2)))
         END
    FROM client_credits cc LEFT JOIN clients cl ON cl.id = cc.client_id
   WHERE cc.user_id = u AND (cc.created_at AT TIME ZONE tz)::date >= st AND cc.kind IN ('exceso', 'aplicado');

  -- importaciones: factura del proveedor (mercancía en tránsito) y recepción (pasa a inventario)
  INSERT INTO _acct_d
  SELECT 'impfact:' || i.id, (cpp.issue_date AT TIME ZONE tz)::date,
         'Importación N°' || i.id || COALESCE(' · Factura ' || i.invoice_number, '') || COALESCE(' · ' || i.supplier_name, ''),
         jsonb_build_array(jsonb_build_object('a', acct_id(u, 'transito'), 'd', round(cpp.total_amount, 2), 'c', 0),
                           jsonb_build_object('a', acct_id(u, 'cxp_exterior'), 'd', 0, 'c', round(cpp.total_amount, 2)))
    FROM imports i JOIN cuentas_por_pagar cpp ON cpp.id = i.cpp_id
   WHERE i.user_id = u AND i.status IN ('facturada', 'en_transito', 'recibida') AND (cpp.issue_date AT TIME ZONE tz)::date >= st;

  INSERT INTO _acct_d
  SELECT 'imprecep:' || i.id, (i.received_at AT TIME ZONE tz)::date, 'Recepción de la importación N°' || i.id || COALESCE(' · ' || i.supplier_name, ''),
         jsonb_build_array(jsonb_build_object('a', acct_id(u, 'inventario'), 'd', x.inv, 'c', 0),
                           jsonb_build_object('a', acct_id(u, 'transito'), 'd', 0, 'c', round(COALESCE(cpp.total_amount, 0), 2)),
                           jsonb_build_object('a', acct_id(u, 'imp_gastos'), 'd', 0, 'c', x.paid),
                           jsonb_build_object('a', acct_id(u, 'imp_gastos_por_pagar'), 'd', GREATEST(-(x.inv - round(COALESCE(cpp.total_amount, 0), 2) - x.paid), 0), 'c', GREATEST(x.inv - round(COALESCE(cpp.total_amount, 0), 2) - x.paid, 0)))
    FROM imports i LEFT JOIN cuentas_por_pagar cpp ON cpp.id = i.cpp_id
    CROSS JOIN LATERAL (SELECT COALESCE(round(sum(m.quantity_change * COALESCE(m.unit_price, 0))::numeric, 2), 0) AS inv,
                               (SELECT COALESCE(round(sum(ip.amount_usd), 2), 0) FROM import_payments ip WHERE ip.import_id = i.id AND ip.expense_id IS NOT NULL AND NOT COALESCE(ip.voided, false)) AS paid
                          FROM stock_movements m WHERE m.user_id = u AND m.purchase_id = 'imp-' || i.id AND m.type = 'Entrada') x
   WHERE i.user_id = u AND i.status = 'recibida' AND i.received_at IS NOT NULL AND (i.received_at AT TIME ZONE tz)::date >= st;

  -- compras locales a proveedores
  INSERT INTO _acct_d
  SELECT 'compra:' || m.purchase_id, (min(m.timestamp) AT TIME ZONE tz)::date,
         'Compra a proveedor' || COALESCE(' · Factura ' || max(m.invoice_number), '') || COALESCE(' · ' || (SELECT sp.name FROM suppliers sp WHERE sp.id = max(m.supplier_id)), ''),
         jsonb_build_array(jsonb_build_object('a', acct_id(u, 'inventario'), 'd', round(sum(m.quantity_change * COALESCE(m.unit_price, 0))::numeric, 2), 'c', 0),
                           jsonb_build_object('a', CASE WHEN EXISTS (SELECT 1 FROM cuentas_por_pagar cp WHERE cp.purchase_id = m.purchase_id AND cp.user_id = u) THEN acct_id(u, 'cxp_nacional') ELSE acct_id(u, 'compras_contado') END,
                                              'd', 0, 'c', round(sum(m.quantity_change * COALESCE(m.unit_price, 0))::numeric, 2)))
    FROM stock_movements m
   WHERE m.user_id = u AND m.type = 'Entrada' AND m.supplier_id IS NOT NULL AND m.purchase_id IS NOT NULL AND m.purchase_id NOT LIKE 'imp-%' AND m.quantity_change > 0
   GROUP BY m.purchase_id
  HAVING (min(m.timestamp) AT TIME ZONE tz)::date >= st AND sum(m.quantity_change * COALESCE(m.unit_price, 0)) > 0;

  -- 1) anular lo que ya no existe o cambió
  FOR r IN SELECT e.id FROM acct_entries e
            WHERE e.user_id = u AND e.kind = 'auto' AND e.reversed_by IS NULL AND e.entry_date >= st
              AND NOT EXISTS (SELECT 1 FROM _acct_d d WHERE d.source_key = e.source_key AND md5(d.lines::text || d.d::text) = e.signature) LOOP
    PERFORM acct_reverse_internal(u, r.id, 'el documento cambió o ya no existe', auth.uid());
    v_rev := v_rev + 1;
  END LOOP;
  -- 2) registrar lo nuevo
  FOR r IN SELECT d.* FROM _acct_d d
            WHERE NOT EXISTS (SELECT 1 FROM acct_entries e WHERE e.user_id = u AND e.kind = 'auto' AND e.reversed_by IS NULL AND e.source_key = d.source_key) ORDER BY d.d, d.source_key LOOP
    v_id := acct_post(u, r.d, r.descr, 'auto', r.source_key, md5(r.lines::text || r.d::text), NULL, r.lines, auth.uid());
    IF v_id IS NOT NULL THEN v_new := v_new + 1; ELSE v_nr := v_nr + 1; END IF;
  END LOOP;
  UPDATE acct_settings SET last_sync = now(), last_sync_info = jsonb_build_object('nuevos', v_new, 'anulados', v_rev) WHERE user_id = u;
  RETURN jsonb_build_object('nuevos', v_new, 'anulados', v_rev, 'sin_monto', v_nr);
END $function$
;

CREATE OR REPLACE FUNCTION public.acct_reconcile()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE u uuid := acct_ctx(); st date; v_led numeric; v_sys numeric; r jsonb := '[]'::jsonb;
BEGIN
  SELECT start_date INTO st FROM acct_settings WHERE user_id = u;
  st := COALESCE(st, DATE '0001-01-01');
  -- Caja
  SELECT COALESCE(sum(l.debit - l.credit), 0) INTO v_led FROM acct_lines l JOIN acct_entries e ON e.id = l.entry_id WHERE e.user_id = u AND l.account_id IN (acct_id(u,'caja_USD'), acct_id(u,'caja_COP'), acct_try(u,'caja_mayor_USD'), acct_try(u,'caja_mayor_COP'));
  SELECT COALESCE(sum(CASE WHEN p.type = 'ingreso' THEN 1 ELSE -1 END * round(CASE p.currency WHEN 'USD' THEN p.amount ELSE p.amount / NULLIF(p.exchange_rate, 0) END, 2)), 0) INTO v_sys
    FROM petty_cash_movements p WHERE p.user_id = u AND p.movement_date >= st AND p.currency IN ('USD','COP');
  v_sys := v_sys + COALESCE((SELECT sum(CASE WHEN m.type = 'ingreso' THEN 1 ELSE -1 END * round(CASE m.currency WHEN 'USD' THEN m.amount ELSE m.amount / NULLIF(m.exchange_rate, 0) END, 2))
                               FROM caja_mayor_movements m WHERE m.user_id = u AND m.movement_date >= st AND m.currency IN ('USD','COP')), 0);
  r := r || jsonb_build_object('label', 'Caja principal y Caja mayor (efectivo)', 'contable', v_led, 'sistema', v_sys, 'note', 'Movimientos de caja desde el inicio contable, en USD');
  -- Bancos
  SELECT COALESCE(sum(l.debit - l.credit), 0) INTO v_led FROM acct_lines l JOIN acct_entries e ON e.id = l.entry_id JOIN acct_accounts a ON a.id = l.account_id
   WHERE e.user_id = u AND a.code LIKE '1.1.02.%';
  SELECT COALESCE(sum(CASE WHEN b.type = 'ingreso' THEN 1 ELSE -1 END * round(COALESCE(b.amount_usd, b.amount), 2)), 0) INTO v_sys
    FROM bank_movements b WHERE b.user_id = u AND COALESCE(b.status, 'confirmado') = 'confirmado' AND b.movement_date >= st;
  r := r || jsonb_build_object('label', 'Bancos y plataformas', 'contable', v_led, 'sistema', v_sys, 'note', 'Movimientos confirmados de Bancos desde el inicio contable');
  -- Clientes
  SELECT COALESCE(sum(l.debit - l.credit), 0) INTO v_led FROM acct_lines l JOIN acct_entries e ON e.id = l.entry_id WHERE e.user_id = u AND l.account_id IN (acct_id(u,'clientes'), acct_id(u,'contado'));
  SELECT COALESCE(sum(total_amount - paid_amount), 0) INTO v_sys FROM cuentas_por_cobrar WHERE user_id = u AND status <> 'pagado';
  r := r || jsonb_build_object('label', 'Cuentas por cobrar', 'contable', v_led, 'sistema', v_sys, 'note', 'Contra lo pendiente en Cuentas por cobrar. Difiere si hay facturas anteriores al inicio, ventas de contado o abonos sin pasar por Bancos/Caja');
  -- Préstamos a socios y personal
  SELECT COALESCE(sum(l.debit - l.credit), 0) INTO v_led FROM acct_lines l JOIN acct_entries e ON e.id = l.entry_id WHERE e.user_id = u AND l.account_id = acct_id(u,'prestamos');
  SELECT COALESCE(sum(amount - paid_amount), 0) INTO v_sys FROM cxc_internas WHERE user_id = u AND kind IN ('prestamo_socio', 'prestamo_empleado');
  r := r || jsonb_build_object('label', 'Préstamos a socios y personal', 'contable', v_led, 'sistema', v_sys, 'note', 'Contra lo pendiente en Cuentas por cobrar → Socios, personal y otras. Difiere por los préstamos anteriores al inicio contable (van en el asiento de apertura)');
  -- Proveedores
  SELECT COALESCE(sum(l.credit - l.debit), 0) INTO v_led FROM acct_lines l JOIN acct_entries e ON e.id = l.entry_id WHERE e.user_id = u AND l.account_id IN (acct_id(u,'cxp_nacional'), acct_id(u,'cxp_exterior'));
  SELECT COALESCE(sum(total_amount - paid_amount), 0) INTO v_sys FROM cuentas_por_pagar WHERE user_id = u AND status <> 'pagado';
  r := r || jsonb_build_object('label', 'Cuentas por pagar', 'contable', v_led, 'sistema', v_sys, 'note', 'Contra lo pendiente en Cuentas por pagar');
  -- Saldo a favor
  SELECT COALESCE(sum(l.credit - l.debit), 0) INTO v_led FROM acct_lines l JOIN acct_entries e ON e.id = l.entry_id WHERE e.user_id = u AND l.account_id = acct_id(u,'saldo_favor');
  SELECT COALESCE(sum(amount_usd), 0) INTO v_sys FROM client_credits WHERE user_id = u;
  r := r || jsonb_build_object('label', 'Saldos a favor de clientes', 'contable', v_led, 'sistema', v_sys, 'note', 'Contra el saldo a favor total de los clientes');
  -- Inventario
  SELECT COALESCE(sum(l.debit - l.credit), 0) INTO v_led FROM acct_lines l JOIN acct_entries e ON e.id = l.entry_id WHERE e.user_id = u AND l.account_id = acct_id(u,'inventario');
  SELECT COALESCE(round(sum(quantity * COALESCE(average_cost, 0))::numeric, 2), 0) INTO v_sys FROM products WHERE user_id = u;
  r := r || jsonb_build_object('label', 'Inventario', 'contable', v_led, 'sistema', v_sys, 'note', 'Existencias x costo promedio. Para cuadrar hace falta el asiento de apertura del inventario inicial');
  RETURN r;
END $function$
;

CREATE OR REPLACE FUNCTION public.acct_seed(p_user uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE r record; v_id bigint; v_parent bigint; v_pc text;
BEGIN
  FOR r IN SELECT * FROM (VALUES
('1', 'ACTIVO', 'activo', 'D', false, NULL),
('1.1', 'Activo corriente', 'activo', 'D', false, NULL),
('1.1.01', 'Caja', 'activo', 'D', false, NULL),
('1.1.01.01', 'Caja USD (efectivo)', 'activo', 'D', true, 'caja_USD'),
('1.1.01.02', 'Caja COP (efectivo)', 'activo', 'D', true, 'caja_COP'),
('1.1.01.03', 'Caja mayor USD (efectivo)', 'activo', 'D', true, 'caja_mayor_USD'),
('1.1.01.04', 'Caja mayor COP (efectivo)', 'activo', 'D', true, 'caja_mayor_COP'),
('1.1.02', 'Bancos y plataformas', 'activo', 'D', false, NULL),
('1.1.02.91', 'Zelle sin cuenta asignada', 'activo', 'D', true, 'bank_default_zelle'),
('1.1.02.92', 'Binance sin cuenta asignada', 'activo', 'D', true, 'bank_default_binance'),
('1.1.02.93', 'Bancos en Bs sin cuenta asignada', 'activo', 'D', true, 'bank_default_bs'),
('1.1.02.94', 'Otras cuentas sin asignar', 'activo', 'D', true, 'bank_default_otro'),
('1.1.03', 'Cuentas por cobrar', 'activo', 'D', false, NULL),
('1.1.03.01', 'Clientes', 'activo', 'D', true, 'clientes'),
('1.1.03.02', 'Préstamos a socios y personal', 'activo', 'D', true, 'prestamos'),
('1.1.03.03', 'Ventas de contado por depositar', 'activo', 'D', true, 'contado'),
('1.1.04', 'Inventarios', 'activo', 'D', false, NULL),
('1.1.04.01', 'Mercancía para la venta', 'activo', 'D', true, 'inventario'),
('1.1.04.02', 'Mercancía en tránsito (importaciones)', 'activo', 'D', true, 'transito'),
('1.1.04.03', 'Gastos de importación por capitalizar', 'activo', 'D', true, 'imp_gastos'),
('1.1.05', 'Impuestos por recuperar', 'activo', 'D', false, NULL),
('1.1.05.01', 'IVA crédito fiscal', 'activo', 'D', true, NULL),
('1.2', 'Activo no corriente', 'activo', 'D', false, NULL),
('1.2.01', 'Propiedad, planta y equipo', 'activo', 'D', false, NULL),
('1.2.01.01', 'Vehículos y flota de carga', 'activo', 'D', true, NULL),
('1.2.01.02', 'Mobiliario y equipos', 'activo', 'D', true, NULL),
('2', 'PASIVO', 'pasivo', 'C', false, NULL),
('2.1', 'Pasivo corriente', 'pasivo', 'C', false, NULL),
('2.1.01', 'Cuentas por pagar', 'pasivo', 'C', false, NULL),
('2.1.01.01', 'Proveedores nacionales', 'pasivo', 'C', true, 'cxp_nacional'),
('2.1.01.02', 'Proveedores del exterior', 'pasivo', 'C', true, 'cxp_exterior'),
('2.1.01.03', 'Compras de contado por conciliar', 'pasivo', 'C', true, 'compras_contado'),
('2.1.02', 'Saldos a favor de clientes', 'pasivo', 'C', true, 'saldo_favor'),
('2.1.03', 'Gastos de importación por pagar', 'pasivo', 'C', true, 'imp_gastos_por_pagar'),
('2.1.04', 'Impuestos por pagar', 'pasivo', 'C', false, NULL),
('2.1.04.01', 'IVA débito fiscal', 'pasivo', 'C', true, NULL),
('2.1.04.02', 'Retenciones de IVA e ISLR por pagar', 'pasivo', 'C', true, NULL),
('2.1.05', 'Ingresos por clasificar', 'pasivo', 'C', true, 'por_clasificar_ingreso'),
('2.1.06', 'Nómina y prestaciones por pagar', 'pasivo', 'C', true, NULL),
('3', 'PATRIMONIO', 'patrimonio', 'C', false, NULL),
('3.1', 'Capital', 'patrimonio', 'C', false, NULL),
('3.1.01', 'Capital social', 'patrimonio', 'C', true, NULL),
('3.1.02', 'Saldos iniciales por conciliar', 'patrimonio', 'C', true, 'apertura'),
('3.2', 'Resultados', 'patrimonio', 'C', false, NULL),
('3.2.01', 'Resultados acumulados', 'patrimonio', 'C', true, NULL),
('4', 'INGRESOS', 'ingreso', 'C', false, NULL),
('4.1', 'Ingresos operacionales', 'ingreso', 'C', false, NULL),
('4.1.01', 'Ventas', 'ingreso', 'C', true, 'ventas'),
('4.1.02', 'Devoluciones sobre ventas', 'ingreso', 'D', true, 'devoluciones'),
('4.1.03', 'Ingresos por flete', 'ingreso', 'C', true, 'flete'),
('4.2', 'Otros ingresos', 'ingreso', 'C', false, NULL),
('4.2.01', 'Otros ingresos', 'ingreso', 'C', true, NULL),
('5', 'COSTOS', 'costo', 'D', false, NULL),
('5.1', 'Costo de ventas', 'costo', 'D', false, NULL),
('5.1.01', 'Costo de mercancía vendida', 'costo', 'D', true, 'costo_ventas'),
('6', 'GASTOS', 'gasto', 'D', false, NULL),
('6.1', 'Gastos de operación', 'gasto', 'D', false, NULL),
('6.1.01', 'Gastos operativos', 'gasto', 'D', true, 'gasto_operativo'),
('6.1.02', 'Gastos flota de carga pesada', 'gasto', 'D', true, 'gasto_flota'),
('6.1.03', 'Viáticos', 'gasto', 'D', true, 'viaticos'),
('6.1.04', 'Comisiones y diferencias en cambios', 'gasto', 'D', true, 'comision_cambio'),
('6.1.05', 'Gastos por clasificar', 'gasto', 'D', true, 'por_clasificar_gasto'),
('6.1.09', 'Gastos de nómina', 'gasto', 'D', true, 'gasto_nomina'),
('6.1.08', 'Mermas y ajustes de inventario', 'gasto', 'D', true, 'ajuste_inventario'),
('6.2', 'Gastos financieros', 'gasto', 'D', false, NULL),
('6.2.01', 'Diferencial cambiario', 'gasto', 'D', true, 'diferencial')
  ) AS t(code, name, type, nature, postable, key) LOOP
    SELECT id INTO v_id FROM acct_accounts WHERE user_id = p_user AND code = r.code;
    IF v_id IS NULL THEN
      v_pc := CASE WHEN position('.' in r.code) = 0 THEN NULL ELSE regexp_replace(r.code, '\.[^.]*$', '') END;
      SELECT id INTO v_parent FROM acct_accounts WHERE user_id = p_user AND code = v_pc;
      INSERT INTO acct_accounts (user_id, code, name, type, nature, parent_id, postable) VALUES (p_user, r.code, r.name, r.type, r.nature, v_parent, r.postable) RETURNING id INTO v_id;
    END IF;
    IF r.key IS NOT NULL THEN
      INSERT INTO acct_mappings (user_id, key, account_id) VALUES (p_user, r.key, v_id) ON CONFLICT DO NOTHING;
    END IF;
  END LOOP;
  INSERT INTO acct_settings (user_id) VALUES (p_user) ON CONFLICT DO NOTHING;
  UPDATE petty_cash_concepts c SET account_id = acct_try(p_user, m.k)
    FROM (VALUES ('Gastos operativos','gasto_operativo'),('Gastos flota de carga pesada','gasto_flota'),('Viáticos','viaticos'),
                 ('Préstamos socios y tipo de personal','prestamos'),('Ingresos por flete','flete')) AS m(n, k)
   WHERE c.user_id = p_user AND c.account_id IS NULL AND c.name = m.n;
END $function$
;