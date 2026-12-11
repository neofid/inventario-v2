-- Cuentas por Cobrar (administración): paginación desde el servidor.
-- En vez de bajar las ~2.800 facturas cada vez, cada página trae solo sus filas (con sus abonos), ya filtradas y ordenadas aquí.
-- Los filtros, la búsqueda y el orden reproducen los que antes hacía la pantalla. No cambia ningún dato.

CREATE OR REPLACE FUNCTION public._cxc_fold(t text) RETURNS text LANGUAGE sql IMMUTABLE AS $$
  SELECT btrim(regexp_replace(translate(lower(COALESCE(t, '')), 'áàäâéèëêíìïîóòöôúùüûñ', 'aaaaeeeeiiiioooouuuun'), '\s+', ' ', 'g'))
$$;

-- 1.234,56 como lo escribe la pantalla (punto de miles, coma decimal)
CREATE OR REPLACE FUNCTION public._cxc_money(n numeric) RETURNS text LANGUAGE sql IMMUTABLE AS $$
  SELECT translate(to_char(COALESCE(n, 0), 'FM999,999,999,990.00'), ',.', '.,')
$$;

CREATE OR REPLACE FUNCTION public.get_cxc_page(
  p_filter text DEFAULT 'pendiente', p_type text DEFAULT NULL, p_seller text DEFAULT NULL, p_search text DEFAULT NULL,
  p_from date DEFAULT NULL, p_to date DEFAULT NULL, p_sort text DEFAULT 'vencimiento', p_asc boolean DEFAULT true,
  p_page integer DEFAULT 0, p_size integer DEFAULT 20)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_q text := _cxc_fold(p_search);
  v_words text[] := CASE WHEN _cxc_fold(p_search) = '' THEN ARRAY[]::text[] ELSE string_to_array(_cxc_fold(p_search), ' ') END;
  v_qraw text := lower(btrim(COALESCE(p_search, '')));
  v_qd text := regexp_replace(lower(btrim(COALESCE(p_search, ''))), '[^a-z0-9]', '', 'g');
  v_size integer := GREATEST(1, LEAST(COALESCE(p_size, 20), 100000));
  v_off integer := GREATEST(0, COALESCE(p_page, 0)) * GREATEST(1, LEAST(COALESCE(p_size, 20), 100000));
  v_by_pay boolean := p_filter IN ('pagado', 'parcial');
  res jsonb;
