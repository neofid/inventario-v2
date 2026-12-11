import { useState } from 'react';
import { Check, Copy, Database } from 'lucide-react';
import { INITIAL_SCHEMA_SQL } from '../services/inventoryService';

interface DatabaseSetupNoticeProps {
  onRetry: () => void;
}

export function DatabaseSetupNotice({ onRetry }: DatabaseSetupNoticeProps) {
  const [copied, setCopied] = useState(false);

  async function handleCopy() {
    await navigator.clipboard.writeText(INITIAL_SCHEMA_SQL);
    setCopied(true);
    setTimeout(() => setCopied(false), 2500);
  }

  return (
    <div className="rounded-2xl border border-amber-200 bg-amber-50 p-5 text-amber-950 shadow-xs">
      <div className="flex items-start gap-3">
        <div className="mt-0.5 flex h-9 w-9 shrink-0 items-center justify-center rounded-xl bg-amber-100 text-amber-700">
          <Database className="h-5 w-5" />
        </div>
        <div className="flex-1">
          <h3 className="text-base font-semibold">
            Falta inicializar las tablas en tu nuevo Supabase
          </h3>
          <p className="mt-1 text-sm text-amber-800">
            Tu proyecto Supabase está conectado, pero aún no tiene las tablas{' '}
            <code className="rounded bg-amber-100 px-1 py-0.5 text-xs">products</code>,{' '}
            <code className="rounded bg-amber-100 px-1 py-0.5 text-xs">stock_movements</code>,{' '}
            <code className="rounded bg-amber-100 px-1 py-0.5 text-xs">clients</code> y{' '}
            <code className="rounded bg-amber-100 px-1 py-0.5 text-xs">suppliers</code>.
          </p>
          <ol className="mt-3 list-inside list-decimal space-y-1 text-xs text-amber-900">
            <li>Copia el SQL con el botón de abajo.</li>
            <li>Abre tu Supabase → <strong>SQL Editor → New Query</strong>, pégalo y presiona <strong>Run</strong>.</li>
            <li>Vuelve aquí y haz clic en <strong>Reintentar conexión</strong>.</li>
          </ol>

          <div className="mt-4 flex flex-wrap gap-2">
            <button
              type="button"
              onClick={handleCopy}
              className="inline-flex items-center gap-1.5 rounded-lg bg-amber-700 px-3.5 py-2 text-xs font-medium text-white transition hover:bg-amber-800"
            >
              {copied ? <Check className="h-4 w-4" /> : <Copy className="h-4 w-4" />}
              {copied ? 'SQL copiado' : 'Copiar SQL inicial'}
            </button>
            <button
              type="button"
              onClick={onRetry}
              className="inline-flex items-center rounded-lg border border-amber-300 bg-white px-3.5 py-2 text-xs font-medium text-amber-900 transition hover:bg-amber-100"
            >
              Reintentar conexión
            </button>
          </div>
        </div>
      </div>
    </div>
  );
}
