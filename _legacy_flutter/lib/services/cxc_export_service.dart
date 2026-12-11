import 'package:inventario/utils/pdf_doc.dart';
import '../utils/file_download.dart';
import '../utils/csv_bytes.dart';
import 'dart:typed_data';
import 'dart:convert';
import 'dart:io';
import 'package:csv/csv.dart';
import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:flutter/widgets.dart' show BuildContext;
import '../utils/whatsapp_pdf.dart';

/// Agrupación disponible para el reporte de Cuentas por Cobrar/Pagar.
enum CxcGroupBy { cliente, vendedor, ninguno }

/// Un pago (cobranza) que se aplicó a una factura: método, día, lo aplicado a esta factura y, si cubrió varias, el total y el reparto.
class CxcPayLine {
  const CxcPayLine({required this.pagoId, required this.method, required this.date, required this.thisUsd, required this.totalUsd, this.invoices = const [], this.client = ''});
  final String client;
  final int pagoId;
  final String method;
  final DateTime date;
  final double thisUsd; // lo aplicado a esta factura
  final double totalUsd; // total del pago (todas las facturas)
  final List<({String sale, double usd, double? balance, int? cuentaId})> invoices; // reparto entre facturas, con lo que aún se debe de cada una (balance)

  bool get several => invoices.length > 1;

  /// "Efectivo · 19/10/2026 · Total $420,00: #12172 $252,47 + #12251 $167,53"
  String get summary {
    final f = DateFormat('dd/MM/yyyy');
    final c = NumberFormat('#,##0.00', 'es');
    final inv = invoices.map((i) => '${i.sale} \$${c.format(i.usd)}${i.balance == null ? '' : (i.balance! <= 0.005 ? ' (pagada)' : ' (debe \$${c.format(i.balance!)})')}').join(' + ');
    return '$method · ${f.format(date)} · ${several ? 'Total \$${c.format(totalUsd)}: $inv' : (inv.isEmpty ? '\$${c.format(thisUsd)}' : inv)}';
  }
}

/// Una fila ya "aplanada" y lista para exportar (sin depender de los
/// modelos de la app, para poder reutilizar este servicio tanto en
/// Cuentas por Cobrar como en Cuentas por Pagar).
class CxcExportRow {
  const CxcExportRow({
    required this.groupName,
    required this.contactRif,
    required this.saleNumber,
    required this.total,
    required this.paid,
    required this.balance,
    required this.issueDate,
    required this.dueDate,
    required this.status,
    required this.seller,
    this.pays = const [],
  });

  final String groupName; // Cliente o Proveedor
  final String? contactRif;
  final String saleNumber;
  final double total;
  final double paid;
  final double balance;
  final DateTime issueDate;
  final DateTime dueDate;
  final String status;
  final String seller; // Vendedor (vacío si no aplica, ej. Cuentas x Pagar)
  final List<CxcPayLine> pays; // pagos recibidos de esta factura (método y reparto entre facturas)

  /// Métodos de pago de esta factura, sin repetir ("Efectivo", "Zelle, Efectivo").
  String get methods => {for (final p in pays) p.method}.join(', ');
}

class CxcExportService {
  static final _dateFmt = DateFormat('dd/MM/yyyy');
  static final _currFmt = NumberFormat('#,##0.00', 'es');

  /// Agrupa las filas según el criterio elegido, ya ordenadas por nombre
  /// de grupo, cada grupo ordenado por fecha de vencimiento.
  static Map<String, List<CxcExportRow>> _group(
      List<CxcExportRow> rows, CxcGroupBy groupBy) {
    if (groupBy == CxcGroupBy.ninguno) {
      final sorted = [...rows]..sort((a, b) => a.dueDate.compareTo(b.dueDate));
      return {'': sorted};
    }
    final map = <String, List<CxcExportRow>>{};
    for (final r in rows) {
      final key = groupBy == CxcGroupBy.cliente
          ? r.groupName
          : (r.seller.isNotEmpty ? r.seller : 'Sin vendedor asignado');
      map.putIfAbsent(key, () => []).add(r);
    }
    final keys = map.keys.toList()..sort();
    final result = <String, List<CxcExportRow>>{};
    for (final k in keys) {
      result[k] = map[k]!..sort((a, b) => a.dueDate.compareTo(b.dueDate));
    }
    return result;
  }

