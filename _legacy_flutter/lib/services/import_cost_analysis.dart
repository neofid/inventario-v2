import 'dart:convert';
import 'dart:typed_data';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart' show PdfGoogleFonts;
import 'presentation_catalog.dart';
import '../utils/group_same_concept.dart';

double _n(dynamic v) => v is num ? v.toDouble() : (double.tryParse('$v') ?? 0);

final _fmt = NumberFormat('#,##0.00', 'es');
String money(double v) => _fmt.format(v);

final _fmt0 = NumberFormat('#,##0', 'es');

/// Pesos colombianos: sin decimales.
String moneyCop(double v) => _fmt0.format(v.roundToDouble());

/// En dólares, o en pesos colombianos si se da la tasa (COP por 1 USD).
String moneyIn(double v, double? copRate) => copRate == null ? money(v) : moneyCop(v * copRate);

/// Parámetros del análisis (se guardan por importación, con historial de versiones).
class AnalysisParams {
  /// Factor PDV: precio de venta mínimo sugerido = nuevo costo ÷ factor (por ejemplo 0,70). Se pone a mano y se ajusta por tasas cambiarias.
  final double pdv;
  final double pct2; // «precio mayor 2» = precio mayor 1 menos este % (como en el Excel: =I10-I10*4.5%)
  final double pct3; // «precio gran mayor» = precio mayor 1 ÷ este número (como en el Excel: =I10/1.1)
  final bool equal; // reparto de gastos: igual por unidad (true) o proporcional al valor (false)
  final double p1Adj; // % que se suma (o resta si es negativo) a todo el precio mayor 1
  /// Precios puestos a mano por código de producto: {'p1'|'p2'|'p3'|'pdv': precio por unidad en USD}.
  final Map<String, Map<String, double>> overrides;
  const AnalysisParams({this.pdv = 0.70, this.pct2 = 4.5, this.pct3 = 1.1, this.equal = false, this.p1Adj = 0, this.overrides = const {}});

  AnalysisParams copyWith({double? pdv, double? pct2, double? pct3, bool? equal, double? p1Adj, Map<String, Map<String, double>>? overrides}) =>
      AnalysisParams(pdv: pdv ?? this.pdv, pct2: pct2 ?? this.pct2, pct3: pct3 ?? this.pct3, equal: equal ?? this.equal, p1Adj: p1Adj ?? this.p1Adj, overrides: overrides ?? this.overrides);

  static Map<String, Map<String, double>> _readOverrides(dynamic v) {
    if (v is! Map) return const {};
    return {
      for (final e in v.entries)
        if (e.value is Map) '${e.key}': {for (final t in (e.value as Map).entries) '${t.key}': _n(t.value)},
    };
  }

  factory AnalysisParams.fromImport(Map<String, dynamic> im) => AnalysisParams(
        pdv: im['pdv_factor'] == null ? 0.70 : _n(im['pdv_factor']),
        pct2: im['pct_mayor2'] == null ? 4.5 : _n(im['pct_mayor2']),
        pct3: im['pct_gran'] == null ? 1.1 : _n(im['pct_gran']),
        // Por defecto "proporcional al valor" (es lo que más se usa); solo queda "igual por unidad" si así se guardó antes.
        equal: im['reparto'] == 'igual',
        p1Adj: _n(im['pct_p1_adj']),
        overrides: _readOverrides(im['price_overrides']),
      );

  factory AnalysisParams.fromVersion(Map<String, dynamic> p) => AnalysisParams(
        pdv: _n(p['pdv_factor']), pct2: _n(p['pct_mayor2']), pct3: _n(p['pct_gran']), equal: p['reparto'] == 'igual', p1Adj: _n(p['pct_p1_adj']), overrides: _readOverrides(p['price_overrides']));

  String get _ovKey => jsonEncode({for (final k in (overrides.keys.toList()..sort())) k: overrides[k]});

  @override
  bool operator ==(Object o) => o is AnalysisParams && o.pdv == pdv && o.pct2 == pct2 && o.pct3 == pct3 && o.equal == equal && o.p1Adj == p1Adj && o._ovKey == _ovKey;
  @override
  int get hashCode => Object.hash(pdv, pct2, pct3, equal, p1Adj, _ovKey);
}

