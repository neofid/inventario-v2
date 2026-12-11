-- El saldo disponible de una cuenta de banco (pantalla de Cambios) se calculaba por MÉTODO («Transferencia en Bs»), así que todas las cuentas
-- del mismo método mostraban el mismo total (Provincial y Bancamiga: Bs 1.912.946,59 las dos). Ahora se calcula por CUENTA.
-- Los movimientos viejos sin cuenta asignada se atribuyen a la cuenta del método si solo tiene una activa.
CREATE OR REPLACE FUNCTION public.cambio_available(p_user uuid, p_kind text, p_account integer, p_currency text)
 RETURNS numeric
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
         SELECT CASE WHEN p_kind = 'caja_mayor' THEN
                  COALESCE((SELECT sum(CASE WHEN type = 'ingreso' THEN amount ELSE -amount END) FROM caja_mayor_movements WHERE user_id = p_user AND currency = p_currency), 0)
                WHEN p_kind = 'caja' THEN
                  COALESCE((SELECT sum(CASE WHEN type = 'ingreso' THEN amount ELSE -amount END) FROM petty_cash_movements WHERE user_id = p_user AND currency = p_currency), 0)
                ELSE
                  COALESCE((SELECT sum(CASE WHEN bm.type = 'ingreso' THEN bm.amount ELSE -bm.amount END) FROM bank_movements bm
                             WHERE bm.user_id = p_user AND bm.status = 'confirmado' AND bm.currency = p_currency
                               AND bm.account = (SELECT COALESCE(pm.bank_key, CASE pm.base WHEN 'zelle' THEN 'zelle' WHEN 'binance_pay' THEN 'binance_pay' WHEN 'transferencia_ves' THEN 'bs' WHEN 'bancolombia' THEN 'bancolombia' ELSE 'otro' END)
                                                   FROM payment_accounts pa JOIN payment_methods pm ON pm.id = pa.method_id WHERE pa.id = p_account)
                               AND (bm.payment_account_id = p_account
                                    OR (bm.payment_account_id IS NULL
                                        AND (SELECT count(*) FROM payment_accounts x
                                              WHERE x.user_id = p_user AND x.active AND x.method_id = (SELECT y.method_id FROM payment_accounts y WHERE y.id = p_account)) = 1
                                        AND (SELECT z.active FROM payment_accounts z WHERE z.id = p_account)))), 0)
                END
       $function$;