  static String _groupLabel(CxcGroupBy g, String clienteLabel) {
    switch (g) {
      case CxcGroupBy.cliente:
        return clienteLabel;
      case CxcGroupBy.vendedor:
        return 'Vendedor';
      case CxcGroupBy.ninguno:
        return 'Sin agrupar';
    }
  }

  // ==================== PDF ====================

  /// PDF del listado (se usa para enviarlo por correo).
  static Future<Uint8List> pdfBytes({
    required String title,
    required List<CxcExportRow> rows,
    required CxcGroupBy groupBy,
    String clienteLabel = 'Cliente',
    bool paidOnly = false,
    String sellerLabel = 'Vendedor',
  }) =>
      _buildPdfBytes(title: title, rows: rows, groupBy: groupBy, clienteLabel: clienteLabel, paidOnly: paidOnly, sellerLabel: sellerLabel);

  static Future<Uint8List> _buildPdfBytes({
    required String title,
    required List<CxcExportRow> rows,
    required CxcGroupBy groupBy,
    required String clienteLabel,
    bool paidOnly = false,
    String sellerLabel = 'Vendedor',
  }) async {
    final pdf = newPdfDoc();
    final grouped = _group(rows, groupBy);
    final now = DateFormat('dd/MM/yyyy hh:mm a', 'es').format(DateTime.now());
    final grandTotal = rows.fold<double>(0, (s, r) => s + r.total);
    final grandBalance = rows.fold<double>(0, (s, r) => s + r.balance);
    final grandPaid = rows.fold<double>(0, (s, r) => s + r.paid);
    // solo cuando se pide un reporte de cobros (por método de pago) los totales son únicamente de lo cobrado
    final onlyPaid = paidOnly;
    // si todas las cuentas son de un mismo vendedor, su nombre va arriba y se quita la columna
    final sellerSet = {for (final r in rows) r.seller};
    final singleSeller = sellerSet.length == 1 && sellerSet.first.isNotEmpty ? sellerSet.first : null;
    final hideSeller = sellerLabel == 'Vendedor' && (singleSeller != null || groupBy == CxcGroupBy.vendedor);

    // con el reporte agrupado por vendedor (o sin agrupar) el cliente no está en el encabezado: va como columna
    final showClient = groupBy != CxcGroupBy.cliente;
    const pw.Alignment left = pw.Alignment.centerLeft, right = pw.Alignment.centerRight;
    final cols = <(String, pw.TableColumnWidth, pw.Alignment)>[
      ('Pedido', const pw.FixedColumnWidth(40), left),
      ('Emisión', const pw.FixedColumnWidth(52), left),
      ('Vence', const pw.FixedColumnWidth(52), left),
      ('Estado', const pw.FixedColumnWidth(46), left),
      if (showClient) (clienteLabel, const pw.FlexColumnWidth(1), left),
      ('Pago', pw.FixedColumnWidth(showClient ? 44 : 50), left),
      if (!hideSeller) (sellerLabel, pw.FlexColumnWidth(showClient ? 0.7 : 1), left),
      ('Cobrado', const pw.FixedColumnWidth(54), right),
      ('Total', const pw.FixedColumnWidth(54), right),
      ('Saldo', const pw.FixedColumnWidth(54), right),
    ];

    pw.Widget groupTable(List<CxcExportRow> group) {
      final subtotal = group.fold<double>(0, (s, r) => s + r.total);
      final subtotalPaid = group.fold<double>(0, (s, r) => s + r.paid);
      final subtotalBalance = group.fold<double>(0, (s, r) => s + r.balance);
      final table = pw.TableHelper.fromTextArray(
        headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 8.5),
        cellStyle: const pw.TextStyle(fontSize: 8.5),
        headerDecoration: const pw.BoxDecoration(color: PdfColors.grey200),
        cellHeight: 16,
        cellPadding: const pw.EdgeInsets.symmetric(horizontal: 3, vertical: 3),
        // carta vertical: columnas angostas para que todo quepa sin cortarse; el cliente toma el espacio que sobra
        columnWidths: {
          for (var i = 0; i < cols.length; i++) i: cols[i].$2,
        },
        cellAlignments: {
          for (var i = 0; i < cols.length; i++) i: cols[i].$3,
        },
        headers: [for (final c in cols) c.$1],
        data: [
          ...group.map((r) => [
                r.saleNumber,
                _dateFmt.format(r.issueDate),
                r.dueDate.year >= 2100 ? "—" : _dateFmt.format(r.dueDate),
                r.status,
                if (showClient) r.groupName,
                r.methods.replaceAll('Transferencia', 'Transf.'),
                if (!hideSeller) r.seller,
                '\$${_currFmt.format(r.paid)}',
                '\$${_currFmt.format(r.total)}',
                '\$${_currFmt.format(r.balance)}',
              ]),
          [
            'Total (${group.length})',
            '',
            '',
            '',
            if (showClient) '',
            '',
            if (!hideSeller) '',
            '\$${_currFmt.format(subtotalPaid)}',
            onlyPaid ? '' : '\$${_currFmt.format(subtotal)}',
            onlyPaid ? '' : '\$${_currFmt.format(subtotalBalance)}',
          ],
        ],
      );
      return table;
    }

