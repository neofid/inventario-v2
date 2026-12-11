import { useCallback, useEffect, useMemo, useState } from 'react';
import { ArrowDownLeft, ArrowUpRight, Search, SlidersHorizontal } from 'lucide-react';
import { DatabaseSetupNotice } from '../components/DatabaseSetupNotice';
import { fetchMovements, isMissingTableError } from '../services/inventoryService';
import type { MovementType, StockMovement } from '../types/inventory';

export function MovementsPage() {
  const [movements, setMovements] = useState<StockMovement[]>([]);
  const [loading, setLoading] = useState(true);
  const [missingTables, setMissingTables] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [search, setSearch] = useState('');
  const [typeFilter, setTypeFilter] = useState<'ALL' | MovementType>('ALL');

  const loadMovements = useCallback(async () => {
    setLoading(true);
    setError(null);
    setMissingTables(false);
    try {
      const data = await fetchMovements(150);
      setMovements(data);
    } catch (err) {
      if (isMissingTableError(err)) {
        setMissingTables(true);
      } else {
        setError(err instanceof Error ? err.message : 'Error al cargar movimientos.');
      }
    } finally {
      setLoading(false);
    }
  }, []);

  useEffect(() => {
    void loadMovements();
  }, [loadMovements]);

  const filtered = useMemo(() => {
    const q = search.trim().toLowerCase();
    return movements.filter((m) => {
      const matchesType = typeFilter === 'ALL' || m.type === typeFilter;
      const name = m.product?.name?.toLowerCase() ?? '';
      const sku = m.product?.sku?.toLowerCase() ?? '';
      const notes = m.notes?.toLowerCase() ?? '';
      const matchesSearch = !q || name.includes(q) || sku.includes(q) || notes.includes(q);
      return matchesType && matchesSearch;
    });
  }, [movements, search, typeFilter]);

  return (
    <div className="space-y-5">
      <div>
        <h1 className="text-xl font-bold tracking-tight text-slate-900 sm:text-2xl">
          Movimientos
        </h1>
        <p className="text-sm text-slate-500">
          Historial de entradas, salidas y ajustes de stock.
        </p>
      </div>

      {missingTables && <DatabaseSetupNotice onRetry={() => void loadMovements()} />}

      {error && (
        <div className="rounded-xl border border-rose-200 bg-rose-50 px-4 py-3 text-sm text-rose-800">
          {error}
        </div>
      )}

      <div className="flex flex-col gap-3 sm:flex-row">
        <div className="relative flex-1">
          <Search className="pointer-events-none absolute left-3 top-1/2 h-4 w-4 -translate-y-1/2 text-slate-400" />
          <input
            type="text"
            value={search}
            onChange={(e) => setSearch(e.target.value)}
            placeholder="Buscar por producto, SKU o nota..."
            className="w-full rounded-xl border border-slate-200 bg-white py-2.5 pl-9 pr-3 text-sm outline-none focus:border-slate-400"
          />
        </div>
        <select
          value={typeFilter}
          onChange={(e) => setTypeFilter(e.target.value as 'ALL' | MovementType)}
          className="rounded-xl border border-slate-200 bg-white px-3 py-2.5 text-sm text-slate-700 outline-none focus:border-slate-400"
        >
          <option value="ALL">Todos los tipos</option>
          <option value="Entrada">Entradas</option>
          <option value="Salida">Salidas</option>
          <option value="Ajuste">Ajustes</option>
        </select>
      </div>

      <div className="overflow-hidden rounded-2xl border border-slate-200 bg-white shadow-xs">
        {filtered.length === 0 ? (
          <div className="p-10 text-center text-sm text-slate-400">
            {loading ? 'Cargando movimientos...' : 'No hay movimientos registrados.'}
          </div>
        ) : (
          <ul className="divide-y divide-slate-100">
            {filtered.map((mov) => {
              const isPositive = mov.quantity_change >= 0;
              return (
                <li
                  key={mov.id}
                  className="flex items-center justify-between gap-3 px-4 py-3.5 hover:bg-slate-50/60"
                >
                  <div className="flex items-center gap-3 min-w-0">
                    <span
                      className={`flex h-8 w-8 shrink-0 items-center justify-center rounded-xl ${
                        mov.type === 'Entrada'
                          ? 'bg-emerald-50 text-emerald-600'
                          : mov.type === 'Salida'
                          ? 'bg-rose-50 text-rose-600'
                          : 'bg-sky-50 text-sky-600'
                      }`}
                    >
                      {mov.type === 'Entrada' ? (
                        <ArrowDownLeft className="h-4 w-4" />
                      ) : mov.type === 'Salida' ? (
                        <ArrowUpRight className="h-4 w-4" />
                      ) : (
                        <SlidersHorizontal className="h-4 w-4" />
                      )}
                    </span>

                    <div className="min-w-0">
                      <p className="truncate text-sm font-medium text-slate-900">
                        {mov.product?.name ?? `Producto #${mov.product_id}`}
                        {mov.product?.sku ? (
                          <span className="ml-2 font-mono text-xs text-slate-400">
                            {mov.product.sku}
                          </span>
                        ) : null}
                      </p>
                      <p className="truncate text-xs text-slate-500">
                        {mov.type} · {new Date(mov.timestamp).toLocaleString()}
                        {mov.notes ? ` · ${mov.notes}` : ''}
                      </p>
                    </div>
                  </div>

                  <span
                    className={`shrink-0 text-sm font-bold ${
                      isPositive ? 'text-emerald-600' : 'text-rose-600'
                    }`}
                  >
                    {isPositive ? `+${mov.quantity_change}` : mov.quantity_change}
                  </span>
                </li>
              );
            })}
          </ul>
        )}
      </div>
    </div>
  );
}
