// Lee una factura de proveedor (PDF, imagen o el texto de un Excel/CSV/TXT) y devuelve sus renglones:
// código, nombre, cantidad y costo unitario. Usa primero Google Gemini (capa gratuita, secreto GEMINI_API_KEY) y, si no está o falla, Anthropic (secreto CLAUDE_API_KEY
// (opcional: INVOICE_MODEL). Solo responde a usuarios con sesión iniciada (verify_jwt) y no guarda nada.
import { serve } from 'https://deno.land/std@0.168.0/http/server.ts'

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
}
const json = (b: unknown, status = 200) =>
  new Response(JSON.stringify(b), { status, headers: { ...cors, 'Content-Type': 'application/json' } })

const TYPES = ['image/jpeg', 'image/png', 'image/webp', 'application/pdf']

// Gemini (capa gratuita): se prueban varios modelos porque a veces uno está saturado. Secretos: GEMINI_API_KEY, opcional GEMINI_MODEL.
const GEMINI_MODELS = ['gemini-3.5-flash', 'gemini-3.6-flash', 'gemini-3-flash-preview', 'gemini-3.5-flash-lite', 'gemini-flash-lite-latest', 'gemini-flash-latest']
async function geminiRead(key: string, parts: unknown[], schema: unknown): Promise<{ r: Record<string, unknown>; truncated: boolean } | null> {
  const models = [Deno.env.get('GEMINI_MODEL') ?? GEMINI_MODELS[0], ...GEMINI_MODELS]
  for (const model of models) {
    try {
      const res = await fetch(`https://generativelanguage.googleapis.com/v1beta/models/${model}:generateContent?key=${key}`, {
        method: 'POST',
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify({
          contents: [{ role: 'user', parts }],
          generationConfig: { temperature: 0, responseMimeType: 'application/json', responseSchema: schema },
        }),
      })
      const out = await res.json()
      if (!res.ok) continue
      const cand = out?.candidates?.[0]
      const raw = (cand?.content?.parts ?? []).map((p: { text?: string }) => p.text ?? '').join('')
      return { r: JSON.parse(raw || '{}'), truncated: cand?.finishReason === 'MAX_TOKENS' }
    } catch (_) { /* siguiente modelo */ }
  }
  return null
}

serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors })
  try {
    const key = Deno.env.get('CLAUDE_API_KEY')
    const gkey = Deno.env.get('GEMINI_API_KEY')
    if (!key && !gkey) return json({ error: 'sin_clave' }, 500)
    const { data, mediaType, text } = await req.json()

    let block: unknown
    if (typeof text === 'string' && text.trim()) {
      block = { type: 'text', text: 'CONTENIDO DEL ARCHIVO (columnas separadas por tabulador):\n' + text.slice(0, 180_000) }
    } else if (data && TYPES.includes(mediaType)) {
      if (String(data).length > 9_000_000) return json({ error: 'muy_grande' }, 413)
      block = mediaType === 'application/pdf'
        ? { type: 'document', source: { type: 'base64', media_type: 'application/pdf', data } }
        : { type: 'image', source: { type: 'base64', media_type: mediaType, data } }
    } else {
      return json({ error: 'archivo_invalido' }, 400)
    }

    if (gkey) {
      const parts: unknown[] = []
      if (typeof text === 'string' && text.trim()) parts.push({ text: 'CONTENIDO DEL ARCHIVO (columnas separadas por tabulador):\n' + text.slice(0, 180_000) })
      else parts.push({ inline_data: { mime_type: mediaType, data } })
      parts.push({ text: 'Esta es una factura o lista de productos de un proveedor. Extrae TODOS los renglones de productos, en el orden en que aparecen, sin omitir ninguno. Copia exactamente el código y el nombre tal como están escritos (no los corrijas ni los traduzcas). La cantidad es el número de unidades; el costo es el precio por unidad: si solo viene el total del renglón, divídelo entre la cantidad. Los números van sin símbolos ni separadores de miles (punto como decimal). No incluyas totales, subtotales, impuestos ni fletes como productos. Si el documento no es una factura o lista de productos, devuelve es_factura=false e items vacío.' })
      const g = await geminiRead(gkey, parts, {
        type: 'OBJECT',
        properties: {
          es_factura: { type: 'BOOLEAN', description: 'true si el documento contiene una lista de productos con cantidades y precios' },
          numero_factura: { type: 'STRING', description: 'Número de factura o prefactura si aparece' },
          proveedor: { type: 'STRING', description: 'Nombre del proveedor si aparece' },
          items: {
            type: 'ARRAY',
            items: {
              type: 'OBJECT',
              properties: {
                codigo: { type: 'STRING', description: 'Código, SKU o referencia del producto tal como está impreso; vacío si no hay' },
                nombre: { type: 'STRING', description: 'Descripción o nombre del producto tal como está impreso' },
                cantidad: { type: 'NUMBER', description: 'Cantidad de unidades' },
                costo: { type: 'NUMBER', description: 'Precio o costo por UNIDAD (no el total del renglón); 0 si no aparece' },
              },
              required: ['nombre', 'cantidad'],
            },
          },
        },
        required: ['es_factura', 'items'],
      })
      if (g) {
        const cl = (v: unknown) => String(v ?? '').replace(/\s+/g, ' ').trim()
        const nm = (v: unknown) => { const n = Number(v); return Number.isFinite(n) ? n : 0 }
        const its = (Array.isArray(g.r.items) ? g.r.items : []).map((i: Record<string, unknown>) => ({ codigo: cl(i.codigo), nombre: cl(i.nombre), cantidad: nm(i.cantidad), costo: nm(i.costo) }))
          .filter((i: { nombre: string; codigo: string; cantidad: number }) => (i.nombre || i.codigo) && i.cantidad > 0)
        return json({ es_factura: g.r.es_factura === true && its.length > 0, numero_factura: cl(g.r.numero_factura), proveedor: cl(g.r.proveedor), truncated: g.truncated, items: its })
      }
      if (!key) return json({ error: 'ia', detail: 'gemini no disponible' }, 502)
    }
    const res = await fetch('https://api.anthropic.com/v1/messages', {
      method: 'POST',
      headers: { 'x-api-key': key ?? '', 'anthropic-version': '2023-06-01', 'content-type': 'application/json' },
      body: JSON.stringify({
        model: Deno.env.get('INVOICE_MODEL') ?? 'claude-haiku-4-5-20251001',
        max_tokens: 16000,
        tools: [{
          name: 'registrar_factura',
          description: 'Registra los renglones de la factura del proveedor',
          input_schema: {
            type: 'object',
            properties: {
              es_factura: { type: 'boolean', description: 'true si el documento contiene una lista de productos con cantidades y precios' },
              numero_factura: { type: 'string', description: 'Número de factura o prefactura si aparece' },
              proveedor: { type: 'string', description: 'Nombre del proveedor si aparece' },
              items: {
                type: 'array',
                items: {
                  type: 'object',
                  properties: {
                    codigo: { type: 'string', description: 'Código, SKU o referencia del producto tal como está impreso; vacío si no hay' },
                    nombre: { type: 'string', description: 'Descripción o nombre del producto tal como está impreso' },
                    cantidad: { type: 'number', description: 'Cantidad de unidades' },
                    costo: { type: 'number', description: 'Precio o costo por UNIDAD (no el total del renglón); 0 si no aparece' },
                  },
                  required: ['nombre', 'cantidad'],
                },
              },
            },
            required: ['es_factura', 'items'],
          },
        }],
        tool_choice: { type: 'tool', name: 'registrar_factura' },
        messages: [{
          role: 'user',
          content: [
            block,
            { type: 'text', text: 'Esta es una factura o lista de productos de un proveedor. Extrae TODOS los renglones de productos, en el orden en que aparecen, sin omitir ninguno. Copia exactamente el código y el nombre tal como están escritos (no los corrijas ni los traduzcas). La cantidad es el número de unidades; el costo es el precio por unidad: si solo viene el total del renglón, divídelo entre la cantidad. Los números van sin símbolos ni separadores de miles (punto como decimal). No incluyas totales, subtotales, impuestos ni fletes como productos. Si el documento no es una factura o lista de productos, devuelve es_factura=false e items vacío.' },
          ],
        }],
      }),
    })
    const out = await res.json()
    if (!res.ok) return json({ error: 'ia', detail: out?.error?.message ?? res.status }, 502)
    const tool = (out.content ?? []).find((c: { type: string }) => c.type === 'tool_use')
    const r = tool?.input ?? {}
    const clean = (s: unknown) => String(s ?? '').replace(/\s+/g, ' ').trim()
    const num = (v: unknown) => {
      const n = Number(v)
      return Number.isFinite(n) ? n : 0
    }
    const items = (Array.isArray(r.items) ? r.items : []).map((i: Record<string, unknown>) => ({
      codigo: clean(i.codigo),
      nombre: clean(i.nombre),
      cantidad: num(i.cantidad),
      costo: num(i.costo),
    })).filter((i: { nombre: string; codigo: string; cantidad: number }) => (i.nombre || i.codigo) && i.cantidad > 0)
    return json({
      es_factura: r.es_factura === true && items.length > 0,
      numero_factura: clean(r.numero_factura),
      proveedor: clean(r.proveedor),
      truncated: out.stop_reason === 'max_tokens',
      items,
    })
  } catch (e) {
    return json({ error: String(e) }, 500)
  }
})
