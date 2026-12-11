// Respaldo diario por correo: exporta todas las tablas, las comprime en un .zip (con contraseña si se configuró) y lo envía como adjunto
// a los correos elegidos en Configuración › Respaldo y Restauración. Guarda además una copia privada en el almacenamiento ('respaldos').
// Dos formas de llamarla:
//   { mode: 'tick' }  la despierta la tarea programada cada hora; solo envía si toca (día y hora configurados, y todavía no se envió en ese horario).
//   { mode: 'now' }   el administrador pulsa "Enviar ahora" (con su sesión); envía en el momento.  { mode: 'now', dry: true } solo prueba, sin enviar.
// Requiere RESEND_API_KEY y el dominio verificado en Resend. Remitente: DOCS_FROM_EMAIL (por defecto cobranza@diservenca.com).
import { serve } from 'https://deno.land/std@0.168.0/http/server.ts'
import { encode } from 'https://deno.land/std@0.168.0/encoding/base64.ts'
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2'
import * as zip from 'https://deno.land/x/zipjs@v2.7.52/index.js'
import * as PDFLib from 'https://esm.sh/pdf-lib@1.17.1'
import { buildCxcPdf } from './cxc_pdf.ts'

zip.configure({ useWebWorkers: false })

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
}
const json = (b: unknown, status = 200) => new Response(JSON.stringify(b), { status, headers: { ...cors, 'Content-Type': 'application/json' } })
const esc = (s: unknown) => String(s ?? '').replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]!))
const fmtBytes = (n: number) => (n >= 1048576 ? `${(n / 1048576).toFixed(1)} MB` : `${Math.max(1, Math.round(n / 1024))} KB`)

type Settings = {
  user_id: string; enabled: boolean; hours: number[]; days: number[]; tz: string; recipients: string[]; zip_password: string | null; keep_copy: boolean; include_data: boolean; include_cxc_pdf: boolean; include_cxp_pdf: boolean; pdf_separate: boolean; last_sent_at: string | null
}

const WEEKDAY: Record<string, number> = { Mon: 1, Tue: 2, Wed: 3, Thu: 4, Fri: 5, Sat: 6, Sun: 7 }

