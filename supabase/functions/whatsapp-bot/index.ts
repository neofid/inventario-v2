import { serve } from 'https://deno.land/std@0.168.0/http/server.ts'
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2'
import { decode as decodeImage } from 'https://deno.land/x/imagescript@1.2.17/mod.ts'

const VERIFY_TOKEN    = 'inventario_bot'
const WA_TOKEN        = Deno.env.get('WA_TOKEN')!
const WA_PHONE_ID     = Deno.env.get('WA_PHONE_ID')!
const CLAUDE_API_KEY  = Deno.env.get('CLAUDE_API_KEY')!
const DEEPGRAM_API_KEY = Deno.env.get('DEEPGRAM_API_KEY')!
// CitasMedicas — proyecto Supabase separado
const CITAS_URL = Deno.env.get('CITAS_SUPABASE_URL')!
const CITAS_KEY = Deno.env.get('CITAS_SERVICE_ROLE_KEY')!
// Pastelven — proyecto Supabase separado
const PASTELVEN_URL = Deno.env.get('PASTELVEN_SUPABASE_URL')!
const PASTELVEN_KEY = Deno.env.get('PASTELVEN_SERVICE_ROLE_KEY')!

const APP_URL = 'https://app.diservenca.com'
// Pizzería Aromas reutiliza el MISMO proyecto Supabase de Pastelven (tablas
// con prefijo aromas_) — no hace falta otro par de credenciales.
const AROMAS_WEB_URL = 'https://pizzeria-aromas.vercel.app'

// ── Supabase clients ──────────────────────────────────────────────────────────

function getSupabase() {
  return createClient(
    Deno.env.get('SUPABASE_URL')!,
    Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!,
  )
}

function getCitasSupabase() {
  return createClient(CITAS_URL, CITAS_KEY)
}

function getPastelvenSupabase() {
  return createClient(PASTELVEN_URL, PASTELVEN_KEY)
}

// Pizzería Aromas vive en el mismo proyecto Supabase que Pastelven (tablas
// aromas_*), así que reutiliza el mismo cliente/credenciales.
function getAromasSupabase() {
  return createClient(PASTELVEN_URL, PASTELVEN_KEY)
}

// ── Sesión ────────────────────────────────────────────────────────────────────

interface SessionData {
  messages: any[]
  mode: string | null
  citasPatientId: string | null
  citasPatientName: string | null
}

async function loadSession(phone: string): Promise<SessionData> {
  const supabase = getSupabase()
  const { data } = await supabase
    .from('bot_sessions')
    .select('messages, mode, citas_patient_id, citas_patient_name')
    .eq('phone', phone)
    .maybeSingle()

  const messages: any[] = data?.messages ?? []
  const hasCorrupted = messages.some((m: any) =>
    m.content === undefined || m.content === null || m.content === ''
  )
  if (hasCorrupted) {
    console.log(`Session corrupted for ${phone}, clearing`)
    await supabase.from('bot_sessions').delete().eq('phone', phone)
    return { messages: [], mode: null, citasPatientId: null, citasPatientName: null }
  }
  return {
    messages,
    mode:            data?.mode             ?? null,
    citasPatientId:  data?.citas_patient_id ?? null,
    citasPatientName: data?.citas_patient_name ?? null,
  }
}

async function saveSession(
  phone: string,
  messages: any[],
  mode: string | null,
  citasPatientId: string | null = null,
  citasPatientName: string | null = null,
) {
  const supabase = getSupabase()
  let trimmed = messages.slice(-20)
  // Evita cortar a mitad de un par tool_use/tool_result: si el primer mensaje
  // que queda es un tool_result huérfano (sin su tool_use previo), se descarta
  // también, o la API de Claude rechaza todo el historial.
  while (trimmed.length > 0) {
    const first = trimmed[0]
    const hasOrphanToolResult =
      first.role === 'user' &&
      Array.isArray(first.content) &&
      first.content.some((b: any) => b.type === 'tool_result')
    if (!hasOrphanToolResult) break
    trimmed = trimmed.slice(1)
  }
  await supabase.from('bot_sessions').upsert({
    phone,
    messages: trimmed,
    mode,
    citas_patient_id:   citasPatientId,
    citas_patient_name: citasPatientName,
    updated_at: new Date().toISOString(),
  }, { onConflict: 'phone' })
}

async function cleanOldSessions() {
  const supabase = getSupabase()
  const cutoff = new Date(Date.now() - 2 * 60 * 60 * 1000).toISOString()
  await supabase.from('bot_sessions').delete().lt('updated_at', cutoff)
}

// ── CORS ──────────────────────────────────────────────────────────────────────

const corsHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
}

// ── WhatsApp send helpers ─────────────────────────────────────────────────────

