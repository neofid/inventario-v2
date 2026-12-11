import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'receipt_ocr_stub.dart' if (dart.library.js_interop) 'receipt_ocr_web.dart' if (dart.library.io) 'receipt_ocr_mobile.dart';

/// Lo que se pudo leer de la captura de un comprobante de pago.
class ReceiptReading {
  final bool ocrRan; // false = la lectura no estuvo disponible o falló
  final double? amount;
  final String? currency; // USD (\$, Zelle) | USDT | VES (Bs)
  final DateTime? date;
  final String? reference;
  final String? sender;

  /// Método de pago al que parece corresponder la captura: zelle, binance_pay, bancolombia o
  /// transferencia_ves. Null si no se pudo saber.
  final String? method;

  /// El texto tal como lo leyó el OCR (para poder revisar por qué no se encontró la referencia).
  final String? rawText;
  const ReceiptReading({this.ocrRan = false, this.amount, this.currency, this.date, this.reference, this.sender, this.method, this.rawText});

  bool get foundAnything => amount != null || date != null || reference != null || sender != null || method != null;
}

String _plain(String s) => s
    .toLowerCase()
    .replaceAll(RegExp('[áàä]'), 'a')
    .replaceAll(RegExp('[éèë]'), 'e')
    .replaceAll(RegExp('[íìï]'), 'i')
    .replaceAll(RegExp('[óòö]'), 'o')
    .replaceAll(RegExp('[úùü]'), 'u');

/// Deduce el método de pago por lo que dice la captura: primero las marcas (Zelle, Binance, Bancolombia),
/// luego la moneda y los bancos de Venezuela, y por último el aspecto de una confirmación de banco de EE. UU.
/// (que no siempre dice "Zelle"). Visible para pruebas.
String? detectPaymentMethod(String raw, {String? currency}) {
  final t = _plain(raw);
  if (RegExp(r'\bzelle\b').hasMatch(t)) return 'zelle';
  if (RegExp(r'binance|\busdt\b|spot\s+(?:y|and)\s+(?:de\s+)?(?:fondos|funding)|funding\s+wallet|billetera\s+de\s+fondos|(?:i[dl]|1d)\.?\s+de\s+orden').hasMatch(t) || currency == 'USDT') return 'binance_pay';
  if (RegExp(r'bancolombia|nequi|daviplata|\bcop\b|pesos colombianos').hasMatch(t)) return 'bancolombia';
  if (currency == 'VES' ||
      RegExp(r'bolivares|\bbs\.?\s?[0-9]|banesco|mercantil|provincial|banco de venezuela|\bbdv\b|bancamiga|\bbnc\b|bicentenario|banplus|sofitasa|pago movil|bancaribe|banco del tesoro|banco exterior|venezolano de credito')
          .hasMatch(t)) {
    return 'transferencia_ves';
  }
  if (currency == 'USD' &&
      RegExp(r'bank of america|chase|wells fargo|citibank|capital one|us bank|\bpnc\b|td bank|truist|merrill|numero\s+de\s+confirmaci.n|confirmation\s+number|dinero enviado|money sent|en instantes|in minutes|jpm99|numero\s+de\s+transaccion|transaction\s+number|enviada a|sent to|su pago fue enviado|inscrito como|safebalance|your payment was sent')
          .hasMatch(t)) {
    return 'zelle';
  }
  return null;
}

/// SHA-256 (hex) de la imagen: sirve para detectar que se use la misma captura dos veces.
String imageHash(Uint8List bytes) => sha256.convert(bytes).toString();

/// Lee monto, fecha y referencia de la captura de un comprobante.
Future<ReceiptReading> readReceiptImage(Uint8List bytes) async {
  final text = await ocrImageText(bytes);
  if (text == null || text.trim().isEmpty) return const ReceiptReading();
  return parseReceiptText(text);
}

const _kAmountWords = r'monto|amount|total|importe|enviaste|env[ií]aste|pagaste|you sent|you paid|sent|pago';

