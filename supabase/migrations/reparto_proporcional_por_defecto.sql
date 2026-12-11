-- Las importaciones nuevas reparten los gastos proporcional al valor (las existentes conservan su reparto).
ALTER TABLE imports ALTER COLUMN reparto SET DEFAULT 'proporcional';