async function sendWhatsAppMessage(to: string, text: string) {
  const res = await fetch(`https://graph.facebook.com/v18.0/${WA_PHONE_ID}/messages`, {
    method: 'POST',
    headers: { 'Authorization': `Bearer ${WA_TOKEN}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ messaging_product: 'whatsapp', to, type: 'text', text: { body: text } }),
  })
  const data = await res.json()
  console.log('WA send:', JSON.stringify(data))
}

async function sendWhatsAppList(
  to: string,
  body: string,
  buttonLabel: string,
  sectionTitle: string,
  rows: { id: string; title: string; description?: string }[],
) {
  const payload = {
    messaging_product: 'whatsapp',
    to,
    type: 'interactive',
    interactive: {
      type: 'list',
      body: { text: body },
      action: {
        button: buttonLabel.slice(0, 20),
        sections: [{
          title: sectionTitle.slice(0, 24),
          rows: rows.slice(0, 10).map(r => ({
            id: r.id.slice(0, 200),
            title: r.title.slice(0, 24),
            ...(r.description ? { description: r.description.slice(0, 72) } : {}),
          })),
        }],
      },
    },
  }
  const res = await fetch(`https://graph.facebook.com/v18.0/${WA_PHONE_ID}/messages`, {
    method: 'POST',
    headers: { 'Authorization': `Bearer ${WA_TOKEN}`, 'Content-Type': 'application/json' },
    body: JSON.stringify(payload),
  })
  const data = await res.json()
  console.log('WA list:', JSON.stringify(data))
}

async function sendWhatsAppButtons(
  to: string,
  titulo: string,
  tipo: string,
  opciones: { id: string; titulo: string }[],
  page = 0,
) {
  const start = page * 2
  const hasMore = opciones.length > start + 2
  const slice = hasMore ? opciones.slice(start, start + 2) : opciones.slice(start, start + 3)
  const buttons: any[] = slice.map(o => ({
    type: 'reply',
    reply: { id: o.id.slice(0, 256), title: o.titulo.slice(0, 20) },
  }))
  if (hasMore) {
    buttons.push({ type: 'reply', reply: { id: `next_${tipo}_${page + 1}`, title: 'Ver más →' } })
  }
  const body = {
    messaging_product: 'whatsapp',
    to,
    type: 'interactive',
    interactive: { type: 'button', body: { text: titulo }, action: { buttons } },
  }
  const res = await fetch(`https://graph.facebook.com/v18.0/${WA_PHONE_ID}/messages`, {
    method: 'POST',
    headers: { 'Authorization': `Bearer ${WA_TOKEN}`, 'Content-Type': 'application/json' },
    body: JSON.stringify(body),
  })
  const data = await res.json()
  console.log('WA buttons:', JSON.stringify(data))
}

async function sendWhatsAppOptionList(
  to: string, titulo: string, seccion: string,
  opciones: { id: string; titulo: string }[],
) {
  const rows = opciones.map(o => ({ id: o.id, title: o.titulo }))
  await sendWhatsAppList(to, titulo, 'Ver opciones', seccion, rows)
}

async function sendWhatsAppConfirmButtons(to: string, summary: string) {
  const body = {
    messaging_product: 'whatsapp',
    to,
    type: 'interactive',
    interactive: {
      type: 'button',
      body: { text: summary },
      action: {
        buttons: [
          { type: 'reply', reply: { id: 'confirm_yes', title: '✅ Confirmar' } },
          { type: 'reply', reply: { id: 'confirm_no',  title: '❌ Cancelar'  } },
        ],
      },
    },
  }
  const res = await fetch(`https://graph.facebook.com/v18.0/${WA_PHONE_ID}/messages`, {
    method: 'POST',
    headers: { 'Authorization': `Bearer ${WA_TOKEN}`, 'Content-Type': 'application/json' },
    body: JSON.stringify(body),
  })
  const data = await res.json()
  console.log('WA confirm:', JSON.stringify(data))
}

// Selector de aplicación. WhatsApp permite máximo 3 botones por mensaje, así
// que con 4 modos se usa una lista interactiva en vez de botones.
async function sendAppSelector(phone: string) {
  const body = {
    messaging_product: 'whatsapp',
    to: phone,
    type: 'interactive',
    interactive: {
      type: 'list',
      body: { text: '¡Hola! 👋 ¿A qué sistema deseas acceder?' },
      action: {
        button: 'Elegir',
        sections: [{
          title: 'Sistemas disponibles',
          rows: [
            { id: 'mode_citas',      title: '🏥 Citas Médicas' },
            { id: 'mode_inventario', title: '📦 Inventario'     },
            { id: 'mode_pastelven',  title: '🥟 Pastelven'      },
            { id: 'mode_aromas',     title: '🍕 Pizzería Aromas' },
          ],
        }],
      },
    },
  }
  await fetch(`https://graph.facebook.com/v18.0/${WA_PHONE_ID}/messages`, {
    method: 'POST',
    headers: { 'Authorization': `Bearer ${WA_TOKEN}`, 'Content-Type': 'application/json' },
    body: JSON.stringify(body),
  })
}

// ── Media helpers ─────────────────────────────────────────────────────────────

async function getWhatsAppMediaUrl(mediaId: string): Promise<string> {
  const res = await fetch(`https://graph.facebook.com/v18.0/${mediaId}`, {
    headers: { 'Authorization': `Bearer ${WA_TOKEN}` },
  })
  const data = await res.json()
  return data.url
}

async function downloadWhatsAppAudio(url: string): Promise<ArrayBuffer> {
  const res = await fetch(url, { headers: { 'Authorization': `Bearer ${WA_TOKEN}` } })
  return res.arrayBuffer()
}

// ── Deepgram STT ──────────────────────────────────────────────────────────────

async function transcribeAudio(audioBuffer: ArrayBuffer): Promise<string> {
  const res = await fetch('https://api.deepgram.com/v1/listen?model=nova-2&language=es&punctuate=true', {
    method: 'POST',
    headers: { 'Authorization': `Token ${DEEPGRAM_API_KEY}`, 'Content-Type': 'audio/ogg' },
    body: audioBuffer,
  })
  const data = await res.json()
  console.log('Deepgram:', JSON.stringify(data))
  return data?.results?.channels?.[0]?.alternatives?.[0]?.transcript ?? ''
}

// ── Phone normalization ───────────────────────────────────────────────────────

// Para cotizaciones (salida WhatsApp): 0414... → 58414...
function normalizePhone(phone: string): string {
  const digits = phone.replace(/\D/g, '')
  if (digits.startsWith('58')) return digits
  if (digits.startsWith('0')) return '58' + digits.slice(1)
  return '58' + digits
}

// Para buscar paciente en CitasMedicas: WhatsApp 584141234567 → 04141234567
function normalizeVePhone(raw: string): string {
  const digits = raw.replace(/\D/g, '')
  if (digits.startsWith('58') && digits.length >= 12) return '0' + digits.slice(2)
  if (!digits.startsWith('0') && digits.length >= 10) return '0' + digits
  return digits
}

// ── Inventario: usuario por teléfono ─────────────────────────────────────────

async function getUserIdForPhone(phone: string): Promise<string | null> {
  const supabase = getSupabase()
  const { data } = await supabase
    .from('bot_phone_mapping')
    .select('user_id')
    .eq('whatsapp_phone', phone)
    .eq('active', true)
    .maybeSingle()
  return data?.user_id ?? null
}

async function sendUnregisteredWelcome(phone: string) {
  const registerLink = `${APP_URL}/#/register/${phone}`
  const text =
    '¡Hola! 👋 Soy el asistente de *Inventario*, tu app para gestionar negocio por WhatsApp.\n\n' +
    'Con Inventario puedes:\n' +
    '📦 Controlar tu inventario y stock en tiempo real\n' +
    '🧾 Registrar ventas, compras y devoluciones\n' +
    '👥 Gestionar tus clientes y proveedores\n' +
    '💬 Enviar cotizaciones y catálogos a tus clientes\n' +
    '📊 Ver reportes y cuentas por cobrar\n' +
    '🤖 Hacer todo esto directamente desde WhatsApp, como ahora\n\n' +
    'Tu número aún no está asociado a ninguna cuenta. Crea tu cuenta gratis aquí y quedará vinculada automáticamente a este WhatsApp:\n' +
    registerLink
  await sendWhatsAppMessage(phone, text)
}

// ── Inventario: funciones de negocio ─────────────────────────────────────────

function formatRif(rif: string): string {
  const upper  = rif.toUpperCase()
  const letter = upper.match(/[VEJGP]/)?.[0] ?? ''
  const digits = upper.replace(/[^0-9]/g, '')
  if (!letter || digits.length !== 9) return rif.toUpperCase().trim()
  return `${letter}-${digits.slice(0,2)}.${digits.slice(2,5)}.${digits.slice(5,8)}-${digits[8]}`
}

async function getProductOptions(userId: string) {
  const supabase = getSupabase()
  const [cats, marcas, presos] = await Promise.all([
    supabase.from('categories').select('name').eq('user_id', userId).order('name'),
    supabase.from('marcas').select('name').eq('user_id', userId).order('name'),
    supabase.from('presentations').select('name').eq('user_id', userId).order('name'),
  ])
  return {
    categories:    (cats.data   ?? []).map((r: any) => r.name as string),
    marcas:        (marcas.data ?? []).map((r: any) => r.name as string),
    presentations: (presos.data ?? []).map((r: any) => r.name as string),
  }
}

async function getInventoryData(userId: string) {
  const supabase = getSupabase()
  const { data } = await supabase
    .from('products')
    .select('id, name, sku, quantity, price, min_stock, category')
    .eq('user_id', userId)
    .order('name')
    .limit(10)
  return data ?? []
}

async function buscarCliente(rif: string, userId: string) {
  const supabase  = getSupabase()
  const upper     = rif.toUpperCase().trim()
  const letter    = upper.match(/[VEJGP]/)?.[0] ?? ''
  const digits    = upper.replace(/[^0-9]/g, '')
  const formatted = formatRif(rif)
  console.log('buscarCliente rif:', rif, '→ formatted:', formatted, 'digits:', digits)
  const { data: allClients, error } = await supabase
    .from('clients').select('id, name, rif, phone, email').eq('user_id', userId)
  console.log('Total clients:', allClients?.length, 'error:', JSON.stringify(error))
  if (!allClients || allClients.length === 0) return null
  const coreDigits = digits.slice(0, 8)
  const match = allClients.find((c: any) => {
    if (!c.rif) return false
    const storedDigits = String(c.rif).replace(/[^0-9]/g, '')
    const storedLetter = String(c.rif).toUpperCase().match(/[VEJGP]/)?.[0] ?? ''
    return storedDigits.startsWith(coreDigits) && (!letter || storedLetter === letter)
  })
  console.log('Match found:', JSON.stringify(match))
  return match ?? null
}

async function crearVenta(
  params: {
    clientId: number | null; clientName: string; clientRif: string
    items: { productId: number; productName: string; quantity: number; unitPrice: number }[]
    notes: string
  },
  userId: string,
) {
  const supabase = getSupabase()
  const { data: lastSale } = await supabase
    .from('stock_movements').select('sale_number').eq('user_id', userId).eq('type', 'Salida')
    .not('sale_number', 'is', null).order('sale_number', { ascending: false }).limit(1)
  const saleNumber = ((lastSale?.[0]?.sale_number as number) ?? 0) + 1
  const timestamp  = new Date().toISOString()
  const saleNote   = params.notes || `Venta WhatsApp - ${params.clientName} (${params.clientRif})`
  for (const item of params.items) {
    const { data: product } = await supabase.from('products')
      .select('quantity, average_cost').eq('id', item.productId).single()
    if (!product) continue
    const costAtSale = product.average_cost ?? 0
    await supabase.from('stock_movements').insert({
      user_id: userId, product_id: item.productId, quantity_change: -item.quantity,
      type: 'Salida', notes: saleNote, timestamp,
      client_id: params.clientId, unit_price: item.unitPrice, cost_at_sale: costAtSale,
      sale_number: saleNumber,
    })
    const newQty = (product.quantity as number) - item.quantity
    await supabase.from('products').update({ quantity: newQty, updated_at: timestamp }).eq('id', item.productId)
  }
  return saleNumber
}

async function crearProducto(
  params: {
    name: string; sku: string; price: number; quantity: number; minStock: number
    category: string; presentation: string; marca: string; imageUrl: string | null
  },
  userId: string,
) {
  const supabase = getSupabase()
  const { data, error } = await supabase.from('products').insert({
    user_id: userId, name: params.name, sku: params.sku, price: params.price,
    quantity: params.quantity, min_stock: params.minStock, category: params.category,
    presentation: params.presentation ?? '', marca: params.marca ?? '',
    image_url: params.imageUrl, average_cost: params.price,
  }).select('id').single()
  if (error) { console.error('Error creando producto:', error); return null }
  return data?.id ?? null
}

async function crearCliente(
  params: {
    name: string; rif: string; phone: string | null
    email: string | null; contactName: string | null
  },
  userId: string,
) {
  const supabase = getSupabase()
  const { data: existing } = await supabase.from('clients').select('id')
    .eq('user_id', userId).ilike('rif', params.rif.trim()).maybeSingle()
  if (existing) return { exito: false, razon: 'rif_duplicado', mensaje: 'Ya existe un cliente con ese RIF.' }
  const { data, error } = await supabase.from('clients').insert({
    user_id: userId, name: params.name.trim(), rif: params.rif.trim().toUpperCase(),
    phone: params.phone?.trim() ?? null, email: params.email?.trim() ?? null,
    contact_name: params.contactName?.trim() ?? null,
  }).select('id').single()
  if (error) { console.error('Error creando cliente:', error); return { exito: false, razon: 'error_db', mensaje: 'Error al guardar el cliente.' } }
  return { exito: true, clienteId: data.id }
}

async function buscarProveedor(nombre: string, userId: string) {
  const supabase = getSupabase()
  const { data } = await supabase.from('suppliers')
    .select('id, name, rif, phone, email, contact_name')
    .eq('user_id', userId).ilike('name', `%${nombre.trim()}%`).limit(5)
  return data ?? []
}

async function crearProveedor(
  params: { name: string; rif: string | null; phone: string | null; email: string | null; contactName: string | null },
  userId: string,
) {
  const supabase = getSupabase()
  const { data, error } = await supabase.from('suppliers').insert({
    user_id: userId, name: params.name.trim(),
    rif: params.rif?.trim().toUpperCase() ?? null,
    phone: params.phone?.trim() ?? null, email: params.email?.trim() ?? null,
    contact_name: params.contactName?.trim() ?? null,
  }).select('id').single()
  if (error) { console.error('Error creando proveedor:', error); return { exito: false, mensaje: 'Error al guardar el proveedor.' } }
  return { exito: true, proveedorId: data.id }
}

async function registrarCompra(
  params: {
    supplierId: number | null; supplierName: string; invoiceNumber: string | null
    items: { productId: number; productName: string; quantity: number; unitCost: number }[]
    notes: string | null
  },
  userId: string,
) {
  const supabase   = getSupabase()
  const timestamp  = new Date().toISOString()
  const purchaseId = crypto.randomUUID()
  const note       = params.notes ?? `Compra WhatsApp - ${params.supplierName}`
  for (const item of params.items) {
    const { data: product } = await supabase.from('products')
      .select('quantity, average_cost').eq('id', item.productId).single()
    if (!product) continue
    const oldQty    = (product.quantity as number) ?? 0
    const oldCost   = (product.average_cost as number) ?? 0
    const newQty    = oldQty + item.quantity
    const newAvgCost = newQty > 0
      ? ((oldQty * oldCost) + (item.quantity * item.unitCost)) / newQty
      : item.unitCost
    await supabase.from('stock_movements').insert({
      user_id: userId, product_id: item.productId, quantity_change: item.quantity,
      type: 'Entrada', notes: note, timestamp,
      supplier_id: params.supplierId, unit_price: item.unitCost, cost_at_sale: item.unitCost,
      purchase_id: purchaseId, invoice_number: params.invoiceNumber ?? null,
    })
    await supabase.from('products').update({ quantity: newQty, average_cost: newAvgCost, updated_at: timestamp }).eq('id', item.productId)
  }
  return purchaseId
}

async function registrarDevolucion(
  params: {
    clientId: number | null; clientName: string; clientRif: string | null; saleNumber: number | null
    items: { productId: number; productName: string; quantity: number; unitPrice: number }[]
    notes: string | null
  },
  userId: string,
) {
  const supabase   = getSupabase()
  const timestamp  = new Date().toISOString()
  const { data: lastDev } = await supabase.from('devoluciones')
    .select('devolucion_number').eq('user_id', userId)
    .order('devolucion_number', { ascending: false }).limit(1)
  const devNumber   = ((lastDev?.[0]?.devolucion_number as number) ?? 0) + 1
  const totalAmount = params.items.reduce((s, i) => s + i.quantity * i.unitPrice, 0)
  const note        = params.notes ?? `Devolución WhatsApp - ${params.clientName}`
  const { data: devRow, error } = await supabase.from('devoluciones').insert({
    user_id: userId, devolucion_number: devNumber, client_id: params.clientId,
    client_name: params.clientName, client_rif: params.clientRif ?? null,
    sale_number: params.saleNumber ?? null, total_amount: totalAmount, notes: note, created_at: timestamp,
  }).select('id').single()
  if (error || !devRow) { console.error('Error creando devolución:', error); return null }
  const devId = devRow.id as number
  await supabase.from('devolucion_items').insert(
    params.items.map(i => ({
      devolucion_id: devId, product_id: i.productId, product_name: i.productName,
      quantity: i.quantity, unit_price: i.unitPrice, subtotal: i.quantity * i.unitPrice,
    }))
  )
  for (const item of params.items) {
    const { data: product } = await supabase.from('products')
      .select('quantity').eq('id', item.productId).single()
    if (!product) continue
    const newQty = (product.quantity as number) + item.quantity
    await supabase.from('products').update({ quantity: newQty, updated_at: timestamp }).eq('id', item.productId)
    await supabase.from('stock_movements').insert({
      user_id: userId, product_id: item.productId, quantity_change: item.quantity,
      type: 'Entrada', notes: `Devolución N° ${String(devNumber).padStart(4, '0')}`,
      timestamp, unit_price: item.unitPrice,
    })
  }
  return devNumber
}

async function enviarCotizacion(params: {
  phone: string; clientName: string
  items: { productName: string; quantity: number; unitPrice: number }[]
  notes: string | null
}) {
  const total = params.items.reduce((s, i) => s + i.quantity * i.unitPrice, 0)
  const lines = params.items
    .map(i => `• ${i.productName} x${i.quantity} = $${(i.quantity * i.unitPrice).toFixed(2)}`)
    .join('\n')
  const text = `📋 *COTIZACIÓN*\n\nCliente: ${params.clientName}\n\n${lines}\n\n*TOTAL: $${total.toFixed(2)}*${params.notes ? `\n\n📝 ${params.notes}` : ''}\n\n_Generado por Inventario App_`
  const to = normalizePhone(params.phone)
  await sendWhatsAppMessage(to, text)
  return { exito: true, enviadoA: to }
}

async function uploadImageToStorage(imageBuffer: ArrayBuffer, sku: string, mimeType: string): Promise<string | null> {
  const supabase = getSupabase()
  const ext = mimeType.includes('png') ? 'png' : mimeType.includes('webp') ? 'webp' : 'jpg'
  const fileName = `${sku.replace(/[^a-zA-Z0-9_-]/g, '_')}.${ext}`
  const { error } = await supabase.storage.from('product-images')
    .upload(fileName, imageBuffer, { contentType: mimeType, upsert: true })
  if (error) { console.error('Storage upload error:', error); return null }
  const { data } = supabase.storage.from('product-images').getPublicUrl(fileName)
  return data.publicUrl
}

// ── Inventario: tools para Claude ────────────────────────────────────────────

const tools = [
  {
    name: 'buscar_cliente',
    description: 'Busca un cliente en la base de datos por su RIF. Úsalo cuando el usuario proporcione un RIF para hacer una venta.',
    input_schema: { type: 'object', properties: { rif: { type: 'string', description: 'El RIF del cliente (ej: J-12345678-9 o V-12345678-9)' } }, required: ['rif'] },
  },
  {
    name: 'crear_venta',
    description: 'Registra una venta en el sistema (descuenta stock). Solo llámalo cuando el cliente haya confirmado explícitamente que desea proceder con la compra.',
    input_schema: {
      type: 'object',
      properties: {
        clientId: { type: ['number', 'null'] }, clientName: { type: 'string' }, clientRif: { type: 'string' },
        items: { type: 'array', items: { type: 'object', properties: { productId: { type: 'number' }, productName: { type: 'string' }, quantity: { type: 'number' }, unitPrice: { type: 'number' } }, required: ['productId', 'productName', 'quantity', 'unitPrice'] } },
        notes: { type: 'string' },
      },
      required: ['clientName', 'clientRif', 'items'],
    },
  },
  {
    name: 'crear_producto',
    description: 'Crea un nuevo producto en el inventario. Llámalo solo cuando el usuario haya confirmado todos los datos. Si el usuario envió una foto, la imageUrl ya estará disponible en la conversación.',
    input_schema: {
      type: 'object',
      properties: {
        name: { type: 'string' }, sku: { type: 'string' }, price: { type: 'number' },
        quantity: { type: 'number' }, minStock: { type: 'number' }, category: { type: 'string' },
        presentation: { type: 'string' }, marca: { type: 'string' }, imageUrl: { type: ['string', 'null'] },
      },
      required: ['name', 'sku', 'price', 'quantity', 'minStock', 'category'],
    },
  },
  {
    name: 'crear_cliente',
    description: 'Crea un nuevo cliente en el sistema. Solo llámalo cuando el usuario haya confirmado todos los datos y el RIF sea válido.',
    input_schema: {
      type: 'object',
      properties: {
        name: { type: 'string' }, rif: { type: 'string' }, phone: { type: ['string', 'null'] },
        email: { type: ['string', 'null'] }, contactName: { type: ['string', 'null'] },
      },
      required: ['name', 'rif'],
    },
  },
  {
    name: 'mostrar_selector_productos',
    description: 'Muestra al usuario un selector interactivo de productos con stock. Úsalo cuando el usuario deba elegir qué producto quiere comprar o cotizar. No uses listas de texto numeradas — usa siempre esta herramienta.',
    input_schema: { type: 'object', properties: { filtro: { type: 'string' } }, required: [] },
  },
  {
    name: 'mostrar_menu_principal',
    description: 'Muestra el menú principal con las opciones disponibles. Úsalo cuando el usuario saluda, pregunta qué puedes hacer, o quiere reiniciar. NUNCA escribas el menú en texto — usa siempre esta herramienta.',
    input_schema: { type: 'object', properties: {}, required: [] },
  },
  {
    name: 'mostrar_selector_opciones',
    description: 'Muestra al usuario un selector interactivo con una lista de opciones. Úsalo cuando el usuario deba elegir categoría, marca o presentación al crear un producto.',
    input_schema: {
      type: 'object',
      properties: { tipo: { type: 'string', enum: ['categorias', 'marcas', 'presentaciones'] } },
      required: ['tipo'],
    },
  },
  {
    name: 'mostrar_confirmacion',
    description: 'Muestra botones interactivos de Confirmar/Cancelar para que el usuario apruebe o rechace una acción.',
    input_schema: { type: 'object', properties: { resumen: { type: 'string' } }, required: ['resumen'] },
  },
  {
    name: 'enviar_cotizacion',
    description: 'Envía una cotización/presupuesto por WhatsApp al número de teléfono del cliente.',
    input_schema: {
      type: 'object',
      properties: {
        phone: { type: 'string' }, clientName: { type: 'string' },
        items: { type: 'array', items: { type: 'object', properties: { productName: { type: 'string' }, quantity: { type: 'number' }, unitPrice: { type: 'number' } }, required: ['productName', 'quantity', 'unitPrice'] } },
        notes: { type: ['string', 'null'] },
      },
      required: ['phone', 'clientName', 'items'],
    },
  },
  {
    name: 'registrar_devolucion',
    description: 'Registra una devolución de cliente. Restaura el stock de los productos devueltos. Solo llámalo cuando el usuario haya confirmado.',
    input_schema: {
      type: 'object',
      properties: {
        clientId: { type: ['number', 'null'] }, clientName: { type: 'string' }, clientRif: { type: ['string', 'null'] },
        saleNumber: { type: ['number', 'null'] },
        items: { type: 'array', items: { type: 'object', properties: { productId: { type: 'number' }, productName: { type: 'string' }, quantity: { type: 'number' }, unitPrice: { type: 'number' } }, required: ['productId', 'productName', 'quantity', 'unitPrice'] } },
        notes: { type: ['string', 'null'] },
      },
      required: ['clientName', 'items'],
    },
  },
  {
    name: 'buscar_proveedor',
    description: 'Busca un proveedor en la base de datos por nombre.',
    input_schema: { type: 'object', properties: { nombre: { type: 'string' } }, required: ['nombre'] },
  },
  {
    name: 'crear_proveedor',
    description: 'Crea un nuevo proveedor en el sistema. Solo llámalo cuando el usuario haya confirmado los datos.',
    input_schema: {
      type: 'object',
      properties: {
        name: { type: 'string' }, rif: { type: ['string', 'null'] }, phone: { type: ['string', 'null'] },
        email: { type: ['string', 'null'] }, contactName: { type: ['string', 'null'] },
      },
      required: ['name'],
    },
  },
  {
    name: 'registrar_compra',
    description: 'Registra una compra (entrada de stock). Actualiza el stock y recalcula el costo promedio. Solo llámalo cuando el usuario haya confirmado.',
    input_schema: {
      type: 'object',
      properties: {
        supplierId: { type: ['number', 'null'] }, supplierName: { type: 'string' }, invoiceNumber: { type: ['string', 'null'] },
        items: { type: 'array', items: { type: 'object', properties: { productId: { type: 'number' }, productName: { type: 'string' }, quantity: { type: 'number' }, unitCost: { type: 'number' } }, required: ['productId', 'productName', 'quantity', 'unitCost'] } },
        notes: { type: ['string', 'null'] },
      },
      required: ['supplierName', 'items'],
    },
  },
]

// ── Inventario: loop de Claude con tools ──────────────────────────────────────

async function runClaudeWithTools(
  messages: any[],
  systemPrompt: string,
  catalogOptions: { categories: string[]; marcas: string[]; presentations: string[] },
  from: string,
  userId: string,
): Promise<{ finalText: string; updatedMessages: any[] }> {
  let currentMessages = messages.filter((m: any) =>
    m.content !== undefined && m.content !== null && m.content !== ''
  )

  for (let iteration = 0; iteration < 5; iteration++) {
    const res = await fetch('https://api.anthropic.com/v1/messages', {
      method: 'POST',
      headers: {
        'x-api-key': CLAUDE_API_KEY,
        'anthropic-version': '2023-06-01',
        'content-type': 'application/json',
      },
      body: JSON.stringify({
        model: 'claude-haiku-4-5-20251001',
        max_tokens: 1024,
        system: systemPrompt,
        tools,
        messages: currentMessages,
      }),
    })

    const data = await res.json()
    console.log('Claude:', JSON.stringify({ status: res.status, stop_reason: data.stop_reason, error: data.error }))

    if (data.type === 'error' || data.error || !data.stop_reason) {
      console.error('Claude API error:', JSON.stringify(data))
      return { finalText: `Error al contactar el asistente: ${data.error?.message ?? JSON.stringify(data)}`, updatedMessages: currentMessages }
    }

    currentMessages = [...currentMessages, { role: 'assistant', content: data.content }]

    if (data.stop_reason === 'end_turn') {
      const text = data.content?.find((b: any) => b.type === 'text')?.text ?? ''
      return { finalText: text, updatedMessages: currentMessages }
    }

    if (data.stop_reason === 'tool_use') {
      const toolResults: any[] = []
      let waitForUser = false

      for (const block of data.content ?? []) {
        if (block.type !== 'tool_use') continue
        let result: any
        console.log('Tool call:', block.name, JSON.stringify(block.input))

        if (block.name === 'buscar_cliente') {
          const cliente = await buscarCliente(block.input.rif, userId)
          result = cliente ? { encontrado: true, ...cliente } : { encontrado: false, mensaje: 'Cliente no encontrado.' }
        } else if (block.name === 'crear_venta') {
          const saleNumber = await crearVenta(block.input, userId)
          result = saleNumber
            ? { exito: true, saleNumber, mensaje: `Venta N° ${String(saleNumber).padStart(4, '0')} registrada.` }
            : { exito: false, mensaje: 'Error al registrar la venta.' }
        } else if (block.name === 'crear_producto') {
          const productId = await crearProducto(block.input, userId)
          result = productId
            ? { exito: true, productId, mensaje: `Producto "${block.input.name}" creado con ID ${productId}.` }
            : { exito: false, mensaje: 'Error al crear el producto. Verifica que el SKU no esté duplicado.' }
        } else if (block.name === 'crear_cliente') {
          result = await crearCliente(block.input, userId)
        } else if (block.name === 'enviar_cotizacion') {
          result = await enviarCotizacion(block.input)
        } else if (block.name === 'registrar_devolucion') {
          const devNumber = await registrarDevolucion(block.input, userId)
          result = devNumber
            ? { exito: true, devNumber, mensaje: `Devolución N° ${String(devNumber).padStart(4, '0')} registrada.` }
            : { exito: false, mensaje: 'Error al registrar la devolución.' }
        } else if (block.name === 'buscar_proveedor') {
          const proveedores = await buscarProveedor(block.input.nombre, userId)
          result = proveedores.length > 0
            ? { encontrado: true, proveedores }
            : { encontrado: false, mensaje: 'No se encontró ningún proveedor con ese nombre.' }
        } else if (block.name === 'crear_proveedor') {
          result = await crearProveedor(block.input, userId)
        } else if (block.name === 'registrar_compra') {
          const purchaseId = await registrarCompra(block.input, userId)
          result = { exito: true, purchaseId, mensaje: 'Compra registrada. Stock y costos actualizados.' }
        } else if (block.name === 'mostrar_selector_productos') {
          const supabase = getSupabase()
          const { data: prods } = await supabase.from('products')
            .select('id, name, quantity, price').eq('user_id', userId).gt('quantity', 0).order('name').limit(10)
          const filtro   = (block.input.filtro ?? '').toLowerCase()
          const filtered = filtro ? (prods ?? []).filter((p: any) => p.name.toLowerCase().includes(filtro)) : (prods ?? [])
          const rows     = filtered.map((p: any) => ({ id: `p_${p.id}`, title: p.name.slice(0, 24), description: `Stock: ${p.quantity} | Precio: ${p.price}` }))
          await sendWhatsAppList(from, '¿Qué producto deseas seleccionar?', 'Ver productos', 'Productos', rows)
          result = { enviado: true, productos: filtered.map((p: any) => ({ id: p.id, name: p.name, quantity: p.quantity, price: p.price })) }
          waitForUser = true
        } else if (block.name === 'mostrar_menu_principal') {
          await sendWhatsAppList(from, '¿En qué te puedo ayudar?', 'Ver opciones', 'Menú', [
            { id: 'registrar_venta',      title: 'Registrar una venta'    },
            { id: 'registrar_compra',     title: 'Registrar una compra'   },
            { id: 'registrar_devolucion', title: 'Registrar devolucion'   },
            { id: 'crear_producto',       title: 'Crear un producto'      },
            { id: 'crear_cliente',        title: 'Crear un cliente'       },
            { id: 'enviar_cotizacion',    title: 'Enviar cotizacion'      },
            { id: 'consultar_stock',      title: 'Consultar stock'        },
          ])
          result = { enviado: true, esperando: 'seleccion del usuario' }
          waitForUser = true
        } else if (block.name === 'mostrar_selector_opciones') {
          const tipo = block.input.tipo as string
          let titulo = ''; let seccion = ''; let nombres: string[] = []
          if (tipo === 'categorias')    { titulo = 'Selecciona la categoria';    seccion = 'Categorias';    nombres = catalogOptions.categories    }
          else if (tipo === 'marcas')   { titulo = 'Selecciona la marca';        seccion = 'Marcas';        nombres = catalogOptions.marcas        }
          else if (tipo === 'presentaciones') { titulo = 'Selecciona la presentacion'; seccion = 'Presentaciones'; nombres = catalogOptions.presentations }
          if (nombres.length === 0) {
            result = { enviado: false, error: `No hay ${tipo} registradas. Pide al usuario que escriba el valor manualmente.` }
          } else {
            const opciones = nombres.map(n => ({ id: n.toLowerCase().replace(/[^a-z0-9]/g, '_').slice(0, 200), titulo: n.slice(0, 24) }))
            await sendWhatsAppOptionList(from, titulo, seccion, opciones)
            result = { enviado: true, opciones: nombres, esperando: 'seleccion del usuario' }
            waitForUser = true
          }
        } else if (block.name === 'mostrar_confirmacion') {
          await sendWhatsAppConfirmButtons(from, block.input.resumen)
          result = { enviado: true, esperando: 'respuesta del usuario (Confirmar o Cancelar)' }
          waitForUser = true
        }

        toolResults.push({ type: 'tool_result', tool_use_id: block.id, content: JSON.stringify(result) })
      }

      currentMessages = [...currentMessages, { role: 'user', content: toolResults }]
      if (waitForUser) return { finalText: '', updatedMessages: currentMessages }
      continue
    }

    const text = data.content?.find((b: any) => b.type === 'text')?.text ?? 'No pude procesar tu consulta.'
    return { finalText: text, updatedMessages: currentMessages }
  }
  return { finalText: 'No pude completar la solicitud.', updatedMessages: currentMessages }
}

// ── CitasMedicas: funciones ───────────────────────────────────────────────────

async function findPatientByPhone(waPhone: string): Promise<{ id: string; name: string; lastname: string } | null> {
  const localPhone = normalizeVePhone(waPhone) // ej: "04121234567"
  console.log('findPatientByPhone: waPhone=', waPhone, 'localPhone=', localPhone)
  const supabase = getCitasSupabase()

  // Traer todos los pacientes con teléfono y comparar normalizando ambos lados
  // (evita fallos con números formateados como "0414-123-4567")
  const { data, error } = await supabase
    .from('patients')
    .select('id, name, lastname, phone')
    .not('phone', 'is', null)

  console.log('patients query: count=', data?.length, 'error=', JSON.stringify(error))
  if (!data || data.length === 0) return null

  const match = data.find((p: any) => {
    if (!p.phone) return false
    const norm = normalizeVePhone(String(p.phone))
    console.log('comparing stored=', p.phone, 'norm=', norm, 'vs local=', localPhone)
    return norm === localPhone
  })
  console.log('match=', JSON.stringify(match))
  return match ?? null
}

function formatDateEs(dateStr: string): string {
  if (!dateStr) return '-'
  const parts = dateStr.split('-')
  if (parts.length !== 3) return dateStr
  const months = ['ene', 'feb', 'mar', 'abr', 'may', 'jun', 'jul', 'ago', 'sep', 'oct', 'nov', 'dic']
  return `${parseInt(parts[2])} ${months[parseInt(parts[1]) - 1]} ${parts[0]}`
}

function formatTimeEs(timeStr: string): string {
  if (!timeStr) return '-'
  const hm = timeStr.substring(0, 5).split(':')
  const h  = parseInt(hm[0])
  return `${h % 12 || 12}:${hm[1]} ${h < 12 ? 'AM' : 'PM'}`
}

async function sendCitasMenu(phone: string, patientName: string) {
  await sendWhatsAppList(
    phone,
    `Hola *${patientName}*! 👋\n¿En qué te puedo ayudar?`,
    'Ver opciones',
    'Menú',
    [
      { id: 'citas_mis_citas',    title: '🗓 Mis Citas'          },
      { id: 'citas_ordenes',      title: '📋 Órdenes Médicas'    },
      { id: 'citas_reposos',      title: '🛌 Reposos'            },
      { id: 'citas_referencias',  title: '🔗 Referencias'        },
      { id: 'citas_cambiar_app',  title: '🔙 Cambiar aplicación' },
    ]
  )
}

async function getCitasMisCitas(patientId: string): Promise<string> {
  const supabase = getCitasSupabase()
  const { data: appointments } = await supabase
    .from('appointments')
    .select('date, time, office, status, user_id')
    .eq('patient_id', patientId)
    .neq('status', 'deleted')
    .order('date', { ascending: true })
    .limit(10)

  if (!appointments || appointments.length === 0) return '📅 No tienes citas registradas.'

  const userIds   = [...new Set(appointments.map((a: any) => a.user_id).filter(Boolean))]
  const officeIds = [...new Set(appointments.map((a: any) => a.office).filter(Boolean))]

  const [{ data: doctors }, { data: offices }] = await Promise.all([
    userIds.length   > 0 ? supabase.from('doctors').select('user_id, first_name, last_name, specialty').in('user_id', userIds)  : Promise.resolve({ data: [] }),
    officeIds.length > 0 ? supabase.from('offices').select('id, name').in('id', officeIds) : Promise.resolve({ data: [] }),
  ])

  const doctorMap: Record<string, any> = {}
  ;(doctors ?? []).forEach((d: any) => { doctorMap[d.user_id] = d })
  const officeMap: Record<string, any> = {}
  ;(offices ?? []).forEach((o: any) => { officeMap[o.id] = o })

  const statusLabel: Record<string, string> = {
    scheduled: '📌 Programada',
    completed: '✅ Completada',
    cancelled: '❌ Cancelada',
    'no-show': '⚠️ No asistió',
  }

  const lines = appointments.map((a: any) => {
    const doc = doctorMap[a.user_id]
    const off = officeMap[a.office]
    const doctorName = doc
      ? `Dr. ${doc.first_name} ${doc.last_name}` + (doc.specialty ? ` (${doc.specialty})` : '')
      : 'Doctor'
    const officeName = off ? off.name : 'Consultorio'
    return (
      `📅 *${formatDateEs(a.date)}*\n` +
      `👨‍⚕️ ${doctorName}\n` +
      `🕐 ${formatTimeEs(a.time)} · ${officeName}\n` +
      `   ${statusLabel[a.status] ?? a.status}`
    )
  })

  return `🗓 *Tus citas:*\n\n${lines.join('\n\n')}`
}

async function getCitasOrdenes(patientId: string): Promise<string> {
  const supabase = getCitasSupabase()
  const { data } = await supabase
    .from('orders')
    .select('type, description, date, status')
    .eq('patient_id', patientId)
    .order('created_at', { ascending: false })
    .limit(5)

  if (!data || data.length === 0) return '📋 No tienes órdenes médicas registradas.'

  const typeLabel: Record<string, string> = {
    lab: '🔬 Laboratorio', imaging: '🩻 Imagenología',
    procedure: '🩺 Procedimiento', other: '📄 Otro',
  }
  const lines = data.map((o: any) =>
    `${typeLabel[o.type] || o.type} — *${formatDateEs(o.date)}*\n` +
    `   ${(o.description || '').slice(0, 120)}\n` +
    `   ${o.status === 'completada' ? '✅ Completada' : '⏳ Pendiente'}`
  )
  return `📋 *Tus órdenes médicas:*\n\n${lines.join('\n\n')}`
}

async function getCitasReposos(patientId: string): Promise<string> {
  const supabase = getCitasSupabase()
  const { data } = await supabase
    .from('rest_records')
    .select('days, start_date, end_date, diagnosis')
    .eq('patient_id', patientId)
    .order('created_at', { ascending: false })
    .limit(5)

  if (!data || data.length === 0) return '🛌 No tienes reposos registrados.'

  const lines = data.map((r: any) =>
    `🛌 *${r.days} días* — del ${formatDateEs(r.start_date)} al ${formatDateEs(r.end_date)}\n` +
    `   Diagnóstico: ${r.diagnosis || '-'}`
  )
  return `🛌 *Tus reposos médicos:*\n\n${lines.join('\n\n')}`
}

async function getCitasReferencias(patientId: string): Promise<string> {
  const supabase = getCitasSupabase()
  const { data } = await supabase
    .from('referrals')
    .select('specialty, reason, date, priority')
    .eq('patient_id', patientId)
    .order('created_at', { ascending: false })
    .limit(5)

  if (!data || data.length === 0) return '🔗 No tienes referencias registradas.'

  const lines = data.map((r: any) =>
    `🔗 *${r.specialty}*` +
    (r.priority === 'urgent' ? ' ⚠️ _URGENTE_' : '') +
    ` — ${formatDateEs(r.date)}\n` +
    `   ${(r.reason || '').slice(0, 120)}`
  )
  return `🔗 *Tus referencias médicas:*\n\n${lines.join('\n\n')}`
}

async function processCitasMedicasMessage(message: any, from: string, session: SessionData) {
  // Extraer acción de botón/lista o de texto
  let actionId = ''
  if (message.type === 'interactive') {
    const ia = message.interactive
    actionId = ia?.button_reply?.id ?? ia?.list_reply?.id ?? ''
  } else if (message.type === 'text') {
    const t = (message.text?.body ?? '').toLowerCase().trim()
    if (t.includes('cita'))       actionId = 'citas_mis_citas'
    else if (t.includes('orden')) actionId = 'citas_ordenes'
    else if (t.includes('reposo')) actionId = 'citas_reposos'
    else if (t.includes('referencia')) actionId = 'citas_referencias'
    else if (t.includes('cambiar') || t.includes('salir') || t.includes('inicio')) actionId = 'citas_cambiar_app'
  }

  // Cambiar de aplicación
  if (actionId === 'citas_cambiar_app') {
    await saveSession(from, [], null, null, null)
    await sendAppSelector(from)
    return
  }

  // Verificar/restaurar paciente
  let patientId   = session.citasPatientId
  let patientName = session.citasPatientName

  if (!patientId) {
    const patient = await findPatientByPhone(from)
    if (!patient) {
      await sendWhatsAppMessage(
        from,
        '❌ Tu número de teléfono *no está registrado* en el sistema de Citas Médicas.\n\nPor favor contacta al administrador para registrarte.',
      )
      await saveSession(from, [], null, null, null)
      return
    }
    patientId   = patient.id
    patientName = `${patient.name} ${patient.lastname}`
    await saveSession(from, [], 'citas_medicas', patientId, patientName)
  }

  // Ejecutar consulta
  let responseText = ''
  if (actionId === 'citas_mis_citas')   responseText = await getCitasMisCitas(patientId)
  else if (actionId === 'citas_ordenes') responseText = await getCitasOrdenes(patientId)
  else if (actionId === 'citas_reposos') responseText = await getCitasReposos(patientId)
  else if (actionId === 'citas_referencias') responseText = await getCitasReferencias(patientId)

  if (responseText) await sendWhatsAppMessage(from, responseText)

  // Mostrar menú siempre (con o sin resultado)
  await sendCitasMenu(from, patientName!)
}

// ── Inventario: procesamiento de mensaje ──────────────────────────────────────

async function processInventarioMessage(message: any, from: string, historyMessages: any[]) {
  // Verificar usuario registrado
  const userId = await getUserIdForPhone(from)
  if (!userId) {
    await sendUnregisteredWelcome(from)
    await saveSession(from, [], null, null, null) // reset mode
    return
  }

  let userText = message.text?.body ?? ''

  // Opción de volver al selector de aplicaciones
  const lowerText = userText.toLowerCase().trim()
  if (lowerText === 'cambiar' || lowerText === 'salir' || lowerText === 'menu principal') {
    await saveSession(from, [], null, null, null)
    await sendAppSelector(from)
    return
  }

  // Mensajes interactivos
  if (message.type === 'interactive') {
    const interactive = message.interactive
    if (interactive?.type === 'button_reply') {
      const id    = interactive.button_reply?.id ?? ''
      const title = interactive.button_reply?.title ?? ''
      if (id === 'confirm_yes')          userText = 'Sí, confirmar'
      else if (id === 'confirm_no')      userText = 'No, cancelar'
      else if (id === 'registrar_venta') userText = 'Quiero registrar una venta'
      else if (id === 'crear_producto')  userText = 'Quiero crear un nuevo producto'
      else if (id === 'crear_cliente')   userText = 'Quiero crear un nuevo cliente'
      else if (id === 'registrar_compra') userText = 'Quiero registrar una compra'
      else if (id === 'registrar_devolucion') userText = 'Quiero registrar una devolución'
      else if (id === 'enviar_cotizacion') userText = 'Quiero enviar una cotización'
      else if (id === 'consultar_stock') userText = 'Quiero consultar el stock o precios'
      else if (id.startsWith('p_'))      userText = `Quiero el producto: ${title} (ID: ${id.replace('p_', '')})`
      else                               userText = `Seleccioné: ${title}`
    } else if (interactive?.type === 'list_reply') {
      const id    = interactive.list_reply?.id ?? ''
      const title = interactive.list_reply?.title ?? ''
      if (id.startsWith('p_'))               userText = `Quiero el producto: ${title} (ID: ${id.replace('p_', '')})`
      else if (id === 'registrar_venta')     userText = 'Quiero registrar una venta'
      else if (id === 'registrar_compra')    userText = 'Quiero registrar una compra'
      else if (id === 'registrar_devolucion') userText = 'Quiero registrar una devolución'
      else if (id === 'crear_producto')      userText = 'Quiero crear un nuevo producto'
      else if (id === 'crear_cliente')       userText = 'Quiero crear un nuevo cliente'
      else if (id === 'enviar_cotizacion')   userText = 'Quiero enviar una cotización'
      else if (id === 'consultar_stock')     userText = 'Quiero consultar el stock o precios'
      else                                   userText = `Seleccioné: ${title} (id: ${id})`
    }
  }

  // Audio
  if (message.type === 'audio' && message.audio?.id) {
    try {
      const mediaUrl    = await getWhatsAppMediaUrl(message.audio.id)
      const audioBuffer = await downloadWhatsAppAudio(mediaUrl)
      userText = await transcribeAudio(audioBuffer)
      console.log('Transcribed:', userText)
      if (!userText) {
        await sendWhatsAppMessage(from, 'No pude entender el audio. Por favor envía tu mensaje en texto.')
        return
      }
    } catch (e) {
      console.error('Audio error:', e)
      await sendWhatsAppMessage(from, 'No pude procesar el audio. Por favor envía tu mensaje en texto.')
      return
    }
  }

  // Imagen
  if (message.type === 'image' && message.image?.id) {
    try {
      const mediaUrl   = await getWhatsAppMediaUrl(message.image.id)
      const imageBuffer = await downloadWhatsAppAudio(mediaUrl)
      const mimeType   = message.image.mime_type ?? 'image/jpeg'
      const sessionForSku = historyMessages
      const sessionText   = JSON.stringify(sessionForSku)
      const skuMatch = sessionText.match(/"sku"\s*:\s*"([^"]+)"/i) ||
                       sessionText.match(/SKU[:\s]+([A-Z0-9_-]+)/i)
      const sku      = skuMatch?.[1] ?? `temp_${userId}`
      const imageUrl = await uploadImageToStorage(imageBuffer, sku, mimeType)
      userText = imageUrl
        ? `[IMAGEN DEL PRODUCTO SUBIDA] URL: ${imageUrl}`
        : '[El usuario envió una imagen pero no se pudo subir]'
    } catch (e) {
      console.error('Image error:', e)
      userText = '[El usuario envió una imagen pero hubo un error al procesarla]'
    }
  }

  if (!userText) return

  const updatedHistory = [...historyMessages, { role: 'user', content: userText }]
  const [products, options] = await Promise.all([getInventoryData(userId), getProductOptions(userId)])
  const inventoryContext = products
    .map((p: any) => `- ${p.name} (SKU: ${p.sku}) | ID: ${p.id} | Stock: ${p.quantity} | Precio: ${p.price} | Categoría: ${p.category}`)
    .join('\n')

  const systemPrompt = `Eres un asistente de ventas e inventario para una empresa venezolana. Ayudas a consultar stock y a registrar ventas y productos.

INVENTARIO ACTUAL (primeros 10):
${inventoryContext}

FLUJO PARA REGISTRAR UNA VENTA:
1. Cuando el usuario quiera hacer una venta, solicita el RIF del cliente.
2. En cuanto el usuario proporcione un RIF (cualquier texto que luzca como un RIF venezolano con letra V/E/J/G/P y números), DEBES llamar OBLIGATORIAMENTE a la herramienta "buscar_cliente". NUNCA respondas que un cliente no existe sin haber llamado primero a la herramienta en este mismo turno.
3. Si el cliente es encontrado: muestra su nombre, RIF y teléfono, y confirma si es el cliente correcto.
4. Si no es encontrado: informa que no está registrado y pregunta si desea continuar con ese RIF (pide el nombre completo del cliente).
5. Cuando el usuario diga qué productos desea, llama SIEMPRE a "mostrar_selector_productos" en lugar de escribir una lista numerada.
6. Cuando el usuario haya seleccionado el producto, pregunta la cantidad. Verifica que haya stock suficiente.
7. Si hay más productos, vuelve a usar "mostrar_selector_productos". Repite hasta que el usuario indique que ya terminó.
8. Muestra el resumen de la venta: lista de productos, cantidades, precios unitarios y TOTAL.
9. Usa "mostrar_confirmacion" con el resumen de la venta para pedir confirmación mediante botones.
10. Solo cuando el usuario confirme (responda "Sí, confirmar"), usa "crear_venta" para registrarla.
11. Confirma con el número de nota de entrega generado (ej: Venta N° 0042).

FLUJO PARA CREAR UN NUEVO PRODUCTO:
1. Solicita los datos en orden: nombre, SKU, precio, cantidad inicial, stock mínimo, categoría (mostrar_selector_opciones tipo=categorias), presentación (tipo=presentaciones), marca (tipo=marcas).
2. Pregunta si desea agregar una foto. Si el usuario envía imagen, usa la URL como imageUrl.
3. Usa "mostrar_confirmacion" y solo al confirmar usa "crear_producto".

FLUJO PARA ENVIAR UNA COTIZACIÓN:
1. Pregunta nombre del cliente, teléfono WhatsApp, productos/cantidades, nota opcional.
2. Usa "mostrar_confirmacion" y solo al confirmar usa "enviar_cotizacion".

FLUJO PARA CREAR UN NUEVO CLIENTE:
1. Solicita: nombre, RIF (validado), teléfono (opcional), email (opcional), nombre de contacto (opcional).
2. Usa "mostrar_confirmacion" y solo al confirmar usa "crear_cliente".

FLUJO PARA REGISTRAR UNA DEVOLUCIÓN:
1. Pregunta cliente (nombre o RIF), venta original (opcional), productos devueltos (usar mostrar_selector_productos).
2. Usa "mostrar_confirmacion" y solo al confirmar usa "registrar_devolucion".

FLUJO PARA REGISTRAR UNA COMPRA:
1. Pregunta proveedor (buscar_proveedor), factura (opcional), productos (mostrar_selector_productos), costos.
2. Usa "mostrar_confirmacion" y solo al confirmar usa "registrar_compra".

REGLAS:
- Responde siempre en español. Respuestas cortas y claras (máx 3 párrafos).
- Nunca registres una venta, cliente o producto sin confirmación.
- NUNCA muestres listas numeradas en texto. SIEMPRE usa las herramientas interactivas.
- CONSULTAS DE STOCK: responde directamente con los datos de INVENTARIO ACTUAL sin llamar herramientas.`

  const { finalText, updatedMessages } = await runClaudeWithTools(updatedHistory, systemPrompt, options, from, userId)
  await saveSession(from, updatedMessages, 'inventario', null, null)
  if (finalText) await sendWhatsAppMessage(from, finalText)
}

