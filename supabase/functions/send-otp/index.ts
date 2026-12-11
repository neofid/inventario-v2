import { serve } from 'https://deno.land/std@0.168.0/http/server.ts'
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2'

const corsHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
}

serve(async (req) => {
  if (req.method === 'OPTIONS') {
    return new Response('ok', { headers: corsHeaders })
  }

  try {
    const body = await req.json()
    const { email, companyName, companyLogoUrl, action, code, orderNum, clientName, items, total, notes } = body

    const supabase = createClient(
      Deno.env.get('SUPABASE_URL')!,
      Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!,
    )

    const company = (companyName ?? '').trim() || 'el vendedor'
    // Diservenca: logo completo, desde el propio sitio (siempre disponible y con fondo transparente)
    const isDiservencaMail = company.trim().toLowerCase() === 'diservenca'
    const logoSrc = isDiservencaMail ? 'https://app.diservenca.com/logo-mail-white.png' : (companyLogoUrl ?? '').trim()
    const logoHtml = logoSrc
      ? `<div style="text-align:center;margin-bottom:20px;"><img src="${logoSrc}" alt="${company}" style="${isDiservencaMail ? 'width:280px;max-width:100%;height:auto;' : 'max-height:120px;max-width:320px;border-radius:8px;object-fit:contain;'}" /></div>`
      : ''
    const fromHeader = `${company.replace(/[<>]/g, '')} <${Deno.env.get('OTP_FROM_EMAIL') ?? 'no-reply@diservenca.com'}>`

    // Paleta de marca por empresa (opt-in). Por defecto todos usan el azul
    // clásico de la app; Diservenca usa su naranja de marca (logo).
    const isDiservenca = company.trim().toLowerCase() === 'diservenca'
    const brand = isDiservenca
      ? { accent: '#E96B10', accentDark: '#C4560A', tint: '#FCEBDD', tintLabel: '#7A4A20' }
      : { accent: '#1a73e8', accentDark: '#1a73e8', tint: '#f0f4ff', tintLabel: '#555' }

    // ── VERIFICAR código OTP ──
    if (action === 'verify') {
      const { data, error } = await supabase
        .from('otp_codes')
        .select('code, expires_at')
        .eq('email', email.toLowerCase())
        .single()

      if (error || !data) {
        return new Response(JSON.stringify({ valid: false, reason: 'not_found' }), {
          headers: { ...corsHeaders, 'Content-Type': 'application/json' },
        })
      }

      if (new Date(data.expires_at) < new Date()) {
        await supabase.from('otp_codes').delete().eq('email', email.toLowerCase())
        return new Response(JSON.stringify({ valid: false, reason: 'expired' }), {
          headers: { ...corsHeaders, 'Content-Type': 'application/json' },
        })
      }

      if (data.code !== String(code ?? '').trim()) {
        return new Response(JSON.stringify({ valid: false, reason: 'wrong_code' }), {
          headers: { ...corsHeaders, 'Content-Type': 'application/json' },
        })
      }

      await supabase.from('otp_codes').delete().eq('email', email.toLowerCase())
      return new Response(JSON.stringify({ valid: true }), {
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      })
    }

    // ── ENVIAR confirmación de pedido ──
    if (action === 'order-confirm') {
      const numStr = String(orderNum ?? '').padStart(4, '0')
      const itemsHtml = (items as { name: string; qty: number; price: string }[] ?? [])
        .map(i => `<tr>
          <td style="padding:8px 12px">${i.name}</td>
          <td style="padding:8px 12px;text-align:center">${i.qty}</td>
          <td style="padding:8px 12px;text-align:right">${i.price}</td>
        </tr>`).join('')

      const res = await fetch('https://api.resend.com/emails', {
        method: 'POST',
        headers: {
          'Authorization': `Bearer ${Deno.env.get('RESEND_API_KEY')}`,
          'Content-Type': 'application/json',
        },
        body: JSON.stringify({
          from: fromHeader,
          to: [email],
          subject: `✅ Pedido N° ${numStr} confirmado — ${company}`,
          html: `<!DOCTYPE html>
<html lang="es"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><meta name="color-scheme" content="light only"><meta name="supported-color-schemes" content="light only"><style>:root{color-scheme:light only;supported-color-schemes:light only}</style></head><body bgcolor="#f5f5f5" style="font-family:sans-serif;background:#f5f5f5;padding:24px;">
<div style="max-width:560px;margin:auto;background:#fff;border-radius:12px;padding:32px;">
  ${logoHtml}
  <h2 style="color:#1a1a2e;margin-top:0;">✅ Pedido recibido</h2>
  <p style="color:#555;">Hola <strong>${clientName ?? ''}</strong>, tu pedido ha sido registrado exitosamente en <strong>${company}</strong>.</p>
  <div style="background:${brand.tint};border-radius:8px;padding:12px 16px;margin:16px 0;">
    <span style="font-size:13px;color:${brand.tintLabel}">Número de pedido:</span>
    <span style="font-size:20px;font-weight:bold;color:${brand.accentDark};margin-left:10px">N° ${numStr}</span>
  </div>
  <table style="width:100%;border-collapse:collapse;margin:16px 0;font-size:13px;">
    <thead>
      <tr style="background:${brand.accent};color:white;">
        <th style="padding:10px 12px;text-align:left">Producto</th>
        <th style="padding:10px 12px;text-align:center">Cant.</th>
        <th style="padding:10px 12px;text-align:right">Subtotal</th>
      </tr>
    </thead>
    <tbody>${itemsHtml}</tbody>
    <tfoot>
      <tr style="background:${brand.tint};">
        <td colspan="2" style="padding:12px;font-weight:bold;font-size:14px">TOTAL</td>
        <td style="padding:12px;text-align:right;font-weight:bold;font-size:18px;color:${brand.accentDark}">${total}</td>
      </tr>
    </tfoot>
  </table>
  ${notes ? `<p style="color:#555;font-size:13px;border-left:3px solid ${brand.accent};padding-left:12px">📝 ${notes}</p>` : ''}
  <p style="color:#888;font-size:12px;margin-top:24px">El vendedor se pondrá en contacto contigo para coordinar el despacho.</p>
  <p style="color:#ccc;font-size:11px;text-align:center;margin-top:16px">Generado con Inventario App</p>
</div></body></html>`,
        }),
      })

      return new Response(JSON.stringify({ sent: res.ok }), {
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      })
    }

    // ── ENVIAR código OTP ──
    const otp = Math.floor(100000 + Math.random() * 900000).toString()
    const expiresAt = new Date(Date.now() + 10 * 60 * 1000).toISOString()

    const { error: upsertErr } = await supabase.from('otp_codes').upsert({
      email: email.toLowerCase(),
      code: otp,
      expires_at: expiresAt,
    }, { onConflict: 'email' })

    if (upsertErr) throw new Error(`DB error: ${upsertErr.message}`)

    const res = await fetch('https://api.resend.com/emails', {
      method: 'POST',
      headers: {
        'Authorization': `Bearer ${Deno.env.get('RESEND_API_KEY')}`,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({
        from: fromHeader,
        to: [email],
        subject: 'Código de verificación para tu pedido',
        html: `<!DOCTYPE html>
<html lang="es"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><meta name="color-scheme" content="light only"><meta name="supported-color-schemes" content="light only"><style>:root{color-scheme:light only;supported-color-schemes:light only}</style></head><body bgcolor="#f5f5f5" style="font-family:sans-serif;background:#f5f5f5;padding:24px;">
<div style="max-width:480px;margin:auto;background:#fff;border-radius:12px;padding:32px;">
  ${logoHtml}
  <h2 style="color:#1a1a2e;margin-top:0;">Verificación de pedido</h2>
  <p style="color:#555;">Tu código de verificación para confirmar el pedido con <strong>${company}</strong> es:</p>
  <div style="background:${brand.tint};border-radius:10px;padding:24px;text-align:center;margin:24px 0;">
    <span style="font-size:38px;font-weight:bold;letter-spacing:10px;color:${brand.accentDark};">${otp.split('').join(' ')}</span>
  </div>
  <p style="color:#888;font-size:13px;">Este código expira en 10 minutos. Si no solicitaste este pedido, ignora este mensaje.</p>
</div></body></html>`,
      }),
    })

    if (!res.ok) {
      const err = await res.text()
      throw new Error(`Resend error: ${err}`)
    }

    return new Response(JSON.stringify({ sent: true }), {
      headers: { ...corsHeaders, 'Content-Type': 'application/json' },
    })

  } catch (e) {
    return new Response(JSON.stringify({ error: String(e) }), {
      status: 500,
      headers: { ...corsHeaders, 'Content-Type': 'application/json' },
    })
  }
})
