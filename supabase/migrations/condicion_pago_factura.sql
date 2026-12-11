-- Cambiar la condición de pago de una factura (contado / crédito): solo administradores.
-- Si pasa a crédito, el vencimiento = emisión + días de crédito (los del cliente si no se indican otros). Si pasa a contado, vence el día de la emisión.
CREATE TABLE IF NOT EXISTS public.cxc_cambios_condicion (
  id bigserial PRIMARY KEY,
  user_id uuid NOT NULL,
  cuenta_id bigint NOT NULL,
  sale_number integer,
  antes_tipo text, antes_dias integer, antes_vence timestamptz,
  despues_tipo text, despues_dias integer, despues_vence timestamptz,
  by_name text,
  created_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE public.cxc_cambios_condicion ENABLE ROW LEVEL SECURITY;

CREATE OR REPLACE FUNCTION public.set_cuenta_condicion(p_cuenta bigint, p_tipo text, p_dias integer DEFAULT NULL)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; cu record; v_dias int; v_due timestamptz;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR ctx.role <> 'admin' THEN RAISE EXCEPTION 'Solo los administradores pueden cambiar la condición de pago'; END IF;
  IF p_tipo NOT IN ('contado', 'credito') THEN RAISE EXCEPTION 'Elige contado o crédito'; END IF;
  SELECT * INTO cu FROM cuentas_por_cobrar WHERE id = p_cuenta AND user_id = ctx.target_user_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Factura no encontrada'; END IF;
  IF p_tipo = 'credito' THEN
    v_dias := COALESCE(p_dias, (SELECT c.credit_days FROM clients c WHERE c.id = cu.client_id AND c.user_id = cu.user_id), 0);
    IF v_dias <= 0 THEN RAISE EXCEPTION 'Escribe los días de crédito: el cliente no tiene días predeterminados'; END IF;
    IF v_dias > 365 THEN RAISE EXCEPTION 'Los días de crédito no pueden pasar de 365'; END IF;
    v_due := cu.issue_date + make_interval(days => v_dias);
  ELSE
    v_dias := 0;
    v_due := cu.issue_date;
  END IF;
  UPDATE cuentas_por_cobrar SET payment_type = p_tipo, credit_days = v_dias, due_date = v_due WHERE id = cu.id;
  -- el pedido de esa venta (si existe) queda con la misma condición
  IF cu.sale_number IS NOT NULL THEN
    UPDATE pedidos SET payment_type = p_tipo, credit_days = v_dias WHERE user_id = cu.user_id AND sale_number = cu.sale_number;
  END IF;
  INSERT INTO cxc_cambios_condicion (user_id, cuenta_id, sale_number, antes_tipo, antes_dias, antes_vence, despues_tipo, despues_dias, despues_vence, by_name)
  VALUES (cu.user_id, cu.id, cu.sale_number, cu.payment_type, cu.credit_days, cu.due_date, p_tipo, v_dias, v_due, actor_name());
  RETURN jsonb_build_object('tipo', p_tipo, 'dias', v_dias, 'vence', v_due);
END $function$;

GRANT EXECUTE ON FUNCTION public.set_cuenta_condicion(bigint, text, integer) TO authenticated;
