import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import '../services/import_export_service.dart';
import '../services/supabase_service.dart';
import 'pdf_doc.dart';

/// Una moneda del cuadre de caja: lo que dice el sistema, lo contado y lo que se lleva a caja mayor.
class CuadreSection {
  final String currency; // 'USD' | 'COP'
  final double opening;
  final double ingresos;
  final double retiros;
  final double expected; // debe haber en caja
  final double? counted; // null: no se contó
  final double toSafe; // lo que se lleva a caja mayor
  final Map<String, double> origins; // ingresos del día por origen
  final Map<int, int> breakdown; // billetes contados
  const CuadreSection({
    required this.currency,
    required this.opening,
    required this.ingresos,
    required this.retiros,
    required this.expected,
    this.counted,
    this.toSafe = 0,
    this.origins = const {},
    this.breakdown = const {},
  });

  double? get difference => counted == null ? null : counted! - expected;

  /// Desde una fila guardada de cash_reconciliations.
  factory CuadreSection.fromSaved(Map<String, dynamic> r) {
    double n(Object? v) => ((v as num?) ?? 0).toDouble();
    return CuadreSection(
      currency: r['currency'] as String,
      opening: n(r['opening_balance']),
      ingresos: n(r['total_ingresos']),
      retiros: n(r['total_retiros']),
      expected: n(r['closing_balance']),
      counted: r['counted_amount'] == null ? null : n(r['counted_amount']),
      toSafe: n(r['amount_to_safe']),
      origins: {for (final e in ((r['ingresos_breakdown'] as Map?) ?? const {}).entries) '${e.key}': n(e.value)},
      breakdown: {for (final e in ((r['counted_breakdown'] as Map?) ?? const {}).entries) int.parse('${e.key}'): (e.value as num).toInt()},
    );
  }
}

String _money(String cur, double v) {
  final f = NumberFormat(cur == 'COP' ? '#,##0.00' : '#,##0.00', 'es');
  final s = f.format(v.abs());
  return '${v < 0 ? '-' : ''}${cur == 'COP' ? 'COP ' : '\$'}$s';
}

