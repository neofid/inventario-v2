import 'package:inventario/utils/pdf_doc.dart';
import 'dart:typed_data';
import 'package:csv/csv.dart';
import 'package:excel/excel.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import '../models/cobranza.dart';
import 'csv_bytes.dart';

const _headers = ['Fecha', 'Cliente', 'Pedido', 'Vendedor', 'Método', 'Monto', 'Equivale (USD)', 'Referencia', 'Estado'];

String _money(double v, String cur) => '${NumberFormat('#,##0.00', 'es').format(v)} $cur';

List<String> _row(CobranzaPago p) => [
      DateFormat('dd/MM/yyyy HH:mm').format(p.createdAt),
      p.clientName,
      '#${p.saleNumber ?? p.cuentaId}${p.coversSeveral ? ' (+${p.invoices.length - 1})' : ''}',
      p.sellerName ?? '',
      p.methodLabel,
      _money(p.amount, p.currency),
      p.currency == 'USD' ? '' : _money(p.amountUsd, 'USD'),
      p.reference ?? '',
      p.statusLabel,
    ];

/// CSV del listado de cobranza (con BOM para que Excel muestre bien los acentos).
Uint8List cobranzaCsvBytes(List<CobranzaPago> list) {
  final text = const ListToCsvConverter().convert([_headers, for (final p in list) _row(p)]);
  return csvBytes(text);
}

/// Excel (.xlsx) del listado de cobranza.
Uint8List? cobranzaXlsxBytes(List<CobranzaPago> list, {String title = 'Cobranza', String filters = ''}) {
  final excel = Excel.createExcel();
  final sheet = excel['Cobranza'];
  excel.delete('Sheet1');
  sheet.appendRow([TextCellValue(title)]);
  if (filters.isNotEmpty) sheet.appendRow([TextCellValue('Filtros: $filters')]);
  sheet.appendRow([]);
  final head = CellStyle(bold: true, backgroundColorHex: ExcelColor.fromHexString('#FCEBDD'));
  sheet.appendRow([for (final h in _headers) TextCellValue(h)]);
  for (var c = 0; c < _headers.length; c++) {
    sheet.cell(CellIndex.indexByColumnRow(columnIndex: c, rowIndex: sheet.maxRows - 1)).cellStyle = head;
  }
  for (final p in list) {
    sheet.appendRow([for (final v in _row(p)) TextCellValue(v)]);
  }
  final widths = [17.0, 38.0, 12.0, 20.0, 16.0, 18.0, 16.0, 20.0, 14.0];
  for (var i = 0; i < widths.length; i++) {
    sheet.setColumnWidth(i, widths[i]);
  }
  final out = excel.encode();
  return out == null ? null : Uint8List.fromList(out);
}

/// Resumen separado por método de pago (Efectivo, Zelle, Binance, Bolívares…) y moneda: cobros, ingresos confirmados, equivalente en dólares y lo que
/// falta por confirmar. Si un método tiene más de una cuenta, debajo de su línea salen las cuentas (marcadas con la sexta columna = 'cuenta').
/// No lleva saldos de cuentas: solo lo que el vendedor cobró. Los rechazados no cuentan.
List<List<String>> cobranzaSummaryRows(List<CobranzaPago> list) {
  List<String> line(String name, List<CobranzaPago> l, String kind) {
    final cur = l.first.currency;
    final conf = l.where((p) => p.status == 'recibido' || p.status == 'confirmado').toList();
    final pend = l.where((p) => p.status == 'en_transito' || p.status == 'por_confirmar').toList();
    return [
      name,
      '${l.length}',
      conf.isEmpty ? '-' : _money(conf.fold<double>(0, (a, p) => a + p.amount), cur),
      conf.isEmpty ? '-' : _money(conf.fold<double>(0, (a, p) => a + p.amountUsd), 'USD'),
      pend.isEmpty ? '-' : _money(pend.fold<double>(0, (a, p) => a + p.amount), cur),
      kind,
    ];
  }

  final byMethod = <String, List<CobranzaPago>>{};
  for (final p in list.where((p) => p.status != 'rechazado')) {
    byMethod.putIfAbsent('${p.methodLabel}|${p.currency}', () => []).add(p);
  }
  final keys = byMethod.keys.toList()..sort();
  final rows = <List<String>>[];
  for (final k in keys) {
    final l = byMethod[k]!;
    rows.add(line(k.split('|').first, l, 'metodo'));
    final byAcc = <String, List<CobranzaPago>>{};
    for (final p in l) {
      final acc = (p.accountLabel ?? '').trim();
      if (acc.isNotEmpty) byAcc.putIfAbsent(acc, () => []).add(p);
    }
    if (byAcc.length > 1) {
      for (final e in (byAcc.entries.toList()..sort((a, b) => a.key.compareTo(b.key)))) {
        rows.add(line('    ${e.key}', e.value, 'cuenta'));
      }
    }
  }
  return rows;
}

