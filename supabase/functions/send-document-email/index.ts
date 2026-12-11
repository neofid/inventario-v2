// Envía por correo un documento en PDF (hoy: comprobante de venta) al cliente, al vendedor y/u otros correos.
// Cada destinatario recibe su propio correo (no se ven entre sí). Con la paleta y el logo de Diservenca.
// Requiere RESEND_API_KEY y el dominio verificado en Resend. Remitente: DOCS_FROM_EMAIL (por defecto cobranza@diservenca.com).
import { serve } from 'https://deno.land/std@0.168.0/http/server.ts'
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2'

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
}
const json = (b: unknown, status = 200) =>
  new Response(JSON.stringify(b), { status, headers: { ...cors, 'Content-Type': 'application/json' } })
const esc = (s: string) => String(s).replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]!))
const EMAIL_RE = /^[^\s@<>"]+@[^\s@<>"]+\.[^\s@<>"]{2,}$/

serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors })
  try {
    const { docType, movementIds, pdfBase64, filename, companyName, docTitle, summary, recipients } = await req.json()
    if (docType !== 'venta' && docType !== 'general') return json({ error: 'tipo de documento no soportado' }, 400)
    if (!pdfBase64 || String(pdfBase64).length > 14_000_000) return json({ error: 'faltan datos' }, 400)
    if (docType === 'venta' && (!Array.isArray(movementIds) || movementIds.length === 0)) return json({ error: 'faltan datos' }, 400)

    // Una consulta con el acceso de quien llama: comprueba el permiso y trae cliente y vendedor
    const userClient = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_ANON_KEY')!, {
      global: { headers: { Authorization: req.headers.get('Authorization') ?? '' } },
    })
    let client: { name?: string; email?: string } = {}
    let clientEmail = ''
    let sellerEmail = ''
    if (docType === 'venta') {
      const { data: info, error } = await userClient.rpc('get_sale_email_targets', { p_ids: movementIds.map(Number) })
      if (error || !info) return json({ error: 'no autorizado' }, 403)
      client = info.client ?? {}
      clientEmail = String(client.email ?? '').trim()
      sellerEmail = String(info.seller?.email ?? '').trim()
    } else {
      // documento general (listados, comprobantes): solo se envía a los correos que se escriben; hace falta tener sesión
      const { data: u, error } = await userClient.auth.getUser()
      if (error || !u?.user) return json({ error: 'no autorizado' }, 401)
    }

    type Dest = { to: string; kind: 'client' | 'seller' | 'extra' }
    const dests: Dest[] = []
    const r = recipients ?? (docType === 'venta' ? { client: true } : {})
    if (docType === 'venta' && r.client) {
      if (!clientEmail) return json({ sent: false, reason: 'sin_correo' })
      dests.push({ to: clientEmail, kind: 'client' })
    }
    if (docType === 'venta' && r.seller) {
      if (!sellerEmail) return json({ sent: false, reason: 'sin_correo_vendedor' })
      dests.push({ to: sellerEmail, kind: 'seller' })
    }
    const extra = (Array.isArray(r.extra) ? r.extra : []).map((e: unknown) => String(e).trim().toLowerCase()).filter(Boolean)
    if (extra.length > 5) return json({ sent: false, reason: 'demasiados' })
    for (const e of extra) {
      if (!EMAIL_RE.test(e)) return json({ sent: false, reason: 'correo_invalido', detail: e })
      dests.push({ to: e, kind: 'extra' })
    }
    if (dests.length === 0) return json({ sent: false, reason: 'sin_destinatarios' })
    const seen = new Set<string>()
    const unique = dests.filter((d) => (seen.has(d.to.toLowerCase()) ? false : (seen.add(d.to.toLowerCase()), true)))

    const company = String(companyName ?? '').replace(/[<>]/g, '').trim() || 'Diservenca'
    const title = String(docTitle ?? 'Comprobante de venta').slice(0, 120)
    const from = `${company} <${Deno.env.get('DOCS_FROM_EMAIL') ?? 'cobranza@diservenca.com'}>`
    const rows: [string, string][] = Array.isArray(summary)
      ? summary.slice(0, 8).filter((x: unknown) => Array.isArray(x) && x.length === 2).map((x: string[]) => [String(x[0]).slice(0, 40), String(x[1]).slice(0, 120)])
      : []
    const rowsHtml = rows.map(([k, v]) => `<tr><td style="padding:8px 14px;color:#7A4A20;font-size:13px;">${esc(k)}</td><td style="padding:8px 14px;text-align:right;font-weight:bold;color:#111;font-size:14px;">${esc(v)}</td></tr>`).join('')
    const buildHtml = (kind: Dest['kind']) => {
      const hello = kind === 'client'
        ? `<p style="color:#111;margin:0 0 8px;">Hola <strong>${esc(client.name ?? '')}</strong>,</p>
    <p style="color:#555;margin:0 0 18px;line-height:1.5;">Te enviamos tu ${esc(title.toLowerCase())}. Lo encuentras adjunto en PDF.</p>`
        : `<p style="color:#555;margin:0 0 18px;line-height:1.5;">Te enviamos el ${esc(title.toLowerCase())}${client.name ? ` de <strong>${esc(client.name)}</strong>` : ''}. Lo encuentras adjunto en PDF.</p>`
      // Paleta de Diservenca: naranja #E96B10 / #C4560A, tinte #FCEBDD, texto #111
      return `<!DOCTYPE html><html lang="es"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><meta name="color-scheme" content="light only"><meta name="supported-color-schemes" content="light only"><style>:root{color-scheme:light only;supported-color-schemes:light only}</style></head><body bgcolor="#f5f5f5" style="margin:0;background:#f5f5f5;font-family:Arial,sans-serif;padding:24px;">
<div style="max-width:560px;margin:auto;background:#ffffff;border-radius:12px;overflow:hidden;">
  <div style="height:6px;background:#E96B10;"></div>
  <div style="padding:28px 32px;">
    <div style="text-align:center;margin-bottom:20px;"><img src="https://app.diservenca.com/logo-mail-white.png" alt="${esc(company)}" width="280" style="width:280px;max-width:100%;height:auto;" /></div>
    <h2 style="color:#C4560A;margin:0 0 12px;">${esc(title)}</h2>
    ${hello}
    ${rowsHtml ? `<table style="width:100%;border-collapse:collapse;background:#FCEBDD;border-radius:8px;">${rowsHtml}</table>` : ''}
    <p style="color:#999;font-size:12px;text-align:center;margin:24px 0 0;">${esc(company)} · Calidad y servicio</p>
  </div>
</div></body></html>`
    }

    // todos los correos salen al mismo tiempo
    const results = await Promise.all(
      unique.map(async (d) => {
        const res = await fetch('https://api.resend.com/emails', {
          method: 'POST',
          headers: { Authorization: `Bearer ${Deno.env.get('RESEND_API_KEY')}`, 'Content-Type': 'application/json' },
          body: JSON.stringify({
            from, to: [d.to], subject: `${title} - ${company}`, html: buildHtml(d.kind),
            attachments: [{ filename: filename || 'documento.pdf', content: pdfBase64 }],
          }),
        })
        return { to: d.to, kind: d.kind, ok: res.ok, detail: res.ok ? undefined : await res.text() }
      }),
    )
    if (!results.some((x) => x.ok)) return json({ sent: false, reason: 'resend', results }, 502)
    return json({ sent: true, results })
  } catch (e) {
    return json({ error: String(e) }, 500)
  }
})