Future<Uint8List> buildCuadrePdf({
  required DateTime date,
  required String by,
  String? receivedBy,
  String? notes,
  required List<CuadreSection> sections,
  bool saved = false,
  List<Map<String, dynamic>>? ingresoDetails,
}) async {
  final pdf = newPdfDoc(title: 'Cuadre de caja');
  final d = DateFormat('dd/MM/yyyy');
  pw.Widget row(String l, String v, {bool bold = false, bool sub = false}) => pw.Padding(
        padding: pw.EdgeInsets.only(top: 3, left: sub ? 14 : 0),
        child: pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, children: [
          pw.Text(l, style: pw.TextStyle(fontSize: sub ? 9.5 : 10.5, fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal)),
          pw.Text(v, style: pw.TextStyle(fontSize: sub ? 9.5 : 10.5, fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal)),
        ]),
      );
  pw.Widget block(CuadreSection s) {
    final cur = s.currency;
    final diff = s.difference;
    final dens = s.breakdown.keys.toList()..sort((a, b) => b.compareTo(a));
    final origins = s.origins.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    return pw.Container(
      margin: const pw.EdgeInsets.only(bottom: 14),
      padding: const pw.EdgeInsets.all(10),
      decoration: pw.BoxDecoration(border: pw.Border.all(color: PdfColors.grey600, width: 0.8)),
      child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
        pw.Text(cur == 'USD' ? 'DÓLARES' : 'PESOS COLOMBIANOS', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 12)),
        pw.SizedBox(height: 6),
        pw.Text('Lo que dice el sistema', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 10, color: PdfColors.grey700)),
        row('Saldo inicial del día', _money(cur, s.opening)),
        row('+ Ingresos del día', _money(cur, s.ingresos)),
        for (final o in origins) row(o.key, _money(cur, o.value), sub: true),
        row('− Retiros del día', _money(cur, s.retiros)),
        pw.Divider(height: 10, thickness: 0.6),
        row('DEBE HABER EN CAJA', _money(cur, s.expected), bold: true),
        pw.SizedBox(height: 8),
        pw.Text('Lo que hay en la caja (conteo)', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 10, color: PdfColors.grey700)),
        if (s.counted == null)
          pw.Padding(padding: const pw.EdgeInsets.only(top: 3), child: pw.Text('No se contó esta moneda.', style: const pw.TextStyle(fontSize: 10)))
        else ...[
          for (final dn in dens) row('${NumberFormat('#,##0', 'es').format(dn)}  ×  ${s.breakdown[dn]}', _money(cur, dn * s.breakdown[dn]!.toDouble()), sub: true),
          row('TOTAL CONTADO', _money(cur, s.counted!), bold: true),
          pw.SizedBox(height: 4),
          pw.Text(
            diff!.abs() <= 0.004 ? 'LA CAJA CUADRA' : (diff > 0 ? 'SOBRAN ${_money(cur, diff)}' : 'FALTAN ${_money(cur, diff.abs())}'),
            style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 11, color: diff.abs() <= 0.004 ? PdfColors.green800 : PdfColors.deepOrange800),
          ),
          pw.SizedBox(height: 6),
          row('Llevado a caja mayor', _money(cur, s.toSafe)),
          row('QUEDA EN CAJA', _money(cur, (s.counted! - s.toSafe).clamp(0, double.infinity).toDouble()), bold: true),
        ],
      ]),
    );
  }

  pdf.addPage(
    pw.MultiPage(
      pageFormat: PdfPageFormat.letter,
      margin: const pw.EdgeInsets.all(32),
      build: (_) => [
        pw.Text('CUADRE DE CAJA', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 17)),
        pw.SizedBox(height: 3),
        pw.Text('Fecha del cuadre: ${d.format(date)}   ·   Emitido: ${DateFormat('dd/MM/yyyy hh:mm a', 'es').format(DateTime.now())}${saved ? '' : '   ·   BORRADOR (aún no guardado)'}', style: const pw.TextStyle(fontSize: 9.5)),
        pw.SizedBox(height: 12),
        for (final s in sections) block(s),
        if ((notes ?? '').trim().isNotEmpty) ...[
          pw.Text('Notas: ${notes!.trim()}', style: const pw.TextStyle(fontSize: 10)),
          pw.SizedBox(height: 8),
        ],
        pw.SizedBox(height: 28),
        pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceAround, children: [
          pw.Column(children: [
            pw.Container(width: 170, height: 0.8, color: PdfColors.black),
            pw.SizedBox(height: 3),
            pw.Text('Cuadró${by.isEmpty ? '' : ': $by'}', style: const pw.TextStyle(fontSize: 9.5)),
          ]),
          pw.Column(children: [
            pw.Container(width: 170, height: 0.8, color: PdfColors.black),
            pw.SizedBox(height: 3),
            pw.Text('Revisó / Recibe${(receivedBy ?? '').isEmpty ? '' : ': $receivedBy'}', style: const pw.TextStyle(fontSize: 9.5)),
          ]),
        ]),
        if (ingresoDetails != null && ingresoDetails.isNotEmpty) ...[
          pw.NewPage(),
          pw.Text('Cuadre de caja del ${d.format(date)}: detalle de ingresos', style: const pw.TextStyle(fontSize: 9.5)),
          pw.SizedBox(height: 6),
          ...ingresosDetailWidgets(ingresoDetails, title: 'DETALLE DE INGRESOS EN EFECTIVO'),
        ],
      ],
    ),
  );
  return pdf.save();
}

String buildCuadreCsv({required DateTime date, required String by, String? notes, required List<CuadreSection> sections}) {
  final b = StringBuffer('Cuadre de caja;${DateFormat('dd/MM/yyyy').format(date)};Cuadró;$by\n');
  for (final s in sections) {
    b.writeln('${s.currency};Saldo inicial;${s.opening}');
    b.writeln('${s.currency};Ingresos;${s.ingresos}');
    for (final o in s.origins.entries) {
      b.writeln('${s.currency};  ${o.key};${o.value}');
    }
    b.writeln('${s.currency};Retiros;${s.retiros}');
    b.writeln('${s.currency};Debe haber;${s.expected}');
    b.writeln('${s.currency};Contado;${s.counted ?? ''}');
    b.writeln('${s.currency};Diferencia;${s.difference ?? ''}');
    b.writeln('${s.currency};Llevado a caja mayor;${s.toSafe}');
  }
  if ((notes ?? '').trim().isNotEmpty) b.writeln('Notas;${notes!.trim()}');
  return b.toString();
}

