-- Nota de débito contra la factura de un cliente: lo opuesto a la nota de crédito, sube lo que debe (no es un
-- abono, así que no usa cpc_abonos/kind='devolucion' como la NC) para: interés moratorio cobrado, corrección
-- por un cobro de menos, o un cargo adicional acordado después (flete, servicio extra). Por ahora sin código
-- OTP, igual que la nota de crédito y el ajuste de bancos.

CREATE TABLE IF NOT EXISTS public.cxc_debit_notes (
  id bigserial PRIMARY KEY,
  cuenta_id integer NOT NULL REFERENCES public.cuentas_por_cobrar(id),
  amount numeric NOT NULL,
  reason_code text NOT NULL CHECK (reason_code IN ('interes_moratorio', 'cobro_de_menos', 'cargo_adicional')),
  notes text,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_cxc_debit_notes_cuenta ON public.cxc_debit_notes (cuenta_id);

CREATE OR REPLACE FUNCTION public.register_cxc_debit_note(p_cuenta_id integer, p_amount numeric, p_scenario text, p_reason text DEFAULT NULL)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record; cu record; v_label text; v_new_total numeric;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL OR NOT (ctx.role IN ('admin', 'oficina') OR can_access_owner(ctx.target_user_id, ARRAY['cxc']::text[])) THEN RAISE EXCEPTION 'No autorizado'; END IF;
  IF p_amount IS NULL OR p_amount <= 0 THEN RAISE EXCEPTION 'El monto debe ser mayor que cero'; END IF;
  IF p_scenario NOT IN ('interes_moratorio', 'cobro_de_menos', 'cargo_adicional') THEN RAISE EXCEPTION 'Motivo inválido'; END IF;

  SELECT * INTO cu FROM cuentas_por_cobrar WHERE id = p_cuenta_id AND user_id = ctx.target_user_id FOR UPDATE;
  IF cu.id IS NULL THEN RAISE EXCEPTION 'Cuenta no encontrada'; END IF;

  v_label := CASE p_scenario
    WHEN 'interes_moratorio' THEN 'Interés moratorio'
    WHEN 'cobro_de_menos' THEN 'Corrección: se cobró de menos'
    ELSE 'Cargo adicional' END;

  INSERT INTO cxc_debit_notes (cuenta_id, amount, reason_code, notes, created_by)
  VALUES (p_cuenta_id, p_amount, p_scenario, v_label || COALESCE(': ' || NULLIF(btrim(p_reason), ''), ''), auth.uid());

  v_new_total := cu.total_amount + p_amount;
  UPDATE cuentas_por_cobrar SET total_amount = v_new_total,
         status = CASE WHEN cu.paid_amount >= v_new_total - 0.0001 THEN 'pagado' WHEN cu.paid_amount > 0 THEN 'parcial' ELSE 'pendiente' END
   WHERE id = p_cuenta_id;
END $function$;
REVOKE ALL ON FUNCTION public.register_cxc_debit_note(integer, numeric, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.register_cxc_debit_note(integer, numeric, text, text) TO authenticated;

-- las notas de débito de una factura (para mostrarlas en su detalle)
CREATE OR REPLACE FUNCTION public.get_cxc_debit_notes(p_cuenta_id integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE ctx record;
BEGIN
  SELECT ra.role, ra.target_user_id INTO ctx FROM role_ctx ra WHERE ra.account_id = auth.uid() AND ra.active;
  IF ctx IS NULL THEN RETURN '[]'::jsonb; END IF;
  RETURN COALESCE((
    SELECT jsonb_agg(jsonb_build_object('id', d.id, 'amount', d.amount, 'reason_code', d.reason_code, 'notes', d.notes, 'created_at', d.created_at,
                     'by_name', (SELECT r.display_name FROM role_ctx r WHERE r.account_id = d.created_by LIMIT 1)) ORDER BY d.created_at DESC)
    FROM cxc_debit_notes d JOIN cuentas_por_cobrar c ON c.id = d.cuenta_id
    WHERE d.cuenta_id = p_cuenta_id AND c.user_id = ctx.target_user_id), '[]'::jsonb);
END $function$;
GRANT EXECUTE ON FUNCTION public.get_cxc_debit_notes(integer) TO authenticated;
