// Envío de notificaciones push a la web (Safari/iPhone instalado, Chrome, escritorio) con Web Push estándar (claves VAPID).
// Se usa junto al envío a Android (FCM): cada dispositivo registrado en web_push_subs recibe el mismo aviso.
import webpush from 'npm:web-push@3.6.7'

// deno-lint-ignore no-explicit-any
export async function sendWebPush(supabase: any, userIds: string[], payload: { title: string; body: string; url?: string; tag?: string }): Promise<number> {
  const pub = Deno.env.get('VAPID_PUBLIC_KEY')
  const priv = Deno.env.get('VAPID_PRIVATE_KEY')
  if (!pub || !priv || !userIds.length) return 0
  try {
    webpush.setVapidDetails('mailto:soporte@diservenca.com', pub, priv)
    const { data: subs } = await supabase.from('web_push_subs').select('id, endpoint, p256dh, auth').in('user_id', userIds)
    if (!subs?.length) return 0
    let sent = 0
    const dead: string[] = []
    await Promise.all(subs.map(async (s: { id: string; endpoint: string; p256dh: string; auth: string }) => {
      try {
        await webpush.sendNotification({ endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } }, JSON.stringify(payload), { TTL: 3600, urgency: 'high' })
        sent++
      } catch (e) {
        const code = (e as { statusCode?: number }).statusCode
        if (code === 404 || code === 410) dead.push(s.id) // dispositivo dado de baja
      }
    }))
    if (dead.length) await supabase.from('web_push_subs').delete().in('id', dead)
    return sent
  } catch (_) {
    return 0
  }
}
