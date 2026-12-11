-- De qué cuenta de Bancos se va a pagar cada gasto (solo se anota; no mueve saldos). -1 = Caja chica (efectivo).
ALTER TABLE import_expenses ADD COLUMN IF NOT EXISTS pay_account_id integer;

-- save_import ahora guarda pay_account_id de cada gasto (ver la función en la base)
