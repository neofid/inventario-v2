import 'dart:typed_data';
import 'package:csv/csv.dart';
import 'package:excel/excel.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'pdf_doc.dart';
import 'csv_bytes.dart';

/// Etiqueta en español de un método de cobranza_pagos.method; null/vacío o desconocido -> 'Manual'
/// (abonos sin cobro vinculado, p. ej. registrados a mano o notas de crédito aplicadas).
String methodLabel(String? key) {
  if (key == null || key.isEmpty) return 'Manual';
  const labels = {
    'efectivo': 'Efectivo',
    'zelle': 'Zelle',
    'binance_pay': 'Binance Pay',
    'transferencia_ves': 'Transferencia en Bs',
    'bancolombia': 'Bancolombia',
    'otro': 'Otro',
    'saldo_favor': 'Saldo a favor',
  };
  return labels[key] ?? 'Otro';
}

/// Una fila de public.get_cobros_relacion, ya resuelta a tipos de Dart.
class CobroRelacion {
  final String clientName;
  final String? clientRif;
  final String? clientPhone;
  final int? sellerId;
  final String sellerName;
  final DateTime fecha;
  final int? saleNumber;
  final DateTime? issueDate;
  final double totalFactura;
  final double monto;
  final double saldo;
  final String? method;

  CobroRelacion.fromMap(Map<String, dynamic> m)
      : clientName = (m['client_name'] as String?) ?? 'Sin cliente',
        clientRif = m['client_rif'] as String?,
        clientPhone = m['client_phone'] as String?,
        sellerId = (m['seller_id'] as num?)?.toInt(),
        sellerName = (m['seller_name'] as String?) ?? 'Sin vendedor',
        fecha = DateTime.parse(m['fecha'] as String),
        saleNumber = (m['sale_number'] as num?)?.toInt(),
        issueDate = m['issue_date'] == null ? null : DateTime.parse(m['issue_date'] as String),
        totalFactura = (m['total_amount'] as num?)?.toDouble() ?? 0,
        monto = (m['monto'] as num).toDouble(),
        saldo = (m['saldo'] as num?)?.toDouble() ?? 0,
        method = m['method'] as String?;

  String get methodLabelText => methodLabel(method);
}

/// Agrupa por cliente, en el mismo orden en que ya vinieron (por nombre, luego fecha).
Map<String, List<CobroRelacion>> groupCobrosByClient(List<CobroRelacion> rows) {
  final by = <String, List<CobroRelacion>>{};
  for (final r in rows) {
    by.putIfAbsent(r.clientName, () => []).add(r);
  }
  return by;
}

/// Agrupa por vendedor, en el mismo orden en que ya vinieron (por nombre, luego fecha).
Map<String, List<CobroRelacion>> groupCobrosBySeller(List<CobroRelacion> rows) {
  final by = <String, List<CobroRelacion>>{};
  for (final r in rows) {
    by.putIfAbsent(r.sellerName, () => []).add(r);
  }
  return by;
}

String _money(double v) => NumberFormat('#,##0.00', 'es').format(v);
String _date(DateTime d) => DateFormat('dd/MM/yyyy').format(d);

