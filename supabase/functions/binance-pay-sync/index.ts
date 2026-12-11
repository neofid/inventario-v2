// Revisa los pagos recibidos por Binance Pay y los registra en Bancos; si coinciden con una cobranza
// (misma referencia = número de orden, mismo monto) la confirma sola.
// La consulta a Binance replica la de https://github.com/neofid/BinancePayments (GET /sapi/v1/pay/transactions firmado con HMAC-SHA256).
// Cuentas de Binance: se configuran en la app (Bancos > Métodos de pago > Binance); las claves quedan en el almacén cifrado de Supabase
// (tabla binance_accounts + vault). Se pueden tener varias. Si no hay ninguna configurada, se usan los secretos BINANCE_API_KEY / BINANCE_API_SECRET
// de Supabase (solo lectura) como hasta ahora. Opcional: BINANCE_API_BASE.
import { serve } from 'https://deno.land/std@0.168.0/http/server.ts'
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2'

const BASE = Deno.env.get('BINANCE_API_BASE') ?? 'https://api.binance.com'
const MIN_GAP_MS = 20_000 // evita consultar a Binance más de 3 veces por minuto aunque llamen varias veces

type PayTx = {
  orderType?: string
  transactionId: string
  orderId?: string
  transactionTime: number
  amount: string
  currency: string
  payerInfo?: { name?: string; binanceId?: string; accountId?: string }
}

