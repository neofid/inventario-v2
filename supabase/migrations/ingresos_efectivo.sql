-- Todo el dinero recibido en efectivo (ingresos de Flujo de Caja) en un rango de fechas, clasificado por origen, para cuadrar la caja.
CREATE OR REPLACE FUNCTION public.get_ingresos_efectivo(p_from date DEFAULT NULL, p_to date DEFAULT NULL)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; manage boolean; v_rows jsonb;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RETURN '[]'::jsonb; END IF;
  manage := ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['cxc', 'cajachica']::text[]);
  IF NOT manage THEN RETURN '[]'::jsonb; END IF;
  SELECT COALESCE(jsonb_agg(x ORDER BY x.fecha DESC, x.id DESC), '[]'::jsonb) INTO v_rows FROM (
    SELECT m.id, m.movement_date AS fecha, m.currency, m.amount, m.concept, m.entrega_id, m.receipt_number,
           COALESCE(s.name, '') AS seller,
           CASE WHEN m.entrega_id IS NOT NULL AND m.concept ILIKE 'Sobrante%' THEN 'Sobrante de entrega'
                WHEN m.entrega_id IS NOT NULL THEN 'Entrega de vendedor'
                WHEN m.cambio_id IS NOT NULL THEN 'Cambio de moneda'
                WHEN m.concept ILIKE 'Cobranza%' THEN 'Cobro directo (cliente en oficina)'
                WHEN m.concept ILIKE 'Ajuste%' THEN 'Ajuste'
                ELSE m.concept END AS origen
      FROM petty_cash_movements m LEFT JOIN sellers s ON s.id = m.seller_id
     WHERE m.user_id = ctx.target_user_id AND m.type = 'ingreso'
       AND (p_from IS NULL OR m.movement_date >= p_from)
       AND (p_to IS NULL OR m.movement_date <= p_to)
  ) x;
  RETURN v_rows;
END; $function$;
GRANT EXECUTE ON FUNCTION public.get_ingresos_efectivo(date, date) TO authenticated;

-- Cuadre de caja de verdad: lo que dice el sistema contra lo que se cuenta, con su diferencia (el retiro a caja mayor es aparte y opcional).
ALTER TABLE public.cash_reconciliations
  ADD COLUMN IF NOT EXISTS counted_amount numeric,
  ADD COLUMN IF NOT EXISTS difference numeric,
  ADD COLUMN IF NOT EXISTS counted_breakdown jsonb,
  ADD COLUMN IF NOT EXISTS ingresos_breakdown jsonb,
  ADD COLUMN IF NOT EXISTS reconciled_by text;