double? _parseNumber(String raw) {
  var s = raw.replaceAll(RegExp(r'\s'), '');
  if (s.isEmpty) return null;
  final hasDot = s.contains('.');
  final hasComma = s.contains(',');
  if (hasDot && hasComma) {
    final decimalIsComma = s.lastIndexOf(',') > s.lastIndexOf('.');
    s = decimalIsComma ? s.replaceAll('.', '').replaceAll(',', '.') : s.replaceAll(',', '');
  } else if (hasDot || hasComma) {
    final sep = hasDot ? '.' : ',';
    final parts = s.split(sep);
    if (parts.length > 2) {
      s = parts.join(); // varios separadores: son de miles
    } else if (parts[1].length == 3) {
      s = parts.join(); // 1.234 o 1,234: miles
    } else {
      s = '${parts[0]}.${parts[1]}'; // decimales
    }
  }
  return double.tryParse(s);
}

const _months = {
  'ene': 1, 'jan': 1, 'feb': 2, 'mar': 3, 'abr': 4, 'apr': 4, 'may': 5, 'jun': 6, 'jul': 7,
  'ago': 8, 'aug': 8, 'sep': 9, 'set': 9, 'oct': 10, 'nov': 11, 'dic': 12, 'dec': 12,
};

DateTime? _safeDate(int y, int m, int d) {
  if (y < 100) y += 2000;
  if (m < 1 || m > 12 || d < 1 || d > 31 || y < 2000 || y > 2100) return null;
  final dt = DateTime(y, m, d);
  return dt.month == m ? dt : null;
}

