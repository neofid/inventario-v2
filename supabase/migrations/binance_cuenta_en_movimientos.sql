-- Los movimientos de Binance siempre llevan la cuenta (Binance · DISERVENCA): antes los que llegaban por la lectura automática quedaban sin cuenta
-- y en los informes de Bancos salían separados como «Binance Pay» y «Binance Pay · DISERVENCA».

-- 1) La cuenta se anota al crear el movimiento y también cuando luego se une a un cobro (antes solo al crearlo).
CREATE OR REPLACE FUNCTION public.bank_movement_set_account()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_n int; v_id integer;
BEGIN
  IF NEW.payment_account_id IS NULL AND NEW.pago_id IS NOT NULL THEN
    SELECT account_id INTO NEW.payment_account_id FROM cobranza_pagos WHERE id = NEW.pago_id;
  END IF;
  -- Binance: si solo hay una cuenta activa de ese método, es esa
  IF NEW.payment_account_id IS NULL AND NEW.account = 'binance_pay' THEN
    SELECT count(*), min(pa.id) INTO v_n, v_id FROM payment_accounts pa JOIN payment_methods pm ON pm.id = pa.method_id
     WHERE pa.user_id = NEW.user_id AND pa.active AND pm.base = 'binance_pay';
    IF v_n = 1 THEN NEW.payment_account_id := v_id; END IF;
  END IF;
  RETURN NEW;
END $function$;

DROP TRIGGER IF EXISTS trg_bank_movement_set_account ON public.bank_movements;
CREATE TRIGGER trg_bank_movement_set_account BEFORE INSERT OR UPDATE OF pago_id ON public.bank_movements
  FOR EACH ROW EXECUTE FUNCTION public.bank_movement_set_account();

-- 2) Los movimientos que ya estaban sin cuenta
UPDATE public.bank_movements m SET payment_account_id = p.account_id
  FROM public.cobranza_pagos p
 WHERE m.account = 'binance_pay' AND m.payment_account_id IS NULL AND m.pago_id = p.id AND p.account_id IS NOT NULL;
UPDATE public.bank_movements m SET payment_account_id = (
    SELECT min(pa.id) FROM public.payment_accounts pa JOIN public.payment_methods pm ON pm.id = pa.method_id
     WHERE pa.user_id = m.user_id AND pa.active AND pm.base = 'binance_pay')
 WHERE m.account = 'binance_pay' AND m.payment_account_id IS NULL
   AND (SELECT count(*) FROM public.payment_accounts pa JOIN public.payment_methods pm ON pm.id = pa.method_id WHERE pa.user_id = m.user_id AND pa.active AND pm.base = 'binance_pay') = 1;