    // Un grupo que cabe en una hoja va como bloque único (nombre, RIF y tabla juntos: si no cabe en lo que queda, pasa completo a la hoja siguiente).
    // Uno más largo se parte entre hojas: la tabla debe ir suelta (dentro de una columna no se puede partir).
    List<pw.Widget> groupWidgets(MapEntry<String, List<CxcExportRow>> entry) {
      final head = <pw.Widget>[
        if (groupBy != CxcGroupBy.ninguno) ...[
          pw.SizedBox(height: 8),
          pw.Text(entry.key, style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold)),
          if (groupBy == CxcGroupBy.cliente && entry.value.first.contactRif != null && entry.value.first.contactRif!.isNotEmpty)
            pw.Text(entry.value.first.contactRif!, style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey700)),
          pw.SizedBox(height: 4),
        ],
      ];
      final table = groupTable(entry.value);
      if (entry.value.length <= 26) {
        return [pw.Container(child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [...head, table]))];
      }
      return [...head, table];
    }

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.letter,
        margin: const pw.EdgeInsets.all(28),
        maxPages: 400, // el tope de 20 hojas cortaba los reportes largos
        header: (context) => context.pageNumber == 1
            ? pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Row(
                    mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                    children: [
                      pw.Text(title, style: pw.TextStyle(fontSize: 16, fontWeight: pw.FontWeight.bold)),
                      pw.Text(now, style: const pw.TextStyle(fontSize: 9)),
                    ],
                  ),
                  if (singleSeller != null) pw.Text('Vendedor: $singleSeller', style: pw.TextStyle(fontSize: 13, fontWeight: pw.FontWeight.bold)),
                  pw.Text(singleSeller != null && groupBy == CxcGroupBy.vendedor ? 'Listado por cliente' : 'Agrupado por: ${_groupLabel(groupBy, clienteLabel)}',
                      style: const pw.TextStyle(fontSize: 10, color: PdfColors.grey700)),
                  pw.SizedBox(height: 6),
                  pw.Divider(),
                ],
              )
            : pw.SizedBox(),
        build: (context) => [
          for (final entry in grouped.entries) ...groupWidgets(entry),
          pw.SizedBox(height: 14),
          pw.Divider(thickness: 1.2),
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text(onlyPaid ? 'TOTAL COBRADO (${rows.length} pedidos)' : 'TOTAL GENERAL (${rows.length} pedidos)',
                  style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold)),
              pw.Text(onlyPaid ? '\$${_currFmt.format(grandPaid)}' : 'Total \$${_currFmt.format(grandTotal)}   ·   Cobrado \$${_currFmt.format(grandPaid)}   ·   Saldo \$${_currFmt.format(grandBalance)}',
                  style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold)),
            ],
          ),
          // devoluciones y pagos del otro sistema bajan el saldo pero no son dinero cobrado aquí
          if (!onlyPaid && (grandTotal - grandPaid - grandBalance) > 0.004)
            pw.Padding(
              padding: const pw.EdgeInsets.only(top: 4),
              child: pw.Text(
                  'Total - Cobrado - Saldo = \$${_currFmt.format(grandTotal - grandPaid - grandBalance)}: devoluciones (notas de crédito) y pagos ya registrados en el otro sistema; bajan el saldo pero no cuentan como cobrado.',
                  style: const pw.TextStyle(fontSize: 8.5)),
            ),
        ],
      ),
    );

    return pdf.save();
  }

  static Future<void> printPdf({
    required String title,
    required List<CxcExportRow> rows,
    required CxcGroupBy groupBy,
    String clienteLabel = 'Cliente',
    bool paidOnly = false,
    String sellerLabel = 'Vendedor',
  }) async {
    final bytes = await _buildPdfBytes(title: title, rows: rows, groupBy: groupBy, clienteLabel: clienteLabel, paidOnly: paidOnly, sellerLabel: sellerLabel);
    await Printing.layoutPdf(onLayout: (_) async => bytes, name: title);
  }

  static Future<void> sharePdf({
    required String title,
    required List<CxcExportRow> rows,
    required CxcGroupBy groupBy,
    required String filename,
    String clienteLabel = 'Cliente',
    bool paidOnly = false,
    String sellerLabel = 'Vendedor',
  }) async {
    final bytes = await _buildPdfBytes(title: title, rows: rows, groupBy: groupBy, clienteLabel: clienteLabel, paidOnly: paidOnly, sellerLabel: sellerLabel);
    await Printing.sharePdf(bytes: bytes, filename: filename);
  }

  // ==================== CSV (Excel) ====================

  static Future<void> exportCsv({
    required List<CxcExportRow> rows,
    required CxcGroupBy groupBy,
    required String filename,
    String clienteLabel = 'Cliente',
  }) async {
    final grouped = _group(rows, groupBy);
    final headers = [
      if (groupBy != CxcGroupBy.ninguno) _groupLabel(groupBy, clienteLabel),
      clienteLabel,
      'RIF',
      'Pedido',
      'Vendedor',
      'Emisión',
      'Vencimiento',
      'Estado',
      'Pago',
      'Total',
      'Abonado',
      'Saldo',
    ];
    final csvRows = <List<dynamic>>[headers];
    for (final entry in grouped.entries) {
      for (final r in entry.value) {
        csvRows.add([
          if (groupBy != CxcGroupBy.ninguno) entry.key,
          r.groupName,
          r.contactRif ?? '',
          r.saleNumber,
          r.seller,
          _dateFmt.format(r.issueDate),
          r.dueDate.year >= 2100 ? '—' : _dateFmt.format(r.dueDate),
          r.status,
          r.pays.map((p) => p.summary).join(' | '),
          r.total.toStringAsFixed(2),
          r.paid.toStringAsFixed(2),
          r.balance.toStringAsFixed(2),
        ]);
      }
    }
    final grandTotal = rows.fold<double>(0, (s, r) => s + r.total);
    final grandPaid = rows.fold<double>(0, (s, r) => s + r.paid);
    final grandBalance = rows.fold<double>(0, (s, r) => s + r.balance);
    final totalRow = List<dynamic>.filled(headers.length, '');
    totalRow[0] = 'TOTAL GENERAL (${rows.length})';
    totalRow[headers.length - 3] = grandTotal.toStringAsFixed(2);
    totalRow[headers.length - 2] = grandPaid.toStringAsFixed(2);
    totalRow[headers.length - 1] = grandBalance.toStringAsFixed(2);
    csvRows.add([]);
    csvRows.add(totalRow);

    final csvData = const ListToCsvConverter().convert(csvRows);
    await _shareFile(csvData, filename, 'text/csv');
  }

  // ==================== TXT ====================

  static Future<void> exportTxt({
    required String title,
    required List<CxcExportRow> rows,
    required CxcGroupBy groupBy,
    required String filename,
    String clienteLabel = 'Cliente',
  }) async {
    final text = _buildPlainText(title: title, rows: rows, groupBy: groupBy, clienteLabel: clienteLabel);
    await _shareFile(text, filename, 'text/plain');
  }

  static String _buildPlainText({
    required String title,
    required List<CxcExportRow> rows,
    required CxcGroupBy groupBy,
    required String clienteLabel,
  }) {
    final grouped = _group(rows, groupBy);
    final sb = StringBuffer();
    sb.writeln(title.toUpperCase());
    sb.writeln('Agrupado por: ${_groupLabel(groupBy, clienteLabel)}');
    sb.writeln(DateFormat('dd/MM/yyyy hh:mm a', 'es').format(DateTime.now()));
    sb.writeln('=' * 40);
    for (final entry in grouped.entries) {
      if (groupBy != CxcGroupBy.ninguno) {
        sb.writeln();
        sb.writeln(entry.key);
        sb.writeln('-' * 40);
      }
      double subtotal = 0;
      double subtotalBalance = 0;
      for (final r in entry.value) {
        sb.writeln(
            '${r.saleNumber}  ${_dateFmt.format(r.issueDate)} → ${r.dueDate.year >= 2100 ? '—' : _dateFmt.format(r.dueDate)}  ${r.status}');
        sb.writeln(
            '   Total: \$${_currFmt.format(r.total)}   Abonado: \$${_currFmt.format(r.paid)}   Saldo: \$${_currFmt.format(r.balance)}');
        for (final p in r.pays) {
          sb.writeln('   Pago: ${p.summary}');
        }
        subtotal += r.total;
        subtotalBalance += r.balance;
      }
      if (groupBy != CxcGroupBy.ninguno) {
        sb.writeln(
            'Subtotal (${entry.value.length}): \$${_currFmt.format(subtotal)}   Saldo: \$${_currFmt.format(subtotalBalance)}');
      }
    }
    sb.writeln();
    sb.writeln('=' * 40);
    final grandTotal = rows.fold<double>(0, (s, r) => s + r.total);
    final grandBalance = rows.fold<double>(0, (s, r) => s + r.balance);
    sb.writeln('TOTAL GENERAL (${rows.length} pedidos): \$${_currFmt.format(grandTotal)}');
    sb.writeln('SALDO TOTAL: \$${_currFmt.format(grandBalance)}');
    return sb.toString();
  }

  // ==================== WhatsApp ====================

  static Future<void> shareWhatsApp({
    required BuildContext context,
    required String title,
    required List<CxcExportRow> rows,
    required CxcGroupBy groupBy,
    String clienteLabel = 'Cliente',
  }) async {
    final bytes = await _buildPdfBytes(title: title, rows: rows, groupBy: groupBy, clienteLabel: clienteLabel);
    await shareWhatsAppPdf(context, bytes: bytes, filename: '${title.replaceAll(' ', '_')}.pdf', message: title);
  }

  static Future<void> _shareFile(
      String content, String filename, String mimeType) async {
    // Descarga real del archivo (antes, en la web, se compartía como texto).
    final bytes = mimeType == 'text/csv' ? csvBytes(content) : Uint8List.fromList(utf8.encode(content));
    await saveBytes(bytes, filename, mimeType);
  }
}
