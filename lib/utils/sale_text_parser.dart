import '../services/sale_import_service.dart';

/// Lectura de respaldo (sin inteligencia artificial) de una venta: se usa cuando el lector con IA no está disponible.
/// Entiende tablas de Excel/CSV/TXT (con títulos como Código, Descripción, Cantidad, Precio, Monto) y las líneas de texto de un PDF.
/// Si el archivo no se parece a eso, devuelve null y se avisa a la persona.
class SaleTextParser {
  static final _total = RegExp(r'^(sub)?total|^iva\b|^impuesto|^flete|^descuento|^base imponible|^monto total|^total a pagar', caseSensitive: false);

  static double? num(String raw) {
    var s = raw.replaceAll(RegExp(r'[^\d.,-]'), '');
    if (s.isEmpty || s == '-' || s == ',' || s == '.') return null;
    final lastComma = s.lastIndexOf(','), lastDot = s.lastIndexOf('.');
    if (lastComma >= 0 && lastDot >= 0) {
      if (lastComma > lastDot) {
        s = s.replaceAll('.', '').replaceAll(',', '.');
      } else {
        s = s.replaceAll(',', '');
      }
    } else if (lastComma >= 0) {
      final dec = s.length - lastComma - 1;
      s = (dec == 3 && s.indexOf(',') == lastComma && s.length > 4) ? s.replaceAll(',', '') : s.replaceAll(',', '.');
    } else if (lastDot >= 0) {
      final dec = s.length - lastDot - 1;
      if (dec == 3 && s.indexOf('.') != lastDot) s = s.replaceAll('.', '');
    }
    return double.tryParse(s);
  }

  static String _norm(String s) => s.toLowerCase().replaceAll(RegExp('[áàä]'), 'a').replaceAll(RegExp('[éèë]'), 'e').replaceAll(RegExp('[íìï]'), 'i').replaceAll(RegExp('[óòö]'), 'o').replaceAll(RegExp('[úùü]'), 'u').trim();

  static List<List<String>> _rows(String text) {
    final rows = <List<String>>[];
    for (final line in text.split('\n')) {
      if (line.trim().isEmpty || line.startsWith('--- Hoja')) continue;
      List<String> cells;
      if (line.contains('\t')) {
        cells = line.split('\t');
      } else if (line.contains(';')) {
        cells = line.split(';');
      } else if (RegExp(',').allMatches(line).length >= 2 && !RegExp(r'\d,\d{3}\b').hasMatch(line)) {
        cells = line.split(',');
      } else {
        cells = [line];
      }
      rows.add([for (final c in cells) c.replaceAll('"', '').trim()]);
    }
    return rows;
  }

  /// Valor de un dato del encabezado: "Cliente: X" en una celda, o "Cliente" y su valor en la celda siguiente.
  static String _field(List<List<String>> rows, RegExp label) {
    for (final r in rows) {
      for (var i = 0; i < r.length; i++) {
        final c = _norm(r[i]);
        final m = label.firstMatch(c);
        if (m == null) continue;
        final rest = r[i].substring(m.end <= r[i].length ? m.end : r[i].length).replaceFirst(RegExp(r'^[\s:.\-]+'), '').trim();
        if (rest.isNotEmpty) return rest;
        for (var j = i + 1; j < r.length; j++) {
          if (r[j].trim().isNotEmpty) return r[j].trim();
        }
      }
    }
    return '';
  }

