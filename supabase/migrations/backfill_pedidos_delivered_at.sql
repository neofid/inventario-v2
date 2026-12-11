-- Pedidos entregados antes de que existiera la columna delivered_at (o entregados por una vía que no la
-- llenaba) se quedan con delivered_at NULL. get_role_delivery_history() los devuelve igual, y la app
-- truena al parsear esa fecha (DateTime.parse de null), dejando el Historial de entregas cargando para
-- siempre sin aviso de error. Se rellena con la fecha real del registro de cambios de estado y, si ese
-- pedido no tiene ni eso, con la fecha de creación (mejor una fecha aproximada que romper la pantalla).

UPDATE public.pedidos p
SET delivered_at = l.at
FROM (
  SELECT pedido_id, min(at) AS at
  FROM public.pedido_status_log
  WHERE status = 'entregado'
  GROUP BY pedido_id
) l
WHERE p.id = l.pedido_id
  AND p.status = 'entregado'
  AND p.delivered_at IS NULL;

UPDATE public.pedidos
SET delivered_at = created_at
WHERE status = 'entregado'
  AND delivered_at IS NULL;