/// Interpreta el texto reconocido (visible para pruebas).
ReceiptReading parseReceiptText(String raw) {
  final text = raw.replaceAll('\r', '');
  final lines = text.split('\n');

  // ---- monto: candidatos con puntaje (palabra de monto en la línea + símbolo de moneda)
  final cands = <({double v, String cur, int score, int order})>[];
  var order = 0;
  final symUsd = RegExp(r'(?:US\$|\$|USD(?!T))\s*([0-9][0-9.,]*[0-9]|[0-9])', caseSensitive: false);
  final sufUsd = RegExp(r'([0-9][0-9.,]*[0-9])\s*(?:USD(?!T)|d[oó]lares)', caseSensitive: false);
  final symUsdt = RegExp(r'USDT\s*([0-9][0-9.,]*[0-9]|[0-9])', caseSensitive: false);
  final sufUsdt = RegExp(r'([0-9][0-9.,]*[0-9])\s*USDT', caseSensitive: false);
  final symVes = RegExp(r'(?:Bs\.?\s?S?\.?|VES|VEF)\s*([0-9][0-9.,]*[0-9]|[0-9])', caseSensitive: false);
  final sufVes = RegExp(r'([0-9][0-9.,]*[0-9])\s*(?:Bs\b|VES|bol[ií]vares)', caseSensitive: false);
  final plain = RegExp(r'(?<![0-9.,])([0-9]{1,3}(?:[.,][0-9]{3})*[.,][0-9]{2}|[0-9]+[.,][0-9]{2})(?![0-9])');
  final kw = RegExp(_kAmountWords, caseSensitive: false);
  for (final line in lines) {
    final hasKw = kw.hasMatch(line);
    void add(RegExpMatch m, String cur, int base) {
      final v = _parseNumber(m.group(1)!);
      if (v == null || v <= 0) return;
      cands.add((v: v, cur: cur, score: base + (hasKw ? 2 : 0), order: order++));
    }

    for (final m in symUsd.allMatches(line)) {
      add(m, 'USD', 2);
    }
    for (final m in sufUsd.allMatches(line)) {
      add(m, 'USD', 2);
    }
    for (final m in symUsdt.allMatches(line)) {
      add(m, 'USDT', 2);
    }
    for (final m in sufUsdt.allMatches(line)) {
      add(m, 'USDT', 2);
    }
    for (final m in symVes.allMatches(line)) {
      add(m, 'VES', 2);
    }
    for (final m in sufVes.allMatches(line)) {
      add(m, 'VES', 2);
    }
    if (hasKw) {
      for (final m in plain.allMatches(line)) {
        add(m, '', 1);
      }
    }
  }
  double? amount;
  String? currency;
  if (cands.isNotEmpty) {
    cands.sort((a, b) => b.score != a.score ? b.score.compareTo(a.score) : a.order.compareTo(b.order));
    amount = cands.first.v;
    currency = cands.first.cur.isEmpty ? null : cands.first.cur;
  }

  // ---- fecha
  DateTime? date;
  final iso = RegExp(r'\b(\d{4})-(\d{2})-(\d{2})\b').firstMatch(text);
  if (iso != null) date = _safeDate(int.parse(iso.group(1)!), int.parse(iso.group(2)!), int.parse(iso.group(3)!));
  if (date == null) {
    final dmy = RegExp(r'\b(\d{1,2})[/\-.](\d{1,2})[/\-.](\d{2,4})\b').firstMatch(text);
    if (dmy != null) {
      final a = int.parse(dmy.group(1)!), b = int.parse(dmy.group(2)!), y = int.parse(dmy.group(3)!);
      // día/mes (formato local); si el "mes" no puede serlo, es mes/día
      date = (b > 12 && a <= 12) ? _safeDate(y, a, b) : _safeDate(y, b, a);
    }
  }
  if (date == null) {
    final dMon = RegExp(r'\b(\d{1,2})\s*(?:de\s+)?([A-Za-z]{3})[A-Za-z]*\.?,?\s*(?:de\s+)?(\d{4})\b').firstMatch(text);
    final mon = dMon == null ? null : _months[dMon.group(2)!.toLowerCase()];
    if (dMon != null && mon != null) date = _safeDate(int.parse(dMon.group(3)!), mon, int.parse(dMon.group(1)!));
  }
  if (date == null) {
    final monD = RegExp(r'\b([A-Za-z]{3})[A-Za-z]*\.?\s+(\d{1,2}),?\s+(\d{4})\b').firstMatch(text);
    final mon = monD == null ? null : _months[monD.group(1)!.toLowerCase()];
    if (monD != null && mon != null) date = _safeDate(int.parse(monD.group(3)!), mon, int.parse(monD.group(2)!));
  }

  // ---- referencia / número de confirmación (cada banco la llama distinto: confirmación, memo, id, referencia…)
  String? reference;
  final refRe = RegExp(
    r'(?:confirmation(?:\s*(?:number|code|no\.?|#))?|confirmaci.n|referencia|reference|\bref\.?|\bmemo\b|'
    r'order\s*(?:id|no\.?|number)|\bid\b|transaction\s*(?:id|number|#)?|transacci.n|'
    r'n[uú]mero\s*de\s*(?:operaci.n|referencia|transacci.n|confirmaci.n)|'
    r'n[°ºo]\.?\s*(?:de\s*)?(?:operaci.n|referencia|confirmaci.n)|operaci.n|'
    r'c[oó]digo(?:\s*de\s*(?:confirmaci.n|operaci.n))?|comprobante|trace\s*(?:number|no\.?)|control)'
    r'\W{0,6}([A-Za-z0-9][A-Za-z0-9\-]{4,})',
    caseSensitive: false,
  );
  // Formato partido en dos líneas: "Número de i4efe8gok / confirmación" (Bank of America en español),
  // o el valor antes de la etiqueta. Las confirmaciones de Zelle pueden tener pocos dígitos.
  for (final re in [
    RegExp(r'n[uú]mero\s+de\s+([A-Za-z0-9]{6,})\s+confirmaci.n', caseSensitive: false),
    RegExp(r'confirmation\s+number\s*[:#]?\s*([A-Za-z0-9]{6,})', caseSensitive: false),
    RegExp(r'([A-Za-z0-9]{6,})\s*\n\s*(?:confirmaci.n|confirmation)\b', caseSensitive: false),
  ]) {
    final m = re.firstMatch(text);
    if (m != null && (RegExp(r'[0-9]').hasMatch(m.group(1)!) || _lettersCode(m.group(1)!))) {
      var code = m.group(1)!;
      // el OCR a veces parte el código con un espacio ("fdx2ee 5ud"): un trozo corto con dígito pegado al final es parte del código
      final tail = RegExp(r'^ ([A-Za-z0-9]{2,4})(?=\s|$)').firstMatch(text.substring(m.end));
      if (tail != null && RegExp(r'[0-9]').hasMatch(tail.group(1)!) && code.length + tail.group(1)!.length <= 14) code += tail.group(1)!;
      reference = code.toUpperCase();
      break;
    }
  }
  if (reference == null) {
    for (final m in refRe.allMatches(text)) {
      final cand = m.group(1)!;
      // antes exigía 3+ dígitos seguidos: algunos bancos (Bank of America/Merrill) generan códigos
      // casi todo letras con 1 o 2 dígitos sueltos ("obkflb71b"), y quedaban descartados aunque la
      // etiqueta ("confirmación", "referencia"...) sí los tuviera justo al lado.
      if (_looksLikeCode(cand) || _lettersCode(cand)) {
        reference = cand.toUpperCase();
        break;
      }
    }
  }
  // Comprobantes en inglés (Chase, Bank of America, Wells Fargo, Citi…): la etiqueta (Confirmation number, Reference ID, Transaction ID, Memo,
  // Conf #) y el código pueden ir en la misma línea o en la siguiente, y el código suele tener letras y pocos dígitos.
  // Solo se usa si las reglas de siempre (español y números largos) no encontraron nada: así no cambia lo que ya se leía bien.
  reference ??= _labeledReference(lines);
  // Sin palabra clave (algunos bancos solo muestran el número): el código más largo con varios dígitos,
  // o uno con pocos dígitos pero que de todas formas parece un código (no una palabra normal).
  if (reference == null) {
    String? best;
    for (final m in RegExp(r'(?<![A-Za-z0-9.,/\-])([A-Za-z0-9]{8,24})(?![A-Za-z0-9.,/\-])').allMatches(text)) {
      final t = m.group(1)!;
      final digits = RegExp(r'[0-9]').allMatches(t).length;
      if (digits < 5 && !((digits >= 1 && _looksLikeCode(t)) || _lettersCode(t))) continue;
      if (best == null || t.length > best.length) best = t;
    }
    reference = best?.toUpperCase();
  }

  // ---- quién envía (nombre del titular), si el comprobante lo muestra
  String? sender;
  final senderRe = RegExp(
    r"(?:\bfrom\b|\bsender\b|\bsent by\b|enviado por|\bremitente\b|\bordenante\b|\bemisor\b|\btitular\b|\bde:)\s*[:\-]?\s*"
    r"([A-ZÁÉÍÓÚÑ][A-Za-zÁÉÍÓÚÑáéíóúñ'.\- ]{4,44})",
    caseSensitive: false,
  );
  final sm = senderRe.firstMatch(text);
  if (sm != null) {
    final name = sm.group(1)!.split(RegExp(r'[\n\r]')).first.trim();
    if (name.length >= 5 && !RegExp(r'^(?:to|para|zelle|account|cuenta)\b', caseSensitive: false).hasMatch(name)) sender = name;
  }

  return ReceiptReading(
      ocrRan: true, amount: amount, currency: currency, date: date, reference: reference, sender: sender, method: detectPaymentMethod(text, currency: currency), rawText: text);
}

