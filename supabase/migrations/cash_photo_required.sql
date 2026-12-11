-- El vendedor siempre debe fotografiar los billetes que recibe en efectivo: se rechaza un cobro en efectivo sin foto.
DO $$
DECLARE src text;
  anchor text := E'  IF p_pagos IS NULL OR jsonb_array_length(p_pagos) = 0 THEN RAISE EXCEPTION ''Agrega al menos un pago''; END IF;\n';
BEGIN
  SELECT pg_get_functiondef(oid) INTO src FROM pg_proc WHERE proname = 'register_cobranza_multi' AND pronamespace = 'public'::regnamespace;
  IF src NOT LIKE '%La foto de los billetes es obligatoria%' AND position(anchor IN src) > 0 THEN
    EXECUTE replace(src, anchor, anchor ||
      E'  IF ctx.role = ''vendedor'' AND EXISTS (SELECT 1 FROM jsonb_array_elements(p_pagos) e\n' ||
      E'        WHERE e->>''method'' = ''efectivo'' AND jsonb_array_length(COALESCE(e->''photos'', ''[]''::jsonb)) = 0) THEN\n' ||
      E'    RAISE EXCEPTION ''La foto de los billetes es obligatoria en los cobros en efectivo'';\n  END IF;\n');
  END IF;
END $$;
