-- El método de pago de una venta NO se guarda en la venta misma (stock_movements.payment_method nunca se llena
-- desde la pantalla de Nueva Venta): se captura cuando se cobra, en Cobranza (lo hagan los vendedores o Cobranza
-- en Oficina). Esta función junta, por cada venta (purchase_id), el método del primer cobro confirmado/recibido
-- que le aplicó, para que el reporte de Ventas pueda mostrar "Por método de pago" de verdad.
--
-- v2: además del cobro en efectivo/transferencia/etc., ahora también detecta cuando la factura se saldó (del
-- todo o en parte) con una nota de crédito (cpc_abonos con nota "Nota de crédito..."): eso no es un cobro de
-- dinero, así que antes cola en "Sin especificar" mezclado con lo que de verdad aún no se ha cobrado. Se marca
-- con la clave especial '__nota_credito__' para que la app lo muestre como su propia categoría.
CREATE OR REPLACE FUNCTION public.get_sale_payment_methods()
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RETURN '{}'::jsonb; END IF;
  IF NOT (ctx.role IN ('oficina', 'admin') OR can_access_owner(ctx.target_user_id, ARRAY['ventas', 'reportes', 'cxc']::text[])) THEN RETURN '{}'::jsonb; END IF;
  RETURN COALESCE((
    SELECT jsonb_object_agg(x.purchase_id, x.method)
    FROM (
      (
        -- método real de cobro (dinero que de verdad entró): efectivo, transferencia, zelle, etc.
        SELECT DISTINCT ON (c.purchase_id) c.purchase_id, p.method
          FROM cuentas_por_cobrar c
          JOIN (
            -- un cobro puede aplicar a una cuenta directo (cobranzas.cuenta_id) o repartido entre varias
            -- (cobranza_pago_aplicaciones); se juntan las dos formas.
            SELECT b.cuenta_id, pg.method, pg.created_at FROM cobranzas b JOIN cobranza_pagos pg ON pg.cobranza_id = b.id
             WHERE pg.status NOT IN ('rechazado') AND pg.voided_at IS NULL
            UNION ALL
            SELECT a.cuenta_id, pg.method, pg.created_at FROM cobranza_pago_aplicaciones a JOIN cobranza_pagos pg ON pg.id = a.pago_id
             WHERE a.cuenta_id IS NOT NULL AND pg.status NOT IN ('rechazado') AND pg.voided_at IS NULL
          ) p ON p.cuenta_id = c.id
         WHERE c.user_id = ctx.target_user_id AND c.purchase_id IS NOT NULL
         ORDER BY c.purchase_id, p.created_at ASC
      )
      UNION ALL
      (
        -- sin cobro en efectivo, pero saldada (del todo o en parte) con una nota de crédito: no es "sin
        -- especificar" de verdad, es un ajuste por devolución, no dinero cobrado.
        SELECT DISTINCT ON (c.purchase_id) c.purchase_id, '__nota_credito__'
          FROM cuentas_por_cobrar c
          JOIN cpc_abonos ca ON ca.cuenta_id = c.id AND ca.notes ILIKE 'Nota de crédito%'
         WHERE c.user_id = ctx.target_user_id AND c.purchase_id IS NOT NULL
           AND NOT EXISTS (
             SELECT 1 FROM cobranzas b JOIN cobranza_pagos pg ON pg.cobranza_id = b.id
              WHERE b.cuenta_id = c.id AND pg.status NOT IN ('rechazado') AND pg.voided_at IS NULL
             UNION ALL
             SELECT 1 FROM cobranza_pago_aplicaciones a JOIN cobranza_pagos pg ON pg.id = a.pago_id
              WHERE a.cuenta_id = c.id AND pg.status NOT IN ('rechazado') AND pg.voided_at IS NULL
           )
         ORDER BY c.purchase_id
      )
    ) x
  ), '{}'::jsonb);
END $function$;
GRANT EXECUTE ON FUNCTION public.get_sale_payment_methods() TO authenticated;
