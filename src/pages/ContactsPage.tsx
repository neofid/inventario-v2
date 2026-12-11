import { useCallback, useEffect, useMemo, useState } from 'react';
import { Pencil, Plus, Search, Trash2, X } from 'lucide-react';
import { DatabaseSetupNotice } from '../components/DatabaseSetupNotice';
import {
  createClientRecord,
  createSupplierRecord,
  deleteClientRecord,
  deleteSupplierRecord,
  fetchClients,
  fetchSuppliers,
  isMissingTableError,
  updateClientRecord,
  updateSupplierRecord,
} from '../services/inventoryService';
import type { Client, ContactInput, Supplier } from '../types/inventory';

type ContactKind = 'clients' | 'suppliers';
type ContactRow = Client | Supplier;

interface ContactsPageProps {
  kind: ContactKind;
}

const emptyContact: ContactInput = {
  name: '',
  contact_name: '',
  phone: '',
  email: '',
};

export function ContactsPage({ kind }: ContactsPageProps) {
  const isClient = kind === 'clients';
  const title = isClient ? 'Clientes' : 'Proveedores';
  const singular = isClient ? 'cliente' : 'proveedor';

  const [rows, setRows] = useState<ContactRow[]>([]);
  const [loading, setLoading] = useState(true);
  const [missingTables, setMissingTables] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [search, setSearch] = useState('');

  const [formOpen, setFormOpen] = useState(false);
  const [editing, setEditing] = useState<ContactRow | null>(null);
  const [form, setForm] = useState<ContactInput>(emptyContact);
  const [saving, setSaving] = useState(false);

  const loadRows = useCallback(async () => {
    setLoading(true);
    setError(null);
    setMissingTables(false);
    try {
      const data = isClient ? await fetchClients() : await fetchSuppliers();
      setRows(data);
    } catch (err) {
      if (isMissingTableError(err)) {
        setMissingTables(true);
      } else {
        setError(err instanceof Error ? err.message : `Error al cargar ${title.toLowerCase()}.`);
      }
    } finally {
      setLoading(false);
    }
  }, [isClient, title]);

  useEffect(() => {
    void loadRows();
  }, [loadRows]);

  const filtered = useMemo(() => {
    const q = search.trim().toLowerCase();
    if (!q) return rows;
    return rows.filter(
      (r) =>
        r.name.toLowerCase().includes(q) ||
        (r.contact_name?.toLowerCase().includes(q) ?? false) ||
        (r.phone?.toLowerCase().includes(q) ?? false) ||
        (r.email?.toLowerCase().includes(q) ?? false)
    );
  }, [rows, search]);

  function openCreate() {
    setEditing(null);
    setForm(emptyContact);
    setFormOpen(true);
  }

  function openEdit(row: ContactRow) {
    setEditing(row);
    setForm({
      name: row.name,
      contact_name: row.contact_name ?? '',
      phone: row.phone ?? '',
      email: row.email ?? '',
    });
    setFormOpen(true);
  }

  async function handleSave(e: React.FormEvent) {
    e.preventDefault();
    setSaving(true);
    setError(null);
    const payload: ContactInput = {
      name: form.name.trim(),
      contact_name: form.contact_name?.trim() || null,
      phone: form.phone?.trim() || null,
      email: form.email?.trim() || null,
    };

    try {
      if (editing) {
        const updated = isClient
          ? await updateClientRecord(editing.id, payload)
          : await updateSupplierRecord(editing.id, payload);
        setRows((prev) => prev.map((r) => (r.id === updated.id ? updated : r)));
      } else {
        const created = isClient
          ? await createClientRecord(payload)
          : await createSupplierRecord(payload);
        setRows((prev) => [...prev, created].sort((a, b) => a.name.localeCompare(b.name)));
      }
      setFormOpen(false);
    } catch (err) {
      setError(err instanceof Error ? err.message : `No se pudo guardar el ${singular}.`);
    } finally {
      setSaving(false);
    }
  }

  async function handleDelete(row: ContactRow) {
    if (!window.confirm(`¿Eliminar a "${row.name}"?`)) return;
    setError(null);
    try {
      if (isClient) {
        await deleteClientRecord(row.id);
      } else {
        await deleteSupplierRecord(row.id);
      }
      setRows((prev) => prev.filter((r) => r.id !== row.id));
    } catch (err) {
      setError(err instanceof Error ? err.message : `No se pudo eliminar el ${singular}.`);
    }
  }

  return (
    <div className="space-y-5">
      <div className="flex flex-wrap items-center justify-between gap-3">
        <div>
          <h1 className="text-xl font-bold tracking-tight text-slate-900 sm:text-2xl">
            {title}
          </h1>
          <p className="text-sm text-slate-500">
            Directorio de {title.toLowerCase()} registrados.
          </p>
        </div>

        <button
          type="button"
          onClick={openCreate}
          className="inline-flex items-center gap-2 rounded-xl bg-slate-900 px-4 py-2.5 text-xs font-semibold text-white shadow-xs transition hover:bg-slate-800"
        >
          <Plus className="h-4 w-4" />
          Nuevo {singular}
        </button>
      </div>

      {missingTables && <DatabaseSetupNotice onRetry={() => void loadRows()} />}

      {error && (
        <div className="rounded-xl border border-rose-200 bg-rose-50 px-4 py-3 text-sm text-rose-800">
          {error}
        </div>
      )}

      <div className="relative">
        <Search className="pointer-events-none absolute left-3 top-1/2 h-4 w-4 -translate-y-1/2 text-slate-400" />
        <input
          type="text"
          value={search}
          onChange={(e) => setSearch(e.target.value)}
          placeholder={`Buscar ${title.toLowerCase()}...`}
          className="w-full rounded-xl border border-slate-200 bg-white py-2.5 pl-9 pr-3 text-sm outline-none focus:border-slate-400"
        />
      </div>

      <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-3">
        {filtered.length === 0 ? (
          <div className="col-span-full rounded-2xl border border-slate-200 bg-white p-10 text-center text-sm text-slate-400">
            {loading ? 'Cargando...' : `No hay ${title.toLowerCase()} registrados.`}
          </div>
        ) : (
          filtered.map((row) => (
            <div
              key={row.id}
              className="flex flex-col justify-between rounded-2xl border border-slate-200 bg-white p-4 shadow-xs"
            >
              <div>
                <h3 className="text-sm font-semibold text-slate-900">{row.name}</h3>
                {row.contact_name && (
                  <p className="mt-0.5 text-xs text-slate-500">Contacto: {row.contact_name}</p>
                )}
                {row.phone && <p className="mt-1 text-xs text-slate-600">{row.phone}</p>}
                {row.email && <p className="text-xs text-slate-500">{row.email}</p>}
              </div>

              <div className="mt-4 flex justify-end gap-1.5 border-t border-slate-100 pt-3">
                <button
                  type="button"
                  onClick={() => openEdit(row)}
                  className="rounded-lg border border-slate-200 p-1.5 text-slate-600 hover:bg-slate-50"
                >
                  <Pencil className="h-3.5 w-3.5" />
                </button>
                <button
                  type="button"
                  onClick={() => void handleDelete(row)}
                  className="rounded-lg border border-slate-200 p-1.5 text-rose-600 hover:bg-rose-50"
                >
                  <Trash2 className="h-3.5 w-3.5" />
                </button>
              </div>
            </div>
          ))
        )}
      </div>

      {formOpen && (
        <div className="fixed inset-0 z-50 flex items-center justify-center bg-slate-900/40 p-4 backdrop-blur-xs">
          <div className="w-full max-w-md rounded-2xl bg-white p-6 shadow-xl">
            <div className="flex items-center justify-between">
              <h2 className="text-base font-semibold text-slate-900">
                {editing ? `Editar ${singular}` : `Nuevo ${singular}`}
              </h2>
              <button
                type="button"
                onClick={() => setFormOpen(false)}
                className="rounded-lg p-1 text-slate-400 hover:bg-slate-100"
              >
                <X className="h-4 w-4" />
              </button>
            </div>

            <form onSubmit={(e) => void handleSave(e)} className="mt-4 space-y-3">
              <div>
                <label className="text-xs font-medium text-slate-600">Nombre / Razón social *</label>
                <input
                  required
                  value={form.name}
                  onChange={(e) => setForm({ ...form, name: e.target.value })}
                  className="mt-1 w-full rounded-xl border border-slate-200 px-3 py-2 text-sm outline-none focus:border-slate-400"
                />
              </div>
              <div>
                <label className="text-xs font-medium text-slate-600">Persona de contacto</label>
                <input
                  value={form.contact_name ?? ''}
                  onChange={(e) => setForm({ ...form, contact_name: e.target.value })}
                  className="mt-1 w-full rounded-xl border border-slate-200 px-3 py-2 text-sm outline-none focus:border-slate-400"
                />
              </div>
              <div className="grid grid-cols-2 gap-3">
                <div>
                  <label className="text-xs font-medium text-slate-600">Teléfono</label>
                  <input
                    value={form.phone ?? ''}
                    onChange={(e) => setForm({ ...form, phone: e.target.value })}
                    className="mt-1 w-full rounded-xl border border-slate-200 px-3 py-2 text-sm outline-none focus:border-slate-400"
                  />
                </div>
                <div>
                  <label className="text-xs font-medium text-slate-600">Correo</label>
                  <input
                    type="email"
                    value={form.email ?? ''}
                    onChange={(e) => setForm({ ...form, email: e.target.value })}
                    className="mt-1 w-full rounded-xl border border-slate-200 px-3 py-2 text-sm outline-none focus:border-slate-400"
                  />
                </div>
              </div>

              <div className="flex justify-end gap-2 pt-3">
                <button
                  type="button"
                  onClick={() => setFormOpen(false)}
                  className="rounded-xl border border-slate-200 px-4 py-2 text-xs font-medium text-slate-600 hover:bg-slate-50"
                >
                  Cancelar
                </button>
                <button
                  type="submit"
                  disabled={saving}
                  className="rounded-xl bg-slate-900 px-4 py-2 text-xs font-semibold text-white hover:bg-slate-800 disabled:opacity-50"
                >
                  {saving ? 'Guardando...' : 'Guardar'}
                </button>
              </div>
            </form>
          </div>
        </div>
      )}
    </div>
  );
}