BEGIN
  IF v_uid IS NULL THEN RETURN jsonb_build_object('rows', '[]'::jsonb, 'total_count', 0, 'sum_total', 0, 'sum_paid', 0, 'sum_balance', 0, 'with_detail', '[]'::jsonb, 'transit', '{}'::jsonb); END IF;
  WITH owners AS (
    SELECT o FROM (SELECT DISTINCT user_id AS o FROM cuentas_por_cobrar) t
     WHERE o = v_uid OR can_access_owner(o, ARRAY['cxc', 'ventas', 'reportes']::text[])
  ), base AS (
    SELECT c.*,
           COALESCE(s.name, (SELECT s2.name FROM stock_movements sm JOIN sellers s2 ON s2.id = sm.seller_id
                              WHERE sm.purchase_id = c.purchase_id AND sm.type = 'Salida' LIMIT 1)) AS sname,
           (c.total_amount - c.paid_amount) AS bal,
           c.paid_amount - COALESCE((SELECT sum(a.amount) FROM cpc_abonos a WHERE a.cuenta_id = c.id AND a.kind <> 'pago'), 0) AS collected,
           EXISTS (SELECT 1 FROM cpc_abonos a WHERE a.cuenta_id = c.id AND p_from IS NOT NULL OR p_to IS NOT NULL AND a.cuenta_id = c.id
                     AND (p_from IS NULL OR (a.payment_date AT TIME ZONE 'America/Caracas')::date >= p_from)
                     AND (p_to IS NULL OR (a.payment_date AT TIME ZONE 'America/Caracas')::date <= p_to)) AS paid_in_range
      FROM cuentas_por_cobrar c LEFT JOIN sellers s ON s.id = c.seller_id
     WHERE c.user_id IN (SELECT o FROM owners)
  ), filt AS (
    SELECT b.* FROM base b
     WHERE
       -- estado
       (CASE p_filter
          WHEN 'vencido' THEN b.status <> 'pagado' AND b.payment_type <> 'contado' AND now() > b.due_date
          WHEN 'porcobrar' THEN b.status <> 'pagado'
          WHEN 'pagado' THEN b.paid_amount > 0.005
          WHEN 'todos' THEN true
          ELSE b.status = p_filter END)
       AND (p_type IS NULL OR (p_type = 'contado') = (b.payment_type = 'contado'))
       AND (p_seller IS NULL OR b.sname = p_seller)
       -- fechas: Pagado/Parcial miran el día del pago; Todos, emisión o pago; el resto, la emisión
       AND (p_from IS NULL AND p_to IS NULL OR (
             CASE WHEN p_filter = 'todos' THEN (
                    (p_from IS NULL OR b.issue_date::date >= p_from) AND (p_to IS NULL OR b.issue_date::date <= p_to))
                    OR b.paid_in_range
                  WHEN v_by_pay THEN b.paid_in_range
                  ELSE (p_from IS NULL OR b.issue_date::date >= p_from) AND (p_to IS NULL OR b.issue_date::date <= p_to) END))
       -- búsqueda por texto
       AND (v_q = '' OR (
             _cxc_fold(b.client_name) LIKE '%' || v_q || '%'
             OR (cardinality(v_words) > 0 AND NOT EXISTS (SELECT 1 FROM unnest(v_words) w WHERE _cxc_fold(b.client_name) NOT LIKE '%' || w || '%'))
             OR lower(COALESCE(b.sname, '')) LIKE '%' || v_qraw || '%'
             OR lower(COALESCE(b.client_rif, '')) LIKE '%' || v_qraw || '%'
             OR (v_qd <> '' AND NOT (v_qd ~ '^[0-9]+$' AND length(v_qd) < 3) AND regexp_replace(lower(COALESCE(b.client_rif, '')), '[^a-z0-9]', '', 'g') LIKE '%' || v_qd || '%')
             OR COALESCE(b.sale_number::text, '') LIKE '%' || v_qraw || '%'
             OR _cxc_money(b.total_amount) LIKE '%' || v_qraw || '%'
             OR _cxc_money(b.bal) LIKE '%' || v_qraw || '%'
             OR to_char(b.issue_date, 'DD/MM/YYYY') LIKE '%' || v_qraw || '%'
             OR to_char(b.due_date, 'DD/MM/YYYY') LIKE '%' || v_qraw || '%'))
  ), tot AS (
    SELECT count(*) AS n, COALESCE(sum(total_amount), 0) AS st, COALESCE(sum(collected), 0) AS sp, COALESCE(sum(bal), 0) AS sb FROM filt
  ), pg AS (
    SELECT f.* FROM filt f
     ORDER BY
       (CASE WHEN p_sort = 'cliente' AND p_asc THEN f.client_name END) COLLATE "C" ASC,
       (CASE WHEN p_sort = 'cliente' AND NOT p_asc THEN f.client_name END) COLLATE "C" DESC,
       (CASE WHEN p_sort = 'vendedor' AND p_asc THEN f.sname END) COLLATE "C" ASC,
       (CASE WHEN p_sort = 'vendedor' AND NOT p_asc THEN f.sname END) COLLATE "C" DESC,
       (CASE WHEN p_sort = 'emision' THEN extract(epoch FROM f.issue_date) * CASE WHEN p_asc THEN 1 ELSE -1 END END) ASC,
       (CASE WHEN p_sort = 'vencimiento' THEN extract(epoch FROM f.due_date) * CASE WHEN p_asc THEN 1 ELSE -1 END END) ASC,
       (CASE WHEN p_sort = 'total' THEN f.total_amount * CASE WHEN p_asc THEN 1 ELSE -1 END END) ASC,
       (CASE WHEN p_sort = 'saldo' THEN f.bal * CASE WHEN p_asc THEN 1 ELSE -1 END END) ASC,
       (CASE WHEN p_sort = 'factura' THEN COALESCE(f.sale_number, 0) * CASE WHEN p_asc THEN 1 ELSE -1 END END) ASC,
       (CASE WHEN p_sort = 'abonado' THEN f.collected * CASE WHEN p_asc THEN 1 ELSE -1 END END) ASC,
       f.due_date ASC, f.id ASC
     LIMIT v_size OFFSET v_off
  ), tr AS (
    SELECT cid, sum(usd) AS usd FROM (
      SELECT a.cuenta_id AS cid, a.amount_usd AS usd FROM cobranza_pago_aplicaciones a JOIN cobranza_pagos p ON p.id = a.pago_id
       WHERE a.cuenta_id IN (SELECT id FROM pg) AND p.status IN ('en_transito', 'por_confirmar')
      UNION ALL
      SELECT b.cuenta_id, p.amount_usd FROM cobranza_pagos p JOIN cobranzas b ON b.id = p.cobranza_id
       WHERE b.cuenta_id IN (SELECT id FROM pg) AND p.status IN ('en_transito', 'por_confirmar')
         AND NOT EXISTS (SELECT 1 FROM cobranza_pago_aplicaciones a2 WHERE a2.pago_id = p.id AND a2.cuenta_id IS NOT NULL)
    ) u GROUP BY cid
  )
  SELECT jsonb_build_object(
    'rows', COALESCE((SELECT jsonb_agg(to_jsonb(pg) - 'sname' - 'bal' - 'collected' - 'paid_in_range' || jsonb_build_object(
              'cpc_abonos', COALESCE((SELECT jsonb_agg(to_jsonb(a)) FROM cpc_abonos a WHERE a.cuenta_id = pg.id), '[]'::jsonb),
              'sellers', jsonb_build_object('name', pg.sname)) ) FROM pg), '[]'::jsonb),
    'total_count', (SELECT n FROM tot), 'sum_total', (SELECT st FROM tot), 'sum_paid', (SELECT sp FROM tot), 'sum_balance', (SELECT sb FROM tot),
    'with_detail', COALESCE((SELECT jsonb_agg(DISTINCT sm.purchase_id) FROM stock_movements sm WHERE sm.purchase_id IN (SELECT purchase_id FROM pg WHERE purchase_id IS NOT NULL)), '[]'::jsonb),
    'transit', COALESCE((SELECT jsonb_object_agg(cid::text, usd) FROM tr), '{}'::jsonb)
  ) INTO res;
  RETURN res;
