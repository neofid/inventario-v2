/// ¿El RIF coincide con lo escrito en un buscador? Vale con o sin la letra, los puntos y los guiones:
/// escribiendo solo `9241621` aparece `V-09.241.621-2`. Con solo números hacen falta al menos 3 para no llenar la lista de falsos positivos.
bool rifMatches(String? rif, String query) {
  final q = query.toLowerCase().trim();
  if (q.isEmpty) return false;
  final r = (rif ?? '').toLowerCase();
  if (r.contains(q)) return true;
  final qd = q.replaceAll(RegExp(r'[^a-z0-9]'), '');
  if (qd.isEmpty || (RegExp(r'^\d+$').hasMatch(qd) && qd.length < 3)) return false;
  return r.replaceAll(RegExp(r'[^a-z0-9]'), '').contains(qd);
}

/// ¿El texto contiene todas las palabras escritas, en cualquier orden y sin importar mayúsculas ni acentos?
/// Así «wendy delgadillo» encuentra «WENDY CAROLINA DELGADILLO PAEZ» (antes hacía falta escribir el nombre seguido y completo).
bool textMatches(String? text, String query) {
  final q = _fold(query);
  if (q.isEmpty) return false;
  final t = _fold(text ?? '');
  if (t.contains(q)) return true;
  final words = q.split(' ').where((w) => w.isNotEmpty);
  return words.isNotEmpty && words.every(t.contains);
}

String _fold(String s) {
  const from = 'áàäâéèëêíìïîóòöôúùüûñ';
  const to = 'aaaaeeeeiiiioooouuuun';
  var t = s.toLowerCase();
  for (var i = 0; i < from.length; i++) {
    t = t.replaceAll(from[i], to[i]);
  }
  return t.replaceAll(RegExp(r'\s+'), ' ').trim();
}