/// Detalle de los ingresos agrupado por factura: bajo el título de cada pedido salen todos sus cobros (fecha, método, cuenta, monto, estado)
/// con lo cobrado confirmado y lo que falta por confirmar. Los rechazados salen marcados pero no suman.
List<pw.Widget> _detalleXFactura(List<CobranzaPago> list) {
  const tint = PdfColor.fromInt(0xFFFCEBDD);
  final by = <String, List<CobranzaPago>>{};
  final order = <String>[];
  for (final p in list) {
    final k = '${p.saleNumber ?? p.cuentaId}';
    if (!by.containsKey(k)) order.add(k);
    by.putIfAbsent(k, () => []).add(p);
  }
  order.sort((a, b) => (int.tryParse(b) ?? 0).compareTo(int.tryParse(a) ?? 0)); // pedidos más recientes primero
  final out = <pw.Widget>[];
  for (final k in order) {
    final l = by[k]!..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    final conf = l.where((p) => p.status == 'recibido' || p.status == 'confirmado').fold<double>(0, (a, p) => a + p.amountUsd);
    final pend = l.where((p) => p.status == 'en_transito' || p.status == 'por_confirmar').fold<double>(0, (a, p) => a + p.amountUsd);
    out.add(pw.SizedBox(height: 8));
    out.add(pw.Container(
      width: double.infinity,
      padding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      color: tint,
      child: pw.Text(
        'Pedido #$k · ${l.first.clientName}   —   Cobrado confirmado ${_money(conf, 'USD')}${pend > 0.004 ? '   ·   Por confirmar ${_money(pend, 'USD')}' : ''}',
        style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 8.8),
      ),
    ));
    out.add(pw.TableHelper.fromTextArray(
      headers: const ['Fecha', 'Método', 'Cuenta', 'Monto', 'Equivale (USD)', 'Referencia', 'Estado'],
      data: [
        for (final p in l)
          [
            DateFormat('dd/MM/yyyy HH:mm').format(p.createdAt),
            p.methodLabel,
            p.accountLabel ?? '',
            _money(p.amount, p.currency),
            p.currency == 'USD' ? '' : _money(p.amountUsd, 'USD'),
            p.reference ?? '',
            '${p.statusLabel}${p.coversSeveral ? ' (cubre ${p.invoices.length} facturas)' : ''}',
          ],
      ],
      headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 8),
      cellStyle: const pw.TextStyle(fontSize: 8),
      cellPadding: const pw.EdgeInsets.symmetric(horizontal: 5, vertical: 3),
      rowDecoration: const pw.BoxDecoration(border: pw.Border(bottom: pw.BorderSide(color: PdfColors.grey300, width: 0.4))),
      columnWidths: {
        0: const pw.FlexColumnWidth(1.8),
        1: const pw.FlexColumnWidth(1.5),
        2: const pw.FlexColumnWidth(2.2),
        3: const pw.FlexColumnWidth(1.9),
        4: const pw.FlexColumnWidth(1.6),
        5: const pw.FlexColumnWidth(2),
        6: const pw.FlexColumnWidth(2.2),
      },
      cellAlignments: {for (var i = 0; i < 7; i++) i: pw.Alignment.centerLeft},
    ));
  }
  return out;
}

