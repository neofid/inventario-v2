import 'package:inventario/utils/pdf_doc.dart';
import 'dart:typed_data';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import '../models/client.dart';

/// Listado de clientes para imprimir (hoja horizontal): encabezado con el logo y el RIF de la empresa,
/// los filtros aplicados y una tabla con todos los clientes que cumplen el filtro (no solo la página visible).
Future<Uint8List> buildClientsPdf({
  required List<Client> clients,
  required Map<int, String> zoneNames,
  required Map<int, String> sellerNames,
  required String company,
  String rif = '',
  String? logoUrl,
  String filtersSummary = '',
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

  String cell(String? v) => (v == null || v.trim().isEmpty) ? '-' : v.trim();

  final doc = newPdfDoc();
  doc.addPage(
    pw.MultiPage(
      pageFormat: PdfPageFormat.letter.landscape,
      margin: const pw.EdgeInsets.fromLTRB(28, 28, 28, 32),
      header: (ctx) => ctx.pageNumber > 1
          ? pw.Padding(
              padding: const pw.EdgeInsets.only(bottom: 8),
              child: pw.Text('Listado de clientes', style: pw.TextStyle(fontSize: 9, color: grey, fontWeight: pw.FontWeight.bold)),
            )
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
              pw.Text('LISTADO DE CLIENTES', style: pw.TextStyle(color: accent, fontWeight: pw.FontWeight.bold, fontSize: 15)),
              pw.Text('${clients.length} cliente${clients.length == 1 ? '' : 's'}', style: const pw.TextStyle(fontSize: 10, color: grey)),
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
        pw.TableHelper.fromTextArray(
          headers: ['Cliente', 'RIF', 'Zona', 'Vendedor', 'Teléfono', 'Dirección', 'Estado'],
          data: [
            for (final c in clients)
              [
                c.name,
                cell(c.rif),
                cell(c.zoneId == null ? null : zoneNames[c.zoneId]),
                cell(c.sellerId == null ? null : sellerNames[c.sellerId]),
                cell(c.phone),
                cell(c.address),
                c.isPending ? 'Por aprobar' : (c.active ? 'Activo' : 'Inactivo'),
              ],
          ],
          headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 8.5),
          headerDecoration: const pw.BoxDecoration(color: tint),
          cellStyle: const pw.TextStyle(fontSize: 8),
          cellPadding: const pw.EdgeInsets.symmetric(horizontal: 5, vertical: 4),
          rowDecoration: const pw.BoxDecoration(border: pw.Border(bottom: pw.BorderSide(color: PdfColors.grey300, width: 0.4))),
          columnWidths: {
            0: const pw.FlexColumnWidth(3.2),
            1: const pw.FlexColumnWidth(1.6),
            2: const pw.FlexColumnWidth(1.6),
            3: const pw.FlexColumnWidth(1.8),
            4: const pw.FlexColumnWidth(1.7),
            5: const pw.FlexColumnWidth(4),
            6: const pw.FlexColumnWidth(1.2),
          },
          cellAlignments: {for (var i = 0; i < 7; i++) i: pw.Alignment.centerLeft},
        ),
      ],
    ),
  );
  return doc.save();
}