/// Una línea del análisis (todo en dólares, por unidad; la pantalla lo pasa a caja si se pide).
class CostRow {
  final String sku;
  final int? productId;
  final String name;
  final String marca;
  final int qty; // unidades
  final int box; // unidades por caja (1 si no se vende por caja)
  final double cost; // costo de la factura, por unidad
  final double extra; // gastos que le tocan, por unidad
  final double price1; // precio mayor 1: el precio con que llegó la factura anterior de este producto; si no hay, el precio actual (por unidad)
  final bool price1Prev; // true: viene de una factura anterior; false: se usó el precio actual
  final double price2;
  final double price3;
  final double pdvFactor;
  final double? pdvFixed; // PDV puesto a mano (por unidad)
  final Set<String> manual; // precios puestos a mano: p1, p2, p3, pdv
  const CostRow({required this.sku, this.productId, required this.name, required this.marca, required this.qty, required this.box, required this.cost, required this.extra, required this.price1, required this.price2, required this.price3, required this.pdvFactor, this.pdvFixed, this.manual = const {}, this.price1Prev = false});

  double get newCost => cost + extra;
  double get pdv => pdvFixed ?? (pdvFactor <= 0 ? 0 : newCost / pdvFactor);
  double get total => qty * newCost;
  double get invoice => qty * cost;
}

class CostAnalysis {
  final List<CostRow> rows;
  final double invoiceTotal;
  final double expenses;
  final int units;
  final bool received;
  final List<Map<String, dynamic>> expenseLines;
  const CostAnalysis(this.rows, this.invoiceTotal, this.expenses, this.units, this.received, this.expenseLines);

  double get pctExpenses => invoiceTotal <= 0 ? 0 : expenses / invoiceTotal * 100;
  double get totalNew => rows.fold(0.0, (s, r) => s + r.total);
  double get boxes => rows.fold(0.0, (s, r) => s + r.qty / r.box);
}

/// Análisis del costo con que viene cada producto de una importación facturada.
/// Precios: mayor 1 = precio de venta actual del producto; mayor 2 = mayor 1 menos [AnalysisParams.pct2] por ciento; gran mayor = mayor 1 entre [pct3].
CostAnalysis analyzeImport(Map<String, dynamic> d, AnalysisParams p) {
  final im = Map<String, dynamic>.from(d['import'] as Map);
  final items = [for (final x in (d['items'] as List)) Map<String, dynamic>.from(x as Map)];
  final exps = [for (final x in (d['expenses'] as List)) Map<String, dynamic>.from(x as Map)];
  final invoice = items.fold<double>(0, (s, i) => s + _n(i['quantity']) * _n(i['unit_cost']));
  final expenses = exps.fold<double>(0, (s, e) => s + _n(e['usd_value']));
  final units = items.fold<int>(0, (s, i) => s + _n(i['quantity']).toInt());
  final received = im['status'] == 'recibida';
  final perUnit = units > 0 ? expenses / units : 0.0;
  final factor = invoice > 0 ? expenses / invoice : 0.0;
  final rows = <CostRow>[];
  for (final i in items) {
    final cost = _n(i['unit_cost']);
    final box = _n(i['units_per_box']).toInt() > 1 ? _n(i['units_per_box']).toInt() : 1;
    // recibida: el costo real que quedó en el inventario
    final landed = i['landed_unit_cost'];
    final extra = (received && landed != null) ? _n(landed) - cost : (p.equal ? perUnit : cost * factor);
    final hasPrev = i['prev_price'] != null;
    final ov = p.overrides['${i['sku'] ?? ''}'] ?? const <String, double>{};
    final base = (hasPrev ? _n(i['prev_price']) : _n(i['price'])) / box;
    final p1 = ov['p1'] ?? base * (1 + p.p1Adj / 100);
    rows.add(CostRow(
      sku: '${i['sku'] ?? ''}',
      productId: (i['product_id'] as num?)?.toInt(),
      name: '${i['product_name'] ?? ''}',
      marca: '${i['marca'] ?? ''}',
      qty: _n(i['quantity']).toInt(),
      box: box,
      cost: cost,
      extra: extra,
      price1: p1,
      price1Prev: hasPrev,
      // Precio mayor 2 y gran mayor siempre salen de la fórmula (solo cambian con su porcentaje global)
      price2: p1 * (1 - p.pct2 / 100),
      price3: p.pct3 <= 0 ? 0 : p1 / p.pct3,
      pdvFactor: p.pdv,
      pdvFixed: ov['pdv'],
      manual: ov.keys.where((k) => k == 'pdv' || k == 'p1').toSet(),
    ));
  }
  return CostAnalysis(rows, invoice, expenses, units, received, groupBySameConcept(exps, (e) => e['type_name']));
}