/// Resultado de comparar el destino que muestra el comprobante con las cuentas configuradas.
class DestinationCheck {
  final int? matchedId; // la única cuenta que coincide exactamente
  final String? read; // lo que el comprobante muestra como destino (correo o ID), si se pudo leer
  final bool mismatch; // se leyó un destino y NO es ninguna de las cuentas
  const DestinationCheck({this.matchedId, this.read, this.mismatch = false});
}

String _destKey(String s) => s.trim().toLowerCase().replaceAll(RegExp(r'[\s.,;:>)\]]+$'), '');

/// Destinos que muestra el comprobante: correos y, en la línea "A / To / Para", un ID numérico (Binance).
List<String> destinationCandidates(String raw) {
  final out = <String>[];
  for (final m in RegExp(r'[A-Za-z0-9][A-Za-z0-9._%+\-]*@[A-Za-z0-9\-]+(?:\.[A-Za-z0-9\-]+)+').allMatches(raw)) {
    out.add(_destKey(m.group(0)!));
  }
  for (final m in RegExp(r'^\s*(?:a|to|para)\s+([0-9]{6,14})\b', caseSensitive: false, multiLine: true).allMatches(raw)) {
    out.add(m.group(1)!);
  }
  return out;
}

/// Compara el destino del comprobante con las cuentas (`keys`: correo, ID o teléfono de cada una). La coincidencia debe ser EXACTA: un correo con
/// una letra distinta ("gamil" en vez de "gmail") es otra cuenta, y el dinero no llegó a Diservenca. Solo se valida lo que se pudo leer, y
/// únicamente si hay cuentas configuradas con un dato del mismo tipo (correo o número) con qué comparar.
DestinationCheck checkDestination(String raw, List<({int id, List<String> keys})> accounts) {
  final cands = destinationCandidates(raw);
  if (cands.isEmpty) return const DestinationCheck();
  final hits = <int>[];
  for (final a in accounts) {
    if (a.keys.any((k) => cands.contains(_destKey(k)))) hits.add(a.id);
  }
  if (hits.length == 1) return DestinationCheck(matchedId: hits.first, read: cands.first);
  if (hits.length > 1) return DestinationCheck(read: cands.first); // varias cuentas con el mismo dato: no se elige ninguna
  final read = cands.firstWhere((c) => c.contains('@') ? accounts.any((a) => a.keys.any((k) => k.contains('@'))) : accounts.any((a) => a.keys.any((k) => RegExp(r'^[0-9]{6,14}$').hasMatch(k.trim()))), orElse: () => '');
  if (read.isEmpty) return const DestinationCheck();
  return DestinationCheck(read: read, mismatch: true);
}

