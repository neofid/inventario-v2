-- Excepción de crédito: un pedido con restricción de crédito (p. ej. el cliente ya tiene 2 facturas abiertas) se puede aprobar
-- con el código OTP de un autorizador y un MOTIVO obligatorio (compromiso de pago, autorización, etc.). El motivo queda guardado en el pedido.
DO $mig$
DECLARE src text; a text; s int; e int;
BEGIN
  SELECT pg_get_functiondef(oid) INTO src FROM pg_proc WHERE proname = 'approve_role_pedido' AND pronamespace = 'public'::regnamespace;
  s := position('      -- única excepción' in src);
  e := position('      v_override := true;' in src);
  IF s = 0 OR e = 0 THEN RAISE EXCEPTION 'no se encontró el bloque de la excepción'; END IF;
  a := substring(src from s for e - s);
  src := replace(src, a, $r$      -- excepción: hace falta el motivo y el código OTP de un autorizador (si hay autorizadores configurados)
      IF char_length(btrim(COALESCE(p_override_note, ''))) < 5 THEN
        RAISE EXCEPTION 'Crédito bloqueado: %. Para aprobar con excepción escribe el motivo (compromiso de pago, autorización…)', array_to_string(reasons, ' · ');
      END IF;
      PERFORM public._pedido_use_code(p_code_id, p_pedido_id);
$r$);
  src := replace(src, $r$      p_override_note := 'Autorizado: el dinero en tránsito / por confirmar del cliente cubre el pedido';$r$,
                      $r$      p_override_note := btrim(p_override_note) || ' (restricción: ' || array_to_string(reasons, ' · ') || ')';$r$);
  src := replace(src, 'reasons text[]; v_override boolean := false; v_cov boolean;', 'reasons text[]; v_override boolean := false;');
  EXECUTE src;
END $mig$;
