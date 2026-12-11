import 'package:inventario/utils/pdf_doc.dart';
import 'dart:typed_data';
import 'package:csv/csv.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'import_export_service.dart';

/// Imprimir o exportar cualquier reporte contable que sea una tabla (diario, mayor, balances…).
class AccountingExport {
  AccountingExport._();

  static Future<Uint8List> pdf({
    required String title,
    required String subtitle,
    required List<String> headers,
    required List<List<String>> rows,
    int firstRightCol = 99,
    bool landscape = false,
  }) async {
    final doc = newPdfDoc();
    doc.addPage(
      pw.MultiPage(
        pageFormat: landscape ? PdfPageFormat.letter.landscape : PdfPageFormat.letter,
        margin: const pw.EdgeInsets.all(24),
        header: (_) => pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
          pw.Text(title.toUpperCase(), style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 15)),
          pw.Text('$subtitle  ·  Emitido ${DateFormat('dd/MM/yyyy').format(DateTime.now())}  ·  Cifras en USD', style: const pw.TextStyle(fontSize: 9)),
          pw.SizedBox(height: 8),
        ]),
        footer: (ctx) => pw.Align(alignment: pw.Alignment.centerRight, child: pw.Text('Página ${ctx.pageNumber} de ${ctx.pagesCount}', style: const pw.TextStyle(fontSize: 8))),
        build: (_) => [
          pw.TableHelper.fromTextArray(
            headers: headers,
            data: rows,
            headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 8.5),
            cellStyle: const pw.TextStyle(fontSize: 8.5),
            headerDecoration: const pw.BoxDecoration(color: PdfColors.grey300),
            cellAlignments: {for (var i = firstRightCol; i < headers.length; i++) i: pw.Alignment.centerRight},
          ),
        ],
      ),
    );
    return doc.save();
  }

  static String csv(List<String> headers, List<List<String>> rows) => const ListToCsvConverter().convert([headers, ...rows]);

  static Future<void> show(
    BuildContext context, {
    required String title,
    required String subtitle,
    required String filename,
    required List<String> headers,
    required List<List<String>> rows,
    int firstRightCol = 99,
    bool landscape = false,
  }) =>
      ImportExportService.showSheet(
        context,
        title: title,
        filename: filename,
        pdf: () => pdf(title: title, subtitle: subtitle, headers: headers, rows: rows, firstRightCol: firstRightCol, landscape: landscape),
        csv: () => csv(headers, rows),
      );
}
