-- Índices que faltaban: Cuentas por Cobrar (y las pantallas del vendedor) buscaban los abonos y los movimientos de inventario de cada
-- factura recorriendo la tabla completa. Solo aceleran las consultas; no cambian ningún dato.
CREATE INDEX IF NOT EXISTS idx_cpc_abonos_cuenta ON public.cpc_abonos (cuenta_id);
CREATE INDEX IF NOT EXISTS idx_stock_movements_purchase ON public.stock_movements (purchase_id);
CREATE INDEX IF NOT EXISTS idx_cxc_user_status ON public.cuentas_por_cobrar (user_id, status);
CREATE INDEX IF NOT EXISTS idx_cxc_seller ON public.cuentas_por_cobrar (seller_id);
CREATE INDEX IF NOT EXISTS idx_cxc_client ON public.cuentas_por_cobrar (client_id);
CREATE INDEX IF NOT EXISTS idx_clients_seller ON public.clients (seller_id);
CREATE INDEX IF NOT EXISTS idx_pedidos_seller ON public.pedidos (seller_id);
ANALYZE public.cpc_abonos;
ANALYZE public.stock_movements;
ANALYZE public.cuentas_por_cobrar;
ANALYZE public.clients;
ANALYZE public.pedidos;
