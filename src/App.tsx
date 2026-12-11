import { Package, CheckCircle2, AlertTriangle, Smartphone, Monitor } from 'lucide-react';
import { isSupabaseConfigured } from './lib/supabase';

const appName = import.meta.env.VITE_APP_NAME || 'Inventario v2';

export default function App() {
  return (
    <div className="min-h-dvh bg-slate-50 text-slate-900 flex flex-col">
      <header className="border-b border-slate-200 bg-white">
        <div className="mx-auto flex max-w-5xl items-center justify-between px-4 py-3 sm:px-6">
          <div className="flex items-center gap-2.5">
            <div className="flex h-9 w-9 items-center justify-center rounded-lg bg-slate-900 text-sky-400">
              <Package className="h-5 w-5" />
            </div>
            <div>
              <h1 className="text-base font-semibold leading-tight">{appName}</h1>
              <p className="text-xs text-slate-500">React + Vite + Tailwind PWA</p>
            </div>
          </div>

          <span
            className={`inline-flex items-center gap-1.5 rounded-full px-2.5 py-1 text-xs font-medium ${
              isSupabaseConfigured
                ? 'bg-emerald-50 text-emerald-700 ring-1 ring-emerald-200'
                : 'bg-amber-50 text-amber-700 ring-1 ring-amber-200'
            }`}
          >
            {isSupabaseConfigured ? (
              <>
                <CheckCircle2 className="h-3.5 w-3.5" />
                Supabase conectado
              </>
            ) : (
              <>
                <AlertTriangle className="h-3.5 w-3.5" />
                Supabase pendiente
              </>
            )}
          </span>
        </div>
      </header>

      <main className="mx-auto flex w-full max-w-5xl flex-1 flex-col gap-6 px-4 py-8 sm:px-6">
        <section className="rounded-2xl border border-slate-200 bg-white p-6 shadow-xs">
          <h2 className="text-lg font-semibold text-slate-900">
            Base independiente lista
          </h2>
          <p className="mt-1 text-sm text-slate-600">
            Este proyecto está completamente desligado de producción. Funciona como
            aplicación web progresiva (PWA) instalable en móviles y escritorio.
          </p>

          <div className="mt-5 grid gap-4 sm:grid-cols-2">
            <div className="rounded-xl border border-slate-200 bg-slate-50 p-4">
              <div className="flex items-center gap-2 text-sm font-medium text-slate-800">
                <Monitor className="h-4 w-4 text-slate-600" />
                Web &amp; Escritorio
              </div>
              <p className="mt-1 text-xs text-slate-600">
                Carga instantánea en navegador y opción de instalar como app de escritorio
                desde Chrome o Edge.
              </p>
            </div>

            <div className="rounded-xl border border-slate-200 bg-slate-50 p-4">
              <div className="flex items-center gap-2 text-sm font-medium text-slate-800">
                <Smartphone className="h-4 w-4 text-slate-600" />
                Móvil (Android / iOS)
              </div>
              <p className="mt-1 text-xs text-slate-600">
                Instalable desde el navegador en pantalla de inicio, sin tiendas ni
                compilación nativa pesada.
              </p>
            </div>
          </div>
        </section>

        {!isSupabaseConfigured && (
          <section className="rounded-2xl border border-amber-200 bg-amber-50 p-5 text-sm text-amber-900">
            <p className="font-semibold">Siguiente paso: conectar tu nuevo Supabase</p>
            <p className="mt-1 text-amber-800">
              Agrega <code className="rounded bg-amber-100 px-1.5 py-0.5 font-mono text-xs">VITE_SUPABASE_URL</code> y{' '}
              <code className="rounded bg-amber-100 px-1.5 py-0.5 font-mono text-xs">VITE_SUPABASE_ANON_KEY</code> en tu archivo{' '}
              <code className="rounded bg-amber-100 px-1.5 py-0.5 font-mono text-xs">.env.local</code> y reinicia el servidor de desarrollo.
            </p>
          </section>
        )}
      </main>
    </div>
  );
}
