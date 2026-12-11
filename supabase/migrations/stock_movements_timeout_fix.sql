-- El Dashboard pide TODO el historial de movimientos de inventario al entrar (sin rango de fechas, para poder
-- calcular "ventas de hoy/ayer" y el top de clientes de siempre), y "Resumen financiero" hace lo mismo con
-- Bancos, Caja chica y Caja mayor. Con esas tablas ya grandes y SIN NINGÚN ÍNDICE, el filtro por user_id
-- obliga a un recorrido completo cada vez, y ahora supera el statement_timeout de la base
-- ("canceling statement due to statement timeout", code 57014), lo que tumba la app al entrar.
--
-- OJO al ejecutar: el primer intento con CREATE INDEX CONCURRENTLY se quedó construyendo en segundo plano y
-- esto empeoró las cosas (compite por recursos con el resto de consultas mientras se construye). Por eso aquí
-- va sin CONCURRENTLY: toma una pausa corta y bloquea escrituras en esa tabla un instante, pero termina en un
-- solo paso, sin quedar a medias.
--
-- Ejecutar en DOS pasos (el DROP CONCURRENTLY no puede ir pegado a otras sentencias):
--
-- Paso 1 (solo, por si el intento anterior quedó a medias construyéndose):
--   DROP INDEX CONCURRENTLY IF EXISTS idx_stock_movements_user_timestamp;
--
-- Paso 2 (junto):
CREATE INDEX IF NOT EXISTS idx_stock_movements_user_timestamp ON public.stock_movements (user_id, timestamp DESC);
CREATE INDEX IF NOT EXISTS idx_bank_movements_user_date ON public.bank_movements (user_id, movement_date);
CREATE INDEX IF NOT EXISTS idx_petty_cash_movements_user_date ON public.petty_cash_movements (user_id, movement_date);
CREATE INDEX IF NOT EXISTS idx_caja_mayor_movements_user_date ON public.caja_mayor_movements (user_id, movement_date);
