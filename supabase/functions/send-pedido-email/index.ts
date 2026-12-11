// Envía al cliente, por correo, el pedido tomado por el vendedor:
//   kind = 'orden'    -> "ORDEN DE PEDIDO": lo que el vendedor registró (pendiente de aprobación)
//   kind = 'aprobado' -> "PEDIDO APROBADO": el pedido tal como quedó realmente aprobado por Oficina (cantidades y precios finales)
// Cada tipo se envía una sola vez por pedido (tabla pedido_email_log). Si el cliente no tiene correo, no se envía nada.
// Requiere RESEND_API_KEY y el dominio verificado en Resend. Remitente: PEDIDOS_FROM_EMAIL (por defecto pedidos@diservenca.com).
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
const money = (n: unknown) => '$' + Number(n ?? 0).toLocaleString('en-US', { minimumFractionDigits: 2, maximumFractionDigits: 2 })

serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors })
  try {
    const { pedidoId, kind, companyName } = await req.json()
    if (!Number.isInteger(pedidoId) || (kind !== 'orden' && kind !== 'aprobado')) return json({ error: 'datos inválidos' }, 400)

    // los datos se piden con el acceso de quien llama: solo el vendedor del pedido, Oficina o el administrador los ven
    const userClient = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_ANON_KEY')!, {
      global: { headers: { Authorization: req.headers.get('Authorization') ?? '' } },
    })
    const { data: info, error } = await userClient.rpc('get_pedido_email_data', { p_pedido_id: pedidoId })
    if (error || !info) return json({ error: 'no autorizado' }, 403)

    const clientEmail = String(info.client?.email ?? '').trim().toLowerCase()
    // MODO PRUEBA: mientras exista el secreto PEDIDOS_TEST_REDIRECT, todos los correos llegan a esa dirección (no al cliente).
    // Para activar el envío real a los clientes basta con borrar ese secreto.
    const redirect = String(Deno.env.get('PEDIDOS_TEST_REDIRECT') ?? '').trim().toLowerCase()
    if (kind === 'aprobado' && info.pedido?.status === 'nuevo') return json({ sent: false, reason: 'aun_no_aprobado' })

    // Todo es configurable desde el módulo Correos: si está activo, a quién va, asunto y texto (tablas email_types / email_settings)
    const admin = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!)
    const cfgKind = kind === 'orden' ? 'orden' : 'pedido_aprobado'
    const { data: ped0 } = await admin.from('pedidos').select('user_id').eq('id', pedidoId).maybeSingle()
    const [{ data: typ }, { data: set }, { data: us }] = await Promise.all([
      admin.from('email_types').select('default_enabled, default_recipients, default_subject, default_intro').eq('kind', cfgKind).maybeSingle(),
      admin.from('email_settings').select('enabled, recipients, subject, intro').eq('user_id', ped0?.user_id ?? '').eq('kind', cfgKind).maybeSingle(),
      admin.from('user_settings').select('company_email').eq('user_id', ped0?.user_id ?? '').maybeSingle(),
    ])
    if (!(set?.enabled ?? typ?.default_enabled ?? true)) return json({ sent: false, reason: 'desactivado' })
    const rcp = (set?.recipients ?? typ?.default_recipients ?? { client: true }) as { client?: boolean; company?: boolean; extra?: string[] }
    const wanted: string[] = []
    if (rcp.client !== false) wanted.push(clientEmail)
    if (rcp.company && us?.company_email) wanted.push(String(us.company_email).trim().toLowerCase())
    for (const e of Array.isArray(rcp.extra) ? rcp.extra : []) wanted.push(String(e).trim().toLowerCase())
    const real = [...new Set(wanted.filter((e) => e && EMAIL_RE.test(e)))]
    const dests = redirect ? [redirect] : real
    const to = dests[0] ?? ''
    if (!to) return json({ sent: false, reason: wanted.length ? 'correo_invalido' : 'sin_correo' })
    const vars: Record<string, string> = {
      cliente: String(info.client?.name ?? ''), pedido: String(info.pedido?.id ?? '').padStart(4, '0'),
      vendedor: String(info.seller?.name ?? ''), vendedor_txt: info.seller?.name ? ` (${info.seller.name})` : '', empresa: '',
    }
    const fill = (t: string) => t.replace(/\{(\w+)\}/g, (_, k) => vars[k] ?? '')

    // una sola vez por pedido y tipo
    const logKind = redirect ? `${kind}:prueba` : kind // los envíos de prueba no cuentan como enviados al cliente
    const { error: logErr } = await admin.from('pedido_email_log').insert({ pedido_id: pedidoId, kind: logKind, to_email: to })
    if (logErr) return json({ sent: false, reason: logErr.code === '23505' ? 'ya_enviado' : 'registro' })

    const company = String(companyName ?? '').replace(/[<>]/g, '').trim() || 'Diservenca'
    const ped = info.pedido
    const num = String(ped.id).padStart(4, '0')
    const isOrder = kind === 'orden'
    vars.empresa = String(companyName ?? '').replace(/[<>]/g, '').trim() || 'Diservenca'
    const title = isOrder ? fill(String(set?.subject ?? typ?.default_subject ?? 'Orden de pedido enviada #{pedido}')) : `Pedido aprobado #${num}`
    const pay = ped.payment_type === 'contado' ? 'Contado' : `Crédito${ped.credit_days ? ` a ${ped.credit_days} días` : ''}`
    const items: { name: string; sku: string; qty: number; price: number }[] = Array.isArray(info.items) ? info.items : []
    const rowsHtml = items
      .map(
        (i) => `<tr>
        <td style="padding:9px 10px;border-bottom:1px solid #F3D9C4;font-size:13px;color:#111;">${esc(i.name)}<br><span style="color:#999;font-size:11px;">${esc(i.sku)}</span></td>
        <td style="padding:9px 6px;border-bottom:1px solid #F3D9C4;text-align:center;font-size:13px;">${esc(i.qty)}</td>
        <td style="padding:9px 6px;border-bottom:1px solid #F3D9C4;text-align:right;font-size:13px;">${money(i.price)}</td>
        <td style="padding:9px 10px;border-bottom:1px solid #F3D9C4;text-align:right;font-size:13px;font-weight:bold;">${money(Number(i.qty) * Number(i.price))}</td>
      </tr>`,
      )
      .join('')
    const accts: { method: string; label: string; detail?: string; bank?: string; doc_type?: string; doc_number?: string; notes?: string }[] = Array.isArray(info.payment_accounts) ? info.payment_accounts : []
    const byMethod = new Map<string, typeof accts>()
    for (const a of accts) byMethod.set(a.method, [...(byMethod.get(a.method) ?? []), a])
    const acctHtml = (a: (typeof accts)[number]) => {
      const bank = String(a.bank ?? '').replace(/^\d{4} · /, '')
      const lines = [bank, a.detail ?? '', a.doc_number ? `${a.doc_type}-${a.doc_number}` : ''].filter(Boolean).map(esc).join('<br>')
      const notes = String(a.notes ?? '').trim().split('\n').filter(Boolean).map((l) => `<span style="color:#B45309;font-weight:bold;">⚠ ${esc(l.trim())}</span>`).join('<br>')
      return `<div style="background:#ffffff;border:1px solid #FECACA;border-radius:8px;padding:8px 10px;margin:0 0 6px;font-size:12.5px;color:#333;line-height:1.5;"><strong>${esc(a.label)}</strong><br>${lines}${notes ? `<br>${notes}` : ''}</div>`
    }
    const payHtml = accts.length
      ? `<div style="margin:22px 0 0;border:2px solid #DC2626;border-radius:10px;overflow:hidden;">
      <div style="background:#DC2626;color:#ffffff;padding:10px 14px;font-weight:bold;font-size:13px;">CUENTAS AUTORIZADAS PARA PAGOS</div>
      <div style="padding:12px 14px;background:#FEF2F2;">
        <p style="margin:0 0 10px;color:#991B1B;font-size:13px;font-weight:bold;">Estas son las ÚNICAS cuentas autorizadas para realizar pagos. No pagues a ninguna otra cuenta.</p>
        ${[...byMethod.entries()].map(([m, list]) => `<p style="margin:10px 0 4px;color:#111;font-weight:bold;font-size:13px;">${esc(m)}</p>${list.map(acctHtml).join('')}`).join('')}
      </div>
    </div>`
      : ''
    const trackUrl = ped.tracking_token ? `https://app.diservenca.com/seguimiento/${ped.tracking_token}` : ''
    const intro = isOrder
      ? esc(fill(String(set?.intro ?? typ?.default_intro ?? 'Gracias por tu pedido.')))
      : `Tu pedido fue <strong>aprobado</strong>. Este es el pedido <strong>tal como quedó aprobado</strong> (puede variar respecto a la orden inicial según la disponibilidad). Ya lo estamos preparando.`
    const testBanner = redirect
      ? `<div style="background:#FFF4DC;border:1px solid #F59E0B;border-radius:8px;padding:10px 14px;margin:0 0 16px;font-size:12.5px;color:#92400E;"><strong>MODO PRUEBA.</strong> Este correo se enviaría a: ${esc(info.client?.name)} &lt;${esc(clientEmail || 'el cliente no tiene correo registrado')}&gt;</div>`
      : ''
    const html = `<!DOCTYPE html><html lang="es"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><meta name="color-scheme" content="light only"><meta name="supported-color-schemes" content="light only"><style>:root{color-scheme:light only;supported-color-schemes:light only}</style></head><body bgcolor="#f5f5f5" style="margin:0;background:#f5f5f5;font-family:Arial,sans-serif;padding:24px;">
<div style="max-width:600px;margin:auto;background:#ffffff;border-radius:12px;overflow:hidden;">
  <div style="height:6px;background:${isOrder ? '#E96B10' : '#10B981'};"></div>
  <div style="padding:28px 32px;">
    <div style="text-align:center;margin-bottom:20px;"><img src="https://app.diservenca.com/logo-mail-white.png" alt="${esc(company)}" width="260" style="width:260px;max-width:100%;height:auto;" /></div>
    ${testBanner}
    <h2 style="color:#C4560A;margin:0 0 4px;letter-spacing:.5px;text-transform:uppercase;">${isOrder ? 'Orden de pedido enviada' : 'Pedido aprobado'}</h2>
    <p style="color:#999;margin:0 0 16px;font-size:13px;">Pedido #${num} · ${new Date(ped.created_at).toLocaleDateString('es-VE', { timeZone: 'America/Caracas' })} · ${esc(pay)}</p>
    <p style="color:#111;margin:0 0 8px;">Hola <strong>${esc(info.client?.name)}</strong>,</p>
    <p style="color:#555;margin:0 0 18px;line-height:1.5;">${intro}</p>
    <table style="width:100%;border-collapse:collapse;background:#FCEBDD;border-radius:8px;">
      <thead><tr style="color:#7A4A20;font-size:12px;">
        <th style="padding:9px 10px;text-align:left;">Artículo</th><th style="padding:9px 6px;">Cant.</th><th style="padding:9px 6px;text-align:right;">Precio</th><th style="padding:9px 10px;text-align:right;">Subtotal</th>
      </tr></thead>
      <tbody>${rowsHtml}</tbody>
      <tfoot><tr><td colspan="3" style="padding:12px 10px;text-align:right;font-weight:bold;color:#7A4A20;">Total</td><td style="padding:12px 10px;text-align:right;font-weight:bold;font-size:16px;color:#C4560A;">${money(ped.total)}</td></tr></tfoot>
    </table>
    ${ped.notes ? `<p style="color:#555;font-size:12.5px;margin:14px 0 0;"><strong>Notas:</strong> ${esc(ped.notes)}</p>` : ''}
    ${payHtml}
    ${trackUrl ? `<div style="text-align:center;margin:26px 0 4px;"><a href="${trackUrl}" style="display:inline-block;background:#E96B10;color:#ffffff;text-decoration:none;font-weight:bold;font-size:15px;padding:14px 28px;border-radius:10px;">Ver estatus de mi pedido</a><p style="color:#999;font-size:11.5px;margin:10px 0 0;">Sigue tu pedido paso a paso, hasta que llegue a tu puerta.</p></div>` : ''}
    <p style="color:#999;font-size:12px;text-align:center;margin:24px 0 0;">${esc(company)} · Calidad y servicio</p>
  </div>
</div></body></html>`

    // un correo por destinatario (no se ven entre sí)
    const results: { to: string; ok: boolean }[] = []
    let firstErr = ''
    for (const d of dests) {
      const res = await fetch('https://api.resend.com/emails', {
        method: 'POST',
        headers: { Authorization: `Bearer ${Deno.env.get('RESEND_API_KEY')}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({
          from: `${company} <${Deno.env.get('PEDIDOS_FROM_EMAIL') ?? 'pedidos@diservenca.com'}>`,
          to: [d],
          subject: `${redirect ? '[PRUEBA] ' : ''}${title} - ${company}`,
          html,
        }),
      })
      if (!res.ok && !firstErr) firstErr = await res.text()
      results.push({ to: d, ok: res.ok })
    }
    if (!results.some((r) => r.ok)) {
      await admin.from('pedido_email_log').delete().eq('pedido_id', pedidoId).eq('kind', logKind) // se podrá reintentar
      return json({ sent: false, reason: 'resend', detail: firstErr }, 502)
    }
    return json({ sent: true, to, results })
  } catch (e) {
    return json({ error: String(e) }, 500)
  }
})
