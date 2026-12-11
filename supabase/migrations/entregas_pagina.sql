-- Recibos de entregas de efectivo: lista paginada y filtrada EN EL SERVIDOR (para que siga rápida con miles de entregas).
-- Filtros: rango de fechas (hora de Venezuela), vendedor, quién recibió y texto (N° de entrega, vendedor o quien recibió).
-- Devuelve el total, los totales de lo filtrado (dólares y pesos contados), la página pedida y las opciones de vendedores y de quienes reciben.
CREATE OR REPLACE FUNCTION public.get_entregas_page(
  p_from date DEFAULT NULL, p_to date DEFAULT NULL, p_seller bigint DEFAULT NULL, p_receiver uuid DEFAULT NULL,
  p_q text DEFAULT NULL, p_sort text DEFAULT 'desc', p_limit integer DEFAULT 20, p_offset integer DEFAULT 0)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; manage boolean; v_q text := NULLIF(btrim(COALESCE(p_q, '')), ''); v_res jsonb; v_sellers jsonb; v_receivers jsonb;
        v_lim integer := GREATEST(1, LEAST(COALESCE(p_limit, 20), 200)); v_off integer := GREATEST(0, COALESCE(p_offset, 0));
BEGIN
  SELECT ra.role, ra.target_user_id, ra.seller_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RETURN jsonb_build_object('total', 0, 'rows', '[]'::jsonb, 'sellers', '[]'::jsonb, 'receivers', '[]'::jsonb, 'usd', 0, 'cop', 0); END IF;
  manage := ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['cxc', 'cajachica']::text[]);
  IF NOT manage AND NOT (ctx.role = 'vendedor' AND ctx.seller_id IS NOT NULL) THEN
    RETURN jsonb_build_object('total', 0, 'rows', '[]'::jsonb, 'sellers', '[]'::jsonb, 'receivers', '[]'::jsonb, 'usd', 0, 'cop', 0);
  END IF;

  WITH base AS (
    SELECT e.id, e.created_at, e.seller_id, COALESCE(s.name, 'Vendedor') AS seller, e.received_by AS receiver_id,
           COALESCE((SELECT r.display_name FROM role_ctx r WHERE r.account_id = e.received_by AND r.target_user_id = ctx.target_user_id LIMIT 1), 'Cobranza') AS receiver,
           e.expected, e.counted, e.change_cop, e.change_usd,
           (SELECT count(*) FROM cobranza_pagos p WHERE p.entrega_id = e.id) AS cobros
      FROM cobranza_entregas e LEFT JOIN sellers s ON s.id = e.seller_id
     WHERE e.user_id = ctx.target_user_id AND (manage OR e.seller_id = ctx.seller_id)
       AND (p_from IS NULL OR (e.created_at AT TIME ZONE 'America/Caracas')::date >= p_from)
       AND (p_to IS NULL OR (e.created_at AT TIME ZONE 'America/Caracas')::date <= p_to)
       AND (p_seller IS NULL OR e.seller_id = p_seller)
       AND (p_receiver IS NULL OR e.received_by = p_receiver)
  ), filt AS (
    SELECT * FROM base b
     WHERE v_q IS NULL OR lpad(b.id::text, 4, '0') LIKE '%' || v_q || '%' OR b.id::text = v_q OR b.seller ILIKE '%' || v_q || '%' OR b.receiver ILIKE '%' || v_q || '%'
  ), agg AS (
    SELECT count(*) AS total, COALESCE(sum((counted->>'USD')::numeric), 0) AS usd, COALESCE(sum((counted->>'COP')::numeric), 0) AS cop FROM filt
  ), pg AS (
    SELECT * FROM filt ORDER BY CASE WHEN p_sort = 'asc' THEN id END ASC, CASE WHEN p_sort <> 'asc' THEN id END DESC LIMIT v_lim OFFSET v_off
  )
  SELECT jsonb_build_object('total', agg.total, 'usd', agg.usd, 'cop', agg.cop,
           'rows', COALESCE((SELECT jsonb_agg(jsonb_build_object(
               'entrega_id', pg.id, 'created_at', pg.created_at, 'seller_id', pg.seller_id, 'seller', pg.seller, 'received_by', pg.receiver,
               'expected', pg.expected, 'counted', pg.counted, 'change_cop', pg.change_cop, 'change_usd', pg.change_usd, 'cobros', pg.cobros)
               ORDER BY CASE WHEN p_sort = 'asc' THEN pg.id END ASC, CASE WHEN p_sort <> 'asc' THEN pg.id END DESC) FROM pg), '[]'::jsonb))
    INTO v_res FROM agg;

  -- opciones de los filtros (sin aplicar los filtros)
  SELECT COALESCE(jsonb_agg(DISTINCT jsonb_build_object('id', e.seller_id, 'name', COALESCE(s.name, 'Vendedor'))), '[]'::jsonb) INTO v_sellers
    FROM cobranza_entregas e LEFT JOIN sellers s ON s.id = e.seller_id
   WHERE e.user_id = ctx.target_user_id AND (manage OR e.seller_id = ctx.seller_id) AND e.seller_id IS NOT NULL;
  SELECT COALESCE(jsonb_agg(DISTINCT jsonb_build_object('id', e.received_by,
           'name', COALESCE((SELECT r.display_name FROM role_ctx r WHERE r.account_id = e.received_by AND r.target_user_id = ctx.target_user_id LIMIT 1), 'Cobranza'))), '[]'::jsonb) INTO v_receivers
    FROM cobranza_entregas e WHERE e.user_id = ctx.target_user_id AND (manage OR e.seller_id = ctx.seller_id) AND e.received_by IS NOT NULL;

  RETURN v_res || jsonb_build_object('sellers', v_sellers, 'receivers', v_receivers);
END $function$;
REVOKE ALL ON FUNCTION public.get_entregas_page(date, date, bigint, uuid, text, text, integer, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_entregas_page(date, date, bigint, uuid, text, text, integer, integer) TO authenticated;
