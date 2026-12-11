import { serve } from 'https://deno.land/std@0.168.0/http/server.ts'
import { sendWebPush } from './webpush.ts'
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2'
import { create, getNumericDate } from 'https://deno.land/x/djwt@v3.0.2/mod.ts'

const corsHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
}

async function getAccessToken(serviceAccount: { client_email: string; private_key: string; project_id: string }) {
  const now = getNumericDate(0)
  const payload = {
    iss: serviceAccount.client_email,
    scope: 'https://www.googleapis.com/auth/firebase.messaging',
    aud: 'https://oauth2.googleapis.com/token',
    iat: now,
    exp: getNumericDate(3600),
  }

  // Import private key
  const pemContents = serviceAccount.private_key
    .replace('-----BEGIN PRIVATE KEY-----', '')
    .replace('-----END PRIVATE KEY-----', '')
    .replace(/\s/g, '')
  const binaryDer = Uint8Array.from(atob(pemContents), (c) => c.charCodeAt(0))
  const cryptoKey = await crypto.subtle.importKey(
    'pkcs8',
    binaryDer,
    { name: 'RSASSA-PKCS1-v1_5', hash: 'SHA-256' },
    false,
    ['sign'],
  )

  const jwt = await create({ alg: 'RS256', typ: 'JWT' }, payload, cryptoKey)

  const tokenRes = await fetch('https://oauth2.googleapis.com/token', {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({
      grant_type: 'urn:ietf:params:oauth:grant-type:jwt-bearer',
      assertion: jwt,
    }),
  })

  const tokenData = await tokenRes.json()
  return tokenData.access_token as string
}

serve(async (req) => {
  if (req.method === 'OPTIONS') {
    return new Response('ok', { headers: corsHeaders })
  }

  try {
    const { userId, pedidoId, clientName, total } = await req.json()

    const supabase = createClient(
      Deno.env.get('SUPABASE_URL')!,
      Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!,
    )

    // Obtener todos los tokens FCM del usuario
    const { data: tokens, error } = await supabase
      .from('fcm_tokens')
      .select('token')
      .eq('user_id', userId)

    const numStr0 = String(pedidoId ?? '').padStart(4, '0')
    const web = await sendWebPush(supabase, [userId], {
      title: `🛒 Nuevo Pedido #${numStr0}`,
      body: clientName ? `${clientName} realizó un pedido por ${total}` : `Nuevo pedido por ${total}`,
      url: '/',
      tag: `new_pedido_${pedidoId ?? ''}`,
    })
    if (error || !tokens?.length) {
      return new Response(JSON.stringify({ sent: 0, web }), {
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      })
    }

    // Cargar service account desde secreto
    const serviceAccountJson = Deno.env.get('FCM_SERVICE_ACCOUNT')!
    const serviceAccount = JSON.parse(serviceAccountJson)
    const accessToken = await getAccessToken(serviceAccount)

    const projectId = serviceAccount.project_id
    const numStr = String(pedidoId ?? '').padStart(4, '0')
    const title = `🛒 Nuevo Pedido #${numStr}`
    const body = clientName
      ? `${clientName} realizó un pedido por ${total}`
      : `Nuevo pedido por ${total}`

    let sent = 0
    for (const { token } of tokens) {
      const res = await fetch(
        `https://fcm.googleapis.com/v1/projects/${projectId}/messages:send`,
        {
          method: 'POST',
          headers: {
            'Authorization': `Bearer ${accessToken}`,
            'Content-Type': 'application/json',
          },
          body: JSON.stringify({
            message: {
              token,
              notification: { title, body },
              android: { priority: 'high', notification: { sound: 'default' } },
              data: { pedidoId: String(pedidoId ?? ''), type: 'new_pedido' },
            },
          }),
        },
      )
      if (res.ok) sent++
    }

    return new Response(JSON.stringify({ sent, web }), {
      headers: { ...corsHeaders, 'Content-Type': 'application/json' },
    })
  } catch (e) {
    return new Response(JSON.stringify({ error: String(e) }), {
      status: 500,
      headers: { ...corsHeaders, 'Content-Type': 'application/json' },
    })
  }
})
