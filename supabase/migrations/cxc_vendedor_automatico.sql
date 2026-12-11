-- Cada cuenta por cobrar lleva el vendedor de su cliente. Las que nacían al facturar un pedido quedaban sin vendedor (seller_id nulo):
-- aunque la vista del vendedor las encontraba por el cliente, el dato estaba incompleto. Se completa lo existente y, de ahora en adelante, se llena solo al crearse.
UPDATE public.cuentas_por_cobrar x SET seller_id = cl.seller_id
  FROM public.clients cl
 WHERE cl.id = x.client_id AND x.seller_id IS NULL AND cl.seller_id IS NOT NULL;

CREATE OR REPLACE FUNCTION public.cxc_fill_seller() RETURNS trigger LANGUAGE plpgsql SET search_path TO 'public' AS $$
BEGIN
  IF NEW.seller_id IS NULL AND NEW.client_id IS NOT NULL THEN
    SELECT cl.seller_id INTO NEW.seller_id FROM clients cl WHERE cl.id = NEW.client_id;
  END IF;
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS cxc_fill_seller_trg ON public.cuentas_por_cobrar;
CREATE TRIGGER cxc_fill_seller_trg BEFORE INSERT ON public.cuentas_por_cobrar FOR EACH ROW EXECUTE FUNCTION public.cxc_fill_seller();
