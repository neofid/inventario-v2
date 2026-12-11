// Lee una venta o pedido (PDF, imagen o el texto de un Excel/CSV/TXT) y devuelve sus datos: cliente, vendedor,
// forma de pago (contado/crédito), días y límite de crédito, y los renglones (código, nombre, cantidad, precio y monto).
// Usa primero Google Gemini (tiene capa gratuita; secreto GEMINI_API_KEY, opcional GEMINI_MODEL) y, si no está o falla,
// Anthropic (secreto CLAUDE_API_KEY, opcional INVOICE_MODEL). Solo responde a usuarios con sesión iniciada (verify_jwt)
// y no guarda nada: la app revisa lo leído con la persona antes de cargarlo a la venta.
import { serve } from 'https://deno.land/std@0.168.0/http/server.ts'

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
}
const json = (b: unknown, status = 200) =>
  new Response(JSON.stringify(b), { status, headers: { ...cors, 'Content-Type': 'application/json' } })

const TYPES = ['image/jpeg', 'image/png', 'image/webp', 'application/pdf']

const INSTRUCTIONS =
  'Este es un documento de venta o pedido. Extrae el cliente, el RIF, el vendedor, si es de contado o a crédito, los días y el límite de crédito si aparecen, y TODOS los renglones de productos en el orden en que aparecen, sin omitir ninguno. Copia exactamente los códigos y nombres tal como están escritos (no los corrijas ni los traduzcas). Los números van sin símbolos ni separadores de miles (punto como decimal). No incluyas totales, subtotales, impuestos ni fletes como productos. Si el documento no es una venta o lista de productos, devuelve es_venta=false e items vacío.'

const FIELD_DOCS = {
  es_venta: 'true si el documento contiene una lista de productos con cantidades (venta, pedido, factura o nota de entrega)',
  numero: 'Número de la venta, pedido o factura si aparece',
  cliente: 'Nombre o razón social del cliente si aparece',
  rif: 'RIF, cédula o documento de identidad del cliente si aparece',
  vendedor: 'Nombre del vendedor si aparece',
  fecha: 'Fecha del documento (de la venta o pedido) en formato AAAA-MM-DD si aparece; vacío si no',
  forma_pago: 'contado si dice contado o pagado de contado; credito si dice crédito o trae días de crédito; vacío si no se sabe',
  dias_credito: 'Días de crédito (plazo) si aparece; 0 si no',
  limite_credito: 'Límite o monto de crédito del cliente si aparece; 0 si no',
  descuento_pct: 'Porcentaje de descuento general si aparece; 0 si no',
  codigo: 'Código, SKU o referencia del producto tal como está impreso; vacío si no hay',
  nombre: 'Descripción o nombre del producto tal como está impreso',
  cantidad: 'Cantidad vendida',
  precio: 'Precio por unidad de venta tal como aparece (no el total del renglón); 0 si no aparece',
  monto: 'Monto o total del renglón si aparece; 0 si no',
}

type Reading = Record<string, unknown> & { items?: unknown; _truncated?: boolean }