// ── Pastelven: funciones de negocio ──────────────────────────────────────────

// Único punto de salida del bot: pedir, modificar o consultar el estado de
// un pedido se hace todo desde la tienda en línea — un solo mensaje, con el
// link directo al pedido en curso (si hay uno) para que no tenga que
// buscarlo. Reemplaza el flujo conversacional completo que existía antes.
// Estatus en los que un pedido todavía se puede modificar desde la web
// (antes de "Listo"/en camino/entregado/cancelado) — determina si se manda
// el link directo de modificación o solo el de estado.
const MODIFIABLE_STATUSES = ['recibido', 'procesando_pago', 'en_preparacion']

async function sendPastelvenMenu(phone: string) {
  const activeOrder = await getPastelvenActiveOrder(phone)
  const partes = [
    'Bienvenido a *Pastelven* 🎉',
    // ?tel= precarga el número en el checkout (ver shop.js) para que no
    // tenga que volver a escribirlo.
    `🛒 Para hacer tu pedido, ingresa aquí:\nhttps://web-pi-fawn-48.vercel.app?tel=${phone}`,
  ]
  // Solo se muestra algo de un pedido si todavía está sin finalizar — un
  // pedido completado o cancelado no tiene nada que consultar ni modificar,
  // y tampoco tiene sentido pedirle un comprobante de pago.
  if (activeOrder && UNFINISHED_STATUSES.includes(activeOrder.status)) {
    const numero = String(activeOrder.order_number).padStart(4, '0')
    const trackUrl = `https://web-pi-fawn-48.vercel.app/track.html?t=${activeOrder.tracking_token}`
    partes.push(`📦 Ver el estado de tu pedido #${numero}:\n${trackUrl}`)
    if (MODIFIABLE_STATUSES.includes(activeOrder.status)) {
      partes.push(`✏️ Modificar tu pedido #${numero}:\n${trackUrl}&accion=modificar`)
    }
    partes.push('📸 Si necesitas enviar el comprobante de tu pago, puedes hacerlo por aquí mismo.')
  }
  await sendWhatsAppMessage(phone, partes.join('\n\n'))
}