/// Listado de cobranza para imprimir (hoja horizontal): logo y RIF de la empresa, filtros y tabla con totales por moneda.
Future<Uint8List> buildCobranzaListPdf({
  required List<CobranzaPago> list,
  required String title,
  required String company,
  String rif = '',
  String? logoUrl,
  String filtersSummary = '',
  bool summary = false, // antepone el resumen por cuenta (sin saldos): lo que el vendedor puede sacar por su cuenta
}) async {
  pw.MemoryImage? logo;
  if (logoUrl != null && logoUrl.isNotEmpty) {
    try {
      final r = await http.get(Uri.parse(logoUrl)).timeout(const Duration(seconds: 15));
      if (r.statusCode == 200 && r.bodyBytes.isNotEmpty) logo = pw.MemoryImage(r.bodyBytes);
    } catch (_) {}
  }
  const accent = PdfColor.fromInt(0xFFE96B10);
  const tint = PdfColor.fromInt(0xFFFCEBDD);
  const grey = PdfColors.grey700;
  final stamp = DateFormat('dd/MM/yyyy hh:mm a', 'es').format(DateTime.now()).replaceAll(' ', ' ').replaceAll(' ', ' ');

  // totales por moneda (sin contar los rechazados)
  final valid = list.where((p) => p.status != 'rechazado');
  final totals = <String, double>{};
  for (final p in valid) {
    totals[p.currency] = (totals[p.currency] ?? 0) + p.amount;
  }
  final totalUsd = valid.fold<double>(0, (s, p) => s + p.amountUsd);

  final summaryRows = summary ? cobranzaSummaryRows(list) : <List<String>>[];

  final doc = newPdfDoc();
  doc.addPage(
    pw.MultiPage(
      pageFormat: PdfPageFormat.letter.landscape,
      margin: const pw.EdgeInsets.fromLTRB(28, 28, 28, 32),
      header: (ctx) => ctx.pageNumber > 1
          ? pw.Padding(padding: const pw.EdgeInsets.only(bottom: 8), child: pw.Text(title, style: pw.TextStyle(fontSize: 9, color: grey, fontWeight: pw.FontWeight.bold)))
          : pw.SizedBox(),
      footer: (ctx) => pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        children: [
          pw.Text('Generado el $stamp', style: const pw.TextStyle(fontSize: 8, color: grey)),
          pw.Text('Página ${ctx.pageNumber} de ${ctx.pagesCount}', style: const pw.TextStyle(fontSize: 8, color: grey)),
        ],
      ),
      build: (ctx) => [
        pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          crossAxisAlignment: pw.CrossAxisAlignment.end,
          children: [
            pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
              if (logo != null)
                pw.Image(logo, width: 170, height: 56, fit: pw.BoxFit.contain, alignment: pw.Alignment.centerLeft)
              else
                pw.Text(company.toUpperCase(), style: pw.TextStyle(color: accent, fontWeight: pw.FontWeight.bold, fontSize: 16)),
              if (rif.isNotEmpty) pw.Text(rif.startsWith('RIF') ? rif : 'RIF: $rif', style: const pw.TextStyle(fontSize: 9, color: grey)),
            ]),
            pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.end, children: [
              pw.Text(title.toUpperCase(), style: pw.TextStyle(color: accent, fontWeight: pw.FontWeight.bold, fontSize: 15)),
              pw.Text('${list.length} cobro${list.length == 1 ? '' : 's'}', style: const pw.TextStyle(fontSize: 10, color: grey)),
            ]),
          ],
        ),
        pw.SizedBox(height: 6),
        pw.Container(height: 2, color: accent),
        if (filtersSummary.isNotEmpty) ...[
          pw.SizedBox(height: 6),
          pw.Text('Filtros: $filtersSummary', style: const pw.TextStyle(fontSize: 9, color: grey)),
        ],
        pw.SizedBox(height: 10),
        if (summary) ...[
          pw.Text('Resumen', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 11)),
          pw.SizedBox(height: 4),
          pw.TableHelper.fromTextArray(
            headers: const ['Método de pago', 'Cobros', 'Ingresos (confirmados)', 'Equivalente en USD', 'Por confirmar'],
            data: [for (final r in summaryRows) r.sublist(0, 5)],
            headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 8.5),
            headerDecoration: const pw.BoxDecoration(color: tint),
            cellStyle: const pw.TextStyle(fontSize: 8.5),
            cellPadding: const pw.EdgeInsets.symmetric(horizontal: 5, vertical: 4),
            columnWidths: {0: const pw.FlexColumnWidth(3.4), 1: const pw.FlexColumnWidth(1), 2: const pw.FlexColumnWidth(2.4), 3: const pw.FlexColumnWidth(2.2), 4: const pw.FlexColumnWidth(2.2)},
            cellAlignments: {0: pw.Alignment.centerLeft, 1: pw.Alignment.center, 2: pw.Alignment.centerRight, 3: pw.Alignment.centerRight, 4: pw.Alignment.centerRight},
          ),
          pw.SizedBox(height: 12),
          pw.Text('Detalle de los ingresos por factura', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 11)),
          ..._detalleXFactura(list),
        ] else
        pw.TableHelper.fromTextArray(
          headers: _headers,
          data: [for (final p in list) _row(p)],
          headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 8.5),
          headerDecoration: const pw.BoxDecoration(color: tint),
          cellStyle: const pw.TextStyle(fontSize: 8),
          cellPadding: const pw.EdgeInsets.symmetric(horizontal: 5, vertical: 4),
          rowDecoration: const pw.BoxDecoration(border: pw.Border(bottom: pw.BorderSide(color: PdfColors.grey300, width: 0.4))),
          columnWidths: {
            0: const pw.FlexColumnWidth(1.7),
            1: const pw.FlexColumnWidth(3.4),
            2: const pw.FlexColumnWidth(1.2),
            3: const pw.FlexColumnWidth(2),
            4: const pw.FlexColumnWidth(1.6),
            5: const pw.FlexColumnWidth(1.9),
            6: const pw.FlexColumnWidth(1.6),
            7: const pw.FlexColumnWidth(2),
            8: const pw.FlexColumnWidth(1.4),
          },
          cellAlignments: {for (var i = 0; i < _headers.length; i++) i: pw.Alignment.centerLeft},
        ),
        pw.SizedBox(height: 10),
        pw.Align(
          alignment: pw.Alignment.centerRight,
          child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.end, children: [
            for (final e in totals.entries) pw.Text('Total ${e.key}: ${_money(e.value, e.key)}', style: const pw.TextStyle(fontSize: 9)),
            pw.Text('Equivalente total: ${_money(totalUsd, 'USD')} (sin rechazados)', style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold)),
          ]),
        ),
      ],
    ),
  );
  return doc.save();
}
