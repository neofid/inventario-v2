export type MovementType = 'Entrada' | 'Salida' | 'Ajuste';

export interface Category {
  id: number;
  name: string;
  created_at: string;
}

export interface Product {
  id: number;
  name: string;
  sku: string;
  price: number;
  quantity: number;
  min_stock: number;
  category: string;
  image_url: string | null;
  average_cost: number;
  created_at: string;
  updated_at: string;
}

export interface ProductInput {
  name: string;
  sku: string;
  price: number;
  quantity: number;
  min_stock: number;
  category: string;
  average_cost: number;
  image_url?: string | null;
}

export interface Client {
  id: number;
  name: string;
  contact_name: string | null;
  phone: string | null;
  email: string | null;
  created_at: string;
}

export interface Supplier {
  id: number;
  name: string;
  contact_name: string | null;
  phone: string | null;
  email: string | null;
  created_at: string;
}

export interface ContactInput {
  name: string;
  contact_name: string | null;
  phone: string | null;
  email: string | null;
}

export interface StockMovement {
  id: number;
  product_id: number;
  quantity_change: number;
  type: MovementType;
  notes: string | null;
  timestamp: string;
  supplier_id: number | null;
  client_id: number | null;
  unit_price: number | null;
  cost_at_sale: number | null;
  product?: { name: string; sku: string } | null;
}
