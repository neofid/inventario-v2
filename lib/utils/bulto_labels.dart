import 'package:inventario/utils/pdf_doc.dart';
import 'dart:typed_data';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import '../models/pedido_bulto.dart';

/// Tamaños de etiqueta para imprimir. El primero es el rollo térmico que usa
/// Diservenca (80 × 40 mm, autoadhesivo).
class LabelSize {
  final String name;
  final double wMm;
  final double hMm;

  /// Hoja con varias etiquetas (en vez de una etiqueta por página).
  final int cols;
  final int rows;
  const LabelSize(this.name, this.wMm, this.hMm, {this.cols = 0, this.rows = 0});

  bool get isSheet => cols > 0;
}

const kLabelSizes = <LabelSize>[
  LabelSize('80 × 40 mm — rollo térmico (predeterminado)', 80, 40),
  LabelSize('60 × 40 mm — rollo térmico', 60, 40),
  LabelSize('100 × 50 mm — rollo térmico', 100, 50),
  LabelSize('100 × 70 mm — rollo térmico', 100, 70),
  LabelSize('100 × 150 mm (4 × 6 pulg) — envíos', 100, 150),
  LabelSize('Hoja carta — 8 etiquetas (2 × 4)', 215.9, 279.4, cols: 2, rows: 4),
  LabelSize('Hoja carta — 4 etiquetas (2 × 2)', 215.9, 279.4, cols: 2, rows: 2),
];

/// Genera el PDF con una etiqueta por bulto: "BULTO 3/10", pedido, cliente y
/// el contenido (referencia, nombre y cantidad de cada producto).
Future<Uint8List> buildBultoLabelsPdf({
  required int pedidoId,
  required String? clientName,
  required List<PedidoBulto> bultos,
  required int totalBultos,
  required LabelSize size,
}) async {
  final doc = newPdfDoc(title: 'Etiquetas pedido #${pedidoId.toString().padLeft(4, '0')}');
  const mm = PdfPageFormat.mm;

  pw.Widget label(PedidoBulto b, double wMm, double hMm) {
    final small = hMm < 60;
    final big = hMm >= 100;
    final titleSize = big ? 26.0 : (small ? 14.0 : 18.0);
    final bodySize = big ? 11.0 : (small ? 7.4 : 8.5);
    final clientSize = big ? 14.0 : (small ? 8.5 : 10.5);
    final headerH = (small ? 11.5 : (big ? 27.0 : 15.0));
    final padMm = small ? 2.2 : 4.0;
    final lineH = bodySize * 1.12 / mm; // alto de una línea en mm
    final room = hMm - padMm * 2 - headerH - (small ? 1.0 : 3.0);
    final maxLines = (room / lineH).floor().clamp(1, 40);
    final lines = b.lines;
    final shown = lines.length > maxLines ? lines.take(maxLines - 1).toList() : lines;
    final hidden = lines.length - shown.length;

    String qtyText(BultoLine l) => l.qtyText;

    return pw.Container(
      width: wMm * mm,
      height: hMm * mm,
      padding: pw.EdgeInsets.all(padMm * mm),
      decoration: pw.BoxDecoration(border: pw.Border.all(width: 0.6, color: PdfColors.grey600)),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Row(
            crossAxisAlignment: pw.CrossAxisAlignment.end,
            children: [
              pw.Text(b.kind == 'suelto' ? 'SIN EMPAQUETAR' : 'BULTO ${b.number}/$totalBultos', style: pw.TextStyle(fontSize: titleSize, fontWeight: pw.FontWeight.bold)),
              pw.Spacer(),
              pw.Text('Pedido #${pedidoId.toString().padLeft(4, '0')}', style: pw.TextStyle(fontSize: bodySize + 1, fontWeight: pw.FontWeight.bold)),
            ],
          ),
          pw.SizedBox(height: small ? 1 : 3),
          pw.Text(
            clientName == null || clientName.isEmpty ? 'Sin cliente' : clientName,
            maxLines: small ? 1 : 2,
            style: pw.TextStyle(fontSize: clientSize, fontWeight: pw.FontWeight.bold),
          ),
          pw.Container(margin: pw.EdgeInsets.symmetric(vertical: small ? 1.2 : 3), height: 0.6, color: PdfColors.grey600),
          for (final l in shown)
            pw.Row(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Expanded(
                  child: pw.Text('${l.sku}  ${l.name}', maxLines: 1, style: pw.TextStyle(fontSize: bodySize)),
                ),
                pw.SizedBox(width: 3),
                pw.Text(qtyText(l), style: pw.TextStyle(fontSize: bodySize, fontWeight: pw.FontWeight.bold)),
              ],
            ),
          if (hidden > 0) pw.Text('+ $hidden más...', style: pw.TextStyle(fontSize: bodySize, fontStyle: pw.FontStyle.italic)),
        ],
      ),
    );
  }

  if (size.isSheet) {
    const margin = 10.0;
    final cellW = (size.wMm - margin * 2) / size.cols;
    final cellH = (size.hMm - margin * 2) / size.rows;
    final perPage = size.cols * size.rows;
    for (var i = 0; i < bultos.length; i += perPage) {
      final chunk = bultos.sublist(i, i + perPage > bultos.length ? bultos.length : i + perPage);
      doc.addPage(pw.Page(
        pageFormat: PdfPageFormat(size.wMm * mm, size.hMm * mm, marginAll: margin * mm),
        build: (_) => pw.Wrap(children: [for (final b in chunk) label(b, cellW, cellH)]),
      ));
    }
  } else {
    for (final b in bultos) {
      doc.addPage(pw.Page(
        pageFormat: PdfPageFormat(size.wMm * mm, size.hMm * mm, marginAll: 0),
        build: (_) => label(b, size.wMm, size.hMm),
      ));
    }
  }
  return doc.save();
}

/// Abre el diálogo de impresión del navegador / dispositivo con las etiquetas.
Future<void> printBultoLabels({
  required int pedidoId,
  required String? clientName,
  required List<PedidoBulto> bultos,
  required int totalBultos,
  required LabelSize size,
}) async {
  final bytes = await buildBultoLabelsPdf(
    pedidoId: pedidoId,
    clientName: clientName,
    bultos: bultos,
    totalBultos: totalBultos,
    size: size,
  );
  await Printing.layoutPdf(
    name: 'Etiquetas pedido ${pedidoId.toString().padLeft(4, '0')}',
    format: PdfPageFormat(size.wMm * PdfPageFormat.mm, size.hMm * PdfPageFormat.mm, marginAll: 0),
    onLayout: (_) async => bytes,
  );
}
