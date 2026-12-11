# Inventario v2

Independent web & PWA application built with **React + TypeScript + Vite + Tailwind CSS**, backed by **Supabase** and deployed on **Vercel**.

## Local Development

1. Install dependencies:
   ```bash
   npm install
   ```
2. Configure environment variables in `.env.local` (see `.env.example`):
   ```env
   VITE_APP_NAME=Inventario v2
   VITE_SUPABASE_URL=https://your-project.supabase.co
   VITE_SUPABASE_ANON_KEY=your-anon-key
   ```
3. Start the dev server:
   ```bash
   npm run dev
   ```
4. Build for production:
   ```bash
   npm run build
   ```

## Folder Structure

- `src/` — New React application
- `supabase/` — Database schema, migrations, and Edge Functions reference
- `_legacy_flutter/` — Archived Flutter project for business-logic reference during migration
