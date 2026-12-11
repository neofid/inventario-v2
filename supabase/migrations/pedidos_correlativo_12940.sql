-- Los pedidos nuevos continúan la numeración del sistema anterior: el último número de factura cargado es el 12906 y los 27 pedidos que seguían en curso
-- reciben del 12907 al 12933 al facturarse; el primer pedido nuevo es el 12940. Al facturar, la venta toma el mismo número del pedido (si está libre).
SELECT setval('pedidos_id_seq', 12939, true);
