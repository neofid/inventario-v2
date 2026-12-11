-- Proveedores del exterior (importaciones): su documento no es un RIF venezolano, así que no se valida.
--  · is_foreign: proveedor del exterior (el documento es obligatorio pero libre).
--  · doc_type: tipo de documento (RIF, ID, Pasaporte, Otro documento). El número se guarda en la columna rif de siempre.
ALTER TABLE public.suppliers ADD COLUMN IF NOT EXISTS is_foreign boolean NOT NULL DEFAULT false;
ALTER TABLE public.suppliers ADD COLUMN IF NOT EXISTS doc_type text;
-- el único proveedor actual es de Turquía y tiene una importación: se marca como del exterior
UPDATE public.suppliers SET is_foreign = true WHERE id = 1 AND name ILIKE '%PARK%GRES%';
