-- Relación de cobros: lista cada pago real aplicado a una factura (cpc_abonos, kind = 'pago') en un rango de
-- fechas, agrupable por cliente o por vendedor -- lo que "Con abonos"/"Pagadas" en Cuentas por Cobrar no da,
-- porque esos filtros clasifican el estado de la FACTURA (si quedó parcial o saldada), no el pago en sí. Aquí
-- se ve todo lo cobrado en el rango sin importar si la factura terminó pagada completa o siguió con saldo,
-- con el total de la factura, el saldo actual y el método de pago (cuando el abono viene de un cobro con
-- método registrado; si no, queda en blanco -- p. ej. abonos manuales o notas de crédito aplicadas).
DROP FUNCTION IF EXISTS public.get_cobros_relacion(date, date);
CREATE OR REPLACE FUNCTION public.get_cobros_relacion(p_desde date, p_hasta date)
 RETURNS TABLE(client_id integer, client_name text, client_rif text, client_phone text,
               seller_id integer, seller_name text,
               abono_id bigint, fecha date, sale_number integer, issue_date date,
               total_amount numeric, monto numeric, saldo numeric, method text)
 LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR NOT (ctx.role IN ('admin', 'oficina') OR can_access_owner(ctx.target_user_id, ARRAY['cxc']::text[])) THEN
    RETURN;
  END IF;
  IF p_desde IS NULL OR p_hasta IS NULL THEN RAISE EXCEPTION 'Indica el rango de fechas'; END IF;
  RETURN QUERY
  SELECT c.client_id, COALESCE(c.client_name, cl.name, 'Sin cliente'), COALESCE(c.client_rif, cl.rif), cl.phone,
         c.seller_id, COALESCE(s.name, 'Sin vendedor'),
         a.id, COALESCE(a.real_date, (a.payment_date AT TIME ZONE 'America/Caracas')::date) AS fecha,
         c.sale_number, (c.issue_date AT TIME ZONE 'America/Caracas')::date,
         c.total_amount, a.amount, round(c.total_amount - c.paid_amount, 2), cp.method
    FROM cpc_abonos a
    JOIN cuentas_por_cobrar c ON c.id = a.cuenta_id
    LEFT JOIN clients cl ON cl.id = c.client_id
    LEFT JOIN sellers s ON s.id = c.seller_id
    LEFT JOIN cobranza_pago_aplicaciones cpa ON cpa.abono_id = a.id
    LEFT JOIN cobranza_pagos cp ON cp.id = cpa.pago_id
   WHERE c.user_id = ctx.target_user_id AND a.kind = 'pago'
     AND COALESCE(a.real_date, (a.payment_date AT TIME ZONE 'America/Caracas')::date) BETWEEN p_desde AND p_hasta
   ORDER BY COALESCE(c.client_name, cl.name, 'Sin cliente'), fecha, a.id;
END $function$;
GRANT EXECUTE ON FUNCTION public.get_cobros_relacion(date, date) TO authenticated;
