// Envía por correo el enlace para que una persona cree su usuario en el sistema (vendedores y demás usuarios).
// Sale del correo de administración (ADMIN_FROM_EMAIL, por defecto administracion@diservenca.com), no del de cobranza ni del de pagos.
// Requiere RESEND_API_KEY y el dominio verificado en Resend. Solo lo puede usar un administrador con sesión iniciada.
import { serve } from 'https://deno.land/std@0.168.0/http/server.ts'
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2'

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
}
const json = (b: unknown, status = 200) =>
  new Response(JSON.stringify(b), { status, headers: { ...cors, 'Content-Type': 'application/json' } })
const esc = (s: string) => String(s).replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]!))

const ROLES: Record<string, string> = { admin: 'administrador', vendedor: 'vendedor', oficina: 'oficina', almacen: 'almacén', despachador: 'despachador' }

serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors })
  try {
    const { inviteId, companyName } = await req.json()
    if (!inviteId) return json({ error: 'faltan datos' }, 400)
    const userClient = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_ANON_KEY')!, {
      global: { headers: { Authorization: req.headers.get('Authorization') ?? '' } },
    })
    const { data: inv, error } = await userClient.rpc('admin_invite_for_send', { p_id: Number(inviteId) })
    if (error || !inv) return json({ error: 'no autorizado o invitación vencida' }, 403)

    const company = String(companyName ?? '').replace(/[<>]/g, '').trim() || 'Diservenca'
    const base = (Deno.env.get('APP_URL') ?? 'https://app.diservenca.com').replace(/\/$/, '')
    const link = `${base}/invite/${inv.token}`
    const role = ROLES[String(inv.role)] ?? 'usuario'
    const days = Math.max(1, Math.round((new Date(inv.expires_at).getTime() - Date.now()) / 86400000))
    const first = String(inv.display_name ?? '').split(' ')[0]
    const html = `<!DOCTYPE html><html lang="es"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><meta name="color-scheme" content="light only"><meta name="supported-color-schemes" content="light only"><style>:root{color-scheme:light only;supported-color-schemes:light only}</style></head><body bgcolor="#f5f5f5" style="margin:0;background:#f5f5f5;font-family:Arial,sans-serif;padding:24px;">
<div style="max-width:560px;margin:auto;background:#ffffff;border-radius:12px;overflow:hidden;">
  <div style="height:6px;background:#E96B10;"></div>
  <div style="padding:28px 32px;">
    <div style="text-align:center;margin-bottom:20px;"><img src="https://app.diservenca.com/logo-mail-white.png" alt="${esc(company)}" width="280" style="width:280px;max-width:100%;height:auto;" /></div>
    <h2 style="color:#C4560A;margin:0 0 12px;">Crea tu usuario</h2>
    <p style="color:#111;margin:0 0 8px;">Hola <strong>${esc(first)}</strong>,</p>
    <p style="color:#555;margin:0 0 18px;line-height:1.5;">${esc(company)} te invita a entrar al sistema como <strong>${esc(role)}</strong>. Toca el botón para elegir tu contraseña y crear tu usuario.</p>
    <div style="text-align:center;margin:26px 0;"><a href="${esc(link)}" style="background:#E96B10;color:#ffffff;text-decoration:none;font-weight:bold;padding:14px 28px;border-radius:10px;display:inline-block;">Crear mi usuario</a></div>
    <p style="color:#777;font-size:13px;line-height:1.5;margin:0 0 6px;">Tu usuario será este correo: <strong>${esc(inv.email)}</strong>. El enlace sirve una sola vez y vence en ${days} día${days === 1 ? '' : 's'}.</p>
    <p style="color:#999;font-size:12px;line-height:1.5;margin:0 0 6px;">Si el botón no abre, copia este enlace en el navegador:<br>${esc(link)}</p>
    <p style="color:#999;font-size:12px;text-align:center;margin:24px 0 0;">${esc(company)} · Administración</p>
  </div>
</div></body></html>`

    const res = await fetch('https://api.resend.com/emails', {
      method: 'POST',
      headers: { Authorization: `Bearer ${Deno.env.get('RESEND_API_KEY')}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({
        from: `${company} <${Deno.env.get('ADMIN_FROM_EMAIL') ?? 'administracion@diservenca.com'}>`,
        to: [inv.email],
        subject: `Crea tu usuario - ${company}`,
        html,
      }),
    })
    if (!res.ok) return json({ sent: false, reason: 'resend', detail: await res.text() }, 502)
    return json({ sent: true, to: inv.email })
  } catch (e) {
    return json({ error: String(e) }, 500)
  }
})
