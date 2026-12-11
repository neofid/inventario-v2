-- La tabla de cambios solo aceptaba 'caja' y 'bank' como origen/destino: un cambio de moneda que saliera de la Caja mayor o entrara a ella fallaba.
-- Ahora acepta también 'caja_mayor'. (El traspaso en la misma moneda sigue haciéndose con un Retiro o Ingreso de la Caja mayor.)
ALTER TABLE public.cambios DROP CONSTRAINT IF EXISTS cambios_from_kind_check;
ALTER TABLE public.cambios ADD CONSTRAINT cambios_from_kind_check CHECK (from_kind = ANY (ARRAY['caja'::text, 'caja_mayor'::text, 'bank'::text]));
ALTER TABLE public.cambios DROP CONSTRAINT IF EXISTS cambios_to_kind_check;
ALTER TABLE public.cambios ADD CONSTRAINT cambios_to_kind_check CHECK (to_kind = ANY (ARRAY['caja'::text, 'caja_mayor'::text, 'bank'::text]));