async function readWithGemini(key: string, model: string, text: string | null, data: string | null, mediaType: string | null): Promise<Reading> {
  const parts: unknown[] = []
  if (text) parts.push({ text: 'CONTENIDO DEL ARCHIVO (columnas separadas por tabulador):\n' + text.slice(0, 180_000) })
  else parts.push({ inline_data: { mime_type: mediaType, data } })
  parts.push({ text: INSTRUCTIONS })
  const S = 'STRING', N = 'NUMBER'
  const res = await fetch(
    `https://generativelanguage.googleapis.com/v1beta/models/${model}:generateContent?key=${key}`,
    {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({
        contents: [{ role: 'user', parts }],
        generationConfig: {
          temperature: 0,
          responseMimeType: 'application/json',
          responseSchema: {
            type: 'OBJECT',
            properties: {
              es_venta: { type: 'BOOLEAN', description: FIELD_DOCS.es_venta },
              numero: { type: S, description: FIELD_DOCS.numero },
              cliente: { type: S, description: FIELD_DOCS.cliente },
              rif: { type: S, description: FIELD_DOCS.rif },
              vendedor: { type: S, description: FIELD_DOCS.vendedor },
              fecha: { type: S, description: FIELD_DOCS.fecha },
              forma_pago: { type: S, description: FIELD_DOCS.forma_pago },
              dias_credito: { type: N, description: FIELD_DOCS.dias_credito },
              limite_credito: { type: N, description: FIELD_DOCS.limite_credito },
              descuento_pct: { type: N, description: FIELD_DOCS.descuento_pct },
              items: {
                type: 'ARRAY',
                items: {
                  type: 'OBJECT',
                  properties: {
                    codigo: { type: S, description: FIELD_DOCS.codigo },
                    nombre: { type: S, description: FIELD_DOCS.nombre },
                    cantidad: { type: N, description: FIELD_DOCS.cantidad },
                    precio: { type: N, description: FIELD_DOCS.precio },
                    monto: { type: N, description: FIELD_DOCS.monto },
                  },
                  required: ['nombre', 'cantidad'],
                },
              },
            },
            required: ['es_venta', 'items'],
          },
        },
      }),
    },
  )
  const out = await res.json()
  if (!res.ok) throw new Error('gemini: ' + (out?.error?.message ?? res.status))
  const cand = out?.candidates?.[0]
  const raw = (cand?.content?.parts ?? []).map((p: { text?: string }) => p.text ?? '').join('')
  const r = JSON.parse(raw || '{}') as Reading
  r._truncated = cand?.finishReason === 'MAX_TOKENS'
  return r
}

async function readWithClaude(key: string, text: string | null, data: string | null, mediaType: string | null): Promise<Reading> {
  const block = text
    ? { type: 'text', text: 'CONTENIDO DEL ARCHIVO (columnas separadas por tabulador):\n' + text.slice(0, 180_000) }
    : mediaType === 'application/pdf'
    ? { type: 'document', source: { type: 'base64', media_type: 'application/pdf', data } }
    : { type: 'image', source: { type: 'base64', media_type: mediaType, data } }
  const res = await fetch('https://api.anthropic.com/v1/messages', {
    method: 'POST',
    headers: { 'x-api-key': key, 'anthropic-version': '2023-06-01', 'content-type': 'application/json' },
    body: JSON.stringify({
      model: Deno.env.get('INVOICE_MODEL') ?? 'claude-haiku-4-5-20251001',
      max_tokens: 16000,
      tools: [{
        name: 'registrar_venta',
        description: 'Registra los datos de la venta o pedido del documento',
        input_schema: {
          type: 'object',
          properties: {
            es_venta: { type: 'boolean', description: FIELD_DOCS.es_venta },
            numero: { type: 'string', description: FIELD_DOCS.numero },
            cliente: { type: 'string', description: FIELD_DOCS.cliente },
            rif: { type: 'string', description: FIELD_DOCS.rif },
            vendedor: { type: 'string', description: FIELD_DOCS.vendedor },
            fecha: { type: 'string', description: FIELD_DOCS.fecha },
            forma_pago: { type: 'string', description: FIELD_DOCS.forma_pago },
            dias_credito: { type: 'number', description: FIELD_DOCS.dias_credito },
            limite_credito: { type: 'number', description: FIELD_DOCS.limite_credito },
            descuento_pct: { type: 'number', description: FIELD_DOCS.descuento_pct },
            items: {
              type: 'array',
              items: {
                type: 'object',
                properties: {
                  codigo: { type: 'string', description: FIELD_DOCS.codigo },
                  nombre: { type: 'string', description: FIELD_DOCS.nombre },
                  cantidad: { type: 'number', description: FIELD_DOCS.cantidad },
                  precio: { type: 'number', description: FIELD_DOCS.precio },
                  monto: { type: 'number', description: FIELD_DOCS.monto },
                },
                required: ['nombre', 'cantidad'],
              },
            },
          },
          required: ['es_venta', 'items'],
        },
      }],
      tool_choice: { type: 'tool', name: 'registrar_venta' },
      messages: [{ role: 'user', content: [block, { type: 'text', text: INSTRUCTIONS }] }],
    }),
  })
  const out = await res.json()
  if (!res.ok) throw new Error('claude: ' + (out?.error?.message ?? res.status))
  const tool = (out.content ?? []).find((c: { type: string }) => c.type === 'tool_use')
  const r = (tool?.input ?? {}) as Reading
  r._truncated = out.stop_reason === 'max_tokens'
  return r
}

serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors })
  try {
    const gemini = Deno.env.get('GEMINI_API_KEY')
    const claude = Deno.env.get('CLAUDE_API_KEY')
    if (!gemini && !claude) return json({ error: 'sin_clave' }, 500)
    const { data, mediaType, text } = await req.json()

    let t: string | null = null
    let d: string | null = null
    let mt: string | null = null
    if (typeof text === 'string' && text.trim()) {
      t = text
    } else if (data && TYPES.includes(mediaType)) {
      if (String(data).length > 9_000_000) return json({ error: 'muy_grande' }, 413)
      d = data
      mt = mediaType
    } else {
      return json({ error: 'archivo_invalido' }, 400)
    }

    let r: Reading | null = null
    const errors: string[] = []
    if (gemini) {
      // varios modelos gratuitos y un reintento: si uno está saturado se prueba con otro
      const models = [Deno.env.get('GEMINI_MODEL') ?? 'gemini-3.5-flash', 'gemini-3.6-flash', 'gemini-3-flash-preview', 'gemini-3.5-flash-lite', 'gemini-flash-lite-latest', 'gemini-flash-latest']
      outer: for (const model of models) {
        for (let attempt = 0; attempt < 1; attempt++) {
          try {
            r = await readWithGemini(gemini, model, t, d, mt)
            break outer
          } catch (e) {
            errors.push(String(e))
            await new Promise((ok) => setTimeout(ok, 500))
          }
        }
      }
    }
    if (!r && claude) {
      try {
        r = await readWithClaude(claude, t, d, mt)
      } catch (e) {
        errors.push(String(e))
      }
    }
    if (!r) return json({ error: 'ia', detail: errors.join(' | ') }, 502)

    const clean = (s: unknown) => String(s ?? '').replace(/\s+/g, ' ').trim()
    const num = (v: unknown) => {
      const n = Number(v)
      return Number.isFinite(n) ? n : 0
    }
    const items = (Array.isArray(r.items) ? r.items : []).map((i: Record<string, unknown>) => ({
      codigo: clean(i.codigo),
      nombre: clean(i.nombre),
      cantidad: num(i.cantidad),
      precio: num(i.precio),
      monto: num(i.monto),
    })).filter((i: { nombre: string; codigo: string; cantidad: number }) => (i.nombre || i.codigo) && i.cantidad > 0)
    const pago = clean(r.forma_pago).toLowerCase()
    return json({
      es_venta: r.es_venta === true && items.length > 0,
      numero: clean(r.numero),
      cliente: clean(r.cliente),
      rif: clean(r.rif),
      vendedor: clean(r.vendedor),
      fecha: /^\d{4}-\d{2}-\d{2}$/.test(clean(r.fecha)) ? clean(r.fecha) : '',
      forma_pago: pago.startsWith('contado') ? 'contado' : pago.startsWith('cr') ? 'credito' : '',
      dias_credito: Math.round(num(r.dias_credito)),
      limite_credito: num(r.limite_credito),
      descuento_pct: num(r.descuento_pct),
      truncated: r._truncated === true,
      items,
    })
  } catch (e) {
    return json({ error: String(e) }, 500)
  }
})