/// Las filas como texto, en el orden de la hoja de cálculo.
List<List<String>> analysisTable(CostAnalysis a, bool perBox, {double? copRate}) {
  String money(double v) => moneyIn(v, copRate);
  double k(CostRow r) => perBox ? r.box.toDouble() : 1;
  String price(double v) => v > 0 ? money(v) : '—';
  return [
    for (final r in a.rows)
      [
        r.sku,
        r.name,
        r.marca,
        presentationOf(r.name, sku: r.sku),
        perBox && r.box > 1 ? NumberFormat('#,##0.#', 'es').format(r.qty / r.box) : NumberFormat('#,##0', 'es').format(r.qty),
        money(r.cost * k(r)),
        money(r.invoice),
        money(r.qty * r.extra),
        money(r.newCost * k(r)),
        '${price(r.pdv * k(r))}${r.manual.contains('pdv') ? ' ✎' : ''}',
        '${price(r.price1 * k(r))}${r.price1Prev ? '' : ' *'}${r.manual.contains('p1') ? ' ✎' : ''}',
        '${price(r.price2 * k(r))}${r.manual.contains('p2') ? ' ✎' : ''}',
        '${price(r.price3 * k(r))}${r.manual.contains('p3') ? ' ✎' : ''}',
        money(r.total),
      ],
  ];
}

List<String> analysisHead(bool perBox) => [
      'Código', 'Producto', 'Marca', 'Presentación', perBox ? 'Cantidad (cajas)' : 'Cantidad (unidades)', perBox ? 'Costo x caja' : 'Costo x unidad', 'Monto factura', 'Gastos de importación',
      perBox ? 'Costo total x caja' : 'Costo total x unidad', 'PDV', 'Precio mayor 1', 'Precio mayor 2', 'Precio gran mayor', 'Total de compra',
    ];

String analysisCsv(Map<String, dynamic> d, CostAnalysis a, AnalysisParams p, {required bool perBox, double? copRate}) {
  String money(double v) => moneyIn(v, copRate);
  final cur = copRate == null ? 'USD' : 'COP';
  final im = Map<String, dynamic>.from(d['import'] as Map);
  String q(String v) => '"${v.replaceAll('"', '""')}"';
  final lines = <String>[
    'FACTURA N° ${im['invoice_number'] ?? ''} · ${im['supplier_name'] ?? ''} · Importación ${im['id']} (valores en ${copRate == null ? 'USD' : 'pesos colombianos, tasa ${money0(copRate)} COP por USD'})',
    'Fecha de la factura de origen: ${_dt(im['invoice_date'])} · Fecha de carga en el sistema: ${_dt(im['created_at'], time: true)}',
    'Reparto de gastos: ${p.equal ? 'igual por unidad' : 'proporcional al valor'} · Factor PDV ${p.pdv} · Precio mayor 2: MAYOR 1 -${p.pct2} % · Precio gran mayor: MAYOR 1 ÷ ${p.pct3} · Valores ${perBox ? 'por caja' : 'por unidad'}',
    '',
    analysisHead(perBox).map(q).join(','),
    for (final r in analysisTable(a, perBox, copRate: copRate)) r.map(q).join(','),
    ['MONTO TOTAL', '', '', '', a.boxes.toStringAsFixed(0), '', money(a.invoiceTotal), money(a.expenses), '', '', '', '', '', money(a.totalNew)].map(q).join(','),
    '',
    'GASTOS DE LA IMPORTACIÓN,$cur,% sobre la factura',
    for (final e in a.expenseLines) [e['type_name'], money(_n(e['usd_value'])), '${(a.invoiceTotal <= 0 ? 0 : _n(e['usd_value']) / a.invoiceTotal * 100).toStringAsFixed(2)} %'].map((x) => q('$x')).join(','),
    ['% GASTOS TOTAL', money(a.expenses), '${a.pctExpenses.toStringAsFixed(2)} %'].map(q).join(','),
  ];
  return lines.join('\n');
}

