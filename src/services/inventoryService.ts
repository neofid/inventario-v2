import { supabase } from '../lib/supabase';
import type {
  Category,
  Client,
  ContactInput,
  MovementType,
  Product,
  ProductInput,
  StockMovement,
  Supplier,
} from '../types/inventory';

function requireClient() {
  if (!supabase) {
    throw new Error('Supabase is not configured. Check your environment variables.');
  }
  return supabase;
}

export const INITIAL_SCHEMA_SQL = `-- Run this in Supabase Dashboard -> SQL Editor -> New Query
CREATE TABLE IF NOT EXISTS categories (
  id BIGSERIAL PRIMARY KEY,
  name TEXT NOT NULL UNIQUE,
  created_at TIMESTAMPTZ DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS suppliers (
  id BIGSERIAL PRIMARY KEY,
  name TEXT NOT NULL,
  contact_name TEXT,
  phone TEXT,
  email TEXT,
  created_at TIMESTAMPTZ DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS clients (
  id BIGSERIAL PRIMARY KEY,
  name TEXT NOT NULL,
  contact_name TEXT,
  phone TEXT,
  email TEXT,
  created_at TIMESTAMPTZ DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS products (
  id BIGSERIAL PRIMARY KEY,
  name TEXT NOT NULL,
  sku TEXT NOT NULL UNIQUE,
  price DOUBLE PRECISION NOT NULL DEFAULT 0 CHECK(price >= 0),
  quantity INTEGER NOT NULL DEFAULT 0 CHECK(quantity >= 0),
  min_stock INTEGER NOT NULL DEFAULT 0 CHECK(min_stock >= 0),
  category TEXT NOT NULL DEFAULT '',
  image_url TEXT,
  average_cost DOUBLE PRECISION NOT NULL DEFAULT 0 CHECK(average_cost >= 0),
  created_at TIMESTAMPTZ DEFAULT NOW(),
  updated_at TIMESTAMPTZ DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS stock_movements (
  id BIGSERIAL PRIMARY KEY,
  product_id BIGINT NOT NULL REFERENCES products(id) ON DELETE RESTRICT,
  quantity_change INTEGER NOT NULL,
  type TEXT NOT NULL CHECK(type IN ('Entrada', 'Salida', 'Ajuste')),
  notes TEXT,
  timestamp TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  supplier_id BIGINT REFERENCES suppliers(id) ON DELETE SET NULL,
  client_id BIGINT REFERENCES clients(id) ON DELETE SET NULL,
  unit_price DOUBLE PRECISION,
  cost_at_sale DOUBLE PRECISION,
  created_at TIMESTAMPTZ DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_movements_product ON stock_movements(product_id);
CREATE INDEX IF NOT EXISTS idx_movements_timestamp ON stock_movements(timestamp DESC);
CREATE INDEX IF NOT EXISTS idx_products_sku ON products(sku);
CREATE INDEX IF NOT EXISTS idx_products_category ON products(category);

ALTER TABLE categories ENABLE ROW LEVEL SECURITY;
ALTER TABLE suppliers ENABLE ROW LEVEL SECURITY;
ALTER TABLE clients ENABLE ROW LEVEL SECURITY;
ALTER TABLE products ENABLE ROW LEVEL SECURITY;
ALTER TABLE stock_movements ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Allow all on categories" ON categories FOR ALL USING (true) WITH CHECK (true);
CREATE POLICY "Allow all on suppliers" ON suppliers FOR ALL USING (true) WITH CHECK (true);
CREATE POLICY "Allow all on clients" ON clients FOR ALL USING (true) WITH CHECK (true);
CREATE POLICY "Allow all on products" ON products FOR ALL USING (true) WITH CHECK (true);
CREATE POLICY "Allow all on stock_movements" ON stock_movements FOR ALL USING (true) WITH CHECK (true);`;

export function isMissingTableError(error: unknown): boolean {
  if (!error || typeof error !== 'object') return false;
  const msg = 'message' in error ? String(error.message) : '';
  const code = 'code' in error ? String(error.code) : '';
  return code === '42P01' || code === 'PGRST205' || msg.includes('Could not find the table');
}

export async function fetchProducts(): Promise<Product[]> {
  const client = requireClient();
  const { data, error } = await client
    .from('products')
    .select('*')
    .order('name', { ascending: true });
  if (error) throw error;
  return (data ?? []) as Product[];
}

