// Procesa la cola de correos disparados por eventos del sistema (hoy: cambios de estatus de un pedido).
// Un trigger de la base de datos encola un correo solo si ese tipo está ACTIVO en el módulo Correos; un cron lo despierta cada minuto.
// Destinatarios, asunto y texto salen de email_settings / email_types (nada fijo en el código).
// MODO PRUEBA: mientras exista PEDIDOS_TEST_REDIRECT, todo llega a esa dirección y no a los clientes.
import { serve } from 'https://deno.land/std@0.168.0/http/server.ts'
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2'

const esc = (s: unknown) => String(s ?? '').replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]!))
const EMAIL_RE = /^[^\s@<>"]+@[^\s@<>"]+\.[^\s@<>"]{2,}$/
const APP = 'https://app.diservenca.com'

serve(async () => {
  const admin = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!)
  const redirect = String(Deno.env.get('PEDIDOS_TEST_REDIRECT') ?? '').trim().toLowerCase()
  const { data: jobs } = await admin.from('email_outbox').select('*').eq('status', 'pendiente').lt('attempts', 3).order('id').limit(20)
  const out: unknown[] = []
  for (const job of jobs ?? []) {
    const done = (status: string, detail = '') =>
      admin.from('email_outbox').update({ status, detail, attempts: job.attempts + 1, processed_at: new Date().toISOString() }).eq('id', job.id)
    try {
      const [{ data: typ }, { data: set }, { data: us }, { data: ped }] = await Promise.all([
        admin.from('email_types').select('*').eq('kind', job.kind).maybeSingle(),
        admin.from('email_settings').select('*').eq('user_id', job.user_id).eq('kind', job.kind).maybeSingle(),
        admin.from('user_settings').select('company_name, company_logo_url, company_email, company_phone').eq('user_id', job.user_id).maybeSingle(),
        admin.from('pedidos').select('id, client_id, client_name, tracking_token, total, seller_id, delivery_received_by').eq('id', job.ref_id).maybeSingle(),
      ])
      if (!typ || !ped) { await done('omitido', 'sin datos'); continue }
      if (!(set?.enabled ?? typ.default_enabled)) { await done('omitido', 'desactivado'); continue }
      const [{ data: cl }, { data: sl }, { data: items }] = await Promise.all([
        ped.client_id ? admin.from('clients').select('name, email').eq('id', ped.client_id).maybeSingle() : Promise.resolve({ data: null }),
        ped.seller_id ? admin.from('sellers').select('name').eq('id', ped.seller_id).maybeSingle() : Promise.resolve({ data: null }),
        admin.from('pedido_items').select('product_name, quantity').eq('pedido_id', ped.id).order('id'),
      ])
      const rcp = (set?.recipients ?? typ.default_recipients ?? { client: true }) as { client?: boolean; company?: boolean; extra?: string[] }
      const wanted: string[] = []
      if (rcp.client !== false) wanted.push(String(cl?.email ?? '').trim().toLowerCase())
      if (rcp.company && us?.company_email) wanted.push(String(us.company_email).trim().toLowerCase())
      for (const e of Array.isArray(rcp.extra) ? rcp.extra : []) wanted.push(String(e).trim().toLowerCase())
      const real = [...new Set(wanted.filter((e) => e && EMAIL_RE.test(e)))]
      const dests = redirect ? [redirect] : real
      if (dests.length === 0) { await done('omitido', 'sin destinatarios'); continue }

      const company = String(us?.company_name ?? 'Diservenca')
      const vars: Record<string, string> = {
        cliente: String(cl?.name ?? ped.client_name ?? ''), pedido: String(ped.id).padStart(4, '0'), vendedor: String(sl?.name ?? ''),
        vendedor_txt: sl?.name ? ` (${sl.name})` : '', empresa: company, recibido_por: String(ped.delivery_received_by ?? ''),
      }
      const fill = (t: string) => t.replace(/\{(\w+)\}/g, (_, k) => vars[k] ?? '')
      const subject = fill(String(set?.subject ?? typ.default_subject ?? 'Tu pedido #{pedido}'))
      const intro = esc(fill(String(set?.intro ?? typ.default_intro ?? '')))
      const trackUrl = ped.tracking_token ? `${APP}/seguimiento/${ped.tracking_token}` : ''
      const rows = (items ?? []).map((i: { product_name: string; quantity: number }) => `<tr><td style="padding:7px 10px;border-bottom:1px solid #F3D9C4;font-size:13px;color:#111;">${esc(i.product_name)}</td><td style="padding:7px 10px;border-bottom:1px solid #F3D9C4;text-align:right;font-size:13px;">×${esc(i.quantity)}</td></tr>`).join('')
      const banner = redirect ? `<div style="background:#FFF4DC;border:1px solid #F59E0B;border-radius:8px;padding:10px 14px;margin:0 0 16px;font-size:12.5px;color:#92400E;"><strong>MODO PRUEBA.</strong> Se enviaría a: ${esc(cl?.name)} &lt;${esc(cl?.email || 'sin correo')}&gt;</div>` : ''
      const html = `<!DOCTYPE html><html lang="es"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><meta name="color-scheme" content="light only"><style>:root{color-scheme:light only}</style></head><body bgcolor="#f5f5f5" style="margin:0;background:#f5f5f5;font-family:Arial,sans-serif;padding:24px;">
<div style="max-width:600px;margin:auto;background:#ffffff;border-radius:12px;overflow:hidden;">
  <div style="height:6px;background:#10B981;"></div>
  <div style="padding:28px 32px;">
    <div style="text-align:center;margin-bottom:20px;"><img src="${esc(us?.company_logo_url || `${APP}/logo-mail-white.png`)}" alt="${esc(company)}" width="240" style="width:240px;max-width:100%;height:auto;" /></div>
    ${banner}
    <h2 style="color:#C4560A;margin:0 0 4px;">${esc(subject)}</h2>
    <p style="color:#111;margin:14px 0 8px;">Hola <strong>${esc(vars.cliente)}</strong>,</p>
    <p style="color:#555;margin:0 0 18px;line-height:1.5;">${intro}</p>
    ${rows ? `<table style="width:100%;border-collapse:collapse;background:#FCEBDD;border-radius:8px;"><tbody>${rows}</tbody></table>` : ''}
    ${trackUrl ? `<div style="text-align:center;margin:24px 0 4px;"><a href="${trackUrl}" style="display:inline-block;background:#E96B10;color:#ffffff;text-decoration:none;font-weight:bold;font-size:15px;padding:14px 28px;border-radius:10px;">Ver estatus de mi pedido</a></div>` : ''}
    <p style="color:#999;font-size:12px;text-align:center;margin:24px 0 0;">${esc(company)}</p>
  </div>
</div></body></html>`
      // una vez por pedido y tipo
      const logKind = `${job.kind}${redirect ? ':prueba' : ''}`
      const { error: logErr } = await admin.from('pedido_email_log').insert({ pedido_id: ped.id, kind: logKind, to_email: dests[0] })
      if (logErr) { await done('omitido', logErr.code === '23505' ? 'ya enviado' : 'registro'); continue }
      let okAny = false
      let err = ''
      for (const to of dests) {
        const r = await fetch('https://api.resend.com/emails', {
          method: 'POST',
          headers: { Authorization: `Bearer ${Deno.env.get('RESEND_API_KEY')}`, 'Content-Type': 'application/json' },
          body: JSON.stringify({ from: `${company} <${Deno.env.get('PEDIDOS_FROM_EMAIL') ?? 'pedidos@diservenca.com'}>`, to: [to], subject: `${redirect ? '[PRUEBA] ' : ''}${subject} - ${company}`, html }),
        })
        if (r.ok) okAny = true
        else if (!err) err = (await r.text()).slice(0, 200)
      }
      if (!okAny) { await admin.from('pedido_email_log').delete().eq('pedido_id', ped.id).eq('kind', logKind); await done('error', err); continue }
      await done('enviado')
      out.push({ id: job.id, kind: job.kind })
    } catch (e) {
      await done('error', String(e).slice(0, 200))
    }
  }
  return new Response(JSON.stringify({ processed: out.length }), { headers: { 'Content-Type': 'application/json' } })
})