/// PDF de la Relación de cobros: agrupado por cliente (con su RIF y teléfono) o por vendedor, cada pago con
/// su fecha de emisión y de pago, la factura, el total, lo abonado, el saldo y el método -- con subtotal por
/// grupo y total general al final -- igual en espíritu al reporte "Relación de cobros" clásico, pero con los
/// datos de esta app.
Future<Uint8List> buildCobrosRelacionPdf({
  required List<CobroRelacion> rows,
  required String company,
  String rif = '',
  String? logoUrl,
  required DateTime desde,
  required DateTime hasta,
  String groupBy = 'cliente',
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
  final stamp = DateFormat('dd/MM/yyyy hh:mm a', 'es').format(DateTime.now());

  final bySeller = groupBy == 'vendedor';
  final byGroup = bySeller ? groupCobrosBySeller(rows) : groupCobrosByClient(rows);
  final groupNames = byGroup.keys.toList()..sort();
  final grandTotal = rows.fold<double>(0, (s, r) => s + r.monto);

  final doc = newPdfDoc(title: 'Relación de cobros');
  doc.addPage(
    pw.MultiPage(
      pageFormat: PdfPageFormat.letter,
      margin: const pw.EdgeInsets.fromLTRB(28, 28, 28, 32),
      header: (ctx) => ctx.pageNumber > 1
          ? pw.Padding(padding: const pw.EdgeInsets.only(bottom: 8), child: pw.Text('RELACIÓN DE COBROS', style: pw.TextStyle(fontSize: 9, color: grey, fontWeight: pw.FontWeight.bold)))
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
              pw.Text('RELACIÓN DE COBROS', style: pw.TextStyle(color: accent, fontWeight: pw.FontWeight.bold, fontSize: 15)),
              pw.Text('Desde ${_date(desde)} hasta ${_date(hasta)}', style: const pw.TextStyle(fontSize: 10, color: grey)),
            ]),
          ],
        ),
        pw.SizedBox(height: 6),
        pw.Container(height: 2, color: accent),
        pw.SizedBox(height: 10),
        for (final name in groupNames) ...[
          pw.Container(
            width: double.infinity,
            padding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 4),
            color: tint,
            margin: const pw.EdgeInsets.only(top: 8),
            child: pw.Text(
              bySeller
                  ? name
                  : [name, if ((byGroup[name]!.first.clientRif ?? '').isNotEmpty) byGroup[name]!.first.clientRif, if ((byGroup[name]!.first.clientPhone ?? '').isNotEmpty) byGroup[name]!.first.clientPhone]
                      .join('   ·   '),
              style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9.5),
            ),
          ),
          pw.TableHelper.fromTextArray(
            headers: const ['Emisión', 'Fecha de pago', 'Factura', 'Total', 'Abonado', 'Saldo', 'Método'],
            data: [
              for (final c in byGroup[name]!)
                [
                  c.issueDate == null ? '' : _date(c.issueDate!),
                  _date(c.fecha),
                  c.saleNumber == null ? '' : '#${c.saleNumber}',
                  _money(c.totalFactura),
                  _money(c.monto),
                  _money(c.saldo),
                  c.methodLabelText,
                ],
            ],
            headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 8),
            cellStyle: const pw.TextStyle(fontSize: 8),
            cellPadding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 3),
            rowDecoration: const pw.BoxDecoration(border: pw.Border(bottom: pw.BorderSide(color: PdfColors.grey300, width: 0.4))),
            columnWidths: {
              0: const pw.FlexColumnWidth(1.6),
              1: const pw.FlexColumnWidth(1.6),
              2: const pw.FlexColumnWidth(1.3),
              3: const pw.FlexColumnWidth(1.6),
              4: const pw.FlexColumnWidth(1.6),
              5: const pw.FlexColumnWidth(1.6),
              6: const pw.FlexColumnWidth(1.8),
            },
            cellAlignments: {
              0: pw.Alignment.centerLeft,
              1: pw.Alignment.centerLeft,
              2: pw.Alignment.centerLeft,
              3: pw.Alignment.centerRight,
              4: pw.Alignment.centerRight,
              5: pw.Alignment.centerRight,
              6: pw.Alignment.centerLeft,
            },
          ),
          pw.Align(
            alignment: pw.Alignment.centerRight,
            child: pw.Padding(
              padding: const pw.EdgeInsets.only(top: 2, right: 4),
              child: pw.Text('Subtotal: ${_money(byGroup[name]!.fold<double>(0, (s, c) => s + c.monto))}', style: pw.TextStyle(fontSize: 8.5, fontWeight: pw.FontWeight.bold)),
            ),
          ),
        ],
        pw.SizedBox(height: 14),
        pw.Container(height: 1, color: PdfColors.grey400),
        pw.SizedBox(height: 6),
        pw.Align(
          alignment: pw.Alignment.centerRight,
          child: pw.Text('Total general: ${_money(grandTotal)}', style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold, color: accent)),
        ),
      ],
    ),
  );
  return doc.save();
}