/** Fecha, hora y día de la semana (1 = lunes ... 7 = domingo) de un instante en la zona horaria elegida. */
function localParts(tz: string, at: Date = new Date()) {
  const p = Object.fromEntries(
    new Intl.DateTimeFormat('en-CA', { timeZone: tz, year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', hour12: false })
      .formatToParts(at).map((x) => [x.type, x.value]),
  )
  const wd = new Intl.DateTimeFormat('en-US', { timeZone: tz, weekday: 'short' }).format(at)
  return { date: `${p.year}-${p.month}-${p.day}`, hour: Number(p.hour) % 24, weekday: WEEKDAY[wd] ?? 1 }
}
const localNow = (tz: string) => localParts(tz)

type PdfFile = { name: string; label: string; bytes: Uint8Array }

async function runBackup(admin: ReturnType<typeof createClient>, s: Settings, opts: { dry?: boolean; preview?: 'cxc' | 'cxp' }) {
  const stamp = localNow(s.tz).date
  const password = (s.zip_password ?? '').trim()
  const wantData = s.include_data !== false
  const wantCxc = s.include_cxc_pdf !== false
  const wantCxp = s.include_cxp_pdf === true
  if (!opts.preview && !wantData && !wantCxc && !wantCxp) throw new Error('No hay nada elegido para enviar')

  // PDF detallado de cuentas por cobrar o por pagar
  const gen = new Intl.DateTimeFormat('es', { timeZone: s.tz, day: '2-digit', month: '2-digit', year: 'numeric', hour: '2-digit', minute: '2-digit', hour12: true }).format(new Date())
  const makePdf = async (kind: 'cobrar' | 'pagar'): Promise<PdfFile> => {
    const { data: rep, error: repErr } = await admin.rpc(kind === 'cobrar' ? 'backup_cxc_report' : 'backup_cxp_report', { p_owner: s.user_id })
    if (repErr || !rep) throw new Error(`No se pudo preparar el PDF de cuentas por ${kind}: ` + (repErr?.message ?? 'sin datos'))
    const bytes = await buildCxcPdf(PDFLib, rep, { asOf: stamp, generado: gen, zona: s.tz.split('/').pop()!.replace('_', ' '), kind })
    return { name: `cuentas-por-${kind}-${stamp}.pdf`, label: `Cuentas por ${kind}`, bytes }
  }
  if (opts.preview) {
    const f = await makePdf(opts.preview === 'cxp' ? 'pagar' : 'cobrar')
    return { pdf_base64: encode(f.bytes), bytes: f.bytes.length }
  }
  const pdfs: PdfFile[] = []
  if (wantCxc) pdfs.push(await makePdf('cobrar'))
  if (wantCxp) pdfs.push(await makePdf('pagar'))

  // datos de todas las tablas
  let dump: Record<string, unknown[]> = {}
  if (wantData) {
    const { data, error } = await admin.rpc('backup_export')
    if (error || !data) throw new Error('No se pudo exportar la base: ' + (error?.message ?? 'sin datos'))
    dump = data as Record<string, unknown[]>
  }
  const tables = Object.keys(dump).sort()

  const writer = new zip.ZipWriter(new zip.Uint8ArrayWriter(), { level: 9, ...(password ? { password, encryptionStrength: 3 } : {}) })
  let rowsTotal = 0
  for (const t of tables) {
    const rows = dump[t]
    if (!t.startsWith('_')) rowsTotal += rows.length
    await writer.add(`respaldo-${stamp}/${t}.json`, new zip.TextReader(JSON.stringify(rows)))
  }
  for (const f of pdfs) await writer.add(`respaldo-${stamp}/${f.name}`, new zip.Uint8ArrayReader(f.bytes))
  await writer.add(`respaldo-${stamp}/LEEME.txt`, new zip.TextReader(
    `Respaldo generado el ${stamp}.\n` +
    (wantData ? `Cada archivo .json es una tabla de la base de datos. El archivo _archivos_en_almacenamiento.json lista las fotos y documentos (no incluye las imágenes).\n` : '') +
    pdfs.map((f) => `El PDF ${f.name} es el detalle completo de ${f.label.toLowerCase()}: resumen, antigüedad del saldo y cada factura con sus abonos.\n`).join('') +
    (wantData ? `No incluye claves, códigos ni tokens de acceso. La estructura de la base está en el proyecto; la restauración completa se hace con el respaldo del plan de Supabase.\n` : '')))
  const bytes: Uint8Array = await writer.close()
  const summary = { tablas: tables.filter((t) => !t.startsWith('_')).length, registros: rowsTotal, bytes: bytes.length, cifrado: !!password, pdfs: pdfs.map((f) => f.name), datos: wantData }
  if (opts.dry) return { ...summary, enviados: 0, dry: true }

  const { data: us } = await admin.from('user_settings').select('company_name').eq('user_id', s.user_id).maybeSingle()
  const company = String(us?.company_name ?? '').replace(/[<>]/g, '').trim() || 'Diservenca'
  const filename = `respaldo-${company.toLowerCase().replace(/[^a-z0-9]+/g, '-')}-${stamp}.zip`

  // copia privada en el almacenamiento (si falla, el correo sale igual)
  let stored = false
  if (s.keep_copy) {
    const up = await admin.storage.from('respaldos').upload(`${s.user_id}/${filename}`, bytes, { contentType: 'application/zip', upsert: true })
    stored = !up.error
  }

  const from = `${company} <${Deno.env.get('BACKUP_FROM_EMAIL') ?? 'soporte@diservenca.com'}>`
  const contenido = [wantData ? 'Datos de todas las tablas' : '', ...pdfs.map((f) => `PDF de ${f.label.toLowerCase()}`)].filter(Boolean)
  const rows: [string, string][] = [
    ['Fecha', stamp],
    ['Contenido', contenido.join(' · ')],
    ...(wantData ? [['Tablas', String(summary.tablas)], ['Registros', rowsTotal.toLocaleString('es')]] as [string, string][] : []),
    ['Tamaño del archivo', fmtBytes(bytes.length)],
    ['Contraseña', password ? 'Sí (cifrado AES-256)' : 'No'],
    ...(pdfs.length && s.pdf_separate ? [['PDF aparte', 'También adjunto fuera del zip (sin contraseña)'] as [string, string]] : []),
  ]
  const rowsHtml = rows.map(([k, v]) => `<tr><td style="padding:8px 14px;color:#7A4A20;font-size:13px;vertical-align:top;">${esc(k)}</td><td style="padding:8px 14px;text-align:right;font-weight:bold;color:#111;font-size:14px;">${esc(v)}</td></tr>`).join('')
  const titulo = wantData ? 'Respaldo diario de tus datos' : 'Respaldo diario: ' + pdfs.map((f) => f.label.toLowerCase()).join(' y ')
  const html = `<!DOCTYPE html><html lang="es"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><meta name="color-scheme" content="light only"><meta name="supported-color-schemes" content="light only"><style>:root{color-scheme:light only;supported-color-schemes:light only}</style></head><body bgcolor="#f5f5f5" style="margin:0;background:#f5f5f5;font-family:Arial,sans-serif;padding:24px;">
<div style="max-width:560px;margin:auto;background:#ffffff;border-radius:12px;overflow:hidden;">
  <div style="height:6px;background:#E96B10;"></div>
  <div style="padding:28px 32px;">
    <div style="text-align:center;margin-bottom:20px;"><img src="https://app.diservenca.com/logo-mail-white.png" alt="${esc(company)}" width="280" style="width:280px;max-width:100%;height:auto;" /></div>
    <h2 style="color:#C4560A;margin:0 0 12px;">${esc(titulo)}</h2>
    <p style="color:#555;margin:0 0 18px;line-height:1.5;">Adjunto va el respaldo de hoy en un archivo comprimido (.zip). Guárdalo en un lugar seguro: contiene información de clientes, cobros y ventas.</p>
    <table style="width:100%;border-collapse:collapse;background:#FCEBDD;border-radius:8px;">${rowsHtml}</table>
    ${password ? '<p style="color:#555;font-size:13px;margin:16px 0 0;line-height:1.5;">El archivo tiene contraseña. Ábrelo con 7-Zip, WinRAR o Keka (el explorador de Windows no abre este tipo de cifrado).</p>' : ''}
    <p style="color:#999;font-size:12px;text-align:center;margin:24px 0 0;">${esc(company)} · Calidad y servicio</p>
  </div>
</div></body></html>`
  const attachments = [{ filename, content: encode(bytes) }, ...(s.pdf_separate ? pdfs.map((f) => ({ filename: f.name, content: encode(f.bytes) })) : [])]
  const results = await Promise.all(s.recipients.map(async (to) => {
    const res = await fetch('https://api.resend.com/emails', {
      method: 'POST',
      headers: { Authorization: `Bearer ${Deno.env.get('RESEND_API_KEY')}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({ from, to: [to], subject: `Respaldo diario ${stamp} - ${company}`, html, attachments }),
    })
    return { to, ok: res.ok, detail: res.ok ? undefined : (await res.text()).slice(0, 200) }
  }))
  const ok = results.filter((r) => r.ok).length
  return { ...summary, enviados: ok, fallidos: results.filter((r) => !r.ok), copia_guardada: stored, filename }
}

serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors })
  try {
    const body = await req.json().catch(() => ({}))
    const mode = body.mode === 'now' ? 'now' : 'tick'
    const admin = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!)

    const finish = async (s: Settings, r: Record<string, unknown>) => {
      const sent = Number(r.enviados ?? 0)
      const failed = Array.isArray(r.fallidos) ? r.fallidos.length : 0
      const status = sent > 0 ? 'ok' : 'error'
      const detail = sent > 0
        ? `Enviado a ${sent} correo${sent === 1 ? '' : 's'}${failed ? ` (${failed} fallaron)` : ''}${r.copia_guardada ? ' · copia guardada' : ''}`
        : 'No se pudo enviar a ningún correo' + (failed ? `: ${JSON.stringify(r.fallidos).slice(0, 300)}` : '')
      await admin.from('backup_settings').update({
        last_status: status, last_detail: detail, last_bytes: Number(r.bytes ?? 0),
        ...(sent > 0 ? { last_sent_at: new Date().toISOString() } : {}),
      }).eq('user_id', s.user_id)
    }
    const fail = async (s: Settings, e: unknown) => {
      await admin.from('backup_settings').update({ last_status: 'error', last_detail: String(e instanceof Error ? e.message : e).slice(0, 300) }).eq('user_id', s.user_id)
    }

    if (mode === 'now') {
      // lo pide el administrador desde Configuración
      const userClient = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_ANON_KEY')!, {
        global: { headers: { Authorization: req.headers.get('Authorization') ?? '' } },
      })
      const { data: owner } = await userClient.rpc('backup_owner')
      if (!owner) return json({ error: 'Solo el administrador puede enviar el respaldo' }, 403)
      const { data: s } = await admin.from('backup_settings').select('*').eq('user_id', owner).maybeSingle()
      if (!s || !Array.isArray(s.recipients) || s.recipients.length === 0) return json({ error: 'Guarda primero al menos un correo' }, 400)
      try {
        const r = await runBackup(admin, s as Settings, { dry: body.dry === true, preview: body.preview === 'cxp' ? 'cxp' : (body.preview === 'pdf' || body.preview === 'cxc' ? 'cxc' : undefined) })
        if (!r.dry && !('pdf_base64' in r)) await finish(s as Settings, r)
        return json(r)
      } catch (e) {
        await fail(s as Settings, e)
        return json({ error: String(e instanceof Error ? e.message : e) }, 500)
      }
    }

    // tarea programada: cada hora revisa a quién le toca
    const { data: all } = await admin.from('backup_settings').select('*').eq('enabled', true)
    const done: unknown[] = []
    for (const s of (all ?? []) as Settings[]) {
      const now = localNow(s.tz)
      if (s.recipients.length === 0 || !(s.days ?? [1, 2, 3, 4, 5, 6, 7]).includes(now.weekday)) continue
      // el horario que corresponde ahora: la última hora elegida que ya pasó hoy, dentro de las 4 horas siguientes (si falló, se reintenta en esas horas)
      const slot = [...(s.hours ?? [2])].sort((x, y) => x - y).filter((h) => h <= now.hour && now.hour < h + 4).pop()
      if (slot === undefined) continue
      // ya se envió en ese horario (o en uno posterior de hoy)
      const last = s.last_sent_at ? localParts(s.tz, new Date(s.last_sent_at)) : null
      const already = last !== null && (last.date > now.date || (last.date === now.date && last.hour >= slot))
      if (already) continue
      try {
        const r = await runBackup(admin, s, {})
        await finish(s, r)
        done.push({ user: s.user_id, enviados: r.enviados })
      } catch (e) {
        await fail(s, e)
        done.push({ user: s.user_id, error: String(e instanceof Error ? e.message : e) })
      }
    }
    return json({ ok: true, done })
  } catch (e) {
    return json({ error: String(e) }, 500)
  }
})
