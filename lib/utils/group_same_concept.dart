/// Junta las filas que tienen el mismo valor en [keyOf] para que se vean seguidas (sin sumarlas ni
/// perder ninguna), conservando el orden en que apareció cada grupo por primera vez y el orden
/// relativo dentro de cada grupo. Útil para listas como los gastos de una importación, donde el
/// mismo concepto (p. ej. "Tesoro Nacional") puede repetirse varias veces intercalado con otros.
List<T> groupBySameConcept<T>(List<T> items, Object? Function(T) keyOf) {
  final order = <Object?>[];
  final groups = <Object?, List<T>>{};
  for (final it in items) {
    final k = keyOf(it);
    if (!groups.containsKey(k)) order.add(k);
    groups.putIfAbsent(k, () => []).add(it);
  }
  return [for (final k in order) ...groups[k]!];
}
