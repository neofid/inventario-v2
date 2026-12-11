-- Precio mayor 2 = costo total (costo + gastos) menos un % (como en el Excel: =L10-L10*4.5%). El % parte en 4,5 en lugar de 0.
ALTER TABLE public.imports ALTER COLUMN pct_mayor2 SET DEFAULT 4.5;
-- las importaciones que nunca guardaron una versión y tenían el valor de fábrica (0) pasan a 4,5
UPDATE public.imports i SET pct_mayor2 = 4.5
WHERE i.pct_mayor2 = 0 AND NOT EXISTS (SELECT 1 FROM public.import_price_versions v WHERE v.import_id = i.id);

-- Precio gran mayor = costo total ÷ (1 + %) (como en el Excel: =I10/1.1, o sea 10 %). El % parte en 10 en lugar de 5.
ALTER TABLE public.imports ALTER COLUMN pct_gran SET DEFAULT 10;
UPDATE public.imports i SET pct_gran = 10
WHERE i.pct_gran = 5 AND NOT EXISTS (SELECT 1 FROM public.import_price_versions v WHERE v.import_id = i.id);

-- El campo del precio gran mayor es directamente el divisor del Excel (=I10/1.1): se guarda 1,1 en lugar de 10 %.
ALTER TABLE public.imports ALTER COLUMN pct_gran SET DEFAULT 1.1;
UPDATE public.imports i SET pct_gran = 1.1
WHERE i.pct_gran = 10 AND NOT EXISTS (SELECT 1 FROM public.import_price_versions v WHERE v.import_id = i.id);
