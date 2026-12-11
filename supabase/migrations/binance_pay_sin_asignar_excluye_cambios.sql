-- La corrección anterior (binance_pay_confirmado_al_entrar.sql) contaba como "Sin asignar" cualquier ingreso
-- confirmado de Binance Pay sin pago_id -- pero un Cambio que trae plata a Binance (p. ej. "Zelle -> Binance")
-- también queda sin pago_id (tiene cambio_id en su lugar) y NUNCA va a tener uno, porque no es un cobro de
-- cliente. Eso infló "Sin asignar" con años de Cambios ya contados desde siempre, mostrando un monto gigante
-- y equivocado ($212.675,49) en vez del puñado de pagos de Binance Pay realmente sin asignar a una cobranza.
-- Ahora "Sin asignar" excluye explícitamente lo que ya tiene cambio_id (eso nunca necesitó asignarse a nada).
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
               THEN COALESCE(sum(amount) FILTER (WHERE status = 'confirmado' AND pago_id IS NULL AND cambio_id IS NULL), 0)
               ELSE COALESCE(sum(amount) FILTER (WHERE status = 'recibido'), 0)
             END AS monto,
             CASE WHEN bm.account = 'binance_pay'
               THEN COALESCE(sum(COALESCE(amount_usd, 0)) FILTER (WHERE status = 'confirmado' AND pago_id IS NULL AND cambio_id IS NULL), 0)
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
