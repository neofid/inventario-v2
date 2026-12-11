-- Tabla para asociar números de WhatsApp con cuentas de empresa
create table if not exists public.bot_phone_mapping (
  whatsapp_phone text primary key,   -- número normalizado ej: 584147064211
  user_id        uuid not null references auth.users(id) on delete cascade,
  company_name   text,               -- nombre descriptivo (solo para referencia)
  active         boolean not null default true,
  created_at     timestamptz not null default now()
);

-- Solo el service role puede leer/escribir
alter table public.bot_phone_mapping enable row level security;

create policy "service role full access"
  on public.bot_phone_mapping
  using (true)
  with check (true);
