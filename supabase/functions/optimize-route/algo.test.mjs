// Pruebas del orden de paradas. Correr con: node supabase/functions/optimize-route/algo.test.mjs  (Node 22+)
import assert from 'node:assert/strict'
import { pathCost, nearestNeighbor, exactBest, improve, optimize, haversineKm } from './algo.ts'

let n = 0
const ok = (name, fn) => {
  fn()
  n++
  console.log('PASS ', name)
}

// matriz euclidiana de puntos (índice 0 = almacén)
const euclid = (pts) => pts.map((a) => pts.map((b) => Math.hypot(a[0] - b[0], a[1] - b[1])))

ok('vecino más cercano en línea recta: va de lo más cerca a lo más lejos', () => {
  const m = euclid([[0, 0], [1, 0], [2, 0], [3, 0], [4, 0]])
  assert.deepEqual(nearestNeighbor(m), [1, 2, 3, 4])
})

ok('la primera parada es la más cercana al almacén', () => {
  const m = euclid([[0, 0], [5, 5], [1, 0], [9, 9], [2, 1]])
  assert.equal(nearestNeighbor(m)[0], 2)
})

ok('el óptimo exacto nunca es peor que el vecino más cercano', () => {
  for (let t = 0; t < 40; t++) {
    const pts = [[0, 0]]
    for (let i = 0; i < 8; i++) pts.push([Math.random() * 100, Math.random() * 100])
    const m = euclid(pts)
    assert.ok(pathCost(m, exactBest(m)) <= pathCost(m, nearestNeighbor(m)) + 1e-9)
  }
})

ok('exacto = fuerza bruta (n=7, 25 casos al azar)', () => {
  const perms = (a) => (a.length <= 1 ? [a] : a.flatMap((x, i) => perms([...a.slice(0, i), ...a.slice(i + 1)]).map((p) => [x, ...p])))
  for (let t = 0; t < 25; t++) {
    const pts = [[0, 0]]
    for (let i = 0; i < 7; i++) pts.push([Math.random() * 50, Math.random() * 50])
    const m = euclid(pts)
    const brute = Math.min(...perms([1, 2, 3, 4, 5, 6, 7]).map((p) => pathCost(m, p)))
    assert.ok(Math.abs(pathCost(m, exactBest(m)) - brute) < 1e-6)
  }
})

ok('hay casos reales donde el vecino más cercano no es lo mejor y el óptimo gana', () => {
  let wins = 0
  for (let t = 0; t < 300; t++) {
    const pts = [[0, 0]]
    for (let i = 0; i < 6; i++) pts.push([Math.random() * 100, Math.random() * 100])
    const m = euclid(pts)
    const gain = pathCost(m, nearestNeighbor(m)) - pathCost(m, exactBest(m))
    assert.ok(gain >= -1e-9) // nunca peor
    if (gain > 1e-6) wins++
  }
  assert.ok(wins > 20, 'el óptimo debería ganar en varios casos: ' + wins)
  console.log('      (el óptimo mejoró al vecino más cercano en', wins, 'de 300 casos al azar)')
})

ok('2-opt/Or-opt mejora o iguala al vecino más cercano (n=20)', () => {
  for (let t = 0; t < 15; t++) {
    const pts = [[0, 0]]
    for (let i = 0; i < 20; i++) pts.push([Math.random() * 100, Math.random() * 100])
    const m = euclid(pts)
    const nn = nearestNeighbor(m)
    const imp = improve(m, nn)
    assert.ok(pathCost(m, imp) <= pathCost(m, nn) + 1e-9)
    assert.deepEqual([...imp].sort((a, b) => a - b), [...nn].sort((a, b) => a - b)) // no pierde ni repite paradas
  }
})

ok('optimize usa el exacto hasta 12 paradas y la mejora con más', () => {
  const mk = (k) => euclid([[0, 0], ...Array.from({ length: k }, () => [Math.random() * 60, Math.random() * 60])])
  assert.equal(optimize(mk(12)).exact, true)
  assert.equal(optimize(mk(13)).exact, false)
})

ok('casos mínimos: sin paradas y con una parada', () => {
  assert.deepEqual(optimize(euclid([[0, 0]])).order, [])
  assert.deepEqual(optimize(euclid([[0, 0], [3, 4]])).order, [1])
})

ok('con tiempos asimétricos (calles de un solo sentido) respeta el sentido', () => {
  // ir de 1 a 2 cuesta 1; de 2 a 1 cuesta 100
  const m = [
    [0, 5, 5],
    [5, 0, 1],
    [5, 100, 0],
  ]
  assert.deepEqual(exactBest(m), [1, 2])
})

ok('haversine: 1 grado de latitud ≈ 111 km', () => {
  assert.ok(Math.abs(haversineKm([0, 0], [1, 0]) - 111.19) < 0.5)
})

console.log(`RESUMEN: ${n} pruebas, ${n} bien`)