/// Hoja para imprimir, compartir en PDF o bajar a Excel el cuadre.
Future<void> showCuadrePrintSheet(
  BuildContext context, {
  required DateTime date,
  required String by,
  String? receivedBy,
  String? notes,
  required List<CuadreSection> sections,
  bool saved = true,
}) {
  final d = DateFormat('dd-MM-yyyy').format(date);
  return ImportExportService.showSheet(
    context,
    title: 'Cuadre de caja $d',
    filename: 'cuadre-de-caja-$d',
    pdf: () async {
      List<Map<String, dynamic>> det = const [];
      try {
        det = await SupabaseService.getIngresosEfectivo(from: date, to: date);
      } catch (_) {}
      return buildCuadrePdf(date: date, by: by, receivedBy: receivedBy, notes: notes, sections: sections, saved: saved, ingresoDetails: det);
    },
    csv: () => buildCuadreCsv(date: date, by: by, notes: notes, sections: sections),
  );
}

double _amtOf(Map<String, dynamic> r) => ((r['amount'] as num?) ?? 0).toDouble();

/// Hoja de totales + por origen + detalle de cada ingreso en efectivo (para imprimir). [rows] viene de get_ingresos_efectivo.
List<pw.Widget> ingresosDetailWidgets(List<Map<String, dynamic>> rows, {String? title}) {
  final usd = rows.where((r) => r['currency'] == 'USD').fold<double>(0, (s, r) => s + _amtOf(r));
  final cop = rows.where((r) => r['currency'] != 'USD').fold<double>(0, (s, r) => s + _amtOf(r));
  final byOrigin = <String, ({int n, double usd, double cop})>{};
  for (final r in rows) {
    final o = '${r['origen'] ?? 'Otros'}';
    final c = byOrigin[o] ?? (n: 0, usd: 0.0, cop: 0.0);
    byOrigin[o] = (n: c.n + 1, usd: c.usd + (r['currency'] == 'USD' ? _amtOf(r) : 0), cop: c.cop + (r['currency'] == 'USD' ? 0 : _amtOf(r)));
  }
  final origins = byOrigin.keys.toList()..sort((a, b) => byOrigin[b]!.usd.compareTo(byOrigin[a]!.usd));
  String day(Object? v) => '${v ?? ''}'.split('-').reversed.join('/');
  final sorted = [...rows]..sort((a, b) {
      final o = '${a['origen']}'.compareTo('${b['origen']}');
      return o != 0 ? o : '${a['fecha']}'.compareTo('${b['fecha']}');
    });
  return [
    pw.Text(title ?? 'INGRESOS EN EFECTIVO', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 14)),
    pw.SizedBox(height: 8),
    pw.Container(
      padding: const pw.EdgeInsets.all(8),
      decoration: pw.BoxDecoration(border: pw.Border.all(width: 0.8), color: PdfColors.grey200),
      child: pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, children: [
        pw.Text('TOTAL RECIBIDO', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 11)),
        pw.Text('${_money('USD', usd)}${cop > 0 ? '    ${_money('COP', cop)}' : ''}    (${rows.length} ingresos)', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 11)),
      ]),
    ),
    pw.SizedBox(height: 10),
    pw.Text('Por origen', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 10.5)),
    pw.SizedBox(height: 3),
    pw.TableHelper.fromTextArray(
      headers: const ['Origen', 'Ingresos', 'Dólares', 'Pesos'],
      data: [
        for (final o in origins) [o, '${byOrigin[o]!.n}', byOrigin[o]!.usd == 0 ? '' : _money('USD', byOrigin[o]!.usd), byOrigin[o]!.cop == 0 ? '' : _money('COP', byOrigin[o]!.cop)],
        ['TOTAL', '${rows.length}', _money('USD', usd), cop == 0 ? '' : _money('COP', cop)],
      ],
      headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9),
      cellStyle: const pw.TextStyle(fontSize: 9),
      headerDecoration: const pw.BoxDecoration(color: PdfColors.grey300),
      cellAlignments: {1: pw.Alignment.centerRight, 2: pw.Alignment.centerRight, 3: pw.Alignment.centerRight},
    ),
    pw.SizedBox(height: 12),
    pw.Text('Detalle de cada ingreso', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 10.5)),
    pw.SizedBox(height: 3),
    pw.TableHelper.fromTextArray(
      headers: const ['Fecha', 'Origen', 'Concepto', 'Vendedor', 'Monto'],
      data: [
        for (final r in sorted)
          [day(r['fecha']), '${r['origen'] ?? ''}', '${r['concept'] ?? ''}', '${r['seller'] ?? ''}', _money('${r['currency']}', _amtOf(r))],
        ['', '', '', 'TOTAL', '${_money('USD', usd)}${cop > 0 ? '  +  ${_money('COP', cop)}' : ''}'],
      ],
      headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 8.5),
      cellStyle: const pw.TextStyle(fontSize: 8),
      headerDecoration: const pw.BoxDecoration(color: PdfColors.grey300),
      columnWidths: {0: const pw.FixedColumnWidth(48), 1: const pw.FixedColumnWidth(88), 2: const pw.FlexColumnWidth(3), 3: const pw.FixedColumnWidth(70), 4: const pw.FixedColumnWidth(86)},
      cellAlignments: {4: pw.Alignment.centerRight},
    ),
  ];
}

