import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import '../services/import_export_service.dart';
import 'pdf_doc.dart';

final _usd = NumberFormat('#,##0.00', 'es');
final _dt = DateFormat('dd/MM/yyyy h:mm a', 'es');

String _m(num? v, [String currency = 'USD']) => currency == 'USD' ? '\$${_usd.format((v ?? 0).toDouble())}' : '${_usd.format((v ?? 0).toDouble())} $currency';
String _fdt(Object? v) {
  final d = v == null ? null : DateTime.tryParse('$v')?.toLocal();
  return d == null ? '' : _dt.format(d);
}

String _statusLabel(String s) => switch (s) {
      'procesada' => 'Procesada (acreditada)',
      'revocada' => 'Revocada',
      'vencida' => 'Vencida sin enviar',
      'enviada' => 'Enviada, por procesar',
      _ => 'Activa (esperando)',
    };

/// Resumen imprimible de una verificación de Zelle (enlace con PIN): el desglose Pendiente/Confirmado/Rechazado/Total
/// y el detalle de cada pago, para entregar o archivar como control.
Future<Uint8List> buildZellePdf(Map<String, dynamic> s, {String companyName = '', String companyRif = ''}) async {
  const red = PdfColor.fromInt(0xFFC2410C);
  const green = PdfColor.fromInt(0xFF16A34A);
  const redBad = PdfColor.fromInt(0xFFC62828);
  final id = (s['id'] as num).toInt();
  final status = s['status'] as String? ?? 'activa';
  final items = [for (final it in (s['items'] as List? ?? const [])) Map<String, dynamic>.from(it as Map)];
  final verifSums = <String, double>{};
  final noEncSums = <String, double>{};
  final pendSums = <String, double>{};
  var verificados = 0, noEncontrados = 0, pendientes = 0;
  for (final it in items) {
    final cur = it['currency'] as String? ?? 'USD';
    final amt = ((it['amount'] as num?) ?? 0).toDouble();
    if (it['decision'] == 'verificado') {
      verificados++;
      verifSums[cur] = (verifSums[cur] ?? 0) + amt;
    } else if (it['decision'] == 'no_encontrado') {
      noEncontrados++;
      noEncSums[cur] = (noEncSums[cur] ?? 0) + amt;
    } else {
      pendientes++;
      pendSums[cur] = (pendSums[cur] ?? 0) + amt;
    }
  }
  final totalSums = <String, double>{};
  for (final m in [verifSums, noEncSums, pendSums]) {
    for (final e in m.entries) totalSums[e.key] = (totalSums[e.key] ?? 0) + e.value;
  }
  String sumsLine(Map<String, double> sums) => sums.isEmpty ? _m(0) : sums.entries.map((e) => _m(e.value, e.key)).join(' + ');
  final pdf = newPdfDoc(title: 'Verificación de Zelle #$id');

  pw.Widget bline(String label, int count, String amount, {PdfColor? color, bool bold = false, bool top = false}) => pw.Container(
        padding: const pw.EdgeInsets.symmetric(vertical: 3),
        decoration: top ? const pw.BoxDecoration(border: pw.Border(top: pw.BorderSide(width: 0.8))) : null,
        child: pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, children: [
          pw.Text(label, style: pw.TextStyle(fontSize: bold ? 11.5 : 10.5, fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal, color: color)),
          pw.Row(children: [
            pw.Text('$count ${count == 1 ? 'pago' : 'pagos'}', style: pw.TextStyle(fontSize: 10, color: color ?? PdfColors.grey700)),
            pw.SizedBox(width: 16),
            pw.Text(amount, style: pw.TextStyle(fontSize: bold ? 11.5 : 10.5, fontWeight: pw.FontWeight.bold, color: color)),
          ]),
        ]),
      );

  pdf.addPage(pw.MultiPage(
    pageFormat: PdfPageFormat.letter,
    margin: const pw.EdgeInsets.all(32),
    footer: (ctx) => pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, children: [
      pw.Text('Verificación de Zelle #$id', style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey600)),
      pw.Text('Página ${ctx.pageNumber} de ${ctx.pagesCount}', style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey600)),
    ]),
    build: (_) => [
      pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
        pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
          pw.Text(companyName.isEmpty ? 'DISERVENCA' : companyName.toUpperCase(), style: pw.TextStyle(fontSize: 15, fontWeight: pw.FontWeight.bold, color: red)),
          if (companyRif.isNotEmpty) pw.Text('RIF: $companyRif', style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey600)),
        ]),
        pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.end, children: [
          pw.Text('VERIFICACIÓN DE PAGOS ZELLE', style: pw.TextStyle(fontSize: 12, fontWeight: pw.FontWeight.bold)),
          pw.Text('Enlace #$id · ${_statusLabel(status)}', style: const pw.TextStyle(fontSize: 10)),
          pw.Text('Emitido: ${DateFormat('dd/MM/yyyy h:mm a', 'es').format(DateTime.now())}', style: const pw.TextStyle(fontSize: 8.5, color: PdfColors.grey600)),
        ]),
      ]),
      pw.Divider(color: red, thickness: 1.2),
      pw.Text('Creado ${_fdt(s['created_at'])}${s['created_by_name'] != null ? ' por ${s['created_by_name']}' : ''}', style: const pw.TextStyle(fontSize: 9.5)),
      if (s['submitted_at'] != null) pw.Text('Enviado ${_fdt(s['submitted_at'])}', style: const pw.TextStyle(fontSize: 9.5)),
      if (s['processed_at'] != null)
        pw.Text('Procesado ${_fdt(s['processed_at'])}${s['processed_by_name'] != null ? ' por ${s['processed_by_name']}' : ''}', style: const pw.TextStyle(fontSize: 9.5)),
      pw.SizedBox(height: 10),
      bline('Pendiente', pendientes, sumsLine(pendSums), color: PdfColors.grey700, top: true),
      bline('Confirmado', verificados, sumsLine(verifSums), color: green, top: true),
      bline('Rechazado', noEncontrados, sumsLine(noEncSums), color: redBad, top: true),
      bline('Total', items.length, sumsLine(totalSums), bold: true, top: true),
      pw.SizedBox(height: 14),
      pw.Text('Detalle de los ${items.length} pagos', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 11.5, color: red)),
      pw.SizedBox(height: 4),
      pw.TableHelper.fromTextArray(
        headers: const ['Cuenta', 'Fecha', 'Remitente', 'Referencia', 'Monto', 'Estado'],
        data: [
          for (final it in items)
            [
              '${it['account'] ?? 'Zelle'}',
              '${it['date'] ?? ''}',
              '${it['sender'] ?? ''}',
              '${it['reference'] ?? ''}',
              _m((it['amount'] as num?) ?? 0, it['currency'] as String? ?? 'USD'),
              it['decision'] == 'verificado' ? 'Verificado' : (it['decision'] == 'no_encontrado' ? 'No encontrado' : 'Sin marcar'),
            ],
        ],
        headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 8.5, color: PdfColors.white),
        headerDecoration: const pw.BoxDecoration(color: red),
        cellStyle: const pw.TextStyle(fontSize: 8.5),
        oddRowDecoration: const pw.BoxDecoration(color: PdfColor.fromInt(0xFFFFF7ED)),
        cellPadding: const pw.EdgeInsets.symmetric(horizontal: 3, vertical: 3),
        columnWidths: {0: const pw.FlexColumnWidth(1.6), 1: const pw.FixedColumnWidth(55), 2: const pw.FlexColumnWidth(1.8), 3: const pw.FlexColumnWidth(1.6), 4: const pw.FixedColumnWidth(60), 5: const pw.FixedColumnWidth(60)},
        cellAlignments: {4: pw.Alignment.centerRight},
      ),
    ],
  ));
  return pdf.save();
}