  static SaleRead? parse(String text, String fileName, {bool pdfLines = false}) {
    final rows = _rows(text);
    if (rows.isEmpty) return null;

    final client = _field(rows, RegExp(r'^(cliente|razon social|nombre del cliente|senor(es)?)\b'));
    var rif = _field(rows, RegExp(r'^(rif|r\.i\.f|cedula|ci)\b'));
    final seller = _field(rows, RegExp(r'^vendedor\b'));
    final numero = _field(rows, RegExp(r'^(pedido|factura|nota|n[°o.]|numero)\b'));
    final pagoTxt = _norm(_field(rows, RegExp(r'^(condicion|condiciones|forma de pago|pago|tipo de venta|tipo de pago)\b')));
    final allText = _norm(text);
    var payment = '';
    if (pagoTxt.contains('contado')) {
      payment = 'contado';
    } else if (pagoTxt.contains('credito')) {
      payment = 'credito';
    } else if (RegExp(r'\bcontado\b').hasMatch(allText) && !RegExp(r'\bcredito\b').hasMatch(allText)) {
      payment = 'contado';
    } else if (RegExp(r'\bcredito\b').hasMatch(allText)) {
      payment = 'credito';
    }
    var days = 0;
    final dm = RegExp(r'(\d{1,3})\s*dias').firstMatch(pagoTxt.isNotEmpty ? pagoTxt : allText);
    if (dm != null) days = int.parse(dm.group(1)!);
    DateTime? date;
    final dt = _field(rows, RegExp(r'^fecha( de (emision|venta|pedido))?\b'));
    final dm2 = RegExp(r'(\d{1,2})[/\-.](\d{1,2})[/\-.](\d{4})').firstMatch(dt);
    if (dm2 != null) date = DateTime.tryParse('${dm2.group(3)}-${dm2.group(2)!.padLeft(2, '0')}-${dm2.group(1)!.padLeft(2, '0')}');
    final limit = num(_field(rows, RegExp(r'^limite( de)? credito\b'))) ?? 0;
    final disc = num(_field(rows, RegExp(r'^descuento( general)?\b'))) ?? 0;
    if (rif.isEmpty) {
      final m = RegExp(r'\b[VEJGPvejgp]-?\d[\d.]{5,}-?\d?\b').firstMatch(text);
      if (m != null) rif = m.group(0)!;
    }

    // tabla: fila de títulos con descripción/código y cantidad
    int hi = -1;
    int cCode = -1, cName = -1, cQty = -1, cPrice = -1, cAmt = -1;
    for (var i = 0; i < rows.length && hi < 0; i++) {
      final r = rows[i].map(_norm).toList();
      int find(RegExp re) => r.indexWhere((c) => re.hasMatch(c));
      final q = find(RegExp(r'^(cant|cantidad|cant\.|qty|unidades|und)'));
      final n = find(RegExp(r'(descripcion|producto|articulo|nombre|detalle)'));
      final c = find(RegExp(r'^(cod|codigo|sku|ref|referencia|item)'));
      if (q >= 0 && (n >= 0 || c >= 0)) {
        hi = i;
        cQty = q;
        cName = n;
        cCode = c;
        cPrice = find(RegExp(r'(precio|p\.? ?unit|p/u|valor unit|costo)'));
        cAmt = find(RegExp(r'(monto|importe|total|subtotal)'));
      }
    }
    final lines = <SaleLine>[];
    if (hi >= 0) {
      String cell(List<String> r, int i) => i >= 0 && i < r.length ? r[i].trim() : '';
      for (var i = hi + 1; i < rows.length; i++) {
        final r = rows[i];
        final name = cell(r, cName), code = cell(r, cCode);
        final qty = num(cell(r, cQty)) ?? 0;
        if (qty <= 0 || (name.isEmpty && code.isEmpty)) continue;
        if (_total.hasMatch(_norm(name.isNotEmpty ? name : code))) continue;
        lines.add((code: code, name: name, qty: qty, price: num(cell(r, cPrice)) ?? 0, amount: num(cell(r, cAmt)) ?? 0));
      }
    } else if (pdfLines) {
      // texto de PDF: "CODIGO DESCRIPCION ... CANT PRECIO MONTO" (los números al final)
      final numTok = RegExp(r'^-?[\d.,]+$');
      for (final r in rows) {
        final line = r.join(' ').trim();
        final toks = line.split(RegExp(r'\s+'));
        if (toks.length < 3 || _total.hasMatch(_norm(line))) continue;
        var e = toks.length;
        final nums = <double>[];
        while (e > 1 && nums.length < 3 && numTok.hasMatch(toks[e - 1]) && num(toks[e - 1]) != null) {
          nums.insert(0, num(toks[e - 1])!);
          e--;
        }
        if (nums.isEmpty || e < 2) continue;
        final head = toks.sublist(0, e);
        final hasCode = RegExp(r'\d').hasMatch(head.first) || RegExp(r'^[A-Z0-9][A-Z0-9\-/.]{2,}$').hasMatch(head.first);
        final code = hasCode ? head.first : '';
        final name = (hasCode ? head.sublist(1) : head).join(' ');
        if (name.length < 3) continue;
        final qty = nums.first;
        if (qty <= 0 || qty > 100000) continue;
        lines.add((code: code, name: name, qty: qty, price: nums.length >= 2 ? nums[1] : 0, amount: nums.length >= 3 ? nums[2] : 0));
      }
    }
    if (lines.isEmpty) return null;
    return SaleRead(
      lines: lines,
      number: numero,
      client: client,
      rif: rif,
      seller: seller,
      payment: payment,
      date: date,
      creditDays: days,
      creditLimit: limit,
      discountPct: disc,
      truncated: false,
      fileName: fileName,
      localRead: true,
    );
  }
}
