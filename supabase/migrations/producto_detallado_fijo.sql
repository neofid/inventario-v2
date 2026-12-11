-- Detallado fijado por inventario (puede ser mayor que una caja): la pantalla lo muestra tal cual mientras cuadre con cajas completas
ALTER TABLE products ADD COLUMN IF NOT EXISTS loose_units integer;