Future<Uint8List> analysisPdf(Map<String, dynamic> d, CostAnalysis a, AnalysisParams p, {required bool perBox, double? copRate}) async {
  String money(double v) => moneyIn(v, copRate);
  final cur = copRate == null ? 'USD' : 'COP';
  final im = Map<String, dynamic>.from(d['import'] as Map);
  // fuente con alfabeto ampliado (el nombre del proveedor puede traer letras como İ, Ş o ğ que la fuente básica del PDF no dibuja)
  pw.ThemeData? theme;
  try {
    theme = pw.ThemeData.withFont(base: await PdfGoogleFonts.notoSansRegular(), bold: await PdfGoogleFonts.notoSansBold());
  } catch (_) {}
  final pdf = pw.Document(theme: theme);
  final head = analysisHead(perBox);
  pdf.addPage(pw.MultiPage(
    pageFormat: PdfPageFormat.letter.landscape,
    margin: const pw.EdgeInsets.all(22),
    build: (_) => [
      pw.Text('FACTURA N° ${im['invoice_number'] ?? ''} · ${im['supplier_name'] ?? ''} · Importación N°${im['id']}', style: pw.TextStyle(fontSize: 13, fontWeight: pw.FontWeight.bold)),
      pw.Text('Fecha de la factura de origen: ${_dt(im['invoice_date'])} · Fecha de carga en el sistema: ${_dt(im['created_at'], time: true)}', style: const pw.TextStyle(fontSize: 8.5)),
      pw.Text(
          'Valores en ${copRate == null ? 'USD' : 'pesos colombianos (COP) a tasa ${money0(copRate)}'} ${perBox ? 'por caja' : 'por unidad'} · Reparto ${p.equal ? 'igual por unidad' : 'proporcional al valor'} · Factor PDV ${p.pdv} · Precio mayor 2: MAYOR 1 -${p.pct2} % · Precio gran mayor: MAYOR 1 ÷ ${p.pct3}',
          style: const pw.TextStyle(fontSize: 8.5)),
      pw.SizedBox(height: 6),
      pw.TableHelper.fromTextArray(
        headers: [for (final h in head) twoLinesHeader(h)],
        headerAlignment: pw.Alignment.center,
        data: [
          ...analysisTable(a, perBox, copRate: copRate),
          ['MONTO TOTAL', '', '', '', a.boxes.toStringAsFixed(0), '', money(a.invoiceTotal), money(a.expenses), '', '', '', '', '', money(a.totalNew)],
        ],
        headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 6.3),
        cellStyle: const pw.TextStyle(fontSize: 6.5),
        cellPadding: const pw.EdgeInsets.symmetric(horizontal: 2.5, vertical: 3),
        headerDecoration: const pw.BoxDecoration(color: PdfColors.grey300),
        // los anchos suman el ancho de la hoja (A4 horizontal): todas las columnas caben; el producto toma lo que sobra
        columnWidths: {
          0: const pw.FixedColumnWidth(50), 1: const pw.FlexColumnWidth(1), 2: const pw.FixedColumnWidth(34), 3: const pw.FixedColumnWidth(52), 4: const pw.FixedColumnWidth(38),
          5: const pw.FixedColumnWidth(40), 6: const pw.FixedColumnWidth(48), 7: const pw.FixedColumnWidth(48), 8: const pw.FixedColumnWidth(46), 9: const pw.FixedColumnWidth(38),
          10: const pw.FixedColumnWidth(42), 11: const pw.FixedColumnWidth(42), 12: const pw.FixedColumnWidth(44), 13: const pw.FixedColumnWidth(52),
        },
        cellAlignments: {for (var i = 3; i < head.length; i++) i: pw.Alignment.center},
      ),
      pw.SizedBox(height: 8),
      pw.Text('Gastos de la importación', style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold)),
      pw.Align(alignment: pw.Alignment.centerLeft, child: pw.SizedBox(width: 330, child: pw.TableHelper.fromTextArray(
        headers: ['Gasto', cur, '% sobre la factura'],
        data: [
          for (final e in a.expenseLines) ['${e['type_name']}', money(_n(e['usd_value'])), '${(a.invoiceTotal <= 0 ? 0 : _n(e['usd_value']) / a.invoiceTotal * 100).toStringAsFixed(2)} %'],
          ['% GASTOS TOTAL', money(a.expenses), '${a.pctExpenses.toStringAsFixed(2)} %'],
        ],
        headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 7.5),
        cellStyle: const pw.TextStyle(fontSize: 7.5),
        columnWidths: {0: const pw.FlexColumnWidth(1), 1: const pw.FixedColumnWidth(90), 2: const pw.FixedColumnWidth(100)},
        cellAlignments: {1: pw.Alignment.centerRight, 2: pw.Alignment.centerRight},
      ))),
    ],
  ));
  return pdf.save();
}

