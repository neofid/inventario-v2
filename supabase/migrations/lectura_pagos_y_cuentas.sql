
-- Quien tiene Flujo de caja o Cuentas por Cobrar debe poder leer los datos del pago (referencia, quién envía) y el nombre de la cuenta destino que se
-- muestran junto a cada movimiento de Bancos. Antes solo el dueño de la cuenta los podía leer: a las demás personas les salían vacíos. Solo lectura.
DROP POLICY IF EXISTS cobranza_pagos_staff_select ON public.cobranza_pagos;
CREATE POLICY cobranza_pagos_staff_select ON public.cobranza_pagos FOR SELECT
  USING (can_access_owner(user_id, ARRAY['cajachica', 'cxc']::text[]));
DROP POLICY IF EXISTS payment_accounts_select ON public.payment_accounts;
CREATE POLICY payment_accounts_select ON public.payment_accounts FOR SELECT
  USING (can_access_owner(user_id, ARRAY['cajachica', 'cxc']::text[]));
DROP POLICY IF EXISTS payment_methods_select ON public.payment_methods;
CREATE POLICY payment_methods_select ON public.payment_methods FOR SELECT
  USING (can_access_owner(user_id, ARRAY['cajachica', 'cxc']::text[]));
