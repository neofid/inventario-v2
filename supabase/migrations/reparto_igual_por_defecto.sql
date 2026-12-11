-- El reparto de gastos vuelve a ser "igual por unidad" por defecto (lo normal en Diservenca).
ALTER TABLE public.imports ALTER COLUMN reparto SET DEFAULT 'igual';