END $function$;
GRANT EXECUTE ON FUNCTION public.get_cxc_page(text, text, text, text, date, date, text, boolean, integer, integer) TO authenticated;

-- Tarjetas de arriba (Por cobrar, Vencido, Pagado, Clientes con deuda) y lista de vendedores: una consulta pequeña, aparte de la página.
CREATE OR REPLACE FUNCTION public.get_cxc_summary()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_uid uuid := auth.uid(); res jsonb;
BEGIN
  IF v_uid IS NULL THEN RETURN '{}'::jsonb; END IF;
  WITH owners AS (
    SELECT o FROM (SELECT DISTINCT user_id AS o FROM cuentas_por_cobrar) t
     WHERE o = v_uid OR can_access_owner(o, ARRAY['cxc', 'ventas', 'reportes']::text[])
  ), x AS (
    SELECT c.id, c.client_id, c.status, c.payment_type, c.due_date, (c.total_amount - c.paid_amount) AS bal,
           c.paid_amount - COALESCE((SELECT sum(a.amount) FROM cpc_abonos a WHERE a.cuenta_id = c.id AND a.kind <> 'pago'), 0) AS collected,
           COALESCE(s.name, (SELECT s2.name FROM stock_movements sm JOIN sellers s2 ON s2.id = sm.seller_id WHERE sm.purchase_id = c.purchase_id AND sm.type = 'Salida' LIMIT 1)) AS sname
      FROM cuentas_por_cobrar c LEFT JOIN sellers s ON s.id = c.seller_id
     WHERE c.user_id IN (SELECT o FROM owners)
  )
  SELECT jsonb_build_object(
    'total_pending', COALESCE((SELECT sum(bal) FROM x WHERE status <> 'pagado'), 0),
    'total_overdue', COALESCE((SELECT sum(bal) FROM x WHERE status <> 'pagado' AND payment_type <> 'contado' AND now() > due_date), 0),
    'total_paid', COALESCE((SELECT sum(collected) FROM x), 0),
    'clients_with_debt', (SELECT count(DISTINCT COALESCE(client_id, -1)) FROM x WHERE status <> 'pagado'),
    'sellers', COALESCE((SELECT jsonb_agg(n ORDER BY n) FROM (SELECT DISTINCT sname AS n FROM x WHERE sname IS NOT NULL) q), '[]'::jsonb)
  ) INTO res;
  RETURN res;
END $function$;
GRANT EXECUTE ON FUNCTION public.get_cxc_summary() TO authenticated;

-- Métodos de pago (y sus cuentas) que ya se acreditaron, para el filtro "Método de pago" sin bajar todos los cobros.
CREATE OR REPLACE FUNCTION public.get_cxc_pay_options()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_uid uuid := auth.uid();
BEGIN
  IF v_uid IS NULL THEN RETURN '[]'::jsonb; END IF;
  RETURN COALESCE((
    SELECT jsonb_agg(jsonb_build_object('method', m, 'account', a) ORDER BY m, a)
    FROM (
      SELECT DISTINCT pm.label AS m, COALESCE(pa.label, '') AS a
        FROM cobranza_pagos p
        LEFT JOIN cobranza_pagos o ON o.id = p.source_pago_id
        JOIN payment_methods pm ON pm.id = COALESCE(o.method_id, p.method_id)
        LEFT JOIN payment_accounts pa ON pa.id = COALESCE(o.account_id, p.account_id)
       WHERE (p.user_id = v_uid OR can_access_owner(p.user_id, ARRAY['cxc', 'ventas', 'reportes']::text[]))
         AND p.status NOT IN ('por_confirmar', 'rechazado') AND p.voided_at IS NULL
         AND COALESCE(o.status, p.status) NOT IN ('por_confirmar', 'rechazado')
    ) q), '[]'::jsonb);
END $function$;
GRANT EXECUTE ON FUNCTION public.get_cxc_pay_options() TO authenticated;
