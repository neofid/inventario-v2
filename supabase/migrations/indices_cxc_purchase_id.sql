-- get_pedido_pay_claims() ahora cruza cada pedido con su cuenta por cobrar por purchase_id (para saber si ya
-- quedó pagada). cuentas_por_cobrar nunca tuvo índice en esa columna -- con pocas cuentas no se nota, pero es
-- el mismo patrón que ya causó los 19s de "aliados comerciales": mejor adelantarse antes de que crezca.
CREATE INDEX IF NOT EXISTS idx_cxc_user_purchase ON public.cuentas_por_cobrar (user_id, purchase_id);
ANALYZE public.cuentas_por_cobrar;