Future<Uint8List> buildIngresosPdf({required String rangeLabel, required List<Map<String, dynamic>> rows}) async {
  final pdf = newPdfDoc(title: 'Ingresos en efectivo');
  pdf.addPage(pw.MultiPage(
    pageFormat: PdfPageFormat.letter,
    margin: const pw.EdgeInsets.all(30),
    build: (_) => [
      pw.Text('Período: $rangeLabel   ·   Emitido: ${DateFormat('dd/MM/yyyy hh:mm a', 'es').format(DateTime.now())}', style: const pw.TextStyle(fontSize: 9.5)),
      pw.SizedBox(height: 8),
      ...ingresosDetailWidgets(rows),
    ],
  ));
  return pdf.save();
}

String buildIngresosCsv(List<Map<String, dynamic>> rows) {
  final b = StringBuffer('Fecha;Origen;Concepto;Vendedor;Moneda;Monto\n');
  for (final r in rows) {
    b.writeln('${r['fecha']};${r['origen'] ?? ''};${'${r['concept'] ?? ''}'.replaceAll(';', ',')};${r['seller'] ?? ''};${r['currency']};${_amtOf(r)}');
  }
  return b.toString();
}

/// Hoja para imprimir, compartir o bajar a Excel los ingresos en efectivo con sus totales.
Future<void> showIngresosPrintSheet(BuildContext context, {required String rangeLabel, required List<Map<String, dynamic>> rows}) {
  return ImportExportService.showSheet(
    context,
    title: 'Ingresos en efectivo · $rangeLabel',
    filename: 'ingresos-en-efectivo',
    pdf: () => buildIngresosPdf(rangeLabel: rangeLabel, rows: rows),
    csv: () => buildIngresosCsv(rows),
  );
}

