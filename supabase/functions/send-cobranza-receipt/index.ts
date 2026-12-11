// Envía "Cobranza recibida" (PDF adjunto) por correo. Sin `recipients` va solo al cliente (envío automático al
// confirmar un pago); con `recipients` quien lo envía elige: cliente, vendedor y/u otros correos.
// Cada destinatario recibe su propio correo (no se ven entre sí). Con `preview: true` solo devuelve los correos
// disponibles (cliente y vendedor) para mostrarlos en el diálogo.
// Requiere el secreto RESEND_API_KEY y un dominio verificado en Resend (remitente en COBRANZA_FROM_EMAIL).
import { serve } from 'https://deno.land/std@0.168.0/http/server.ts'
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2'

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
}
const json = (b: unknown, status = 200) =>
  new Response(JSON.stringify(b), { status, headers: { ...cors, 'Content-Type': 'application/json' } })
const esc = (s: string) => s.replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]!))
const EMAIL_RE = /^[^\s@<>"]+@[^\s@<>"]+\.[^\s@<>"]{2,}$/

serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors })
  try {
    const { pagoId, pdfBase64, companyName, filename, preview, recipients } = await req.json()
    if (!pagoId || (!preview && !pdfBase64)) return json({ error: 'faltan datos' }, 400)

    const url = Deno.env.get('SUPABASE_URL')!
    // Una sola consulta (con el acceso de quien llama): comprueba que puede ver el pago y trae cliente, vendedor y datos del pago
    const userClient = createClient(url, Deno.env.get('SUPABASE_ANON_KEY')!, {
      global: { headers: { Authorization: req.headers.get('Authorization') ?? '' } },
    })
    const { data: info, error: vErr } = await userClient.rpc('get_cobranza_email_targets', { p_pago_id: Number(pagoId) })
    if (vErr || !info) return json({ error: 'no autorizado' }, 403)
    const client = info.client ?? {}
    const clientEmail = String(client.email ?? '').trim()
    const sellerEmail = String(info.seller?.email ?? '').trim()
    const pago = { ...info.pago, client_name: client.name ?? '', seller_name: info.seller?.name ?? '' }

    if (preview) {
      return json({
        client: { name: client.name ?? '', email: clientEmail },
        seller: { name: info.seller?.name ?? '', email: sellerEmail },
      })
    }

    if (!['recibido', 'confirmado', 'por_confirmar', 'en_transito'].includes(pago.status)) {
      return json({ sent: false, reason: 'estado' })
    }

    // Destinatarios: sin `recipients`, solo el cliente (comportamiento automático de siempre)
    type Dest = { to: string; kind: 'client' | 'seller' | 'extra' }
    const dests: Dest[] = []
    if (!recipients) {
      if (!clientEmail) return json({ sent: false, reason: 'sin_correo' })
      dests.push({ to: clientEmail, kind: 'client' })
    } else {
      if (recipients.client) {
        if (!clientEmail) return json({ sent: false, reason: 'sin_correo' })
        dests.push({ to: clientEmail, kind: 'client' })
      }
      if (recipients.seller) {
        if (!sellerEmail) return json({ sent: false, reason: 'sin_correo_vendedor' })
        dests.push({ to: sellerEmail, kind: 'seller' })
      }
      const extra = (Array.isArray(recipients.extra) ? recipients.extra : []).map((e: unknown) => String(e).trim().toLowerCase()).filter(Boolean)
      if (extra.length > 5) return json({ sent: false, reason: 'demasiados' })
      for (const e of extra) {
        if (!EMAIL_RE.test(e)) return json({ sent: false, reason: 'correo_invalido', detail: e })
        dests.push({ to: e, kind: 'extra' })
      }
      if (dests.length === 0) return json({ sent: false, reason: 'sin_destinatarios' })
    }
    // sin repetidos
    const seen = new Set<string>()
    const unique = dests.filter((d) => (seen.has(d.to.toLowerCase()) ? false : (seen.add(d.to.toLowerCase()), true)))

    const company = (companyName ?? '').toString().replace(/[<>]/g, '').trim() || 'Diservenca'
    const from = `${company} <${Deno.env.get('COBRANZA_FROM_EMAIL') ?? 'cobranza@diservenca.com'}>`
    // Resumen del pago para el cuerpo del correo
    const methods: Record<string, string> = {
      efectivo: 'Efectivo', zelle: 'Zelle', binance_pay: 'Binance Pay', transferencia_ves: 'Transferencia en Bs',
      bancolombia: 'Bancolombia', saldo_favor: 'Saldo a favor', otro: 'Otro',
    }
    const nf = (n: number) => Number(n).toLocaleString('es-VE', { minimumFractionDigits: 2, maximumFractionDigits: 2 })
    const amountTxt = pago.currency === 'VES' ? `Bs. ${nf(pago.amount)}` : pago.currency === 'COP' ? `COP $${nf(pago.amount)}` : `$${nf(pago.amount)}`
    const facturas = ((pago.invoices ?? []) as { sale_number?: number }[]).map((i) => `#${i.sale_number ?? ''}`).join(', ') || (pago.sale_number ? `#${pago.sale_number}` : '')
    const rows: [string, string][] = [
      ['Cliente', String(client?.name ?? pago.client_name ?? '')],
      ['Método', methods[pago.method] ?? String(pago.method ?? '')],
      ['Monto', amountTxt],
      ...(facturas ? [['Facturas', facturas] as [string, string]] : []),
      ...(pago.reference ? [['Referencia', String(pago.reference)] as [string, string]] : []),
    ]
    const rowsHtml = rows.map(([k, v]) => `<tr><td style="padding:8px 14px;color:#7A4A20;font-size:13px;">${esc(k)}</td><td style="padding:8px 14px;text-align:right;font-weight:bold;color:#111;font-size:14px;">${esc(v)}</td></tr>`).join('')
    const buildHtml = (kind: Dest['kind']) => {
      const hello = kind === 'client'
        ? `<p style="color:#111;margin:0 0 8px;">Hola <strong>${esc(client?.name ?? '')}</strong>,</p>
    <p style="color:#555;margin:0 0 18px;line-height:1.5;">Recibimos tu pago. Adjuntamos el comprobante en PDF con las facturas que cubre, el método y el detalle.</p>`
        : `<p style="color:#555;margin:0 0 18px;line-height:1.5;">Te enviamos el comprobante de cobranza de <strong>${esc(client?.name ?? '')}</strong>. Adjuntamos el PDF con las facturas que cubre, el método y el detalle.</p>`
      // Paleta de Diservenca: naranja #E96B10 / #C4560A, tinte #FCEBDD, texto #111
      return `<!DOCTYPE html><html lang="es"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><meta name="color-scheme" content="light only"><meta name="supported-color-schemes" content="light only"><style>:root{color-scheme:light only;supported-color-schemes:light only}</style></head><body bgcolor="#f5f5f5" style="margin:0;background:#f5f5f5;font-family:Arial,sans-serif;padding:24px;">
<div style="max-width:560px;margin:auto;background:#ffffff;border-radius:12px;overflow:hidden;">
  <div style="height:6px;background:#E96B10;"></div>
  <div style="padding:28px 32px;">
    <div style="text-align:center;margin-bottom:20px;"><img src="https://app.diservenca.com/logo-mail-white.png" alt="${esc(company)}" width="280" style="width:280px;max-width:100%;height:auto;" /></div>
    <h2 style="color:#C4560A;margin:0 0 12px;">Cobranza recibida</h2>
    ${hello}
    <table style="width:100%;border-collapse:collapse;background:#FCEBDD;border-radius:8px;">${rowsHtml}</table>
    <p style="color:#999;font-size:12px;text-align:center;margin:24px 0 0;">${esc(company)} · Calidad y servicio</p>
  </div>
</div></body></html>`
    }

    // todos los correos salen al mismo tiempo
    const results: { to: string; kind: string; ok: boolean; detail?: string }[] = await Promise.all(
      unique.map(async (d) => {
        const res = await fetch('https://api.resend.com/emails', {
          method: 'POST',
          headers: { Authorization: `Bearer ${Deno.env.get('RESEND_API_KEY')}`, 'Content-Type': 'application/json' },
          body: JSON.stringify({
            from, to: [d.to], subject: `Cobranza recibida - ${company}`, html: buildHtml(d.kind),
            attachments: [{ filename: filename || 'cobranza.pdf', content: pdfBase64 }],
          }),
        })
        return { to: d.to, kind: d.kind, ok: res.ok, detail: res.ok ? undefined : await res.text() }
      }),
    )
    const anyOk = results.some((r) => r.ok)
    if (!anyOk) return json({ sent: false, reason: 'resend', results }, 502)
    return json({ sent: true, results })
  } catch (e) {
    return json({ error: String(e) }, 500)
  }
})
