import { useCallback, useEffect, useState } from 'react';
import { Link } from 'react-router-dom';
import {
  AlertTriangle,
  ArrowDownLeft,
  ArrowRight,
  ArrowUpRight,
  DollarSign,
  Package,
  RefreshCw,
  SlidersHorizontal,
} from 'lucide-react';
import { DatabaseSetupNotice } from '../components/DatabaseSetupNotice';
import {
  fetchMovements,
  fetchProducts,
  isMissingTableError,
} from '../services/inventoryService';
import type { Product, StockMovement } from '../types/inventory';

function formatCurrency(value: number): string {
  return new Intl.NumberFormat('en-US', {
    style: 'currency',
    currency: 'USD',
    minimumFractionDigits: 2,
  }).format(value);
}

export function DashboardPage() {
  const [products, setProducts] = useState<Product[]>([]);
  const [movements, setMovements] = useState<StockMovement[]>([]);
  const [loading, setLoading] = useState(true);
  const [missingTables, setMissingTables] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const loadData = useCallback(async () => {
    setLoading(true);
    setError(null);
    setMissingTables(false);
    try {
      const [prods, movs] = await Promise.all([fetchProducts(), fetchMovements(8)]);
      setProducts(prods);
      setMovements(movs);
    } catch (err) {
      if (isMissingTableError(err)) {
        setMissingTables(true);
      } else {
        setError(err instanceof Error ? err.message : 'Error al cargar el resumen.');
      }
    } finally {
      setLoading(false);
    }
  }, []);

  useEffect(() => {
    void loadData();
  }, [loadData]);

  const totalUnits = products.reduce((sum, p) => sum + p.quantity, 0);
  const totalValue = products.reduce((sum, p) => sum + p.quantity * p.price, 0);
  const lowStockProducts = products.filter((p) => p.quantity <= p.min_stock);

  return (
    <div className="space-y-6">
      <div className="flex flex-wrap items-center justify-between gap-3">
        <div>
          <h1 className="text-xl font-bold tracking-tight text-slate-900 sm:text-2xl">
            Resumen general
          </h1>
          <p className="text-sm text-slate-500">
            Estado actual del inventario y actividad reciente.
          </p>
        </div>

        <button
          type="button"
          onClick={() => void loadData()}
          disabled={loading}
          className="inline-flex items-center gap-2 rounded-xl border border-slate-200 bg-white px-3.5 py-2 text-xs font-medium text-slate-700 shadow-xs transition hover:bg-slate-50 disabled:opacity-50"
        >
          <RefreshCw className={`h-3.5 w-3.5 ${loading ? 'animate-spin' : ''}`} />
          Actualizar
        </button>
      </div>

      {missingTables && <DatabaseSetupNotice onRetry={() => void loadData()} />}

      {error && (
        <div className="rounded-xl border border-rose-200 bg-rose-50 px-4 py-3 text-sm text-rose-800">
          {error}
        </div>
      )}

      {/* KPI cards */}
      <div className="grid gap-4 sm:grid-cols-2 lg:grid-cols-4">
        <div className="rounded-2xl border border-slate-200 bg-white p-5 shadow-xs">
          <div className="flex items-center justify-between">
            <span className="text-xs font-medium text-slate-500">Productos</span>
            <Package className="h-4 w-4 text-slate-400" />
          </div>
          <p className="mt-2 text-2xl font-bold text-slate-900">
            {loading ? '—' : products.length}
          </p>
          <p className="mt-1 text-xs text-slate-500">{totalUnits} unidades en total</p>
        </div>

        <div className="rounded-2xl border border-slate-200 bg-white p-5 shadow-xs">
          <div className="flex items-center justify-between">
            <span className="text-xs font-medium text-slate-500">Valor en inventario</span>
            <DollarSign className="h-4 w-4 text-emerald-500" />
          </div>
          <p className="mt-2 text-2xl font-bold text-slate-900">
            {loading ? '—' : formatCurrency(totalValue)}
          </p>
          <p className="mt-1 text-xs text-slate-500">Calculado a precio de venta</p>
        </div>

        <div className="rounded-2xl border border-slate-200 bg-white p-5 shadow-xs">
          <div className="flex items-center justify-between">
            <span className="text-xs font-medium text-slate-500">Stock bajo</span>
            <AlertTriangle
              className={`h-4 w-4 ${
                lowStockProducts.length > 0 ? 'text-amber-500' : 'text-slate-400'
              }`}
            />
          </div>
          <p className="mt-2 text-2xl font-bold text-slate-900">
            {loading ? '—' : lowStockProducts.length}
          </p>
          <p className="mt-1 text-xs text-slate-500">En mínimo o agotados</p>
        </div>

        <div className="rounded-2xl border border-slate-200 bg-white p-5 shadow-xs">
          <div className="flex items-center justify-between">
            <span className="text-xs font-medium text-slate-500">Movimientos</span>
            <SlidersHorizontal className="h-4 w-4 text-sky-500" />
          </div>
          <p className="mt-2 text-2xl font-bold text-slate-900">
            {loading ? '—' : movements.length}
          </p>
          <p className="mt-1 text-xs text-slate-500">Últimos registrados</p>
        </div>
      </div>

      {/* Low stock + recent movements */}
      <div className="grid gap-6 lg:grid-cols-2">
        <section className="rounded-2xl border border-slate-200 bg-white p-5 shadow-xs">
          <div className="flex items-center justify-between">
            <h2 className="text-sm font-semibold text-slate-900">Alertas de stock bajo</h2>
            <Link
              to="/productos"
              className="inline-flex items-center gap-1 text-xs font-medium text-sky-600 hover:text-sky-700"
            >
              Ver productos
              <ArrowRight className="h-3.5 w-3.5" />
            </Link>
          </div>

          {lowStockProducts.length === 0 ? (
            <p className="mt-6 text-center text-sm text-slate-400">
              {loading ? 'Cargando...' : 'No hay productos con stock bajo.'}
            </p>
          ) : (
            <ul className="mt-4 divide-y divide-slate-100">
              {lowStockProducts.slice(0, 6).map((item) => (
                <li key={item.id} className="flex items-center justify-between py-2.5">
                  <div className="min-w-0">
                    <p className="truncate text-sm font-medium text-slate-800">{item.name}</p>
                    <p className="text-xs text-slate-500">SKU: {item.sku}</p>
                  </div>
                  <span
                    className={`rounded-full px-2.5 py-0.5 text-xs font-semibold ${
                      item.quantity === 0
                        ? 'bg-rose-50 text-rose-700'
                        : 'bg-amber-50 text-amber-700'
                    }`}
                  >
                    {item.quantity} / min {item.min_stock}
                  </span>
                </li>
              ))}
            </ul>
          )}
        </section>

        <section className="rounded-2xl border border-slate-200 bg-white p-5 shadow-xs">
          <div className="flex items-center justify-between">
            <h2 className="text-sm font-semibold text-slate-900">Últimos movimientos</h2>
            <Link
              to="/movimientos"
              className="inline-flex items-center gap-1 text-xs font-medium text-sky-600 hover:text-sky-700"
            >
              Ver historial
              <ArrowRight className="h-3.5 w-3.5" />
            </Link>
          </div>

          {movements.length === 0 ? (
            <p className="mt-6 text-center text-sm text-slate-400">
              {loading ? 'Cargando...' : 'Aún no hay movimientos registrados.'}
            </p>
          ) : (
            <ul className="mt-4 divide-y divide-slate-100">
              {movements.map((mov) => {
                const isPositive = mov.quantity_change >= 0;
                return (
                  <li key={mov.id} className="flex items-center justify-between py-2.5">
                    <div className="flex items-center gap-2.5 min-w-0">
                      <span
                        className={`flex h-7 w-7 shrink-0 items-center justify-center rounded-lg ${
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
                          <SlidersHorizontal className="h-3.5 w-3.5" />
                        )}
                      </span>
                      <div className="min-w-0">
                        <p className="truncate text-sm font-medium text-slate-800">
                          {mov.product?.name ?? `Producto #${mov.product_id}`}
                        </p>
                        <p className="truncate text-xs text-slate-500">
                          {mov.type}
                          {mov.notes ? ` · ${mov.notes}` : ''}
                        </p>
                      </div>
                    </div>
                    <span
                      className={`text-sm font-semibold ${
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
        </section>
      </div>
    </div>
  );
}
