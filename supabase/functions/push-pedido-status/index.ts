// Aviso push (celular/web) para dos cosas distintas, según qué venga en el body:
//   1) { pedidoId } — aviso cuando un pedido llega a la cola de un rol: nuevo -> oficina · aprobado -> almacén · preparado -> oficina.
//      Antes "listo_despacho" también avisaba a TODOS los despachadores; ahora el despachador solo se avisa por ruta (ver 2),
//      dirigido solo al que lleva esa ruta, no a todo el rol.
//   2) { driverId, title, body } — aviso directo a un despachador puntual: ruta nueva asignada, pedido agregado o retirado de
//      su ruta. Lo arman las funciones SQL de rutas (ya saben el texto exacto), este endpoint solo entrega el push.
// Lo llama un trigger/función de la base de datos (pg_net); el llamador no puede inventar el destinatario del caso 1 (se
// resuelve aquí desde el pedido), y en el caso 2 el destinatario es siempre un solo despachador puntual.
import { serve } from 'https://deno.land/std@0.168.0/http/server.ts'
import { sendWebPush } from './webpush.ts'
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2'
import { create, getNumericDate } from 'https://deno.land/x/djwt@v3.0.2/mod.ts'

const corsHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
}

async function getAccessToken(sa: { client_email: string; private_key: string }) {
  const now = getNumericDate(0)
  const pem = sa.private_key.replace('-----BEGIN PRIVATE KEY-----', '').replace('-----END PRIVATE KEY-----', '').replace(/\s/g, '')
  const der = Uint8Array.from(atob(pem), (c) => c.charCodeAt(0))
  const key = await crypto.subtle.importKey('pkcs8', der, { name: 'RSASSA-PKCS1-v1_5', hash: 'SHA-256' }, false, ['sign'])
  const jwt = await create({ alg: 'RS256', typ: 'JWT' }, {
    iss: sa.client_email,
    scope: 'https://www.googleapis.com/auth/firebase.messaging',
    aud: 'https://oauth2.googleapis.com/token',
    iat: now,
    exp: getNumericDate(3600),
  }, key)
  const res = await fetch('https://oauth2.googleapis.com/token', {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({ grant_type: 'urn:ietf:params:oauth:grant-type:jwt-bearer', assertion: jwt }),
  })
  return (await res.json()).access_token as string
}

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...corsHeaders, 'Content-Type': 'application/json' } })

// Envía el push (web + FCM) a una lista de account_id. Común a los dos casos de arriba.
async function sendToAccounts(
  supabase: ReturnType<typeof createClient>,
  ids: string[],
  title: string,
  body: string,
  tag: string,
  dataExtra: Record<string, string>,
  dryRun: boolean,
  icon: string = 'ic_stat_box',
) {
  if (!ids.length) return json({ sent: 0, reason: 'sin destinatarios' })
  const { data: tokens } = await supabase.from('fcm_tokens').select('token').in('user_id', ids)
  if (dryRun) {
    const { count } = await supabase.from('web_push_subs').select('id', { count: 'exact', head: true }).in('user_id', ids)
    return json({ title, body, accounts: ids.length, tokens: tokens?.length ?? 0, web: count ?? 0 })
  }
  // la web (Safari/iPhone instalado, Chrome, escritorio) recibe el mismo aviso
  const web = await sendWebPush(supabase, ids, { title, body, url: '/', tag })
  if (!tokens?.length) return json({ sent: 0, web, reason: 'sin teléfonos registrados' })

  const sa = JSON.parse(Deno.env.get('FCM_SERVICE_ACCOUNT')!)
  const accessToken = await getAccessToken(sa)
  let sent = 0
  const dead: string[] = []
  for (const { token } of tokens) {
    const res = await fetch(`https://fcm.googleapis.com/v1/projects/${sa.project_id}/messages:send`, {
      method: 'POST',
      headers: { Authorization: `Bearer ${accessToken}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({
        message: {
          token,
          notification: { title, body },
          android: { priority: 'high', notification: { sound: 'default', channel_id: 'pedidos_channel', icon } },
          data: dataExtra,
        },
      }),
    })
    if (res.ok) sent++
    else if (res.status === 404) dead.push(token) // teléfono dado de baja
  }
  if (dead.length) await supabase.from('fcm_tokens').delete().in('token', dead)
  return json({ sent, web, removed: dead.length })
}

serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: corsHeaders })
  try {
    const payload = await req.json()
    const supabase = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!)

    // Caso 2: aviso directo a un despachador puntual (ruta nueva / pedido agregado o retirado de su ruta).
    if (payload.driverId) {
      const { driverId, title, body, tag, dryRun } = payload
      if (!title || !body) return json({ error: 'Falta title o body' }, 400)
      return await sendToAccounts(supabase, [driverId], title, body, tag || 'ruta', { type: 'ruta_evento' }, !!dryRun, 'ic_stat_truck')
    }

    // Caso 1: aviso por cambio de estado del pedido (nuevo/aprobado/preparado).
    const { pedidoId, dryRun } = payload
    if (!pedidoId) return json({ error: 'Falta pedidoId o driverId' }, 400)

    const { data: ped } = await supabase
      .from('pedidos')
      .select('id, user_id, status, client_name, prep_changes')
      .eq('id', pedidoId)
      .maybeSingle()
    if (!ped) return json({ sent: 0, reason: 'pedido no existe' })

    // anti-abuso: solo si el pedido cambió a este estado hace poco
    const { data: log } = await supabase
      .from('pedido_status_log')
      .select('at')
      .eq('pedido_id', ped.id)
      .eq('status', ped.status)
      .order('at', { ascending: false })
      .limit(1)
    const last = log?.[0]?.at ? new Date(log[0].at).getTime() : 0
    if (!dryRun && Date.now() - last > 120_000) return json({ sent: 0, reason: 'cambio no reciente' })

    const num = String(ped.id).padStart(4, '0')
    const cliente = ped.client_name || 'Sin cliente'
    // "listo_despacho" ya no avisa aquí a todo el rol despachador: ahora avisa el SQL de rutas, solo al
    // despachador puntual que lleva esa ruta (ruta nueva / pedido agregado / pedido retirado).
    const rules: Record<string, { role: string; title: string; body: string }> = {
      nuevo: { role: 'oficina', title: `📦 Pedido nuevo #${num}`, body: cliente },
      aprobado: { role: 'almacen', title: `📦 Pedido por preparar #${num}`, body: cliente },
      preparado: {
        role: 'oficina',
        title: `✅ Pedido #${num} preparado`,
        body: ped.prep_changes ? `${cliente} · Almacén despachó menos de lo pedido: revísalo y factúralo` : `${cliente} · listo para facturar`,
      },
    }
    const rule = rules[ped.status]
    if (!rule) return json({ sent: 0, reason: 'estado sin aviso' })

    const { data: accounts } = await supabase
      .from('role_accounts')
      .select('account_id')
      .eq('target_user_id', ped.user_id)
      .eq('role', rule.role)
      .eq('active', true)
    const ids = (accounts ?? []).map((a) => a.account_id)
    return await sendToAccounts(supabase, ids, rule.title, rule.body, `pedido_${ped.id}_${ped.status}`, { pedidoId: String(ped.id), type: `pedido_${ped.status}` }, !!dryRun)
  } catch (e) {
    return json({ error: String(e) }, 500)
  }
})
