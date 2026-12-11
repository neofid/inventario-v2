import { serve } from 'https://deno.land/std@0.168.0/http/server.ts'

// Puente para que los paneles de Pastelven Y Pizzería Aromas puedan pedir el
// envío de un WhatsApp de notificación (pago, cambio de estatus, etc.), sin
// exponerles nunca las credenciales reales de WhatsApp (WA_TOKEN/WA_PHONE_ID
// viven solo aquí). El campo "business" del payload decide marca, nombre del
// negocio y dominio de tracking a usar en el mensaje — 'pastelven' (default)
// o 'aromas'.

const BUSINESS_CONFIG: Record<string, { label: string; trackingBaseUrl: string }> = {
  pastelven: { label: 'Pastelven', trackingBaseUrl: 'https://web-pi-fawn-48.vercel.app' },
  aromas:    { label: 'Pizzería Aromas', trackingBaseUrl: 'https://pizzeria-aromas.vercel.app' },
}

const WA_TOKEN    = Deno.env.get('WA_TOKEN')!
const WA_PHONE_ID = Deno.env.get('WA_PHONE_ID')!
const NOTIFY_SECRET = Deno.env.get('PASTELVEN_NOTIFY_SECRET')!

const corsHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, content-type',
}

async function sendWhatsAppMessage(to: string, text: string) {
  const res = await fetch(`https://graph.facebook.com/v18.0/${WA_PHONE_ID}/messages`, {
    method: 'POST',
    headers: { 'Authorization': `Bearer ${WA_TOKEN}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ messaging_product: 'whatsapp', to, type: 'text', text: { body: text } }),
  })
  return res.json()
}

function buildMessage(
  business: string,
  orderNumber: number,
  type: string,
  status?: string,
  amount?: number,
  orderTotal?: number,
  trackingToken?: string,
  displayAmount?: string,
  detail?: string,
): string {
  const cfg = BUSINESS_CONFIG[business] ?? BUSINESS_CONFIG.pastelven
  const marca = cfg.label
  const numero = `#${String(orderNumber).padStart(4, '0')}`
  // displayAmount viene ya formateado en la moneda correcta (Bs si el
  // pedido es Pago Móvil, calculado por el panel con la tasa configurada) —
  // si no llega, se cae a mostrar el monto en USD.
  const monto = displayAmount || `$${Number(amount ?? 0).toFixed(2)}`
  if (type === 'order_confirmation') {
    const trackingUrl = `${cfg.trackingBaseUrl}/track.html?t=${trackingToken}`
    return `✅ ¡Recibimos tu pedido ${numero} de *${marca}*! Te contactaremos por aquí para coordinar el pago y la entrega.\n\n` +
      `🔗 En este link puedes ver el *estatus de tu pedido* en cualquier momento:\n${trackingUrl}`
  }
  if (type === 'payment_reminder') {
    return `⏰ Recuerda realizar y enviar tu *comprobante de pago* por un total de *${monto}* para que tu pedido ${numero} de *${marca}* pueda ser despachado.`
  }
  if (type === 'balance_reminder') {
    return `Recibimos tu pago, pero aún falta *${monto}* para completar tu pedido ${numero} de *${marca}*. Por favor envía el comprobante del restante para poder despacharlo.`
  }
  if (type === 'delivery_fee') {
    // "monto" ya viene como el SALDO PENDIENTE real (total + delivery menos
    // lo ya aprobado), en la moneda correcta según el método de pago — lo
    // calcula el trigger de la base de datos, no se recalcula aquí en USD.
    return `🛵 Ya tenemos el costo del delivery de tu pedido ${numero} de *${marca}*. El total pendiente por pagar (incluyendo delivery) es *${monto}*.`
  }
  if (type === 'modification_approved') {
    const cambios = detail ? ` Cambios: ${detail}.` : ''
    if ((amount ?? 0) > 0.01) {
      return `✏️ Aprobamos los cambios a tu pedido ${numero} de *${marca}*.${cambios} Con el nuevo total, falta *${monto}* por pagar — envía el comprobante del restante cuando puedas.`
    }
    return `✏️ Aprobamos los cambios a tu pedido ${numero} de *${marca}*.${cambios} No hay ningún monto adicional por pagar. 🥟`
  }
  if (type === 'modification_refund') {
    const cambios = detail ? ` Cambios: ${detail}.` : ''
    return `✏️ Aprobamos los cambios a tu pedido ${numero} de *${marca}*.${cambios} Con el nuevo total te quedó un saldo a favor de *${monto}* — cuéntanos por aquí a qué cuenta o método deseas que te reembolsemos ese monto.`
  }
  if (type === 'modification_rejected') {
    const cambios = detail ? ` (${detail})` : ''
    return `❌ No pudimos aprobar los cambios que pediste para tu pedido ${numero} de *${marca}*${cambios}. Contáctanos por aquí si tienes dudas.`
  }
  if (type === 'status_change') {
    const statusMessages: Record<string, string> = {
      en_preparacion: `👩‍🍳 ¡Tu pedido ${numero} de *${marca}* ya está en preparación!`,
      preparado: `✅ ¡Tu pedido ${numero} de *${marca}* ya está listo!`,
      listo_retiro: `✅ ¡Tu pedido ${numero} de *${marca}* ya está listo!`,
      en_camino: `🛵 ¡Tu pedido ${numero} de *${marca}* va en camino!`,
      completado: `🎉 ¡Tu pedido ${numero} de *${marca}* fue entregado! Gracias por tu compra. 🥟\n\nRecuerda que también puedes hacer tus próximos pedidos directamente desde nuestra tienda en línea:\n${cfg.trackingBaseUrl}`,
      cancelado: `❌ Tu pedido ${numero} de *${marca}* fue cancelado. Si tienes dudas, contáctanos por aquí.`,
    }
    return statusMessages[status ?? ''] ?? `Actualización de tu pedido ${numero} de ${marca}: ${status}.`
  }
  // type === 'payment' (o sin type, por compatibilidad)
  if (status === 'aprobado') {
    return `✅ ¡Pago confirmado! Tu pedido ${numero} de *${marca}* ya está siendo preparado. Te avisaremos cuando esté listo. 🥟`
  }
  if (status === 'rechazado') {
    return `❌ No pudimos verificar el pago de tu pedido ${numero} de *${marca}*. Por favor envía nuevamente la captura del comprobante o contáctanos para resolverlo.`
  }
  return `Actualización de tu pedido ${numero} de ${marca}: ${status}.`
}

serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: corsHeaders })
  if (req.method !== 'POST') return new Response('Method not allowed', { status: 405, headers: corsHeaders })

  const auth = req.headers.get('authorization') ?? ''
  if (auth !== `Bearer ${NOTIFY_SECRET}`) {
    return new Response(JSON.stringify({ error: 'unauthorized' }), { status: 401, headers: corsHeaders })
  }

  try {
    const { business, phone, orderNumber, status, type, amount, orderTotal, trackingToken, displayAmount, detail } = await req.json()
    const modificationTypes = ['modification_approved', 'modification_refund', 'modification_rejected']
    if (!phone || !orderNumber || (!status && !amount && !displayAmount && type !== 'order_confirmation' && !modificationTypes.includes(type))) {
      return new Response(JSON.stringify({ error: 'phone, orderNumber y status/amount son requeridos' }), {
        status: 400, headers: corsHeaders,
      })
    }
    const message = buildMessage(business ?? 'pastelven', orderNumber, type ?? 'payment', status, amount, orderTotal, trackingToken, displayAmount, detail)
    const data = await sendWhatsAppMessage(phone, message)
    console.log('pastelven-notify sent to', phone, JSON.stringify(data))
    return new Response(JSON.stringify({ ok: true, data }), { status: 200, headers: corsHeaders })
  } catch (e) {
    console.error('pastelven-notify error:', e)
    return new Response(JSON.stringify({ error: String(e) }), { status: 500, headers: corsHeaders })
  }
})
