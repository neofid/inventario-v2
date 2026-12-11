-- "Sin asignar" de Binance Pay (confirmado, sin pago_id ni cambio_id) resultó incluir años de pagos que ya
-- están confirmados desde hace mucho y nunca se formalizaron con un pago_id -- no son pendientes de hoy, son
-- historial viejo que ya está bien contado en el Disponible. Mostrarlos todos junto a los realmente recientes
-- infla el número y lo vuelve inaccionable ($103.147,85 en vez de un puñado de pagos de los últimos días).
-- Ahora "Sin asignar" solo muestra lo de los últimos 30 días: lo viejo queda fuera del conteo (ya está bien
-- contado en el Disponible, solo que esta etiqueta deja de mostrarlo como pendiente).
CREATE OR REPLACE FUNCTION public.get_bank_balances()
 RETURNS TABLE(account text, currency text, balance numeric, balance_usd numeric,
               disponible numeric, disponible_usd numeric, por_confirmar numeric, por_confirmar_usd numeric)
 LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR NOT (ctx.role IN ('admin', 'oficina') OR can_access_owner(ctx.target_user_id, ARRAY['cajachica']::text[])) THEN RETURN; END IF;
  RETURN QUERY
  SELECT bm.account, bm.currency,
         conf.monto, conf.monto_usd,
         conf.monto - COALESCE(out_.monto, 0), conf.monto_usd - COALESCE(out_.monto_usd, 0),
         COALESCE(in_.monto, 0), COALESCE(in_.monto_usd, 0)
    FROM (SELECT DISTINCT b.account, b.currency FROM bank_movements b WHERE b.user_id = ctx.target_user_id) bm
    LEFT JOIN LATERAL (
      SELECT COALESCE(sum(CASE WHEN type = 'ingreso' THEN amount ELSE -amount END), 0) AS monto,
             COALESCE(sum(CASE WHEN type = 'ingreso' THEN COALESCE(amount_usd, 0) ELSE -COALESCE(amount_usd, 0) END), 0) AS monto_usd
        FROM bank_movements m WHERE m.user_id = ctx.target_user_id AND m.account = bm.account AND m.currency = bm.currency AND m.status = 'confirmado'
    ) conf ON true
    LEFT JOIN LATERAL (
      SELECT CASE WHEN bm.account = 'binance_pay'
               THEN COALESCE(sum(amount) FILTER (WHERE status = 'confirmado' AND pago_id IS NULL AND cambio_id IS NULL AND movement_date >= CURRENT_DATE - 30), 0)
               ELSE COALESCE(sum(amount) FILTER (WHERE status = 'recibido'), 0)
             END AS monto,
             CASE WHEN bm.account = 'binance_pay'
               THEN COALESCE(sum(COALESCE(amount_usd, 0)) FILTER (WHERE status = 'confirmado' AND pago_id IS NULL AND cambio_id IS NULL AND movement_date >= CURRENT_DATE - 30), 0)
               ELSE COALESCE(sum(COALESCE(amount_usd, 0)) FILTER (WHERE status = 'recibido'), 0)
             END AS monto_usd
        FROM bank_movements m WHERE m.user_id = ctx.target_user_id AND m.account = bm.account AND m.currency = bm.currency AND m.type = 'ingreso'
    ) in_ ON true
    LEFT JOIN LATERAL (
      SELECT sum(amount) AS monto, sum(COALESCE(amount_usd, 0)) AS monto_usd
        FROM bank_movements m WHERE m.user_id = ctx.target_user_id AND m.account = bm.account AND m.currency = bm.currency AND m.status = 'recibido' AND m.type = 'egreso'
    ) out_ ON true;
END $function$;
REVOKE ALL ON FUNCTION public.get_bank_balances() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_bank_balances() TO authenticated;