// Métodos que se cobran en bolívares (según tasa configurada en el panel),
// a diferencia de Zelle/Efectivo que son en USD. Se detecta por nombre porque
// "payment_methods" no tiene un campo de moneda — si se agregan más métodos
// en bolívares, sumar su patrón aquí.
function isPaymentMethodInBs(paymentMethod: string): boolean {
  return /pago\s*m[oó]vil/i.test(paymentMethod)
}

async function getPastelvenVesRate(): Promise<number> {
  const supabase = getPastelvenSupabase()
  const { data } = await supabase.from('currency_rates').select('rate').eq('code', 'VES').maybeSingle()
  return Number(data?.rate ?? 0)
}

async function getAromasVesRate(): Promise<number> {
  const supabase = getAromasSupabase()
  const { data } = await supabase.from('aromas_currency_rates').select('rate').eq('code', 'VES').maybeSingle()
  return Number(data?.rate ?? 0)
}

function formatBs(amountUsd: number, rate: number): string {
  return (amountUsd * rate).toLocaleString('es-VE', { minimumFractionDigits: 2, maximumFractionDigits: 2 })
}

async function findPendingPastelvenOrder(phone: string): Promise<{ id: number; order_number: number; total: number } | null> {
  const supabase = getPastelvenSupabase()
  const { data } = await supabase
    .from('orders')
    .select('id, order_number, total, status')
    .eq('customer_phone', phone)
    // Cualquier pedido SIN FINALIZAR puede tener saldo pendiente por cobrar
    // (ej. tras aprobar una modificación que sube el total, o tras fijar el
    // costo de delivery) — no solo los recién creados ('recibido' /
    // 'procesando_pago'). Restringir a esos dos dejaba al bot sin responder
    // cuando llegaba un comprobante para un pedido ya 'en_preparacion'.
    .in('status', UNFINISHED_STATUSES)
    .order('created_at', { ascending: false })
  if (!data || data.length === 0) return null
  // Si el cliente tiene varios pedidos esperando pago, un comprobante nuevo
  // es mucho más probable que sea para completar un pago YA iniciado
  // ("procesando_pago") que para un pedido recién creado al que ni siquiera
  // se le ha pedido comprobante todavía — evita adjuntarlo al pedido
  // equivocado solo por ser el más reciente.
  const enProceso = data.find((o) => o.status === 'procesando_pago')
  return enProceso ?? data[0]
}