/// Historial de cuadres (filas de cash_reconciliations) para imprimir, con totales de diferencias y de lo llevado a caja mayor.
Future<Uint8List> buildCuadresHistorialPdf({required List<Map<String, dynamic>> rows, required String rangeLabel}) async {
  double n(Object? v) => ((v as num?) ?? 0).toDouble();
  final sorted = [...rows]..sort((a, b) {
      final c = '${b['reconciliation_date']}'.compareTo('${a['reconciliation_date']}');
      return c != 0 ? c : '${b['currency']}'.compareTo('${a['currency']}');
    });
  double dU = 0, dC = 0, sU = 0, sC = 0;
  final data = <List<String>>[];
  for (final r in sorted) {
    final cur = '${r['currency']}';
    final exp = n(r['closing_balance']);
    final counted = r['counted_amount'] == null ? null : n(r['counted_amount']);
    final diff = counted == null ? null : counted - exp;
    if (cur == 'USD') {
      dU += diff ?? 0;
      sU += n(r['amount_to_safe']);
    } else {
      dC += diff ?? 0;
      sC += n(r['amount_to_safe']);
    }
    data.add([
      '${r['reconciliation_date']}'.split('-').reversed.join('/'),
      cur,
      _money(cur, exp),
      counted == null ? '—' : _money(cur, counted),
      diff == null ? 'sin conteo' : (diff.abs() <= 0.004 ? 'Cuadra' : _money(cur, diff)),
      n(r['amount_to_safe']) > 0 ? _money(cur, n(r['amount_to_safe'])) : '',
      '${r['reconciled_by'] ?? ''}',
    ]);
  }
  final pdf = newPdfDoc(title: 'Historial de cuadres');
  pdf.addPage(pw.MultiPage(
    pageFormat: PdfPageFormat.letter.landscape,
    margin: const pw.EdgeInsets.all(28),
    build: (_) => [
      pw.Text('HISTORIAL DE CUADRES DE CAJA', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 15)),
      pw.SizedBox(height: 3),
      pw.Text('Período: $rangeLabel   ·   Emitido: ${DateFormat('dd/MM/yyyy hh:mm a', 'es').format(DateTime.now())}', style: const pw.TextStyle(fontSize: 9.5)),
      pw.SizedBox(height: 10),
      pw.TableHelper.fromTextArray(
        headers: const ['Fecha', 'Moneda', 'Debía haber', 'Contado', 'Diferencia', 'A caja mayor', 'Cuadró'],
        data: data,
        headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9),
        cellStyle: const pw.TextStyle(fontSize: 9),
        headerDecoration: const pw.BoxDecoration(color: PdfColors.grey300),
        cellAlignments: {2: pw.Alignment.centerRight, 3: pw.Alignment.centerRight, 4: pw.Alignment.centerRight, 5: pw.Alignment.centerRight},
      ),
      pw.SizedBox(height: 10),
      pw.Container(
        padding: const pw.EdgeInsets.all(8),
        decoration: pw.BoxDecoration(border: pw.Border.all(width: 0.8), color: PdfColors.grey200),
        child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
          pw.Text('TOTALES (${rows.length} cuadres)', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 10.5)),
          pw.SizedBox(height: 3),
          pw.Text('Diferencia acumulada:  ${dU == 0 ? 'sin diferencia' : _money('USD', dU)} (dólares)   ·   ${dC == 0 ? 'sin diferencia' : _money('COP', dC)} (pesos)', style: const pw.TextStyle(fontSize: 10)),
          pw.Text('Llevado a caja mayor:  ${_money('USD', sU)}   ·   ${_money('COP', sC)}', style: const pw.TextStyle(fontSize: 10)),
        ]),
      ),
    ],
  ));
  return pdf.save();
}

Future<void> showCuadresHistorialPrintSheet(BuildContext context, {required List<Map<String, dynamic>> rows, required String rangeLabel}) {
  return ImportExportService.showSheet(
    context,
    title: 'Historial de cuadres',
    filename: 'historial-de-cuadres',
    pdf: () => buildCuadresHistorialPdf(rows: rows, rangeLabel: rangeLabel),
    csv: () {
      final b = StringBuffer('Fecha;Moneda;Debía haber;Contado;Diferencia;A caja mayor;Cuadró\n');
      for (final r in rows) {
        b.writeln('${r['reconciliation_date']};${r['currency']};${r['closing_balance']};${r['counted_amount'] ?? ''};${r['difference'] ?? ''};${r['amount_to_safe']};${r['reconciled_by'] ?? ''}');
      }
      return b.toString();
    },
  );
}
