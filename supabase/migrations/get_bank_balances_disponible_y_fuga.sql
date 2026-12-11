-- get_bank_balances() tenía dos problemas serios:
-- 1) FUGA ENTRE EMPRESAS: no filtraba por user_id, así que mezclaba los bank_movements de TODAS las empresas
--    que usan la app en un solo total por cuenta (igual al bug que ya se corrigió en get_bank_balances_by_account()).
-- 2) "pending"/"pending_usd" sumaba el monto de TODO lo "recibido" como si fuera dinero que va a entrar, sin
--    distinguir ingreso de egreso -- un pago YA ENVIADO por Binance Pay (egreso "Sin asignar", dinero real que
--    ya salió de la cuenta aunque el sistema no lo tenga como "confirmado") se sumaba de más en vez de restarse.
-- Se corrige el filtro por empresa y se separa lo "recibido" en dos: lo que puede llegar (pending_in, un ingreso
-- que todavía no se confirma: no cuenta como disponible hasta que llegue) y lo que ya salió de verdad aunque no
-- esté confirmado (pending_out: si Binance ya lo envió, no está disponible aunque el sistema no lo sepa todavía).
-- "disponible"/"disponible_usd" = balance (confirmado) menos pending_out: el saldo real con el que se cuenta
-- ahora mismo para usar. "por_confirmar"/"por_confirmar_usd" = pending_in: lo que podría sumarse después.
DROP FUNCTION IF EXISTS public.get_bank_balances();
CREATE FUNCTION public.get_bank_balances()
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
      SELECT sum(amount) AS monto, sum(COALESCE(amount_usd, 0)) AS monto_usd
        FROM bank_movements m WHERE m.user_id = ctx.target_user_id AND m.account = bm.account AND m.currency = bm.currency AND m.status = 'recibido' AND m.type = 'ingreso'
    ) in_ ON true
    LEFT JOIN LATERAL (
      SELECT sum(amount) AS monto, sum(COALESCE(amount_usd, 0)) AS monto_usd
        FROM bank_movements m WHERE m.user_id = ctx.target_user_id AND m.account = bm.account AND m.currency = bm.currency AND m.status = 'recibido' AND m.type = 'egreso'
    ) out_ ON true;
END $function$;
REVOKE ALL ON FUNCTION public.get_bank_balances() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_bank_balances() TO authenticated;