interface PastelvenActiveOrder {
  id: number
  order_number: number
  status: string
  tracking_token: string
}

// El pedido MÁS RECIENTE del cliente (cualquier estatus, incluso ya
// finalizado) — se usa para armar el link directo de seguimiento/modificación
// en sendPastelvenMenu.
async function getPastelvenActiveOrder(phone: string): Promise<PastelvenActiveOrder | null> {
  const supabase = getPastelvenSupabase()
  const { data: order } = await supabase
    .from('orders')
    .select('id, order_number, status, tracking_token')
    .eq('customer_phone', phone)
    .order('created_at', { ascending: false })
    .limit(1)
    .maybeSingle()
  return order ?? null
}

// Estatus en los que un pedido cuenta como "sin finalizar" — los usa
// findPendingPastelvenOrder para saber a qué pedido adjuntar un comprobante
// de pago que llegue por WhatsApp.
const UNFINISHED_STATUSES = ['recibido', 'procesando_pago', 'en_preparacion', 'preparado', 'listo_retiro', 'en_camino']

// Si hay una modificación aprobada con saldo a favor del cliente y sin datos
// de reembolso todavía, su próximo mensaje de texto se guarda tal cual como
// esos datos (ver processPastelvenMessage) — sin necesidad de IA.
async function getPastelvenPendingRefund(orderId: number): Promise<boolean> {
  const supabase = getPastelvenSupabase()
  const { data } = await supabase
    .from('order_modifications')
    .select('id')
    .eq('order_id', orderId)
    .eq('status', 'aprobado')
    .lt('amount_diff', -0.01)
    .is('refund_info', null)
    .order('resolved_at', { ascending: false })
    .limit(1)
    .maybeSingle()
  return !!data
}