/// Excel (.xlsx) de la Relación de cobros, agrupado por cliente o por vendedor.
Uint8List? cobrosRelacionXlsxBytes(List<CobroRelacion> rows, {required DateTime desde, required DateTime hasta, String groupBy = 'cliente'}) {
  final bySeller = groupBy == 'vendedor';
  final excel = Excel.createExcel();
  final sheet = excel['Relación de cobros'];
  excel.delete('Sheet1');
  sheet.appendRow([TextCellValue('RELACIÓN DE COBROS')]);
  sheet.appendRow([TextCellValue('Desde ${_date(desde)} hasta ${_date(hasta)}')]);
  sheet.appendRow([]);
  final head = CellStyle(bold: true, backgroundColorHex: ExcelColor.fromHexString('#FCEBDD'));
  final headers = bySeller
      ? ['Vendedor', 'Cliente', 'Emisión', 'Fecha de pago', 'Factura', 'Total', 'Abonado', 'Saldo', 'Método']
      : ['Cliente', 'RIF', 'Teléfono', 'Vendedor', 'Emisión', 'Fecha de pago', 'Factura', 'Total', 'Abonado', 'Saldo', 'Método'];
  sheet.appendRow([for (final h in headers) TextCellValue(h)]);
  for (var c = 0; c < headers.length; c++) {
    sheet.cell(CellIndex.indexByColumnRow(columnIndex: c, rowIndex: sheet.maxRows - 1)).cellStyle = head;
  }
  final byGroup = bySeller ? groupCobrosBySeller(rows) : groupCobrosByClient(rows);
  double grand = 0;
  for (final name in byGroup.keys.toList()..sort()) {
    for (final c in byGroup[name]!) {
      sheet.appendRow([
        TextCellValue(name),
        if (bySeller) TextCellValue(c.clientName) else TextCellValue(c.clientRif ?? ''),
        if (!bySeller) TextCellValue(c.clientPhone ?? ''),
        if (!bySeller) TextCellValue(c.sellerName),
        TextCellValue(c.issueDate == null ? '' : _date(c.issueDate!)),
        TextCellValue(_date(c.fecha)),
        TextCellValue(c.saleNumber == null ? '' : '#${c.saleNumber}'),
        DoubleCellValue(c.totalFactura),
        DoubleCellValue(c.monto),
        DoubleCellValue(c.saldo),
        TextCellValue(c.methodLabelText),
      ]);
      grand += c.monto;
    }
  }
  sheet.appendRow([]);
  final totalsRow = <CellValue>[for (var i = 0; i < headers.length - 2; i++) TextCellValue(i == 0 ? 'Total general' : ''), DoubleCellValue(grand), TextCellValue('')];
  sheet.appendRow(totalsRow);
  final widths = bySeller ? [24.0, 28.0, 12.0, 14.0, 10.0, 12.0, 12.0, 12.0, 16.0] : [28.0, 16.0, 16.0, 20.0, 12.0, 14.0, 10.0, 12.0, 12.0, 12.0, 16.0];
  for (var i = 0; i < widths.length; i++) {
    sheet.setColumnWidth(i, widths[i]);
  }
  final out = excel.encode();
  return out == null ? null : Uint8List.fromList(out);
}

/// CSV de la Relación de cobros (con BOM para que Excel muestre bien los acentos).
Uint8List cobrosRelacionCsvBytes(List<CobroRelacion> rows) {
  final headers = ['Cliente', 'RIF', 'Teléfono', 'Vendedor', 'Emisión', 'Fecha de pago', 'Factura', 'Total', 'Abonado', 'Saldo', 'Método'];
  final data = [
    headers,
    for (final c in rows)
      [
        c.clientName,
        c.clientRif ?? '',
        c.clientPhone ?? '',
        c.sellerName,
        c.issueDate == null ? '' : _date(c.issueDate!),
        _date(c.fecha),
        c.saleNumber == null ? '' : '#${c.saleNumber}',
        c.totalFactura.toStringAsFixed(2),
        c.monto.toStringAsFixed(2),
        c.saldo.toStringAsFixed(2),
        c.methodLabelText,
      ],
  ];
  final text = const ListToCsvConverter().convert(data);
  return csvBytes(text);
}
