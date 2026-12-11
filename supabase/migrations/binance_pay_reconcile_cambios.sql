-- El dinero que entra a Binance Pay por un Cambio (no por un cobro de cliente) también llega solo por el
-- sync automático de Binance Pay, y como no es un cobro, nunca se concilia: queda repetido para siempre
-- como "Sin asignar" (una vez por el registro manual del Cambio, ya confirmado, y otra por el que llegó
-- solo). Esta función concilia esos duplicados: por cada registro sin asignar que llegó solo, busca un
-- Cambio ya registrado en la misma cuenta con el mismo monto y una fecha cercana, y si lo encuentra,
-- borra el duplicado que llegó solo (el del Cambio, ya confirmado y con el concepto correcto, se queda).
CREATE OR REPLACE FUNCTION public.binance_pay_reconcile_cambios(p_user uuid DEFAULT NULL::uuid) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE n integer;
BEGIN
  WITH unassigned AS (
    SELECT bm.id AS bm_id, bm.user_id, bm.amount, bm.movement_date, i.id AS inbox_id,
           row_number() OVER (PARTITION BY bm.user_id, round(bm.amount, 2) ORDER BY bm.id) AS rn
      FROM bank_movements bm
      JOIN binance_pay_inbox i ON i.bank_movement_id = bm.id
     WHERE bm.account = 'binance_pay' AND bm.status = 'recibido' AND bm.pago_id IS NULL AND bm.cambio_id IS NULL
       AND (p_user IS NULL OR bm.user_id = p_user)
  ),
  cambios_legs AS (
    SELECT c.id AS cambio_bm_id, c.user_id, c.amount, c.movement_date,
           row_number() OVER (PARTITION BY c.user_id, round(c.amount, 2) ORDER BY c.id) AS rn
      FROM bank_movements c
     WHERE c.account = 'binance_pay' AND c.cambio_id IS NOT NULL AND c.type = 'ingreso'
       AND (p_user IS NULL OR c.user_id = p_user)
  ),
  matched AS (
    SELECT u.bm_id, u.inbox_id
      FROM unassigned u
      JOIN cambios_legs c ON c.user_id = u.user_id AND round(c.amount, 2) = round(u.amount, 2) AND c.rn = u.rn
     -- el Cambio suele registrarse varios días después de que el dinero realmente entró a Binance
     WHERE abs(c.movement_date - u.movement_date) <= 15
  ),
  del AS (DELETE FROM bank_movements WHERE id IN (SELECT bm_id FROM matched) RETURNING id)
  UPDATE binance_pay_inbox SET status = 'conciliado' WHERE id IN (SELECT inbox_id FROM matched);
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
END $$;

-- sin GRANT a "authenticated": igual que binance_pay_reconcile, solo la llama el sync (con la clave de
-- servicio) o se ejecuta directo aquí en el Editor SQL; no debe quedar al alcance de la app.

-- limpia de una vez los duplicados que ya se acumularon antes de este arreglo
SELECT public.binance_pay_reconcile_cambios(NULL);