async function registrarDatosReembolsoPastelven(
  orderNumber: number,
  datosReembolso: string,
  phone: string,
): Promise<{ exito: boolean; mensaje: string }> {
  const supabase = getPastelvenSupabase()
  const { data: order } = await supabase
    .from('orders')
    .select('id')
    .eq('order_number', orderNumber)
    .eq('customer_phone', phone)
    .maybeSingle()
  if (!order) {
    return { exito: false, mensaje: 'No encontré ese pedido asociado a tu número.' }
  }
  const { data: mod } = await supabase
    .from('order_modifications')
    .select('id')
    .eq('order_id', order.id)
    .eq('status', 'aprobado')
    .lt('amount_diff', -0.01)
    .is('refund_info', null)
    .order('resolved_at', { ascending: false })
    .limit(1)
    .maybeSingle()
  if (!mod) {
    return { exito: false, mensaje: 'No encontré un reembolso pendiente por registrar para ese pedido.' }
  }
  const { error } = await supabase.from('order_modifications').update({ refund_info: datosReembolso }).eq('id', mod.id)
  if (error) {
    console.error('Error guardando datos de reembolso Pastelven:', error)
    return { exito: false, mensaje: 'No pude guardar esos datos. Intenta de nuevo.' }
  }
  return { exito: true, mensaje: 'Datos de reembolso guardados.' }
}

function arrayBufferToBase64(buffer: ArrayBuffer): string {
  const bytes = new Uint8Array(buffer)
  let binary = ''
  const chunkSize = 0x8000
  for (let i = 0; i < bytes.length; i += chunkSize) {
    binary += String.fromCharCode(...bytes.subarray(i, i + chunkSize))
  }
  return btoa(binary)
}

// Lee el monto y la moneda de la captura del comprobante (transferencia,
// Pago Móvil, Zelle, Binance/USDT, etc.) usando visión de Claude — solo para
// PRELLENAR el monto en el panel; el admin sigue aprobando el pago a mano.
// USDT se trata como USD 1:1 por ser una stablecoin, no hay tasa aparte.
async function extraerMontoComprobante(imageBuffer: ArrayBuffer, mimeType: string): Promise<{ amount: number; currency: 'USD' | 'VES' } | null> {
  try {
    const base64 = arrayBufferToBase64(imageBuffer)
    const res = await fetch('https://api.anthropic.com/v1/messages', {
      method: 'POST',
      headers: { 'x-api-key': CLAUDE_API_KEY, 'anthropic-version': '2023-06-01', 'content-type': 'application/json' },
      body: JSON.stringify({
        model: 'claude-haiku-4-5-20251001',
        max_tokens: 200,
        messages: [{
          role: 'user',
          content: [
            { type: 'image', source: { type: 'base64', media_type: mimeType, data: base64 } },
            {
              type: 'text',
              text: 'Esta imagen es (o podría ser) un comprobante de pago venezolano: transferencia bancaria, Pago Móvil, Zelle, o un envío de Binance/USDT. Extrae el MONTO pagado y su MONEDA. Trata USDT como USD (son equivalentes 1:1). Responde ÚNICAMENTE con JSON válido, sin texto adicional ni explicación, con este formato exacto: {"amount": <número>, "currency": "USD"} o {"amount": <número>, "currency": "VES"}. Si la imagen no es un comprobante de pago o no puedes leer el monto con certeza, responde exactamente {"amount": null, "currency": null}.',
            },
          ],
        }],
      }),
    })
    const data = await res.json()
    const text = data.content?.find((b: any) => b.type === 'text')?.text ?? ''
    const match = text.match(/\{[\s\S]*?\}/)
    if (!match) return null
    const parsed = JSON.parse(match[0])
    if (typeof parsed.amount !== 'number' || !(parsed.amount > 0)) return null
    if (parsed.currency !== 'USD' && parsed.currency !== 'VES') return null
    return { amount: parsed.amount, currency: parsed.currency }
  } catch (e) {
    console.error('Error extrayendo monto del comprobante:', e)
    return null
  }
}

// Comprime a máx. 800px de ancho + JPEG calidad 80 antes de subir — un
// comprobante de pago no necesita resolución de foto, solo que el monto y la
// referencia se lean bien, y esto reduce ~75-90% el peso (930KB → ~200KB en
// las pruebas reales), lo que evita llenar el storage gratis de Supabase en
// pocas semanas a buen volumen de pedidos.
async function compressPaymentProof(imageBuffer: ArrayBuffer): Promise<Uint8Array> {
  try {
    const decoded = await decodeImage(new Uint8Array(imageBuffer))
    // Un GIF animado decodifica como Frame[]; un comprobante nunca lo es, pero
    // por robustez se toma el primer cuadro si llegara a pasar.
    const frame: any = Array.isArray(decoded) ? decoded[0] : decoded
    const maxWidth = 800
    if (frame.width > maxWidth) {
      const ratio = maxWidth / frame.width
      frame.resize(maxWidth, Math.round(frame.height * ratio))
    }
    return await frame.encodeJPEG(80)
  } catch (e) {
    console.error('Error comprimiendo comprobante, se sube sin comprimir:', e)
    return new Uint8Array(imageBuffer)
  }
}

