-- Unifica la numeración de "N° de pedido" y "N° de factura/venta": las ventas
-- directas (sin pedido) ahora sacan su número del MISMO contador global que ya
-- usan los pedidos (pedidos_id_seq), en vez de su propio conteo aparte.
--
-- Por qué: un pedido se factura con su propio id como número de venta (ver
-- sales_screen.dart), pero si una venta directa ya había tomado ese número
-- antes (porque sacaba su número de otro conteo independiente), el pedido se
-- quedaba sin su número al facturar y le tocaba el siguiente. Al compartir el
-- mismo contador, un número de pedido queda reservado para siempre desde que
-- se crea: ninguna venta directa puede tomarlo después, así que el número
-- impreso en el pedido y el de la factura serán siempre el mismo.
--
-- Verificado contra el respaldo de hoy: el sale_number real más alto en uso
-- (excluyendo dos registros de prueba marcados "BORRAR") es 13318, muy por
-- debajo de donde ya va pedidos_id_seq (~13330), así que no hay choque con
-- ningún número ya existente.

CREATE OR REPLACE FUNCTION public.next_pedido_sale_number()
RETURNS integer
LANGUAGE sql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
  SELECT nextval('public.pedidos_id_seq')::integer;
$$;

GRANT EXECUTE ON FUNCTION public.next_pedido_sale_number() TO authenticated;
