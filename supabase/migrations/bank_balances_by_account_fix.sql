-- get_bank_balances_by_account() no filtraba por usuario: mezclaba los movimientos bancarios de TODAS las
-- empresas que usan la app en un solo total por cuenta. Se corrige con el mismo patrón de auth que el resto de
-- Bancos, y de paso se arregla "pending_usd" (sumaba egresos "Sin asignar" como si fueran dinero recibido).
DROP FUNCTION IF EXISTS public.get_bank_balances_by_account();

CREATE FUNCTION public.get_bank_balances_by_account()
 RETURNS TABLE(account text, payment_account_id integer, label text, currency text, balance numeric, balance_usd numeric, pending_usd numeric)
 LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR NOT (ctx.role IN ('admin', 'oficina') OR can_access_owner(ctx.target_user_id, ARRAY['cajachica']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;
  RETURN QUERY
  SELECT bm.account, bm.payment_account_id, COALESCE(pa.label, 'Sin cuenta asignada'), bm.currency,
         COALESCE(sum(CASE WHEN bm.status = 'confirmado' THEN CASE WHEN bm.type = 'ingreso' THEN bm.amount ELSE -bm.amount END END), 0),
         COALESCE(sum(CASE WHEN bm.status = 'confirmado' THEN CASE WHEN bm.type = 'ingreso' THEN COALESCE(bm.amount_usd, 0) ELSE -COALESCE(bm.amount_usd, 0) END END), 0),
         COALESCE(sum(CASE WHEN bm.status = 'recibido' THEN CASE WHEN bm.type = 'ingreso' THEN COALESCE(bm.amount_usd, 0) ELSE -COALESCE(bm.amount_usd, 0) END END), 0)
    FROM bank_movements bm LEFT JOIN payment_accounts pa ON pa.id = bm.payment_account_id
   WHERE bm.user_id = ctx.target_user_id
   GROUP BY bm.account, bm.payment_account_id, pa.label, bm.currency;
END $function$;
REVOKE ALL ON FUNCTION public.get_bank_balances_by_account() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_bank_balances_by_account() TO authenticated;