async function uploadPastelvenPaymentProof(imageBuffer: ArrayBuffer, mimeType: string, orderNumber: number): Promise<string | null> {
  const supabase = getPastelvenSupabase()
  const compressed = await compressPaymentProof(imageBuffer)
  const fileName = `order_${orderNumber}_${Date.now()}.jpg`
  const { error } = await supabase.storage.from('payment-proofs').upload(fileName, compressed, { contentType: 'image/jpeg', upsert: true })
  if (error) { console.error('Error subiendo comprobante:', error); return null }
  const { data } = supabase.storage.from('payment-proofs').getPublicUrl(fileName)
  return data.publicUrl
}

// Se guarda como una fila de "order_payments" (soporta varios pagos por
// pedido, ej. pagos fraccionados) en vez de sobreescribir un único campo del
// pedido. Si Claude pudo leer el monto del comprobante (parámetro
// "extracted"), se usa ESE monto — solo para prellenar, el admin lo sigue
// aprobando/corrigiendo a mano desde el panel. Si no se pudo leer, se cae de
// vuelta al comportamiento anterior: asumir que cubre el SALDO PENDIENTE
// (total - lo ya aprobado), nunca el total completo del pedido de nuevo.
async function attachPastelvenPaymentProof(
  orderId: number,
  url: string,
  extracted: { amount: number; currency: 'USD' | 'VES' } | null,
): Promise<{ amountUsd: number; totalDue: number; remainingAfter: number; paymentMethod: string }> {
  const supabase = getPastelvenSupabase()
  const [{ data: order }, { data: payments }, vesRate] = await Promise.all([
    supabase.from('orders').select('total, delivery_fee, payment_method').eq('id', orderId).single(),
    supabase.from('order_payments').select('amount, currency, status').eq('order_id', orderId),
    getPastelvenVesRate(),
  ])
  const toUsd = (amount: number, currency: string) => (currency === 'VES' && vesRate > 0 ? Number(amount) / vesRate : Number(amount))
  const paidSoFar = (payments ?? [])
    .filter((p) => p.status === 'aprobado')
    .reduce((sum, p) => sum + toUsd(p.amount, p.currency), 0)
  const totalDue = Number(order?.total ?? 0) + Number(order?.delivery_fee ?? 0)
  const remaining = Math.max(totalDue - paidSoFar, 0.01)

  const amount = extracted?.amount ?? remaining
  const currency = extracted?.currency ?? 'USD'

  await supabase.from('order_payments').insert({
    order_id: orderId,
    amount,
    currency,
    proof_url: url,
    payment_date: new Date().toISOString(),
    status: 'pendiente',
  })
  await supabase.from('orders').update({ status: 'procesando_pago' }).eq('id', orderId)

  const remainingAfter = Math.max(remaining - toUsd(amount, currency), 0)
  return { amountUsd: toUsd(amount, currency), totalDue, remainingAfter, paymentMethod: order?.payment_method ?? '' }
}

// ── Pastelven: procesamiento de mensaje ──────────────────────────────────────

async function processPastelvenMessage(message: any, from: string, historyMessages: any[]) {
  // Comprobante de pago: si el cliente envía una foto y tiene un pedido
  // esperando comprobante, se adjunta ahí y NO pasa por Claude.
  if (message.type === 'image' && message.image?.id) {
    const pending = await findPendingPastelvenOrder(from)
    if (pending) {
      try {
        const mediaUrl = await getWhatsAppMediaUrl(message.image.id)
        const imageBuffer = await downloadWhatsAppAudio(mediaUrl)
        const mimeType = message.image.mime_type ?? 'image/jpeg'
        const [url, extracted] = await Promise.all([
          uploadPastelvenPaymentProof(imageBuffer, mimeType, pending.order_number),
          extraerMontoComprobante(imageBuffer, mimeType),
        ])
        if (url) {
          const { remainingAfter, paymentMethod } = await attachPastelvenPaymentProof(pending.id, url, extracted)
          const numero = String(pending.order_number).padStart(4, '0')
          let texto = `📸 ¡Recibimos el comprobante de tu pedido #${numero}! Estamos verificando el pago, te avisamos apenas esté confirmado.`
          // Solo un aviso informativo del saldo que leyó la IA en el comprobante —
          // NO es una aprobación, el admin sigue confirmando el pago desde el panel.
          if (remainingAfter > 0.01) {
            const restanteTexto = isPaymentMethodInBs(paymentMethod)
              ? `Bs ${formatBs(remainingAfter, await getPastelvenVesRate())}`
              : `$${remainingAfter.toFixed(2)}`
            texto += `\n\n⚠️ Notamos que el comprobante no cubre el total del pedido — quedaría un saldo pendiente de *${restanteTexto}*. Puedes enviar el comprobante del restante para completar tu pedido.`
          }
          await sendWhatsAppMessage(from, texto)
        } else {
          await sendWhatsAppMessage(from, 'No pude procesar la imagen del comprobante. ¿Puedes intentar enviarla de nuevo?')
        }
      } catch (e) {
        console.error('Error procesando comprobante Pastelven:', e)
        await sendWhatsAppMessage(from, 'No pude procesar la imagen del comprobante. ¿Puedes intentar enviarla de nuevo?')
      }
      return
    }
  }

  const userText = message.text?.body ?? ''
  const lowerText = userText.toLowerCase().trim()
  if (lowerText === 'cambiar' || lowerText === 'salir' || lowerText === 'menu principal') {
    await saveSession(from, [], null, null, null)
    await sendAppSelector(from)
    return
  }

  // Cualquier otro tipo de mensaje (ubicación, sticker, un botón viejo de
  // antes de este cambio, etc.) no tiene a dónde ir — se ignora en silencio.
  if (!userText) return

  // Si el cliente tiene un reembolso pendiente de datos (por una
  // modificación aprobada con saldo a favor), su próximo mensaje de texto
  // se guarda tal cual como esos datos — sin IA de por medio, ya se le avisó
  // el monto por WhatsApp cuando se aprobó.
  const activeOrder = await getPastelvenActiveOrder(from)
  if (activeOrder) {
    const pendingRefund = await getPastelvenPendingRefund(activeOrder.id)
    if (pendingRefund) {
      const result = await registrarDatosReembolsoPastelven(activeOrder.order_number, userText, from)
      await sendWhatsAppMessage(from, result.exito
        ? '✅ Datos de reembolso recibidos, gracias. Nuestro equipo procesará el reembolso a la brevedad.'
        : result.mensaje)
      await saveSession(from, [], 'pastelven', null, null)
      return
    }
  }

  // Pedir, modificar o consultar el estado de un pedido se hace todo desde
  // la tienda en línea — el bot ya no conversa para eso (ver sendPastelvenMenu).
  await sendPastelvenMenu(from)
  await saveSession(from, [], 'pastelven', null, null)
}

// ── Pizzería Aromas ───────────────────────────────────────────────────────────
// Mismo patrón que Pastelven: el bot no toma el pedido conversando — solo
// manda el link a la tienda en línea y atiende comprobantes de pago. Sin
// order_payments/order_modifications (eso quedó como posible mejora futura,
// no es parte de este primer alcance).

async function getAromasActiveOrder(phone: string): Promise<{ id: number; order_number: number; status: string; tracking_token: string } | null> {
  const supabase = getAromasSupabase()
  const { data: order } = await supabase
    .from('aromas_orders')
    .select('id, order_number, status, tracking_token')
    .eq('customer_phone', phone)
    .order('created_at', { ascending: false })
    .limit(1)
    .maybeSingle()
  return order ?? null
}

const AROMAS_UNFINISHED_STATUSES = ['recibido', 'procesando_pago', 'en_preparacion', 'preparado', 'listo_retiro', 'en_camino']

async function findPendingAromasOrder(phone: string): Promise<{ id: number; order_number: number } | null> {
  const supabase = getAromasSupabase()
  const { data } = await supabase
    .from('aromas_orders')
    .select('id, order_number, status')
    .eq('customer_phone', phone)
    .in('status', AROMAS_UNFINISHED_STATUSES)
    .order('created_at', { ascending: false })
  if (!data || data.length === 0) return null
  const enProceso = data.find((o) => o.status === 'procesando_pago')
  return enProceso ?? data[0]
}

const AROMAS_MODIFIABLE_STATUSES = ['recibido', 'procesando_pago', 'en_preparacion']

async function sendAromasMenu(phone: string) {
  const activeOrder = await getAromasActiveOrder(phone)
  const partes = [
    'Bienvenido a *Pizzería Aromas* 🍕',
    `🛒 Para hacer tu pedido, ingresa aquí:\n${AROMAS_WEB_URL}?tel=${phone}`,
  ]
  if (activeOrder && AROMAS_UNFINISHED_STATUSES.includes(activeOrder.status)) {
    const numero = String(activeOrder.order_number).padStart(4, '0')
    const trackUrl = `${AROMAS_WEB_URL}/track.html?t=${activeOrder.tracking_token}`
    partes.push(`📦 Ver el estado de tu pedido #${numero}:\n${trackUrl}`)
    if (AROMAS_MODIFIABLE_STATUSES.includes(activeOrder.status)) {
      partes.push(`✏️ Modificar tu pedido #${numero}:\n${trackUrl}&accion=modificar`)
    }
    partes.push('📸 Si necesitas enviar el comprobante de tu pago, puedes hacerlo por aquí mismo.')
  }
  await sendWhatsAppMessage(phone, partes.join('\n\n'))
}

async function uploadAromasPaymentProof(imageBuffer: ArrayBuffer, mimeType: string, orderNumber: number): Promise<string | null> {
  const supabase = getAromasSupabase()
  const compressed = await compressPaymentProof(imageBuffer)
  const fileName = `aromas_order_${orderNumber}_${Date.now()}.jpg`
  const { error } = await supabase.storage.from('payment-proofs').upload(fileName, compressed, { contentType: 'image/jpeg', upsert: true })
  if (error) { console.error('Error subiendo comprobante Aromas:', error); return null }
  const { data } = supabase.storage.from('payment-proofs').getPublicUrl(fileName)
  return data.publicUrl
}

