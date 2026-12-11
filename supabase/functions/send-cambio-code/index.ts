// Envía por correo un código de seguridad de 6 dígitos a la persona que autoriza un cambio entre cuentas, la anulación de un pago/abono (payload.kind = 'void_pago' | 'void_abono')
// o aprobar un pedido con restricción de crédito cubierto por dinero en tránsito (payload.kind = 'pedido_credito').
// El código vence a los minutos configurados (por defecto 3), solo sirve para ese cambio (monto y cuentas) y se guarda cifrado.
// Sale del correo de seguridad (SECURITY_FROM_EMAIL, por defecto seguridad@diservenca.com). Requiere RESEND_API_KEY.
import { serve } from 'https://deno.land/std@0.168.0/http/server.ts'
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2'
import { sendWebPush } from './webpush.ts'
import { create, getNumericDate } from 'https://deno.land/x/djwt@v3.0.2/mod.ts'

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
}
const json = (b: unknown, status = 200) =>
  new Response(JSON.stringify(b), { status, headers: { ...cors, 'Content-Type': 'application/json' } })
const esc = (s: unknown) => String(s ?? '').replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]!))
const sha256 = async (s: string) =>
  Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(s)))).map((b) => b.toString(16).padStart(2, '0')).join('')

serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors })
  try {
    const { approverId, payload, summary, companyName } = await req.json()
    if (!approverId || !payload) return json({ error: 'faltan datos' }, 400)
    const p = payload as Record<string, unknown>
    const isPedido = p.kind === 'pedido_credito'
    const isDev = p.kind === 'devolucion'
    const isPrecio = p.kind === 'precio'
    const isAjuste = p.kind === 'ajuste'
    const isDescuento = p.kind === 'descuento'
    const isVoid = p.kind === 'void_pago' || p.kind === 'void_abono' || isPedido || isDev || isPrecio || isAjuste || isDescuento
    if (isVoid) {
      if (p.ref === undefined || p.ref === null || p.ref === '') return json({ error: 'faltan datos de la anulación' }, 400)
    } else {
      for (const k of ['from_kind', 'from_currency', 'from_amount', 'to_kind', 'to_currency', 'to_amount']) {
        if (p[k] === undefined || p[k] === null || p[k] === '') return json({ error: 'faltan datos del cambio' }, 400)
      }
    }

    const userClient = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_ANON_KEY')!, {
      global: { headers: { Authorization: req.headers.get('Authorization') ?? '' } },
    })
    const { data: me } = await userClient.auth.getUser()
    if (!me?.user) return json({ error: 'no autorizado' }, 401)
    // quien pide tiene acceso y la persona elegida es de las que autorizan (y no es la misma)
    const { data: info, error } = await userClient.rpc(isAjuste ? 'ajuste_code_check' : isDescuento ? 'descuento_code_check' : isPrecio ? 'precio_code_check' : isDev ? 'devolucion_code_check' : isPedido ? 'pedido_code_check' : isVoid ? 'void_code_check' : 'cambio_code_check', { p_approver: approverId })
    if (error || !info) return json({ error: error?.message ?? 'no autorizado' }, 403)

    const admin = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!)
    const { data: au } = await admin.auth.admin.getUserById(String(approverId))
    const to = au?.user?.email
    if (!to) return json({ error: 'sin_correo' }, 400)

    // un solo código vigente por solicitante
    await admin.from('cambio_codes').update({ expires_at: new Date().toISOString() }).eq('requester', me.user.id).is('used_at', null).gt('expires_at', new Date().toISOString())

    const code = String(crypto.getRandomValues(new Uint32Array(1))[0] % 1_000_000).padStart(6, '0')
    const id = crypto.randomUUID()
    const { data: cfg } = await admin.from('cambio_settings').select('otp_ttl_minutes').eq('target_user_id', info.target_user_id).maybeSingle()
    const ttl = Math.min(30, Math.max(1, Number(cfg?.otp_ttl_minutes ?? 3) || 3))
    const expires = new Date(Date.now() + ttl * 60 * 1000)
    const { error: insErr } = await admin.from('cambio_codes').insert({
      id, target_user_id: info.target_user_id, requester: me.user.id, approver: approverId,
      code_hash: await sha256(code + id), payload: p, expires_at: expires.toISOString(),
    })
    if (insErr) return json({ error: 'no se pudo crear el código' }, 500)

    const company = String(companyName ?? '').replace(/[<>]/g, '').trim() || 'Diservenca'
    const s = (summary ?? {}) as Record<string, string>
    const row = (k: string, v?: string) => v ? `<tr><td style="padding:8px 14px;color:#7A4A20;font-size:13px;">${esc(k)}</td><td style="padding:8px 14px;text-align:right;font-weight:bold;color:#111;font-size:14px;">${esc(v)}</td></tr>` : ''
    // lista de renglones (uno por línea) para el detalle de lo que se autoriza; máximo 16 renglones de 160 caracteres
    const lines = (k: string, v?: string) => {
      const ls = String(v ?? '').split('\n').map((x) => x.trim()).filter(Boolean).slice(0, 16)
      return ls.length ? `<tr><td colspan="2" style="padding:8px 14px 10px;"><div style="color:#7A4A20;font-size:13px;margin-bottom:4px;">${esc(k)}</div>${ls.map((x) => `<div style="font-size:13px;color:#111;padding:3px 0;border-top:1px solid #F3D9C4;">${esc(x.slice(0, 160))}</div>`).join('')}</td></tr>` : ''
    }
    const html = `<!DOCTYPE html><html lang="es"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><meta name="color-scheme" content="light only"><meta name="supported-color-schemes" content="light only"><style>:root{color-scheme:light only;supported-color-schemes:light only}</style></head><body bgcolor="#f5f5f5" style="margin:0;background:#f5f5f5;font-family:Arial,sans-serif;padding:24px;">
<div style="max-width:560px;margin:auto;background:#ffffff;border-radius:12px;overflow:hidden;">
  <div style="height:6px;background:#E96B10;"></div>
  <div style="padding:28px 32px;">
    <div style="text-align:center;margin-bottom:20px;"><img src="https://app.diservenca.com/logo-mail-white.png" alt="${esc(company)}" width="280" style="width:280px;max-width:100%;height:auto;" /></div>
    <h2 style="color:#C4560A;margin:0 0 12px;">${isAjuste ? 'Autoriza un ajuste de inventario' : isDescuento ? 'Autoriza un descuento' : isPrecio ? 'Autoriza cambiar la lista de precios' : isDev ? 'Autoriza una devolución' : isPedido ? 'Autoriza aprobar un pedido con restricción de crédito' : isVoid ? 'Autoriza anular un pago' : 'Autoriza un cambio entre cuentas'}</h2>
    <p style="color:#555;margin:0 0 14px;line-height:1.5;"><strong>${esc(info.requester_name)}</strong> pide tu autorización para ${isAjuste ? 'hacer este ajuste de inventario' : isDescuento ? 'aplicar un descuento a un pedido' : isPrecio ? 'facturar con otra lista de precios' : isDev ? 'registrar esta devolución' : isPedido ? 'aprobar este pedido' : isVoid ? 'anular este movimiento' : 'este movimiento'}:</p>
    <table style="width:100%;border-collapse:collapse;background:#FCEBDD;border-radius:8px;margin-bottom:18px;">
      ${isAjuste ? row('Ajuste', s.what) + row('Productos', s.items) + row('Motivo', s.reason) : isDescuento ? row('Pedido', s.what) + row('Cliente', s.client) + row('Monto del descuento', s.amount) + row('Motivo', s.reason) : isPrecio ? row('Documento', s.what) + row('Cambio', s.reason) + row('Vendedor', s.seller) + row('Cliente', s.client) + lines('Artículos (precio en la lista nueva)', s.items) + row('Total del pedido', s.amount) : isDev ? row('Venta / factura', s.what) + row('Cliente', s.client) + row('Artículos', s.items) + row('Monto a devolver', s.amount) + row('Motivo', s.reason) : isPedido ? row('Pedido', s.what) + row('Cliente', s.client) + row('Monto del pedido', s.amount) + row('Dinero en tránsito / por confirmar', s.held) + row('Motivo de la restricción', s.reason) + row('Motivo de la excepción', s.note) : isVoid ? row('Qué se anula', s.what) + row('Cliente', s.client) + row('Monto', s.amount) + row('Motivo', s.reason) : row('Sale de', s.from) + row('Entra a', s.to) + row('Entrega', s.delivered) + row('Recibe', s.received)}
    </table>
    <p style="color:#555;margin:0 0 8px;text-align:center;">Si lo apruebas, dale este código a quien lo pidió:</p>
    <div style="text-align:center;font-size:34px;font-weight:bold;letter-spacing:8px;color:#111;background:#FCEBDD;border-radius:10px;padding:14px 0;margin:0 0 14px;">${code}</div>
    <p style="color:#B3261E;font-size:13px;text-align:center;margin:0 0 6px;"><strong>Vence en ${ttl} minuto${ttl === 1 ? '' : 's'}.</strong></p>
    <p style="color:#999;font-size:12px;line-height:1.5;margin:0;">Si no esperabas este correo o no estás de acuerdo con ${isAjuste ? 'el ajuste' : isDescuento ? 'el descuento' : isPrecio ? 'el cambio de precios' : isDev ? 'la devolución' : isPedido ? 'aprobar el pedido' : isVoid ? 'la anulación' : 'el movimiento'}, no compartas el código.</p>
    <p style="color:#999;font-size:12px;text-align:center;margin:20px 0 0;">${esc(company)} · Seguridad</p>
  </div>
</div></body></html>`

    const res = await fetch('https://api.resend.com/emails', {
      method: 'POST',
      headers: { Authorization: `Bearer ${Deno.env.get('RESEND_API_KEY')}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({
        from: `${company} <${Deno.env.get('SECURITY_FROM_EMAIL') ?? 'seguridad@diservenca.com'}>`,
        to: [to],
        subject: isAjuste ? `Código para autorizar un ajuste de inventario - ${company}` : isDescuento ? `Código para autorizar un descuento - ${company}` : isPrecio ? `Código para autorizar un cambio de lista de precios - ${company}` : isDev ? `Código para autorizar una devolución - ${company}` : isPedido ? `Código para autorizar un pedido con restricción de crédito - ${company}` : isVoid ? `Código para autorizar anular un pago - ${company}` : `Código para autorizar un cambio - ${company}`,
        html,
      }),
    })
    if (!res.ok) {
      await admin.from('cambio_codes').update({ expires_at: new Date().toISOString() }).eq('id', id)
      return json({ sent: false, reason: 'resend', detail: await res.text() }, 502)
    }
    // aviso push opcional (lo activa el administrador en Configuración > Seguridad): no incluye el código, solo avisa que llegó al correo
    let pushed = 0
    if (info.push) {
      try {
        const what = isAjuste ? 'un ajuste de inventario' : isDescuento ? 'un descuento' : isPrecio ? 'un cambio de lista de precios' : isDev ? 'una devolución' : isPedido ? 'un pedido con restricción de crédito' : isVoid ? 'anular un pago' : 'un cambio entre cuentas'
        const title = '🔐 Te piden una autorización'
        const body = `${info.requester_name} pide autorizar ${what}. El código llegó a tu correo (vence en ${ttl} minuto${ttl === 1 ? '' : 's'}).`
        pushed = await sendWebPush(admin, [String(approverId)], { title, body, url: '/', tag: `otp_${id}` })
        const { data: tokens } = await admin.from('fcm_tokens').select('token').eq('user_id', String(approverId))
        if (tokens?.length && Deno.env.get('FCM_SERVICE_ACCOUNT')) {
          const sa = JSON.parse(Deno.env.get('FCM_SERVICE_ACCOUNT')!)
          const now = getNumericDate(0)
          const pem = sa.private_key.replace('-----BEGIN PRIVATE KEY-----', '').replace('-----END PRIVATE KEY-----', '').replace(/\s/g, '')
          const key = await crypto.subtle.importKey('pkcs8', Uint8Array.from(atob(pem), (c) => c.charCodeAt(0)), { name: 'RSASSA-PKCS1-v1_5', hash: 'SHA-256' }, false, ['sign'])
          const jwt = await create({ alg: 'RS256', typ: 'JWT' }, { iss: sa.client_email, scope: 'https://www.googleapis.com/auth/firebase.messaging', aud: 'https://oauth2.googleapis.com/token', iat: now, exp: getNumericDate(3600) }, key)
          const tr = await fetch('https://oauth2.googleapis.com/token', { method: 'POST', headers: { 'Content-Type': 'application/x-www-form-urlencoded' }, body: new URLSearchParams({ grant_type: 'urn:ietf:params:oauth:grant-type:jwt-bearer', assertion: jwt }) })
          const accessToken = (await tr.json()).access_token as string
          for (const { token } of tokens) {
            const r = await fetch(`https://fcm.googleapis.com/v1/projects/${sa.project_id}/messages:send`, {
              method: 'POST', headers: { Authorization: `Bearer ${accessToken}`, 'Content-Type': 'application/json' },
              body: JSON.stringify({ message: { token, notification: { title, body }, android: { priority: 'high', notification: { sound: 'default' } }, data: { type: 'otp_request' } } }),
            })
            if (r.ok) pushed++
          }
        }
      } catch (_) { /* el correo ya salió: un fallo del aviso no cancela nada */ }
    }
    return json({ sent: true, codeId: id, expiresAt: expires.toISOString(), approverName: info.approver_name, pushed })
  } catch (e) {
    return json({ error: String(e) }, 500)
  }
})
