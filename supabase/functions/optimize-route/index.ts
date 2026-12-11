// Calcula el mejor orden de las paradas de una ruta: sale del almacén y recorre todas las paradas
// minimizando el tiempo de manejo POR CALLES (OSRM sobre datos de OpenStreetMap). Si el servicio de calles no
// responde, usa la distancia en línea recta y lo avisa (method: 'recta').
// Entrada: { warehouseId, pedidoIds[] }. Solo Oficina/administrador (lo valida la base de datos).
import { serve } from 'https://deno.land/std@0.168.0/http/server.ts'
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2'
import { haversineKm, optimize, pathCost, type Matrix } from './algo.ts'

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
}
const json = (b: unknown, status = 200) =>
  new Response(JSON.stringify(b), { status, headers: { ...cors, 'Content-Type': 'application/json' } })

const OSRM = Deno.env.get('OSRM_URL') ?? 'https://router.project-osrm.org'
const AVG_KMH_FALLBACK = 30 // solo si no hay servicio de calles: velocidad urbana promedio

serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors })
  try {
    const { warehouseId, pedidoIds } = await req.json()
    if (!warehouseId || !Array.isArray(pedidoIds) || pedidoIds.length === 0) return json({ error: 'faltan datos' }, 400)
    if (pedidoIds.length > 40) return json({ error: 'demasiadas paradas' }, 400)

    const userClient = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_ANON_KEY')!, {
      global: { headers: { Authorization: req.headers.get('Authorization') ?? '' } },
    })
    const [wh, co] = await Promise.all([
      userClient.rpc('get_role_warehouses'),
      userClient.rpc('get_role_pedidos_coords', { p_ids: pedidoIds.map(Number) }),
    ])
    if (wh.error || co.error) return json({ error: 'no autorizado' }, 403)
    const warehouse = (wh.data ?? []).find((w: any) => Number(w.id) === Number(warehouseId))
    if (!warehouse) return json({ error: 'almacén no encontrado' }, 404)
    const rows = (co.data ?? []) as { pedido_id: number; client_name: string; lat: number | null; lng: number | null }[]
    if (rows.length === 0) return json({ error: 'no autorizado' }, 403)

    // Las paradas sin coordenadas no se pueden calcular: van al final, en el orden recibido
    const located = rows.filter((r) => r.lat != null && r.lng != null)
    const noCoords = rows.filter((r) => r.lat == null || r.lng == null).map((r) => Number(r.pedido_id))
    const pts: [number, number][] = [[warehouse.lat, warehouse.lng], ...located.map((r) => [r.lat!, r.lng!] as [number, number])]

    // Matrices de tiempo (segundos) y distancia (metros) entre todos los puntos: una sola consulta
    let dur: Matrix
    let dist: Matrix
    let method: 'calles' | 'recta' = 'calles'
    try {
      const coords = pts.map((p) => `${p[1]},${p[0]}`).join(';')
      const ctl = new AbortController()
      const timer = setTimeout(() => ctl.abort(), 9000)
      const r = await fetch(`${OSRM}/table/v1/driving/${coords}?annotations=duration,distance`, { signal: ctl.signal })
      clearTimeout(timer)
      const d = await r.json()
      if (!r.ok || d.code !== 'Ok' || !d.durations || !d.distances) throw new Error('osrm')
      // un tramo sin camino (null) se castiga con un costo enorme para que nunca se elija
      dur = d.durations.map((row: (number | null)[]) => row.map((x) => (x == null ? 1e9 : x)))
      dist = d.distances.map((row: (number | null)[]) => row.map((x) => (x == null ? 1e9 : x)))
    } catch (_) {
      method = 'recta'
      dist = pts.map((a) => pts.map((b) => haversineKm(a, b) * 1000))
      dur = dist.map((row) => row.map((m) => (m / 1000 / AVG_KMH_FALLBACK) * 3600))
    }

    const { order, nn, exact } = optimize(dur)
    const totals = (o: number[]) => {
      let prev = 0
      let m = 0
      for (const i of o) {
        m += dist[prev][i]
        prev = i
      }
      return { km: Math.round(m / 100) / 10, min: Math.round(pathCost(dur, o) / 60) }
    }
    const legs: Record<string, { km: number; min: number }> = {}
    const stops: { pedido_id: number; client_name: string; km: number; min: number }[] = []
    let prev = 0
    for (const i of order) {
      const r = located[i - 1]
      const leg = { km: Math.round(dist[prev][i] / 100) / 10, min: Math.round(dur[prev][i] / 60) }
      legs[String(r.pedido_id)] = leg
      stops.push({ pedido_id: Number(r.pedido_id), client_name: r.client_name, ...leg })
      prev = i
    }
    const best = totals(order)
    const base = totals(nn)
    return json({
      method,
      exact,
      order: [...stops.map((s) => s.pedido_id), ...noCoords],
      stops,
      noCoords,
      total: best,
      nn: { ...base, order: nn.map((i) => Number(located[i - 1].pedido_id)) },
      saved: { km: Math.round((base.km - best.km) * 10) / 10, min: base.min - best.min },
      route_info: { method, exact, total: best, nn: base, legs },
    })
  } catch (e) {
    return json({ error: String(e) }, 500)
  }
})