String _numTxt(double v) => v == v.roundToDouble() ? v.toStringAsFixed(0) : '$v';

/// Cómo se calcula cada columna (como la fila amarilla del Excel), con PDV en lugar de la celda.
List<String> analysisFormulas(AnalysisParams p, {required bool perBox}) {
  final n = analysisHead(perBox).length;
  final out = List<String>.filled(n, '');
  out[9] = '=+COSTO TOTAL/${_numTxt(p.pdv)}';
  if (p.p1Adj != 0) out[10] = '=+MAYOR 1 ${p.p1Adj > 0 ? '+' : ''}${_numTxt(p.p1Adj)}%';
  out[11] = '=+MAYOR 1-MAYOR 1*${_numTxt(p.pct2)}%';
  out[12] = '=+MAYOR 1/${_numTxt(p.pct3)}';
  return out;
}

String _dt(dynamic v, {bool time = false}) {
  final d = DateTime.tryParse('${v ?? ''}');
  if (d == null) return '—';
  final l = time ? d.toLocal() : d;
  String two(int n) => n.toString().padLeft(2, '0');
  final h12 = l.hour % 12 == 0 ? 12 : l.hour % 12;
  return '${two(l.day)}/${two(l.month)}/${l.year}${time ? ' ${two(h12)}:${two(l.minute)} ${l.hour < 12 ? 'a. m.' : 'p. m.'}' : ''}';
}

/// Presentación del artículo sacada de su descripción: «Caja 1x12», «Pimpina 1x19», «Mini tambor 1x60», «Tambor 1x208».
/// Devuelve vacío si la descripción no alcanza para saberla (el usuario revisa esos a mano o con los catálogos).
String presentationOf(String name, {String? sku}) {
  final fromName = _presentationFromName(name);
  if (fromName.isNotEmpty) return fromName;
  // la descripción no alcanza: se busca por código en la lista de precios
  return kPresentationBySku[(sku ?? '').replaceAll(RegExp(r'\s+'), ' ').trim().toUpperCase()] ?? '';
}

String _presentationFromName(String name) {
  final n = name.toUpperCase();
  String? firstGroup(RegExp r) => r.firstMatch(n)?.group(1);
  final nx = firstGroup(RegExp(r'1\s*X\s*(\d+)'));
  final liters = firstGroup(RegExp(r'(\d+)\s*(?:LITROS|LITRO|LTS|LT|L)\b'));
  // todo «mini tambor» trae 60
  if (n.contains('MINI')) return 'Mini tambor 1x60';
  // el tambor dice sus litros (208) y va 1x208
  if (n.contains('TAMBOR')) return 'Tambor 1x${nx ?? liters ?? firstGroup(RegExp(r'TAMBOR\s*(\d+)')) ?? '208'}';
  // la pimpina trae 1 envase de 19 o 20 litros: 1x19 / 1x20
  if (n.contains('PIMPINA')) {
    final c = nx ?? liters;
    return c == null ? '' : 'Pimpina 1x$c';
  }
  if (n.contains('CAJA')) {
    if (nx != null) return 'Caja 1x$nx';
    // «CAJA X12»: la caja trae 12 aunque no diga «1x»
    final cx = firstGroup(RegExp(r'\bX\s*(\d+)\b'));
    if (cx != null && int.parse(cx) > 1) return 'Caja 1x$cx';
    if (liters == '4') return 'Caja 1x4'; // de 4 litros solo caben 4 en la caja
    if (liters == '1') return 'Caja 1x12'; // la caja de 1 litro trae 12
  }
  if (liters == '19' || liters == '20') return 'Pimpina 1x$liters'; // 19 o 20 litros sin más datos: es pimpina
  return '';
}

String money0(double v) => _fmt0.format(v);

/// Encabezado en dos líneas («Gastos de / importación», «Cantidad / (cajas)») para que la columna sea angosta.
String twoLinesHeader(String h) {
  final p = h.indexOf('(');
  if (p > 0) return '${h.substring(0, p).trim()}\n${h.substring(p)}';
  final words = h.split(' ');
  if (words.length < 2) return h;
  var best = 1, bestDiff = 1 << 30;
  for (var k = 1; k < words.length; k++) {
    final diff = (words.take(k).join(' ').length - words.skip(k).join(' ').length).abs();
    if (diff < bestDiff) {
      bestDiff = diff;
      best = k;
    }
  }
  return '${words.take(best).join(' ')}\n${words.skip(best).join(' ')}';
}