export async function createProduct(input: ProductInput): Promise<Product> {
  const client = requireClient();
  const { data, error } = await client
    .from('products')
    .insert({
      ...input,
      updated_at: new Date().toISOString(),
    })
    .select()
    .single();
  if (error) throw error;

  if (input.quantity > 0) {
    await client.from('stock_movements').insert({
      product_id: data.id,
      quantity_change: input.quantity,
      type: 'Entrada',
      notes: 'Initial stock',
    });
  }

  return data as Product;
}

export async function updateProduct(id: number, input: Partial<ProductInput>): Promise<Product> {
  const client = requireClient();
  const { data, error } = await client
    .from('products')
    .update({
      ...input,
      updated_at: new Date().toISOString(),
    })
    .eq('id', id)
    .select()
    .single();
  if (error) throw error;
  return data as Product;
}

export async function deleteProduct(id: number): Promise<void> {
  const client = requireClient();
  const { error } = await client.from('products').delete().eq('id', id);
  if (error) throw error;
}

export async function adjustProductStock(params: {
  product: Product;
  type: MovementType;
  amount: number;
  notes?: string;
}): Promise<Product> {
  const client = requireClient();
  const { product, type, amount, notes } = params;

  let nextQuantity = product.quantity;
  let quantityChange = amount;

  if (type === 'Entrada') {
    nextQuantity = product.quantity + Math.abs(amount);
    quantityChange = Math.abs(amount);
  } else if (type === 'Salida') {
    const absAmount = Math.abs(amount);
    if (absAmount > product.quantity) {
      throw new Error('Stock insuficiente para registrar esta salida.');
    }
    nextQuantity = product.quantity - absAmount;
    quantityChange = -absAmount;
  } else {
    if (amount < 0) {
      throw new Error('El stock ajustado no puede ser negativo.');
    }
    nextQuantity = amount;
    quantityChange = amount - product.quantity;
  }

  const { data: updated, error: updateError } = await client
    .from('products')
    .update({
      quantity: nextQuantity,
      updated_at: new Date().toISOString(),
    })
    .eq('id', product.id)
    .select()
    .single();
  if (updateError) throw updateError;

  const { error: movError } = await client.from('stock_movements').insert({
    product_id: product.id,
    quantity_change: quantityChange,
    type,
    notes: notes?.trim() || null,
    unit_price: product.price,
    cost_at_sale: product.average_cost,
  });
  if (movError) throw movError;

  return updated as Product;
}

export async function fetchCategories(): Promise<Category[]> {
  const client = requireClient();
  const { data, error } = await client
    .from('categories')
    .select('*')
    .order('name', { ascending: true });
  if (error) throw error;
  return (data ?? []) as Category[];
}

export async function fetchMovements(limit = 100): Promise<StockMovement[]> {
  const client = requireClient();
  const { data, error } = await client
    .from('stock_movements')
    .select('*, product:products(name, sku)')
    .order('timestamp', { ascending: false })
    .limit(limit);
  if (error) throw error;
  return (data ?? []) as StockMovement[];
}

async function fetchContacts<T>(table: 'clients' | 'suppliers'): Promise<T[]> {
  const client = requireClient();
  const { data, error } = await client
    .from(table)
    .select('*')
    .order('name', { ascending: true });
  if (error) throw error;
  return (data ?? []) as T[];
}

async function createContact<T>(table: 'clients' | 'suppliers', input: ContactInput): Promise<T> {
  const client = requireClient();
  const { data, error } = await client.from(table).insert(input).select().single();
  if (error) throw error;
  return data as T;
}

async function updateContact<T>(
  table: 'clients' | 'suppliers',
  id: number,
  input: ContactInput
): Promise<T> {
  const client = requireClient();
  const { data, error } = await client
    .from(table)
    .update(input)
    .eq('id', id)
    .select()
    .single();
  if (error) throw error;
  return data as T;
}

async function deleteContact(table: 'clients' | 'suppliers', id: number): Promise<void> {
  const client = requireClient();
  const { error } = await client.from(table).delete().eq('id', id);
  if (error) throw error;
}

export const fetchClients = () => fetchContacts<Client>('clients');
export const createClientRecord = (input: ContactInput) => createContact<Client>('clients', input);
export const updateClientRecord = (id: number, input: ContactInput) =>
  updateContact<Client>('clients', id, input);
export const deleteClientRecord = (id: number) => deleteContact('clients', id);

export const fetchSuppliers = () => fetchContacts<Supplier>('suppliers');
export const createSupplierRecord = (input: ContactInput) =>
  createContact<Supplier>('suppliers', input);
export const updateSupplierRecord = (id: number, input: ContactInput) =>
  updateContact<Supplier>('suppliers', id, input);
export const deleteSupplierRecord = (id: number) => deleteContact('suppliers', id);
