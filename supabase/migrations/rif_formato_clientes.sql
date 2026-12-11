-- Todos los RIF de clientes con el mismo formato: L-XX.XXX.XXX-D.
--  · los que ya tenían 9 dígitos solo reciben puntos y guiones (no cambia ningún dígito);
--  · los que no tenían dígito verificador (letra + 7 u 8 dígitos) lo reciben, calculado con el algoritmo del SENIAT;
--  · si al completarlo resultara igual al RIF de OTRO cliente, ese cliente no se toca (queda para revisar a mano).
-- Se guarda el valor anterior en clients_rif_backup para poder revertir.
CREATE TABLE IF NOT EXISTS public.clients_rif_backup (
  client_id bigint NOT NULL,
  rif_anterior text,
  respaldado_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE public.clients_rif_backup ENABLE ROW LEVEL SECURITY;

INSERT INTO public.clients_rif_backup (client_id, rif_anterior)
SELECT c.id, c.rif FROM public.clients c
WHERE c.rif IS NOT NULL AND c.rif IS DISTINCT FROM public.rif_complete(c.rif)
  AND NOT EXISTS (SELECT 1 FROM public.clients o WHERE o.id <> c.id AND o.user_id = c.user_id AND o.rif IS NOT NULL AND public.rif_complete(o.rif) = public.rif_complete(c.rif) AND o.id < c.id);

UPDATE public.clients c SET rif = public.rif_complete(c.rif)
WHERE c.rif IS NOT NULL AND c.rif IS DISTINCT FROM public.rif_complete(c.rif)
  AND NOT EXISTS (SELECT 1 FROM public.clients o WHERE o.id <> c.id AND o.user_id = c.user_id AND o.rif IS NOT NULL AND public.rif_complete(o.rif) = public.rif_complete(c.rif) AND o.id < c.id);

-- de ahora en adelante, cualquier RIF de 9 dígitos que se guarde queda con puntos y guiones
CREATE OR REPLACE FUNCTION public.clients_rif_format_trg() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF NEW.rif IS NOT NULL THEN NEW.rif := public.format_rif(NEW.rif); END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS clients_rif_format ON public.clients;
CREATE TRIGGER clients_rif_format BEFORE INSERT OR UPDATE OF rif ON public.clients FOR EACH ROW EXECUTE FUNCTION public.clients_rif_format_trg();
