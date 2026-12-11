-- Observación o nota opcional en los movimientos de Flujo de Caja (retiros).
ALTER TABLE public.petty_cash_movements ADD COLUMN IF NOT EXISTS notes text;
