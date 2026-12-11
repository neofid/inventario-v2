-- Binance Pay se concilia solo con la API al registrar el cobro; register_cobranza_office intentaba confirmarlo de nuevo
-- ("Este pago ya no está por confirmar") y se revertía todo. Ahora solo confirma los pagos que siguen por confirmar.
DO $$
DECLARE src text;
BEGIN
  SELECT pg_get_functiondef(oid) INTO src FROM pg_proc WHERE proname = 'register_cobranza_office' AND pronamespace = 'public'::regnamespace;
  IF position('SELECT status FROM cobranza_pagos WHERE id = pg.id' in src) > 0 THEN RETURN; END IF;
  src := replace(src, E'           ELSE\n             PERFORM confirm_cobranza_pago(',
                      E'           ELSIF (SELECT status FROM cobranza_pagos WHERE id = pg.id) = ''por_confirmar'' THEN\n             PERFORM confirm_cobranza_pago(');
  IF position('SELECT status FROM cobranza_pagos WHERE id = pg.id' in src) = 0 THEN RAISE EXCEPTION 'no se pudo parchear'; END IF;
  EXECUTE src;
END $$;