/// Distancia entre dos palabras (letras cambiadas, de más o de menos); se corta al pasar el límite.
int _editDistance(String a, String b, int limit) {
  var prev = List<int>.generate(b.length + 1, (i) => i);
  for (var i = 1; i <= a.length; i++) {
    final cur = List<int>.filled(b.length + 1, 0)..[0] = i;
    var rowMin = cur[0];
    for (var j = 1; j <= b.length; j++) {
      final c = a.codeUnitAt(i - 1) == b.codeUnitAt(j - 1) ? 0 : 1;
      var v = prev[j - 1] + c;
      if (prev[j] + 1 < v) v = prev[j] + 1;
      if (cur[j - 1] + 1 < v) v = cur[j - 1] + 1;
      cur[j] = v;
      if (v < rowMin) rowMin = v;
    }
    if (rowMin > limit) return limit + 1;
    prev = cur;
  }
  return prev[b.length];
}

// palabras de los nombres de cuenta que no identifican a nadie
const _genericAccountWords = {
  'cuenta', 'cuentas', 'ahorros', 'corriente', 'zelle', 'pago', 'movil', 'cash', 'usd', 'dolar', 'dolares', 'banco', 'bank', 'the', 'del', 'los', 'las',
};

List<String> _nameTokens(String s) => _plain(s).replaceAll(RegExp(r'[^a-z0-9 ]'), ' ').split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();

/// Cuenta destino a partir del NOMBRE que muestra el comprobante (la mayoría de los bancos muestran el nombre del destinatario o su correo
/// enmascarado, no el correo completo). Compara las palabras del nombre de cada cuenta con el texto leído (con tolerancia a una letra mal leída)
/// y los correos enmascarados ("t***@gmail.com"). Devuelve el id solo si UNA cuenta gana con claridad; si hay duda, null (no se adivina).
int? inferDestinationByName(String raw, List<({int id, String label, String detail})> accounts) {
  if (raw.trim().isEmpty) return null;
  final words = _nameTokens(raw);
  final wordSet = words.toSet();
  bool has(String w) {
    if (wordSet.contains(w)) return true;
    if (w.length < 6) return false;
    for (final t in wordSet) {
      if ((t.length - w.length).abs() <= 1 && t[0] == w[0] && _editDistance(t, w, 1) <= 1) return true;
    }
    return false;
  }

  final masked = RegExp(r'([a-z0-9]{1,6})[*•x·.]{2,}[a-z0-9]*@([a-z0-9\-]+(?:\.[a-z0-9\-]+)+)', caseSensitive: false).allMatches(raw).toList();
  final scores = <int, int>{};
  for (final a in accounts) {
    final label = a.label.contains('·') ? a.label.split('·').last : a.label;
    final labelWords = _nameTokens(label).where((w) => w.length >= 3 && !_genericAccountWords.contains(w)).toList();
    var score = 0;
    for (final w in labelWords) {
      if (has(w)) score++;
    }
    // exige al menos dos palabras del nombre (o todas, si el nombre tiene una sola)
    final needed = labelWords.length >= 2 ? 2 : 1;
    if (labelWords.isEmpty || score < needed) score = 0;
    final email = a.detail.toLowerCase();
    if (email.contains('@')) {
      for (final m in masked) {
        if (email.startsWith(m.group(1)!.toLowerCase()) && email.endsWith('@${m.group(2)!.toLowerCase()}')) score += 3;
      }
    }
    if (score > 0) scores[a.id] = score;
  }
  if (scores.isEmpty) return null;
  final sorted = scores.entries.toList()..sort((x, y) => y.value.compareTo(x.value));
  if (sorted.length > 1 && sorted[0].value == sorted[1].value) return null;
  return sorted.first.key;
}

