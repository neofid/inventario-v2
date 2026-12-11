// Envía una campaña de correo comercial (catálogo, productos nuevos u oferta) a los clientes de la audiencia elegida.
// Todo sale del módulo Correos: título, asunto, mensaje, productos y audiencia están guardados en la campaña.
// - Cada cliente recibe su propio correo, con el enlace para darse de baja (/baja/<token>); quien se dio de baja no entra.
// - `testTo`: envía solo una vista previa a esa dirección (no toca la campaña ni a los clientes).
// - MODO PRUEBA: mientras exista el secreto PEDIDOS_TEST_REDIRECT, el envío real NO sale a los clientes: se manda un único
//   correo a esa dirección con el aviso de a cuántos clientes habría llegado, y la campaña queda como "prueba".
// Requiere RESEND_API_KEY y el dominio verificado en Resend. Remitente: COMMERCIAL_FROM_EMAIL (por defecto ventas@diservenca.com).
import { serve } from 'https://deno.land/std@0.168.0/http/server.ts'
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2'

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
}
const json = (b: unknown, status = 200) =>
  new Response(JSON.stringify(b), { status, headers: { ...cors, 'Content-Type': 'application/json' } })
const esc = (s: unknown) => String(s ?? '').replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]!))
const EMAIL_RE = /^[^\s@<>"]+@[^\s@<>"]+\.[^\s@<>"]{2,}$/
const APP = 'https://app.diservenca.com'
const money = (n: number) => '$' + n.toLocaleString('en-US', { minimumFractionDigits: 2, maximumFractionDigits: 2 })

type Product = { id: number; name: string; sku: string; price: number; image_url: string | null; category: string | null; marca: string | null }
type Recipient = { client_id: number; name: string; email: string; token: string }

function buildHtml(d: any, banner: string, unsubUrl: string | null): string {
  const c = d.campaign
  const company = String(d.company?.name ?? 'Diservenca')
  const logo = d.company?.logo || `${APP}/logo-mail-white.png`
  const catalogUrl = `${APP}/c/${d.owner_id}`
  const pct = Number(c.filters?.discount ?? 0)
  const isOffer = c.kind === 'oferta'
  const until = c.filters?.valid_until ? new Date(`${c.filters.valid_until}T12:00:00`).toLocaleDateString('es-VE', { day: '2-digit', month: 'long', year: 'numeric' }) : ''
  const products: Product[] = Array.isArray(d.products) ? d.products : []
  const cell = (p: Product) => {
    const now = isOffer && pct > 0 ? Number(p.price) * (1 - pct / 100) : Number(p.price)
    const img = p.image_url && /^https?:/.test(p.image_url) ? `<img src="${esc(p.image_url)}" alt="" width="120" style="width:120px;height:120px;object-fit:contain;border-radius:8px;background:#fff;" />` : ''
    const price = isOffer && pct > 0
      ? `<span style="color:#999;text-decoration:line-through;font-size:12px;">${money(Number(p.price))}</span> <span style="color:#C4560A;font-weight:bold;font-size:16px;">${money(now)}</span> <span style="background:#E96B10;color:#fff;border-radius:6px;padding:1px 6px;font-size:11px;font-weight:bold;">-${pct}%</span>`
      : `<span style="color:#C4560A;font-weight:bold;font-size:16px;">${money(now)}</span>`
    return `<td width="50%" valign="top" style="padding:8px;"><div style="background:#FCEBDD;border-radius:10px;padding:10px;text-align:center;">${img}<div style="font-size:13px;color:#111;margin:8px 0 4px;min-height:34px;">${esc(p.name)}</div><div>${price}</div></div></td>`
  }
  let grid = ''
  for (let i = 0; i < products.length; i += 2) grid += `<tr>${cell(products[i])}${products[i + 1] ? cell(products[i + 1]) : '<td width="50%"></td>'}</tr>`
  const button = (label: string) => `<div style="text-align:center;margin:22px 0 6px;"><a href="${catalogUrl}" style="display:inline-block;background:#E96B10;color:#ffffff;text-decoration:none;font-weight:bold;font-size:15px;padding:14px 28px;border-radius:10px;">${esc(label)}</a></div>`
  const message = c.message ? `<p style="color:#555;margin:0 0 16px;line-height:1.5;">${esc(c.message).replace(/\n/g, '<br>')}</p>` : ''
  const offerNote = isOffer && until ? `<p style="color:#C4560A;font-weight:bold;margin:0 0 14px;">Oferta válida hasta el ${esc(until)}</p>` : ''
  const body = c.kind === 'catalogo'
    ? `${message}${button('Ver el catálogo')}`
    : `${message}${offerNote}${products.length ? `<table width="100%" cellpadding="0" cellspacing="0" style="border-collapse:collapse;">${grid}</table>` : ''}${button('Ver todo en el catálogo')}`
  const contact = [d.company?.phone, d.company?.email].filter(Boolean).map(esc).join(' · ')
  return `<!DOCTYPE html><html lang="es"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><meta name="color-scheme" content="light only"><meta name="supported-color-schemes" content="light only"><style>:root{color-scheme:light only;supported-color-schemes:light only}</style></head><body bgcolor="#f5f5f5" style="margin:0;background:#f5f5f5;font-family:Arial,sans-serif;padding:24px;">
<div style="max-width:600px;margin:auto;background:#ffffff;border-radius:12px;overflow:hidden;">
  <div style="height:6px;background:#E96B10;"></div>
  <div style="padding:28px 32px;">
    <div style="text-align:center;margin-bottom:20px;"><img src="${esc(logo)}" alt="${esc(company)}" width="240" style="width:240px;max-width:100%;height:auto;" /></div>
    ${banner}
    <h2 style="color:#C4560A;margin:0 0 12px;">${esc(c.title)}</h2>
    ${body}
    <p style="color:#999;font-size:12px;text-align:center;margin:26px 0 0;">${esc(company)}${contact ? ` · ${contact}` : ''}</p>
    ${unsubUrl ? `<p style="color:#aaa;font-size:11px;text-align:center;margin:8px 0 0;"><a href="${unsubUrl}" style="color:#aaa;">Dejar de recibir correos comerciales</a></p>` : ''}
  </div>
</div></body></html>`
}

serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors })
  try {
    const { campaignId, testTo } = await req.json()
    if (!Number.isInteger(campaignId)) return json({ error: 'datos inválidos' }, 400)
    const userClient = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_ANON_KEY')!, {
      global: { headers: { Authorization: req.headers.get('Authorization') ?? '' } },
    })
    const { data: d, error } = await userClient.rpc('get_campaign_send_data', { p_campaign_id: campaignId })
    if (error || !d) return json({ error: 'no autorizado' }, 403)
    const c = d.campaign
    const company = String(d.company?.name ?? 'Diservenca')
    const from = `${company} <${Deno.env.get('COMMERCIAL_FROM_EMAIL') ?? 'ventas@diservenca.com'}>`
    const key = Deno.env.get('RESEND_API_KEY')
    const send = (payload: unknown) => fetch('https://api.resend.com/emails', { method: 'POST', headers: { Authorization: `Bearer ${key}`, 'Content-Type': 'application/json' }, body: JSON.stringify(payload) })

    // vista previa a una dirección
    if (testTo) {
      const to = String(testTo).trim().toLowerCase()
      if (!EMAIL_RE.test(to)) return json({ sent: false, reason: 'correo_invalido' })
      const banner = `<div style="background:#FFF4DC;border:1px solid #F59E0B;border-radius:8px;padding:10px 14px;margin:0 0 16px;font-size:12.5px;color:#92400E;"><strong>VISTA PREVIA.</strong> Así lo verán tus clientes.</div>`
      const r = await send({ from, to: [to], subject: `[PRUEBA] ${c.subject}`, html: buildHtml(d, banner, null) })
      if (!r.ok) return json({ sent: false, reason: 'resend', detail: await r.text() }, 502)
      return json({ sent: true, test: true, to })
    }

    if (c.status === 'enviada') return json({ sent: false, reason: 'ya_enviada' })
    const recipients: Recipient[] = (d.recipients ?? []).filter((r: Recipient) => EMAIL_RE.test(String(r.email ?? '')))
    if (recipients.length === 0) return json({ sent: false, reason: 'sin_destinatarios' })
    if (c.kind !== 'catalogo' && (d.products ?? []).length === 0) return json({ sent: false, reason: 'sin_productos' })

    const admin = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!)
    const redirect = String(Deno.env.get('PEDIDOS_TEST_REDIRECT') ?? '').trim().toLowerCase()
    await admin.from('email_campaign_recipients').delete().eq('campaign_id', campaignId)

    if (redirect) {
      // MODO PRUEBA: nada sale a los clientes
      const list = recipients.slice(0, 8).map((r) => esc(r.name || r.email)).join(', ') + (recipients.length > 8 ? ` y ${recipients.length - 8} más` : '')
      const banner = `<div style="background:#FFF4DC;border:1px solid #F59E0B;border-radius:8px;padding:10px 14px;margin:0 0 16px;font-size:12.5px;color:#92400E;"><strong>MODO PRUEBA.</strong> Esta campaña se enviaría a ${recipients.length} cliente(s): ${list}.</div>`
      const r = await send({ from, to: [redirect], subject: `[PRUEBA] ${c.subject}`, html: buildHtml(d, banner, null) })
      if (!r.ok) return json({ sent: false, reason: 'resend', detail: await r.text() }, 502)
      await admin.from('email_campaign_recipients').insert(recipients.map((x) => ({ campaign_id: campaignId, client_id: x.client_id, client_name: x.name, email: x.email, status: 'prueba' })))
      await admin.from('email_campaigns').update({ status: 'prueba', sent_at: new Date().toISOString(), total: recipients.length, sent_count: 0, failed_count: 0 }).eq('id', campaignId)
      return json({ sent: true, testMode: true, to: redirect, wouldSend: recipients.length })
    }

    // envío real, en tandas
    let ok = 0
    let fail = 0
    for (let i = 0; i < recipients.length; i += 50) {
      const chunk = recipients.slice(i, i + 50)
      const payload = chunk.map((r) => {
        const unsub = `${APP}/baja/${r.token}`
        return { from, to: [r.email], subject: c.subject, html: buildHtml(d, '', unsub), headers: { 'List-Unsubscribe': `<${unsub}>` } }
      })
      const res = await fetch('https://api.resend.com/emails/batch', { method: 'POST', headers: { Authorization: `Bearer ${key}`, 'Content-Type': 'application/json' }, body: JSON.stringify(payload) })
      const detail = res.ok ? '' : (await res.text()).slice(0, 200)
      const rows = chunk.map((r) => ({
        campaign_id: campaignId, client_id: r.client_id, client_name: r.name, email: r.email,
        status: res.ok ? 'enviado' : 'error', error: res.ok ? null : detail, sent_at: res.ok ? new Date().toISOString() : null,
      }))
      await admin.from('email_campaign_recipients').insert(rows)
      if (res.ok) ok += chunk.length
      else fail += chunk.length
    }
    await admin.from('email_campaigns').update({ status: ok > 0 ? 'enviada' : 'borrador', sent_at: new Date().toISOString(), total: recipients.length, sent_count: ok, failed_count: fail }).eq('id', campaignId)
    return json({ sent: ok > 0, total: recipients.length, ok, failed: fail })
  } catch (e) {
    return json({ error: String(e) }, 500)
  }
})
