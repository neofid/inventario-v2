-- Formato único del RIF: L-XX.XXX.XXX-D (por ejemplo J-29.351.290-5 o V-09.241.621-2).
-- format_rif: pone puntos y guiones a un RIF de letra + 9 dígitos (no cambia ningún dígito).
CREATE OR REPLACE FUNCTION public.format_rif(p text)
 RETURNS text LANGUAGE plpgsql IMMUTABLE AS $$
DECLARE c text := upper(regexp_replace(COALESCE(p, ''), '[^A-Za-z0-9]', '', 'g'));
BEGIN
  IF c ~ '^[VEJGP][0-9]{9}$' THEN
    RETURN substr(c, 1, 1) || '-' || substr(c, 2, 2) || '.' || substr(c, 4, 3) || '.' || substr(c, 7, 3) || '-' || substr(c, 10, 1);
  END IF;
  RETURN p;
END $$;

-- rif_complete: igual que format_rif, y si al RIF le falta el dígito verificador (letra + 7 u 8 dígitos) lo calcula con el algoritmo del SENIAT
-- (la cédula de 7 dígitos se completa con un cero a la izquierda).
CREATE OR REPLACE FUNCTION public.rif_complete(p text)
 RETURNS text LANGUAGE plpgsql IMMUTABLE AS $$
DECLARE c text := upper(regexp_replace(COALESCE(p, ''), '[^A-Za-z0-9]', '', 'g')); w int[] := ARRAY[4,3,2,7,6,5,4,3,2]; s int; r int; chk int; lv int; d text;
BEGIN
  IF c ~ '^[VEJGP][0-9]{7,8}$' THEN
    d := lpad(substr(c, 2), 8, '0');
    lv := CASE substr(c, 1, 1) WHEN 'V' THEN 1 WHEN 'E' THEN 2 WHEN 'J' THEN 3 WHEN 'G' THEN 4 ELSE 5 END;
    s := lv * w[1];
    FOR i IN 1..8 LOOP s := s + substr(d, i, 1)::int * w[i + 1]; END LOOP;
    r := s % 11;
    chk := CASE WHEN r < 2 THEN 0 ELSE 11 - r END;
    RETURN format_rif(substr(c, 1, 1) || d || chk::text);
  END IF;
  RETURN format_rif(p);
END $$;
