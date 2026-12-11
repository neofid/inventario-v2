-- El descuento (%) de la pantalla de Ventas (el que se usa al facturar, sea un pedido existente o una venta
-- nueva) no tenia el mismo candado de OTP que ya tiene el descuento de Oficina al editar un pedido: Oficina
-- podia facturar con descuento directo desde Ventas sin que nadie lo autorizara, y asi quedo sin descuento
-- registrado en ningun lado la venta #13601. Se agrega una funcion que Ventas llama para consumir un codigo
-- del mismo criterio 'descuento' antes de registrar la venta; un administrador no necesita codigo.
CREATE OR REPLACE FUNCTION public.consume_descuento_code_venta(p_code_id uuid, p_ref bigint) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE ctx record;
BEGIN
  SELECT ra.role INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role NOT IN ('oficina', 'admin') THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF ctx.role = 'admin' THEN RETURN; END IF;
  PERFORM public._descuento_use_code(p_code_id, p_ref);
END $$;
REVOKE ALL ON FUNCTION public.consume_descuento_code_venta(uuid, bigint) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.consume_descuento_code_venta(uuid, bigint) TO authenticated;
