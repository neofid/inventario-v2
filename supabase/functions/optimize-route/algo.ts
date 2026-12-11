// Orden de las paradas de una ruta de reparto. Solo TypeScript "borrable" (sin enums ni decoradores)
// para poder probarlo también con Node.
//
// Problema: salir del almacén (punto 0), pasar por todas las paradas y terminar donde convenga
// (no se regresa al almacén). Se minimiza el TIEMPO total de manejo.
//
//   1. Vecino más cercano: la 1ª parada es la más cercana al almacén y cada siguiente es la más cercana a la
//      anterior (el criterio base).
//   2. Mejora: hasta 12 paradas se prueba TODO (programación dinámica de Held-Karp) y se obtiene el orden óptimo.
//      Con más paradas se parte del vecino más cercano y se mejora con 2-opt (deshacer cruces) y Or-opt
//      (mover una parada o un tramo corto a un mejor lugar) hasta que ya no haya mejora.

export type Matrix = number[][]; // m[i][j] = costo (segundos) de ir de i a j; índice 0 = almacén

export function pathCost(m: Matrix, order: number[]): number {
  let c = 0
  let prev = 0
  for (const i of order) {
    c += m[prev][i]
    prev = i
  }
  return c
}

/** Vecino más cercano desde el almacén. Devuelve los índices de las paradas (1..n) en orden. */
export function nearestNeighbor(m: Matrix): number[] {
  const n = m.length - 1
  const left = new Set<number>()
  for (let i = 1; i <= n; i++) left.add(i)
  const order: number[] = []
  let cur = 0
  while (left.size) {
    let best = -1
    let bestC = Infinity
    for (const j of left) {
      if (m[cur][j] < bestC) {
        bestC = m[cur][j]
        best = j
      }
    }
    order.push(best)
    left.delete(best)
    cur = best
  }
  return order
}

/** Óptimo exacto (Held-Karp) para recorrido abierto que empieza en el almacén. Úsese con n <= 12. */
export function exactBest(m: Matrix): number[] {
  const n = m.length - 1
  if (n <= 1) return n === 1 ? [1] : []
  const full = 1 << n
  const dp: Float64Array[] = Array.from({ length: full }, () => new Float64Array(n).fill(Infinity))
  const par: Int8Array[] = Array.from({ length: full }, () => new Int8Array(n).fill(-1))
  for (let j = 0; j < n; j++) dp[1 << j][j] = m[0][j + 1]
  for (let mask = 1; mask < full; mask++) {
    for (let j = 0; j < n; j++) {
      if (!(mask & (1 << j))) continue
      const cur = dp[mask][j]
      if (cur === Infinity) continue
      for (let k = 0; k < n; k++) {
        if (mask & (1 << k)) continue
        const nm = mask | (1 << k)
        const c = cur + m[j + 1][k + 1]
        if (c < dp[nm][k]) {
          dp[nm][k] = c
          par[nm][k] = j
        }
      }
    }
  }
  let mask = full - 1
  let last = 0
  let best = Infinity
  for (let j = 0; j < n; j++) {
    if (dp[mask][j] < best) {
      best = dp[mask][j]
      last = j
    }
  }
  const out: number[] = []
  while (last !== -1) {
    out.push(last + 1)
    const p = par[mask][last]
    mask &= ~(1 << last)
    last = p
  }
  return out.reverse()
}

/** Mejora local: 2-opt (invierte tramos para deshacer cruces) y Or-opt (mueve 1 a 3 paradas), hasta no mejorar. */
export function improve(m: Matrix, start: number[]): number[] {
  let order = start.slice()
  let best = pathCost(m, order)
  let improved = true
  let guard = 0
  while (improved && guard++ < 200) {
    improved = false
    // 2-opt
    for (let i = 0; i < order.length - 1; i++) {
      for (let j = i + 1; j < order.length; j++) {
        const cand = order.slice(0, i).concat(order.slice(i, j + 1).reverse(), order.slice(j + 1))
        const c = pathCost(m, cand)
        if (c + 1e-9 < best) {
          order = cand
          best = c
          improved = true
        }
      }
    }
    // Or-opt: mover un tramo de 1 a 3 paradas a otra posición
    for (let len = 1; len <= 3 && !improved; len++) {
      for (let i = 0; i + len <= order.length && !improved; i++) {
        const seg = order.slice(i, i + len)
        const rest = order.slice(0, i).concat(order.slice(i + len))
        for (let k = 0; k <= rest.length; k++) {
          if (k === i) continue
          for (const s of [seg, seg.slice().reverse()]) {
            const cand = rest.slice(0, k).concat(s, rest.slice(k))
            const c = pathCost(m, cand)
            if (c + 1e-9 < best) {
              order = cand
              best = c
              improved = true
              break
            }
          }
          if (improved) break
        }
      }
    }
  }
  return order
}

/** Orden final: óptimo exacto con pocas paradas; con muchas, vecino más cercano + mejora. */
export function optimize(m: Matrix): { order: number[]; nn: number[]; exact: boolean } {
  const n = m.length - 1
  const nn = nearestNeighbor(m)
  if (n <= 12) return { order: exactBest(m), nn, exact: true }
  return { order: improve(m, nn), nn, exact: false }
}

/** Distancia en línea recta (km). */
export function haversineKm(a: [number, number], b: [number, number]): number {
  const R = 6371
  const rad = (d: number) => (d * Math.PI) / 180
  const dLat = rad(b[0] - a[0])
  const dLng = rad(b[1] - a[1])
  const h = Math.sin(dLat / 2) ** 2 + Math.cos(rad(a[0])) * Math.cos(rad(b[0])) * Math.sin(dLng / 2) ** 2
  return 2 * R * Math.asin(Math.sqrt(h))
}
