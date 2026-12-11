// Lee un RIF (foto o PDF) y devuelve solo tres datos: número de RIF, razón social y domicilio fiscal.
// Usa solo Google Gemini (capa gratuita, secreto GEMINI_API_KEY) -- sin IA de pago.
// Solo responde a usuarios con sesión iniciada (verify_jwt) y no guarda nada.
import { serve } from 'https://deno.land/std@0.168.0/http/server.ts'

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
}
const json = (b: unknown, status = 200) =>
  new Response(JSON.stringify(b), { status, headers: { ...cors, 'Content-Type': 'application/json' } })

const TYPES = ['image/jpeg', 'image/png', 'image/webp', 'application/pdf']
const clean0 = (v: unknown) => String(v ?? '').replace(/\s+/g, ' ').trim()
const PROMPT = 'Este documento debería ser un Registro Único de Información Fiscal (RIF) de Venezuela. Copia exactamente lo impreso: el número de RIF, el nombre o razón social y el domicilio fiscal. No inventes ni corrijas nada; si un dato no se lee con claridad, déjalo vacío. Si el documento no es un RIF, devuelve es_rif=false.'
const SCHEMA = {
  type: 'OBJECT',
  properties: {
    es_rif: { type: 'BOOLEAN', description: 'true solo si el documento es un RIF venezolano (SENIAT)' },
    rif: { type: 'STRING', description: 'Número de RIF con formato J-12345678-9 (letra, 8 dígitos, guion, dígito verificador)' },
    razon_social: { type: 'STRING', description: 'Nombre o razón social del contribuyente, tal como está impreso' },
    domicilio_fiscal: { type: 'STRING', description: 'Domicilio fiscal completo, tal como está impreso' },
  },
  required: ['es_rif'],
}
type RifData = { es_rif: boolean; rif: string; razon_social: string; domicilio_fiscal: string }

// Se prueban varios modelos porque a veces uno está saturado y, sobre todo, porque un modelo puede identificar el
// RIF pero dejar el nombre o la dirección en blanco (letra más chica que el número de RIF): en vez de quedarse con
// el primero que responda, se sigue probando (con lo que queda de tiempo) hasta completar los 3 datos o agotar la
// lista. "gemini-3-flash-preview" va de último: en los logs de diciembre siempre agota los 8 s y aborta.
const GEMINI_MODELS = ['gemini-3.5-flash-lite', 'gemini-flash-lite-latest', 'gemini-flash-latest', 'gemini-3.5-flash', 'gemini-3.6-flash', 'gemini-3-flash-preview']
const TIME_BUDGET_MS = 28_000 // el cliente Flutter espera hasta 35s; se deja margen

async function geminiCall(key: string, model: string, parts: unknown[]): Promise<RifData | null> {
  const ctrl = new AbortController()
  const timer = setTimeout(() => ctrl.abort(), 8000) // no dejar que un modelo lento consuma todo el tiempo
  try {
    const res = await fetch(`https://generativelanguage.googleapis.com/v1beta/models/${model}:generateContent?key=${key}`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({
        contents: [{ role: 'user', parts }],
        generationConfig: { temperature: 0, responseMimeType: 'application/json', responseSchema: SCHEMA },
      }),
      signal: ctrl.signal,
    })
    const out = await res.json()
    if (!res.ok) { console.log(`extract-rif: gemini ${model} -> ${res.status} ${JSON.stringify(out).slice(0, 200)}`); return null }
    const cand = out?.candidates?.[0]
    const raw = (cand?.content?.parts ?? []).map((p: { text?: string }) => p.text ?? '').join('')
    const r = JSON.parse(raw || '{}')
    return { es_rif: r.es_rif === true, rif: clean0(r.rif).toUpperCase(), razon_social: clean0(r.razon_social), domicilio_fiscal: clean0(r.domicilio_fiscal) }
  } catch (e) {
    console.log(`extract-rif: gemini ${model} -> ${String(e)}`)
    return null
  } finally {
    clearTimeout(timer)
  }
}

const complete = (r: RifData) => r.es_rif && r.rif && r.razon_social && r.domicilio_fiscal

serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors })
  try {
    const gkey = Deno.env.get('GEMINI_API_KEY')
    if (!gkey) return json({ error: 'sin_clave' }, 500)
    const { data, mediaType } = await req.json()
    if (!data || !TYPES.includes(mediaType)) return json({ error: 'archivo_invalido' }, 400)
    if (String(data).length > 7_500_000) return json({ error: 'muy_grande' }, 413)
    const parts = [{ inline_data: { mime_type: mediaType, data } }, { text: PROMPT }]

    const override = Deno.env.get('GEMINI_MODEL')
    const models = override ? [override, ...GEMINI_MODELS.filter((m) => m !== override)] : GEMINI_MODELS
    let best: RifData | null = null
    const start = Date.now()
    for (const model of models) {
      if (best && complete(best)) break
      if (Date.now() - start > TIME_BUDGET_MS) break
      const r = await geminiCall(gkey, model, parts)
      if (!r) continue
      if (!best) { best = r; continue }
      // se queda con lo que ya tenía y completa lo que falte con esta nueva lectura
      if (!best.rif && r.rif) best.rif = r.rif
      if (!best.razon_social && r.razon_social) best.razon_social = r.razon_social
      if (!best.domicilio_fiscal && r.domicilio_fiscal) best.domicilio_fiscal = r.domicilio_fiscal
      best.es_rif = best.es_rif || r.es_rif
    }
    if (!best) return json({ error: 'ia', detail: 'gemini no disponible' }, 502)
    return json(best)
  } catch (e) {
    return json({ error: String(e) }, 500)
  }
})
