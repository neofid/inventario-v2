-- Aliados comerciales tardaba ~19s en cargar la lista (y Bancos se veía afectado por la misma carga en el
-- servidor): comision_entregas() recorre TODO el historial de cada aliado y, por cada factura, busca su
-- pedido más reciente y la fecha en que pasó a "entregado" sin índice que lo soporte -- Postgres termina
-- escaneando pedidos y pedido_status_log entera por cada factura, de cada aliado, en cada carga de la lista.
CREATE INDEX IF NOT EXISTS idx_pedidos_user_sale_id ON public.pedidos (user_id, sale_number, id DESC);
CREATE INDEX IF NOT EXISTS idx_pedido_status_log_pedido_status ON public.pedido_status_log (pedido_id, status, at);
CREATE INDEX IF NOT EXISTS idx_cxc_user_seller ON public.cuentas_por_cobrar (user_id, seller_id);
CREATE INDEX IF NOT EXISTS idx_cpc_abonos_cuenta_kind ON public.cpc_abonos (cuenta_id, kind, real_date, payment_date);
