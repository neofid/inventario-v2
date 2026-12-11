-- El enlace de verificación Zelle y su código (PIN) valen 72 horas (antes 24).
DROP FUNCTION IF EXISTS public.zelle_verification_create(int);
CREATE OR REPLACE FUNCTION public.zelle_verification_create(p_hours int DEFAULT 72)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public', 'extensions' AS $$
DECLARE v_owner uuid := public._zelle_staff(); v_token text; v_pin text; v_id bigint; v_n int; b bytea;
BEGIN
  v_token := encode(gen_random_bytes(24), 'hex');
  b := gen_random_bytes(4);
  v_pin := lpad((((get_byte(b,0)::bigint*16777216 + get_byte(b,1)*65536 + get_byte(b,2)*256 + get_byte(b,3)) % 1000000))::text, 6, '0');
  INSERT INTO zelle_verifications (user_id, token, pin_hash, created_by, expires_at)
  VALUES (v_owner, v_token, crypt(v_pin, gen_salt('bf')), auth.uid(), now() + make_interval(hours => GREATEST(1, LEAST(COALESCE(p_hours, 72), 168))))
  RETURNING id INTO v_id;
  INSERT INTO zelle_verification_items (verification_id, pago_id)
  SELECT v_id, p.id FROM cobranza_pagos p WHERE p.user_id = v_owner AND p.status = 'por_confirmar' AND p.method = 'zelle';
  GET DIAGNOSTICS v_n = ROW_COUNT;
  IF v_n = 0 THEN RAISE EXCEPTION 'No hay pagos Zelle por confirmar'; END IF;
  RETURN jsonb_build_object('id', v_id, 'token', v_token, 'pin', v_pin, 'count', v_n,
                            'expires_at', (SELECT expires_at FROM zelle_verifications WHERE id = v_id));
END $$;
REVOKE ALL ON FUNCTION public.zelle_verification_create(int) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.zelle_verification_create(int) TO authenticated;
