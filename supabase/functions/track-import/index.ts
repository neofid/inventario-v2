// Estado de una importación según su número de seguimiento (BL, contenedor o reserva), con Ship24.
//  - refresh=false: devuelve lo último guardado (no llama a Ship24, no gasta cupo).
//  - refresh=true: crea el rastreo en Ship24 la primera vez (cuenta como 1 envío del plan) y luego solo lo consulta.
// Requiere el secreto SHIP24_API_KEY. Solo responde a quien puede ver la importación.
import { serve } from 'https://deno.land/std@0.168.0/http/server.ts'
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2'

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
}
const json = (b: unknown, status = 200) =>
  new Response(JSON.stringify(b), { status, headers: { ...cors, 'Content-Type': 'application/json' } })

const API = 'https://api.ship24.com/public/v1'
const COURIERS: Record<string, string[]> = { Maersk: ['maersk'] }

// deno-lint-ignore no-explicit-any
function normalize(t: any, number: string) {
  const sh = t?.shipment ?? {}
  // deno-lint-ignore no-explicit-any
  const events = ((t?.events ?? []) as any[])
    .map((e) => ({
      at: e.occurrenceDatetime ?? null,
      text: String(e.status ?? e.statusCode ?? '').trim(),
      location: String(e.location ?? '').trim(),
      milestone: e.statusMilestone ?? null,
    }))
    .sort((a, b) => String(b.at ?? '').localeCompare(String(a.at ?? '')))
    .slice(0, 15)
  return {
    number,
    milestone: sh.statusMilestone ?? 'pending',
    eta: sh.delivery?.estimatedDeliveryDate ?? null,
    origin: sh.originCountryCode ?? null,
    destination: sh.destinationCountryCode ?? null,
    events,
  }
}

serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors })
  try {
    const { importId, refresh } = await req.json()
    if (!importId) return json({ error: 'falta_importacion' }, 400)
    const url = Deno.env.get('SUPABASE_URL')!
    const user = createClient(url, Deno.env.get('SUPABASE_ANON_KEY')!, { global: { headers: { Authorization: req.headers.get('Authorization') ?? '' } } })
    const { data: info, error: vErr } = await user.rpc('get_import', { p_id: Number(importId) })
    if (vErr || !info) return json({ error: 'no_autorizado' }, 403)

    const admin = createClient(url, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!)
    const { data: row } = await admin.from('imports').select('tracking_number, tracking_carrier, ship24_tracker_id, tracking_data, tracking_checked_at').eq('id', Number(importId)).single()
    const number = String(row?.tracking_number ?? '').trim()
    const cached = row?.tracking_data && row?.tracking_data.number === number ? row.tracking_data : null
    const base = { cached, checkedAt: row?.tracking_checked_at ?? null, number }

    if (!refresh) return json({ ...base, data: cached })
    if (!number) return json({ error: 'sin_numero' }, 400)
    const key = Deno.env.get('SHIP24_API_KEY')
    if (!key) return json({ error: 'sin_clave' }, 500)

    // pocas veces por hora: lo consultado hace menos de 10 min no se vuelve a pedir
    if (cached && row?.tracking_checked_at && Date.now() - new Date(row.tracking_checked_at).getTime() < 10 * 60 * 1000) {
      return json({ data: cached, checkedAt: row.tracking_checked_at, number, throttled: true })
    }

    const headers = { Authorization: `Bearer ${key}`, 'Content-Type': 'application/json' }
    let trackerId: string | null = cached ? (row?.ship24_tracker_id ?? null) : null
    let created = false
    // deno-lint-ignore no-explicit-any
    let tracking: any = null
    if (trackerId) {
      const r = await fetch(`${API}/trackers/${trackerId}/results`, { headers })
      const j = await r.json()
      if (!r.ok) return json({ error: 'ship24', detail: j?.errors?.[0]?.message ?? r.status }, 502)
      tracking = j?.data?.trackings?.[0]
    } else {
      const courier = COURIERS[String(row?.tracking_carrier ?? '')]
      const r = await fetch(`${API}/trackers/track`, { method: 'POST', headers, body: JSON.stringify({ trackingNumber: number, ...(courier ? { courierCode: courier } : {}) }) })
      const j = await r.json()
      if (!r.ok) return json({ error: 'ship24', detail: j?.errors?.[0]?.message ?? r.status }, 502)
      tracking = j?.data?.trackings?.[0]
      trackerId = tracking?.tracker?.trackerId ?? null
      created = true
    }
    const data = normalize(tracking, number)
    const now = new Date().toISOString()
    await admin.from('imports').update({ ship24_tracker_id: trackerId, tracking_data: data, tracking_checked_at: now }).eq('id', Number(importId))
    return json({ data, checkedAt: now, number, created })
  } catch (e) {
    return json({ error: String(e) }, 500)
  }
})
