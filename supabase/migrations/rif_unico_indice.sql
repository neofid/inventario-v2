-- Red de seguridad: ni por error pueden quedar dos clientes con el mismo RIF (con o sin puntos y guiones).
CREATE UNIQUE INDEX IF NOT EXISTS clients_user_norm_rif_uq ON public.clients (user_id, public.norm_rif(rif)) WHERE rif IS NOT NULL AND public.norm_rif(rif) <> '';
