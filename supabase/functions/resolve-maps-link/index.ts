// Extrae las coordenadas de un enlace de Google Maps (incluidos los cortos: maps.app.goo.gl/…, goo.gl/maps/…).
// El navegador no puede seguir esos enlaces por CORS, por eso se resuelven aquí. Solo se aceptan enlaces de Google.
// Entrada: { url }  ·  Salida: { lat, lng, place? } o { error }
import { serve } from 'https://deno.land/std@0.168.0/http/server.ts'

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
}
const json = (b: unknown, status = 200) =>
  new Response(JSON.stringify(b), { status, headers: { ...cors, 'Content-Type': 'application/json' } })

const okHost = (h: string) =>
  h === 'goo.gl' || h.endsWith('.goo.gl') || h === 'g.co' || h === 'google.com' || h.endsWith('.google.com') ||
  /^(www\.)?google\.[a-z.]{2,6}$/.test(h)

// El pin exacto (!3d…!4d…) es más fiel que el centro del mapa (@lat,lng,zoom).
function coordsFrom(text: string): { lat: number; lng: number } | null {
  const pats = [
    /!3d(-?\d+\.\d+)!4d(-?\d+\.\d+)/,
    /[?&](?:q|ll|query|destination|center|daddr)=(-?\d+\.\d+)(?:,|%2C)\s*(-?\d+\.\d+)/,
    /@(-?\d+\.\d+),(-?\d+\.\d+)/,
    /\[null,null,(-?\d+\.\d+),(-?\d+\.\d+)\]/,
  ]
  for (const p of pats) {
    const m = text.match(p)
    if (m) {
      const lat = Number(m[1]), lng = Number(m[2])
      if (lat >= -90 && lat <= 90 && lng >= -180 && lng <= 180) return { lat, lng }
    }
  }
  return null
}

serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors })
  try {
    const { url } = await req.json()
    let u: URL
    try {
      u = new URL(String(url ?? '').trim())
    } catch {
      return json({ error: 'El enlace no es válido' }, 400)
    }
    if (!['http:', 'https:'].includes(u.protocol) || !okHost(u.hostname.toLowerCase())) {
      return json({ error: 'Solo se aceptan enlaces de Google Maps' }, 400)
    }
    const res = await fetch(u.toString(), {
      redirect: 'follow',
      headers: {
        'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120 Safari/537.36',
        'Accept-Language': 'es',
      },
    })
    const finalUrl = res.url
    const fromUrl = coordsFrom(decodeURIComponent(finalUrl)) ?? coordsFrom(finalUrl)
    let c = fromUrl
    if (!c) {
      const body = (await res.text()).slice(0, 400000)
      c = coordsFrom(body)
    }
    if (!c) return json({ error: 'No se encontraron coordenadas en ese enlace' }, 404)
    const place = decodeURIComponent(finalUrl).match(/\/maps\/place\/([^/@]+)/)?.[1]?.replace(/\+/g, ' ')
    return json({ lat: c.lat, lng: c.lng, place: place ?? null })
  } catch (e) {
    return json({ error: `No se pudo abrir el enlace: ${(e as Error).message}` }, 500)
  }
})
