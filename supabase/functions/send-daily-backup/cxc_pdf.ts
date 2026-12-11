// PDF detallado de Cuentas por Cobrar (o por Pagar, con kind: 'pagar') para el respaldo: resumen, antigüedad del saldo, por vendedor, mayores deudores y el detalle de cada cliente
// (cada factura con sus abonos y, de cada abono, el método, la referencia, quién envía y la cuenta). Se genera en el servidor con pdf-lib.
// La biblioteca se recibe por parámetro para poder probar este archivo fuera del servidor.

// deno-lint-ignore-file no-explicit-any
type Abono = { fecha: string; monto: number; nota?: string | null; pago?: { metodo?: string; referencia?: string; envia?: string; cuenta?: string; estado?: string; fecha_comprobante?: string; moneda?: string; monto_pago?: number } | null }
type Pendiente = { fecha: string; monto_usd: number; metodo?: string; referencia?: string; envia?: string; cuenta?: string; estado?: string }
export type Cuenta = {
  id: number; pedido: number | string | null; cliente: string; rif?: string | null; telefono?: string | null; telefono2?: string | null; vendedor?: string | null
  total: number; abonado: number; dias_credito?: number | null; emision: string; vence: string; estado: string; abonos: Abono[]; pendientes: Pendiente[]
}

const ORANGE = [0.914, 0.42, 0.063], DARK = [0.769, 0.337, 0.039], INK = [0.1, 0.1, 0.1], GREY = [0.4, 0.4, 0.4], RED = [0.78, 0.16, 0.16], GREEN = [0.09, 0.55, 0.25]
const TINT = [0.988, 0.922, 0.867], LINE = [0.88, 0.82, 0.76]

/** Deja solo caracteres que la fuente estándar del PDF puede dibujar. */
const clean = (v: unknown) =>
  String(v ?? '').replace(/[‘’]/g, "'").replace(/[“”]/g, '"').replace(/[–—]/g, '-').replace(/•/g, '·').replace(/…/g, '...')
    .replace(/[^\x20-\x7E\xA0-\xFF]/g, '?')

const money = (n: number) => {
  const neg = n < 0
  const [i, d] = Math.abs(n).toFixed(2).split('.')
  return `${neg ? '-' : ''}$${i.replace(/\B(?=(\d{3})+(?!\d))/g, '.')},${d}`
}
const fdate = (iso?: string | null) => (iso ? `${iso.slice(8, 10)}/${iso.slice(5, 7)}/${iso.slice(0, 4)}` : '')
const dayNum = (ymd: string) => Math.round(Date.parse(ymd.slice(0, 10) + 'T00:00:00Z') / 86400000)
const METODO: Record<string, string> = {
  efectivo: 'Efectivo', zelle: 'Zelle', binance_pay: 'Binance Pay', transferencia_ves: 'Transferencia en Bs', bancolombia: 'Bancolombia', otro: 'Otro', saldo_favor: 'Saldo a favor',
}
const metodo = (m?: string) => (m ? METODO[m] ?? m : '')
const ESTADO_PAGO: Record<string, string> = { por_confirmar: 'por confirmar', en_transito: 'en tránsito', recibido: 'recibido', confirmado: 'confirmado' }