final _labelRe = RegExp(
  r'(?:confirmation(?:\s*(?:number|code|no\.?|#))?|conf\.?\s*(?:#|no\.?|number)|reference(?:\s*(?:id|number|no\.?|#))?|\bref\.?(?:\s*(?:id|no\.?|#))?|'
  r'transaction\s*(?:id|number|no\.?|#)?|trace\s*(?:number|no\.?)|order\s*(?:id|no\.?|number)|\bmemo\b|'
  r'confirmaci.n|referencia|n[uú]mero\s*de\s*(?:operaci.n|referencia|transacci.n|confirmaci.n))',
  caseSensitive: false,
);
final _tokenRe = RegExp(r'[A-Za-z0-9][A-Za-z0-9\-]{4,}');

/// Un código de referencia: 5 o más letras/dígitos y al menos un dígito (descarta palabras sueltas como "number" o "payment").
bool _looksLikeCode(String t) => t.length >= 5 && RegExp(r'[0-9]').hasMatch(t) && !RegExp(r'^[0-9]{1,4}$').hasMatch(t);

// palabras que aparecen en los comprobantes y nunca son un código
const _notCodes = {
  'confirmacion', 'confirmation', 'transaccion', 'transaction', 'referencia', 'reference', 'cantidad', 'importe', 'fecha', 'desde', 'estado',
  'mensaje', 'destinatario', 'enviado', 'enviada', 'imprimir', 'guardar', 'numero', 'comprobante', 'banking', 'balance', 'checking', 'savings',
  'account', 'cuenta', 'nombre', 'correo', 'delivered', 'entregado', 'completed', 'completado', 'success', 'payment', 'amount',
};

/// Código SOLO con letras (algunos bancos, como Bank of America, lo generan así: "fyaplwkek"). Se acepta únicamente justo después de una
/// etiqueta de confirmación, en minúsculas o mayúsculas seguidas (una palabra normal empieza con mayúscula y sigue en minúscula).
bool _lettersCode(String t) {
  if (t.length < 6 || t.length > 16 || !RegExp(r'^[A-Za-z]+$').hasMatch(t)) return false;
  if (_notCodes.contains(_plain(t))) return false;
  if (t == t.toLowerCase() || t == t.toUpperCase()) return true;
  // mezcla de mayúsculas y minúsculas: una palabra normal cambia de caja una sola vez (Cantidad); un código aleatorio, varias
  var switches = 0;
  for (var i = 1; i < t.length; i++) {
    final a = t[i - 1], b = t[i];
    if ((a == a.toUpperCase()) != (b == b.toUpperCase())) switches++;
  }
  return t.length >= 8 && switches >= 3;
}

String? _codeIn(String segment, {bool allowLetters = false}) {
  for (final m in _tokenRe.allMatches(segment)) {
    var t = m.group(0)!;
    if (!_looksLikeCode(t)) {
      if (allowLetters && _lettersCode(t)) return t.toUpperCase();
      continue;
    }
    // el OCR a veces parte el código con un espacio ("fdx2ee 5ud"): si lo que sigue es un trozo corto con dígito, es parte del código
    final rest = segment.substring(m.end);
    final tail = RegExp(r'^ ([A-Za-z0-9]{2,4})(?:\s|$)').firstMatch(rest);
    if (tail != null && RegExp(r'[0-9]').hasMatch(tail.group(1)!) && t.length + tail.group(1)!.length <= 14 && RegExp(r'^[0-9]+$').hasMatch(t) == false) {
      t += tail.group(1)!;
    }
    return t.toUpperCase();
  }
  return null;
}

String? _labeledReference(List<String> lines) {
  for (var i = 0; i < lines.length; i++) {
    for (final m in _labelRe.allMatches(lines[i])) {
      // con una etiqueta de confirmación, un código solo con letras también vale
      final strong = RegExp(r'confirm', caseSensitive: false).hasMatch(m.group(0)!);
      final same = _codeIn(lines[i].substring(m.end), allowLetters: strong);
      if (same != null) return same;
      // el código puede estar en una de las dos líneas siguientes
      for (var k = i + 1; k < lines.length && k <= i + 2; k++) {
        if (lines[k].trim().isEmpty) continue;
        final next = _codeIn(lines[k], allowLetters: strong);
        if (next != null) return next;
        break;
      }
    }
  }
  return null;
}