String buildZelleCsv(Map<String, dynamic> s) {
  final id = (s['id'] as num).toInt();
  final items = [for (final it in (s['items'] as List? ?? const [])) Map<String, dynamic>.from(it as Map)];
  final b = StringBuffer('Verificación de Zelle;Enlace #$id;${_statusLabel(s['status'] as String? ?? 'activa')}\n');
  b.writeln('Cuenta;Fecha;Remitente;Referencia;Monto;Moneda;Estado');
  for (final it in items) {
    final decision = it['decision'] == 'verificado' ? 'Verificado' : (it['decision'] == 'no_encontrado' ? 'No encontrado' : 'Sin marcar');
    b.writeln('${it['account'] ?? ''};${it['date'] ?? ''};${'${it['sender'] ?? ''}'.replaceAll(';', ',')};${it['reference'] ?? ''};${it['amount'] ?? 0};${it['currency'] ?? 'USD'};$decision');
  }
  return b.toString();
}

Future<void> showZellePrintSheet(BuildContext context, Map<String, dynamic> session, {String companyName = '', String companyRif = ''}) {
  final id = (session['id'] as num).toInt();
  final name = 'Verificacion-Zelle-$id';
  return ImportExportService.showSheet(
    context,
    title: 'Enlace #$id',
    filename: name,
    pdf: () => buildZellePdf(session, companyName: companyName, companyRif: companyRif),
    csv: () => buildZelleCsv(session),
  );
}