export async function buildCxcPdf(PDFLib: any, data: { empresa?: string | null; cuentas: Cuenta[] }, opts: { asOf: string; generado: string; zona: string; kind?: 'cobrar' | 'pagar' }): Promise<Uint8Array> {
  const pagar = opts.kind === 'pagar'
  const T = pagar
    ? { titulo: 'Cuentas por pagar', entidad: 'Proveedor', entidades: 'Proveedores', fact: 'Factura', hecho: 'Pagado', saldoDe: 'Saldo por pagar', total: 'Total pagado' }
    : { titulo: 'Cuentas por cobrar', entidad: 'Cliente', entidades: 'Clientes', fact: 'Pedido', hecho: 'Cobrado', saldoDe: 'Saldo por cobrar', total: 'Total cobrado' }
  const { PDFDocument, StandardFonts, rgb } = PDFLib
  const pdf = await PDFDocument.create()
  const font = await pdf.embedFont(StandardFonts.Helvetica)
  const bold = await pdf.embedFont(StandardFonts.HelveticaBold)
  const empresa = clean(data.empresa || 'Diservenca')
  const W = 612, H = 792, M = 34, CW = W - 2 * M
  const col = (c: number[]) => rgb(c[0], c[1], c[2])
  const today = dayNum(opts.asOf)

  let page: any = null
  let y = 0
  const pages: any[] = []
  const newPage = () => {
    page = pdf.addPage([W, H])
    pages.push(page)
    page.drawRectangle({ x: 0, y: H - 6, width: W, height: 6, color: col(ORANGE) })
    page.drawText(empresa, { x: M, y: H - 26, size: 10, font: bold, color: col(DARK) })
    const t = `${T.titulo} · detalle completo`
    page.drawText(t, { x: W - M - font.widthOfTextAtSize(t, 8.5), y: H - 25, size: 8.5, font, color: col(GREY) })
    page.drawLine({ start: { x: M, y: H - 33 }, end: { x: W - M, y: H - 33 }, thickness: 0.6, color: col(LINE) })
    y = H - 48
  }
  const need = (h: number) => { if (!page || y - h < 44) newPage() }
  const wid = (s: string, size: number, f = font) => f.widthOfTextAtSize(s, size)
  const fit = (s0: unknown, maxW: number, size: number, f = font) => {
    let s = clean(s0)
    if (wid(s, size, f) <= maxW) return s
    while (s.length > 1 && wid(s + '...', size, f) > maxW) s = s.slice(0, -1)
    return s + '...'
  }
  const txt = (s: unknown, x: number, size: number, f = font, c = INK, maxW?: number) => page.drawText(maxW ? fit(s, maxW, size, f) : clean(s), { x, y, size, font: f, color: col(c) })
  const right = (s: unknown, xr: number, size: number, f = font, c = INK) => { const t = clean(s); page.drawText(t, { x: xr - wid(t, size, f), y, size, font: f, color: col(c) }) }
  const wrap = (s0: unknown, maxW: number, size: number, f = font): string[] => {
    const words = clean(s0).split(/\s+/).filter(Boolean)
    const lines: string[] = []
    let cur = ''
    for (const w of words) {
      const test = cur ? cur + ' ' + w : w
      if (wid(test, size, f) <= maxW) cur = test
      else { if (cur) lines.push(cur); cur = w }
    }
    if (cur) lines.push(cur)
    return lines.length ? lines : ['']
  }
  const rect = (x: number, yy: number, w: number, h: number, c: number[]) => page.drawRectangle({ x, y: yy, width: w, height: h, color: col(c) })

  // -------- números de cada factura
  const cs = data.cuentas
  const info = cs.map((c) => {
    const saldo = Math.max(0, c.total - c.abonado)
    const open = saldo > 0.005
    const dias = dayNum(c.vence) - today // negativo = vencida
    return { c, saldo, open, dias, vencida: open && dias < 0 }
  })
  const sum = (a: number[]) => a.reduce((s, v) => s + v, 0)
  const open = info.filter((i) => i.open)
  const totalFact = sum(info.map((i) => i.c.total)), totalCob = sum(info.map((i) => Math.min(i.c.abonado, i.c.total))), totalSaldo = sum(open.map((i) => i.saldo))
  const vencidas = open.filter((i) => i.vencida)
  const pendMonto = sum(cs.flatMap((c) => c.pendientes.map((p) => p.monto_usd)))
  const pendN = cs.reduce((n, c) => n + c.pendientes.length, 0)
  const clientesDeuda = new Set(open.map((i) => i.c.cliente)).size

  // -------- portada y resumen
  newPage()
  if (cs.length === 0) { txt(T.titulo, M, 22, bold, DARK); y -= 30; txt(`No hay ${T.titulo.toLowerCase()} registradas al ${fdate(opts.asOf)}.`, M, 11, font, GREY); return await pdf.save() }
  txt(T.titulo, M, 22, bold, DARK); y -= 18
  txt(`Detalle completo al ${fdate(opts.asOf)}  ·  generado ${opts.generado} (${opts.zona})`, M, 9, font, GREY); y -= 22

  const pct = `${totalFact > 0 ? ((totalCob / totalFact) * 100).toFixed(1).replace('.', ',') : '0'}% de lo facturado`
  const kpis: [string, string, string?][] = [
    ['Facturas', `${cs.length}`, `${open.length} con saldo · ${cs.length - open.length} ${pagar ? 'pagadas' : 'pagadas'}`],
    ['Total facturado', money(totalFact)],
    [T.total, money(totalCob), pct],
    [T.saldoDe, money(totalSaldo), `${clientesDeuda} ${pagar ? 'proveedores' : 'clientes'} con deuda`],
    ['Vencido', money(sum(vencidas.map((i) => i.saldo))), `${vencidas.length} facturas vencidas`],
    pagar ? ['Proveedores', `${new Set(cs.map((c) => c.cliente)).size}`, 'con facturas registradas'] : ['Pagos sin acreditar', money(pendMonto), `${pendN} por confirmar o en tránsito`],
  ]
  const kw = (CW - 16) / 3
  kpis.forEach((k, i) => {
    const x = M + (i % 3) * (kw + 8)
    const top = y - Math.floor(i / 3) * 62
    rect(x, top - 52, kw, 52, TINT)
    page.drawText(clean(k[0]), { x: x + 10, y: top - 14, size: 8.5, font, color: col(DARK) })
    page.drawText(clean(k[1]), { x: x + 10, y: top - 33, size: 16, font: bold, color: col(INK) })
    if (k[2]) page.drawText(fit(k[2], kw - 16, 7.5), { x: x + 10, y: top - 46, size: 7.5, font, color: col(GREY) })
  })
  y -= 2 * 62 + 8

  const table = (title: string, heads: string[], widths: number[], rows: (string | number)[][], opt: { alignRight?: number[]; redCols?: number[] } = {}) => {
    need(40 + rows.length * 14)
    txt(title, M, 11, bold, DARK); y -= 8
    const draw = (cells: (string | number)[], hdr: boolean, band: boolean) => {
      if (band) rect(M, y - 4, CW, 14, [0.985, 0.97, 0.955])
      let x = M
      cells.forEach((cell, i) => {
        const r = (opt.alignRight ?? []).includes(i)
        const f = hdr ? bold : font
        const c = hdr ? DARK : (opt.redCols ?? []).includes(i) && Number(String(cell).replace(/[^0-9]/g, '')) > 0 ? RED : INK
        if (r) right(fit(cell, widths[i] - 6, 8.5, f), x + widths[i] - 4, 8.5, f, c)
        else txt(cell, x + 4, 8.5, f, c, widths[i] - 8)
        x += widths[i]
      })
      y -= 14
    }
    y -= 6
    draw(heads, true, false)
    page.drawLine({ start: { x: M, y: y + 10 }, end: { x: M + CW, y: y + 10 }, thickness: 0.8, color: col(ORANGE) })
    rows.forEach((r, i) => { need(18); draw(r, false, i % 2 === 1) })
    y -= 10
  }

  // antigüedad del saldo
  const buckets: [string, (i: typeof info[0]) => boolean][] = [
    ['Por vencer', (i) => i.dias >= 0],
    ['Vencido 1 a 30 días', (i) => i.dias < 0 && i.dias >= -30],
    ['Vencido 31 a 60 días', (i) => i.dias < -30 && i.dias >= -60],
    ['Vencido 61 a 90 días', (i) => i.dias < -60 && i.dias >= -90],
    ['Vencido más de 90 días', (i) => i.dias < -90],
  ]
  table('Antigüedad del saldo', ['Tramo', 'Facturas', 'Saldo', '% del saldo'], [200, 90, 140, 114],
    [...buckets.map(([n, f]) => {
      const g = open.filter(f)
      const s = sum(g.map((i) => i.saldo))
      return [n, g.length, money(s), totalSaldo > 0 ? `${((s / totalSaldo) * 100).toFixed(1).replace('.', ',')}%` : '0%']
    }), ['Total', open.length, money(totalSaldo), '100%']], { alignRight: [1, 2, 3] })

  // por vendedor (solo cuentas por cobrar)
  const vend = new Map<string, typeof info>()
  for (const i of info) { const k = i.c.vendedor || 'Sin vendedor'; vend.set(k, [...(vend.get(k) ?? []), i]) }
  if (!pagar) table('Por vendedor', ['Vendedor', 'Facturas', 'Facturado', 'Cobrado', 'Saldo', 'Vencido'], [150, 52, 86, 86, 86, 84],
    [...vend.entries()].sort((a, b) => sum(b[1].map((i) => i.saldo)) - sum(a[1].map((i) => i.saldo))).map(([n, g]) => [
      n, g.length, money(sum(g.map((i) => i.c.total))), money(sum(g.map((i) => Math.min(i.c.abonado, i.c.total)))), money(sum(g.map((i) => i.saldo))),
      money(sum(g.filter((i) => i.vencida).map((i) => i.saldo))),
    ]), { alignRight: [1, 2, 3, 4, 5] })

  // clientes agrupados
  type Grp = { nombre: string; rif?: string | null; tel: string; items: typeof info; saldo: number; vencido: number; total: number; cobrado: number }
  const gm = new Map<string, Grp>()
  for (const i of info) {
    const k = String(i.c.cliente || 'Sin cliente')
    const g = gm.get(k) ?? { nombre: k, rif: i.c.rif, tel: [i.c.telefono, i.c.telefono2].filter(Boolean).join(' / '), items: [], saldo: 0, vencido: 0, total: 0, cobrado: 0 }
    g.items.push(i); g.saldo += i.saldo; g.total += i.c.total; g.cobrado += Math.min(i.c.abonado, i.c.total)
    if (i.vencida) g.vencido += i.saldo
    gm.set(k, g)
  }
  const groups = [...gm.values()].sort((a, b) => b.saldo - a.saldo || a.nombre.localeCompare(b.nombre))
  table(`${T.entidades} con mayor saldo`, [T.entidad, 'Facturas con saldo', 'Saldo', 'Vencido'], [250, 90, 100, 104],
    groups.filter((g) => g.saldo > 0.005).slice(0, 10).map((g) => [g.nombre, g.items.filter((i) => i.open).length, money(g.saldo), money(g.vencido)]), { alignRight: [1, 2, 3] })

  // -------- detalle por cliente
  newPage()
  txt(`Detalle por ${T.entidad.toLowerCase()}`, M, 15, bold, DARK); y -= 8
  txt((pagar ? 'Cada factura con sus abonos: fecha, monto y nota. Ordenado de mayor a menor saldo.' : 'Cada factura con sus abonos: fecha, monto, método, referencia, quién envía y cuenta destino. Ordenado de mayor a menor saldo.'), M, 8, font, GREY); y -= 16

  const X = { ped: 0, emi: 44, ven: 96, cre: 148, est: 180, vdr: 282, tot: 354, abo: 416, sal: 478 }
  for (const g of groups) {
    need(88)
    rect(M, y - 30, CW, 38, TINT)
    page.drawText(fit(g.nombre, CW - 16, 10.5, bold), { x: M + 8, y: y - 6, size: 10.5, font: bold, color: col(INK) })
    page.drawText(fit([g.rif, g.tel].filter(Boolean).join('  ·  '), 190, 8), { x: M + 8, y: y - 22, size: 8, font, color: col(GREY) })
    const sres = clean(`Facturado ${money(g.total)}  ·  ${T.hecho} ${money(g.cobrado)}  ·  Saldo ${money(g.saldo)}${g.vencido > 0.005 ? `  ·  Vencido ${money(g.vencido)}` : ''}`)
    const sw = Math.min(wid(sres, 8, bold), CW - 16 - 200)
    page.drawText(fit(sres, sw + 1, 8, bold), { x: M + CW - 8 - sw, y: y - 22, size: 8, font: bold, color: col(g.vencido > 0.005 ? RED : DARK) })
    y -= 42
    // encabezado de columnas
    const head = (s: string, x: number, r = false) => (r ? right(s, M + x, 7.5, bold, DARK) : txt(s, M + x, 7.5, bold, DARK))
    head(T.fact, X.ped + 2); head('Emisión', X.emi); head('Vence', X.ven); head('Créd.', X.cre); head('Estado', X.est); if (!pagar) head('Vendedor', X.vdr)
    head('Total', X.tot + 58, true); head(pagar ? 'Pagado' : 'Abonado', X.abo + 58, true); head('Saldo', X.sal + 62, true)
    y -= 4
    page.drawLine({ start: { x: M, y: y + 1 }, end: { x: M + CW, y: y + 1 }, thickness: 0.6, color: col(ORANGE) })
    y -= 12
    for (const it of g.items.sort((a, b) => (a.c.vence < b.c.vence ? -1 : 1))) {
      const c = it.c
      const lines: { t: string; color: number[]; bold?: boolean }[] = []
      for (const a of c.abonos) {
        const p = a.pago
        const parts = [`${pagar ? 'Pago' : 'Abono'} ${fdate(a.fecha)}  ${money(a.monto)}`]
        if (p) {
          parts.push(metodo(p.metodo))
          if (p.referencia) parts.push(`Ref. ${p.referencia}`)
          if (p.envia) parts.push(`Envía: ${p.envia}`)
          if (p.cuenta) parts.push(`Cuenta: ${p.cuenta}`)
          if (p.monto_pago != null && Math.abs(p.monto_pago - a.monto) > 0.009) parts.push(`(pago de ${p.moneda === 'USD' || !p.moneda ? '$' : p.moneda + ' '}${p.monto_pago})`)
          if (p.fecha_comprobante) parts.push(`comprobante ${fdate(p.fecha_comprobante)}`)
        } else if (a.nota) parts.push(pagar ? a.nota : `Abono manual: ${a.nota}`)
        lines.push({ t: parts.filter(Boolean).join('  ·  '), color: GREEN })
      }
      for (const p of c.pendientes) {
        lines.push({ t: [`Sin acreditar (${ESTADO_PAGO[p.estado ?? ''] ?? p.estado})`, money(p.monto_usd), metodo(p.metodo), p.referencia ? `Ref. ${p.referencia}` : '', p.envia ? `Envía: ${p.envia}` : '', p.cuenta ? `Cuenta: ${p.cuenta}` : '', `registrado ${fdate(p.fecha)}`].filter(Boolean).join('  ·  '), color: [0.7, 0.4, 0.04] })
      }
      const wrapped = lines.flatMap((l) => wrap(l.t, CW - 24, 7.5).map((w, i) => ({ t: (i ? '   ' : '') + w, color: l.color })))
      need(24 + wrapped.length * 10)
      const estado = !it.open ? 'Pagada' : `${c.estado === 'parcial' ? 'Parcial' : 'Pendiente'} · ${it.vencida ? `vencida ${-it.dias} d` : `vence en ${it.dias} d`}`
      txt(c.pedido != null ? (typeof c.pedido === 'number' ? `#${c.pedido}` : fit(c.pedido, 44, 8.5)) : `(${c.id})`, M + X.ped + 2, 8.5, bold, INK)
      txt(fdate(c.emision), M + X.emi, 8.5)
      txt(fdate(c.vence), M + X.ven, 8.5)
      txt(c.dias_credito ? `${c.dias_credito} d` : '', M + X.cre, 8, font, GREY)
      txt(estado, M + X.est, 7.5, font, it.vencida ? RED : (it.open ? INK : GREEN), 98)
      if (!pagar) txt(c.vendedor ?? '', M + X.vdr, 7.5, font, INK, 68)
      right(money(c.total), M + X.tot + 58, 8.5)
      right(money(c.abonado), M + X.abo + 58, 8.5)
      right(money(it.saldo), M + X.sal + 62, 8.5, bold, it.vencida ? RED : INK)
      y -= 12
      for (const w of wrapped) { txt(w.t, M + 14, 7.5, font, w.color); y -= 10 }
      // separador a medio camino entre la última línea de esta factura y la fila siguiente (antes pasaba por encima del texto de la siguiente)
      const lastBase = y + (wrapped.length ? 10 : 12)
      page.drawLine({ start: { x: M, y: lastBase - 6.5 }, end: { x: M + CW, y: lastBase - 6.5 }, thickness: 0.3, color: col(LINE) })
      y = lastBase - 17
    }
    y -= 8
  }

  // -------- cierre
  need(70)
  rect(M, y - 36, CW, 40, TINT)
  page.drawText(`TOTAL GENERAL  ·  ${cs.length} facturas  ·  ${T.titulo.toLowerCase()}`, { x: M + 10, y: y - 14, size: 10, font: bold, color: col(DARK) })
  page.drawText(clean(`Facturado ${money(totalFact)}   ·   ${T.hecho} ${money(totalCob)}   ·   ${T.saldoDe} ${money(totalSaldo)}   ·   Vencido ${money(sum(vencidas.map((i) => i.saldo)))}`), { x: M + 10, y: y - 29, size: 8.5, font: bold, color: col(INK) })

  // pie de página con número
  pages.forEach((p, i) => {
    const t = `Página ${i + 1} de ${pages.length}`
    p.drawText(t, { x: W - M - font.widthOfTextAtSize(t, 7.5), y: 22, size: 7.5, font, color: col(GREY) })
    p.drawText(`${empresa} · Información confidencial`, { x: M, y: 22, size: 7.5, font, color: col(GREY) })
  })
  return await pdf.save()
}
