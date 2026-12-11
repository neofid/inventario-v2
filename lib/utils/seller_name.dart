/// Nombre corto para listas: un solo nombre y un solo apellido.
/// "Ender Armando Contreras Rodriguez" -> "Ender Contreras"; "Andreina Ayala Joves" -> "Andreina Ayala".
String shortSellerName(String full) {
  final w = full.trim().split(RegExp(r'\s+'));
  if (w.length >= 4) return '${w[0]} ${w[2]}';
  if (w.length == 3) return '${w[0]} ${w[1]}';
  return full.trim();
}