async function hmacHex(secret: string, msg: string): Promise<string> {
  const key = await crypto.subtle.importKey('raw', new TextEncoder().encode(secret), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign'])
  const sig = await crypto.subtle.sign('HMAC', key, new TextEncoder().encode(msg))
  return Array.from(new Uint8Array(sig)).map((b) => b.toString(16).padStart(2, '0')).join('')
}

async function getPayTransactions(key: string, secret: string, days: number): Promise<PayTx[]> {
  const now = Date.now()
  const params = new URLSearchParams({
    startTimestamp: String(now - Math.min(days, 90) * 86_400_000),
    endTimestamp: String(now),
    limit: '100',
    recvWindow: '10000',
    timestamp: String(now),
  })
  params.append('signature', await hmacHex(secret, params.toString()))
  const res = await fetch(`${BASE}/sapi/v1/pay/transactions?${params}`, { headers: { 'X-MBX-APIKEY': key } })
  const text = await res.text()
  let body: any
  try { body = JSON.parse(text) } catch { throw new Error(`Binance respondió ${res.status}: ${text.slice(0, 160)}`) }
  if (!res.ok || (body.code && body.code !== '000000' && body.success === false)) {
    throw new Error(body.msg ?? body.message ?? `Binance error ${res.status}`)
  }
  return (body.data ?? []) as PayTx[]
}

serve(async (req) => {
  const json = (o: unknown, status = 200) => new Response(JSON.stringify(o), { status, headers: { 'Content-Type': 'application/json' } })
  try {
    const envKey = Deno.env.get('BINANCE_API_KEY')
    const envSecret = Deno.env.get('BINANCE_API_SECRET')

    const sb = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!)
    const { data: cfgs } = await sb.from('binance_pay_config').select('*').eq('enabled', true)
    if (!cfgs || cfgs.length === 0) return json({ ok: true, skipped: 'sin configuración activa' })

    const url = new URL(req.url)
    const days = Number(url.searchParams.get('days') ?? 3)
    const out: unknown[] = []

    for (const cfg of cfgs) {
      // cuentas configuradas en la app; si no hay ninguna, la conexión de siempre (secretos de Supabase)
      const { data: rows } = await sb.rpc('binance_account_creds', { p_user: cfg.user_id })
      type Acct = { id: number | null; label: string | null; key: string; secret: string; last_sync_at: string | null }
      let accts: Acct[] = (rows ?? []).map((r: any) => ({ id: r.id, label: r.label, key: r.api_key, secret: r.api_secret, last_sync_at: r.last_sync_at }))
      if (accts.length === 0) {
        const { count } = await sb.from('binance_accounts').select('id', { count: 'exact', head: true }).eq('user_id', cfg.user_id)
        if ((count ?? 0) > 0) { out.push({ user: cfg.user_id, skipped: 'hay cuentas de Binance, pero ninguna está activa' }); continue }
        if (!envKey || !envSecret) {
          await sb.from('binance_pay_config').update({ last_error: 'Falta configurar una cuenta de Binance' }).eq('user_id', cfg.user_id)
          out.push({ user: cfg.user_id, error: 'Falta configurar una cuenta de Binance' })
          continue
        }
        accts = [{ id: null, label: null, key: envKey, secret: envSecret, last_sync_at: cfg.last_sync_at }]
      }

      let any = false
      for (const a of accts) {
        if (a.last_sync_at && Date.now() - new Date(a.last_sync_at).getTime() < MIN_GAP_MS) {
          out.push({ user: cfg.user_id, account: a.label, skipped: 'consulta reciente' })
          continue
        }
        any = true
        const now = new Date().toISOString()
        const setStatus = async (patch: Record<string, unknown>) => {
          if (a.id !== null) await sb.from('binance_accounts').update(patch).eq('id', a.id)
        }
        try {
          const txs = await getPayTransactions(a.key, a.secret, days)
          // amount negativo = Diservenca envió el pago (egreso); positivo = lo recibió (ingreso). Antes se
          // descartaban los negativos, así que un retiro hecho directo por Binance Pay nunca bajaba el saldo.
          const items = txs
            .filter((t) => Number(t.amount) !== 0)
            .map((t) => ({
              transaction_id: t.transactionId,
              order_id: t.orderId ?? null,
              order_type: t.orderType,
              time_ms: t.transactionTime,
              amount: t.amount,
              currency: t.currency,
              payer_name: t.payerInfo?.name ?? null,
              payer_id: t.payerInfo?.binanceId ?? t.payerInfo?.accountId ?? null,
              raw: t,
            }))
          const ing = await sb.rpc('binance_pay_ingest', { p_user: cfg.user_id, p_items: items, p_account: a.id })
          if (ing.error) throw new Error(ing.error.message)
          await setStatus({ last_sync_at: now, last_ok_at: now, last_error: null })
          out.push({ user: cfg.user_id, account: a.label, fetched: txs.length, new: ing.data })
        } catch (e) {
          const msg = (e as Error).message
          await setStatus({ last_sync_at: now, last_error: msg.slice(0, 300) })
          if (a.id === null) await sb.from('binance_pay_config').update({ last_sync_at: now, last_error: msg.slice(0, 300) }).eq('user_id', cfg.user_id)
          out.push({ user: cfg.user_id, account: a.label, error: msg })
        }
      }
      if (any) {
        // una sola conciliación por empresa, con los pagos de todas sus cuentas
        const rec = await sb.rpc('binance_pay_reconcile', { p_user: cfg.user_id })
        // lo que entró por un Cambio (no por un cobro de cliente) también llega solo por este mismo sync:
        // se concilia contra el registro manual del Cambio para que no quede repetido como "Sin asignar"
        const recCambios = await sb.rpc('binance_pay_reconcile_cambios', { p_user: cfg.user_id })
        const now = new Date().toISOString()
        const failed = out.filter((o: any) => o.user === cfg.user_id && o.error).length
        if (rec.error) {
          await sb.from('binance_pay_config').update({ last_sync_at: now, last_error: rec.error.message.slice(0, 300) }).eq('user_id', cfg.user_id)
        } else {
          await sb.from('binance_pay_config').update({ last_sync_at: now, ...(failed === 0 ? { last_ok_at: now, last_error: null } : {}) }).eq('user_id', cfg.user_id)
        }
        out.push({ user: cfg.user_id, matched: rec.data, matched_cambios: recCambios.data })
      }
    }
    return json({ ok: true, results: out })
  } catch (e) {
    return json({ ok: false, error: (e as Error).message }, 500)
  }
})