// Igual que attachPastelvenPaymentProof: guarda el comprobante como una fila
// de aromas_order_payments (soporta pagos fraccionados en distintas monedas)
// en vez de sobreescribir un único campo del pedido. Si Claude pudo leer el
// monto del comprobante (parámetro "extracted"), se usa ESE monto — solo para
// prellenar, el admin lo sigue aprobando/corrigiendo a mano desde el panel.
async function attachAromasPaymentProof(
  orderId: number,
  url: string,
  extracted: { amount: number; currency: 'USD' | 'VES' } | null,
): Promise<{ remainingAfter: number; paymentMethod: string }> {
  const supabase = getAromasSupabase()
  const [{ data: order }, { data: payments }, vesRate] = await Promise.all([
    supabase.from('aromas_orders').select('total, delivery_fee, payment_method').eq('id', orderId).single(),
    supabase.from('aromas_order_payments').select('amount, currency, status').eq('order_id', orderId),
    getAromasVesRate(),
  ])
  const toUsd = (amount: number, currency: string) => (currency === 'VES' && vesRate > 0 ? Number(amount) / vesRate : Number(amount))
  const paidSoFar = (payments ?? [])
    .filter((p) => p.status === 'aprobado')
    .reduce((sum, p) => sum + toUsd(p.amount, p.currency), 0)
  const totalDue = Number(order?.total ?? 0) + Number(order?.delivery_fee ?? 0)
  const remaining = Math.max(totalDue - paidSoFar, 0.01)

  const amount = extracted?.amount ?? remaining
  const currency = extracted?.currency ?? 'USD'

  await supabase.from('aromas_order_payments').insert({
    order_id: orderId,
    amount,
    currency,
    proof_url: url,
    payment_date: new Date().toISOString(),
    status: 'pendiente',
  })
  await supabase.from('aromas_orders').update({ status: 'procesando_pago' }).eq('id', orderId)

  const remainingAfter = Math.max(remaining - toUsd(amount, currency), 0)
  return { remainingAfter, paymentMethod: order?.payment_method ?? '' }
}

async function getAromasPendingRefund(orderId: number): Promise<boolean> {
  const supabase = getAromasSupabase()
  const { data } = await supabase
    .from('aromas_order_modifications')
    .select('id')
    .eq('order_id', orderId)
    .eq('status', 'aprobado')
    .lt('amount_diff', -0.01)
    .is('refund_info', null)
    .order('resolved_at', { ascending: false })
    .limit(1)
    .maybeSingle()
  return !!data
}

async function registrarDatosReembolsoAromas(
  orderNumber: number,
  datosReembolso: string,
  phone: string,
): Promise<{ exito: boolean; mensaje: string }> {
  const supabase = getAromasSupabase()
  const { data: order } = await supabase
    .from('aromas_orders')
    .select('id')
    .eq('order_number', orderNumber)
    .eq('customer_phone', phone)
    .maybeSingle()
  if (!order) {
    return { exito: false, mensaje: 'No encontré ese pedido asociado a tu número.' }
  }
  const { data: mod } = await supabase
    .from('aromas_order_modifications')
    .select('id')
    .eq('order_id', order.id)
    .eq('status', 'aprobado')
    .lt('amount_diff', -0.01)
    .is('refund_info', null)
    .order('resolved_at', { ascending: false })
    .limit(1)
    .maybeSingle()
  if (!mod) {
    return { exito: false, mensaje: 'No encontré un reembolso pendiente por registrar para ese pedido.' }
  }
  const { error } = await supabase.from('aromas_order_modifications').update({ refund_info: datosReembolso }).eq('id', mod.id)
  if (error) {
    console.error('Error guardando datos de reembolso Aromas:', error)
    return { exito: false, mensaje: 'No pude guardar esos datos. Intenta de nuevo.' }
  }
  return { exito: true, mensaje: 'Datos de reembolso guardados.' }
}

async function processAromasMessage(message: any, from: string, historyMessages: any[]) {
  if (message.type === 'image' && message.image?.id) {
    const pending = await findPendingAromasOrder(from)
    if (pending) {
      try {
        const mediaUrl = await getWhatsAppMediaUrl(message.image.id)
        const imageBuffer = await downloadWhatsAppAudio(mediaUrl)
        const mimeType = message.image.mime_type ?? 'image/jpeg'
        const [url, extracted] = await Promise.all([
          uploadAromasPaymentProof(imageBuffer, mimeType, pending.order_number),
          extraerMontoComprobante(imageBuffer, mimeType),
        ])
        const numero = String(pending.order_number).padStart(4, '0')
        if (url) {
          const { remainingAfter, paymentMethod } = await attachAromasPaymentProof(pending.id, url, extracted)
          let texto = `📸 ¡Recibimos el comprobante de tu pedido #${numero}! Estamos verificando el pago, te avisamos apenas esté confirmado.`
          if (remainingAfter > 0.01) {
            const restanteTexto = isPaymentMethodInBs(paymentMethod)
              ? `Bs ${formatBs(remainingAfter, await getAromasVesRate())}`
              : `$${remainingAfter.toFixed(2)}`
            texto += `\n\n⚠️ Notamos que el comprobante no cubre el total del pedido — quedaría un saldo pendiente de *${restanteTexto}*. Puedes enviar el comprobante del restante para completar tu pedido.`
          }
          await sendWhatsAppMessage(from, texto)
        } else {
          await sendWhatsAppMessage(from, 'No pude procesar la imagen del comprobante. ¿Puedes intentar enviarla de nuevo?')
        }
      } catch (e) {
        console.error('Error procesando comprobante Aromas:', e)
        await sendWhatsAppMessage(from, 'No pude procesar la imagen del comprobante. ¿Puedes intentar enviarla de nuevo?')
      }
      return
    }
  }

  const userText = message.text?.body ?? ''
  const lowerText = userText.toLowerCase().trim()
  if (lowerText === 'cambiar' || lowerText === 'salir' || lowerText === 'menu principal') {
    await saveSession(from, [], null, null, null)
    await sendAppSelector(from)
    return
  }
  if (!userText) return

  const activeOrder = await getAromasActiveOrder(from)
  if (activeOrder) {
    const pendingRefund = await getAromasPendingRefund(activeOrder.id)
    if (pendingRefund) {
      const result = await registrarDatosReembolsoAromas(activeOrder.order_number, userText, from)
      await sendWhatsAppMessage(from, result.exito
        ? '✅ Datos de reembolso recibidos, gracias. Nuestro equipo procesará el reembolso a la brevedad.'
        : result.mensaje)
      await saveSession(from, [], 'aromas', null, null)
      return
    }
  }

  await sendAromasMenu(from)
  await saveSession(from, [], 'aromas', null, null)
}

// ── Router principal ──────────────────────────────────────────────────────────

async function processMessage(message: any) {
  const from    = message.from
  const session = await loadSession(from)
  let { mode } = session

  // ── Keywords globales (funcionan desde cualquier modo) ────────────────────
  if (message.type === 'text') {
    const rawText = (message.text?.body ?? '').toLowerCase().trim()

    // Resetear al selector de apps
    if (rawText === 'menu' || rawText === 'menú' || rawText === '/menu' || rawText === 'inicio') {
      await saveSession(from, [], null, null, null)
      await sendAppSelector(from)
      return
    }

    // Ir directo a Citas Médicas
    if (rawText === 'citas' || rawText === 'citas médicas' || rawText === 'citas medicas') {
      try {
        const patient = await findPatientByPhone(from)
        if (!patient) {
          await sendWhatsAppMessage(from, '❌ Tu número no está registrado en *Citas Médicas*.\n\nContacta al administrador para registrarte.')
          return
        }
        const name = `${patient.name} ${patient.lastname}`
        await saveSession(from, [], 'citas_medicas', patient.id, name)
        await sendCitasMenu(from, name)
      } catch (e) {
        console.error('keyword citas error:', e)
        await sendWhatsAppMessage(from, '⚠️ Error al conectar con Citas Médicas. Intenta de nuevo.')
      }
      return
    }

    // Ir directo a Inventario
    if (rawText === 'inventario') {
      const userId = await getUserIdForPhone(from)
      if (!userId) { await sendUnregisteredWelcome(from); return }
      await saveSession(from, [], 'inventario', null, null)
      await processInventarioMessage({ from, type: 'text', text: { body: 'hola' } } as any, from, [])
      return
    }

    // Ir directo a Pastelven
    if (rawText === 'pastelven') {
      await saveSession(from, [], 'pastelven', null, null)
      await sendPastelvenMenu(from)
      return
    }

    // Ir directo a Pizzería Aromas
    if (rawText === 'aromas' || rawText === 'pizza' || rawText === 'pizzeria aromas' || rawText === 'pizzería aromas') {
      await saveSession(from, [], 'aromas', null, null)
      await sendAromasMenu(from)
      return
    }
  }

  // Extraer ID de botón/lista (para detectar selección de modo)
  let btnId = ''
  if (message.type === 'interactive') {
    const ia = message.interactive
    btnId = ia?.button_reply?.id ?? ia?.list_reply?.id ?? ''
  }

  // ── Selección de aplicación ────────────────────────────────────────────────
  if (btnId === 'mode_citas') {
    try {
      const patient = await findPatientByPhone(from)
      if (!patient) {
        await sendWhatsAppMessage(
          from,
          '❌ Tu número no está registrado en *Citas Médicas*.\n\nContacta al administrador para registrarte.',
        )
        return
      }
      const name = `${patient.name} ${patient.lastname}`
      await saveSession(from, [], 'citas_medicas', patient.id, name)
      await sendCitasMenu(from, name)
    } catch (e) {
      console.error('mode_citas error:', e)
      await sendWhatsAppMessage(from, '⚠️ Error al conectar con Citas Médicas. Intenta de nuevo en un momento.')
    }
    return
  }

  if (btnId === 'mode_inventario') {
    const userId = await getUserIdForPhone(from)
    if (!userId) {
      await sendUnregisteredWelcome(from)
      return
    }
    await saveSession(from, [], 'inventario', null, null)
    // Pasar un saludo para que Claude muestre el menú principal de Inventario
    await processInventarioMessage({ from, type: 'text', text: { body: 'hola' } } as any, from, [])
    return
  }

  if (btnId === 'mode_pastelven') {
    await saveSession(from, [], 'pastelven', null, null)
    await sendPastelvenMenu(from)
    return
  }

  if (btnId === 'mode_aromas') {
    await saveSession(from, [], 'aromas', null, null)
    await sendAromasMenu(from)
    return
  }

  // ── Sin modo: mostrar selector ─────────────────────────────────────────────
  if (!mode) {
    await sendAppSelector(from)
    return
  }

  // ── Ruta por modo ──────────────────────────────────────────────────────────
  if (mode === 'citas_medicas') {
    await processCitasMedicasMessage(message, from, session)
    return
  }

  if (mode === 'pastelven') {
    await processPastelvenMessage(message, from, session.messages)
    return
  }

  if (mode === 'aromas') {
    await processAromasMessage(message, from, session.messages)
    return
  }

  // mode === 'inventario'
  await processInventarioMessage(message, from, session.messages)
}

// ── Servidor ──────────────────────────────────────────────────────────────────

serve(async (req: Request) => {
  if (req.method === 'GET') {
    const url       = new URL(req.url)
    const mode      = url.searchParams.get('hub.mode')
    const token     = url.searchParams.get('hub.verify_token')
    const challenge = url.searchParams.get('hub.challenge')
    if (mode === 'subscribe' && token === VERIFY_TOKEN) return new Response(challenge, { status: 200 })
    return new Response('Forbidden', { status: 403 })
  }

  if (req.method === 'OPTIONS') return new Response('ok', { headers: corsHeaders })

  if (req.method === 'POST') {
    const body = await req.json().catch(() => null)
    if (!body) return new Response('ok', { status: 200 })

    const message = body.entry?.[0]?.changes?.[0]?.value?.messages?.[0]
    if (!message) return new Response('ok', { status: 200 })
    await Promise.all([
      processMessage(message).catch(console.error),
      cleanOldSessions().catch(console.error),
    ])
    return new Response('ok', { status: 200 })
  }

  return new Response('Method not allowed', { status: 405 })
})
