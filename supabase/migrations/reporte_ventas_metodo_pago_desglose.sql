-- `get_sale_payment_methods` solo trae el PRIMER cobro de cada venta (sirve para la columna "PAGO" de la
-- lista de Ventas, que necesita una sola etiqueta por venta) -- pero el gráfico "Por método de pago" del
-- reporte de ventas lo usaba también para repartir el DINERO, y ahí sí era un problema: una venta pagada
-- en parte con un cobro mínimo de saldo a favor y el resto todavía pendiente (o pagada en dos cobros por
-- métodos distintos) quedaba con el 100% de su monto bajo un solo método, ocultando tanto lo que de
-- verdad sigue sin cobrar como los demás métodos reales que sí se usaron.
--
-- Esta función trae, por cada venta (purchase_id), la lista COMPLETA de cobros reales que se le aplicaron
-- (método + monto de cada uno, incluida la nota de crédito como su propio renglón), para que la app pueda
-- sumar cada pedazo por su propio método y dejar el resto sin cobrar en "Pendiente de cobro".
--
-- Nota: se usa solo `cobranza_pago_aplicaciones` (no se une con `cobranzas.cuenta_id` como hace
-- `get_sale_payment_methods`) porque todo cobro directo a una sola cuenta también se refleja ahí --
-- unir las dos fuentes duplicaría el monto de cada cobro de una sola cuenta.
CREATE OR REPLACE FUNCTION public.get_sale_payment_breakdown()
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RETURN '{}'::jsonb; END IF;
  IF NOT (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['ventas', 'reportes', 'cxc']::text[])) THEN RETURN '{}'::jsonb; END IF;
  RETURN COALESCE((
    SELECT jsonb_object_agg(y.purchase_id, y.pagos)
    FROM (
      SELECT x.purchase_id, jsonb_agg(x.pago) AS pagos
      FROM (
        -- cobro real (dinero que de verdad entró): efectivo, transferencia, zelle, saldo a favor, etc.
        SELECT c.purchase_id, jsonb_build_object('method', pg.method, 'amount', a.amount_usd) AS pago
          FROM cuentas_por_cobrar c
          JOIN cobranza_pago_aplicaciones a ON a.cuenta_id = c.id
          JOIN cobranza_pagos pg ON pg.id = a.pago_id
         WHERE c.user_id = ctx.target_user_id AND c.purchase_id IS NOT NULL
           AND pg.status NOT IN ('rechazado') AND pg.voided_at IS NULL
        UNION ALL
        -- saldada (del todo o en parte) con una nota de crédito: no es dinero cobrado, es un ajuste.
        SELECT c.purchase_id, jsonb_build_object('method', '__nota_credito__', 'amount', ca.amount)
          FROM cuentas_por_cobrar c
          JOIN cpc_abonos ca ON ca.cuenta_id = c.id AND ca.notes ILIKE 'Nota de crédito%'
         WHERE c.user_id = ctx.target_user_id AND c.purchase_id IS NOT NULL
      ) x
      GROUP BY x.purchase_id
    ) y
  ), '{}'::jsonb);
END $function$;
GRANT EXECUTE ON FUNCTION public.get_sale_payment_breakdown() TO authenticated;
