-- Columna faltante que causaba fallo silencioso en _saveToSupabase (upsert fallaba con "column not found")
ALTER TABLE public.user_settings
  ADD COLUMN IF NOT EXISTS catalog_oos_mode text NOT NULL DEFAULT 'badge';
