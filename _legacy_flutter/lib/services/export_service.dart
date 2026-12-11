import 'package:inventario/utils/pdf_doc.dart';
import 'dart:io';
import 'package:csv/csv.dart';
import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:share_plus/share_plus.dart';
import '../models/product.dart';
import '../models/stock_movement_detail.dart';

class ExportService {
  /// Exporta la lista de productos a CSV y lo comparte.
  static Future<void> exportProductsCsv(List<Product> products) async {
    final headers = [
      'ID',
      'Nombre',
      'SKU',
      'Categoría',
      'Precio Venta',
      'Costo Promedio',
      'Cantidad',
      'Existencia Mínima',
    ];

    final rows = products.map((p) => [
          p.id,
          p.name,
          p.sku,
          p.category,
          p.price.toStringAsFixed(2),
          p.averageCost.toStringAsFixed(2),
          p.quantity,
          p.minStock,
        ]);

    final csvData = const ListToCsvConverter()
        .convert([headers, ...rows]);

    await _shareFile(csvData, 'inventario_productos.csv', 'text/csv');
  }

  /// Exporta movimientos de stock a CSV.
  static Future<void> exportMovementsCsv(
      List<StockMovementDetail> movements) async {
    final headers = [
      'ID',
      'Fecha',
      'Producto',
      'Tipo',
      'Cantidad',
      'Precio Unitario',
      'Costo al Vender',
      'Proveedor',
      'Cliente',
      'Notas',
    ];

    final dateFormat = DateFormat('dd/MM/yyyy hh:mm a', 'es');
    final rows = movements.map((m) => [
          m.id,
          dateFormat.format(m.timestamp),
          m.productName,
          m.type,
          m.quantityChange,
          m.unitPrice?.toStringAsFixed(2) ?? '',
          m.costAtSale?.toStringAsFixed(2) ?? '',
          m.supplierName ?? '',
          m.clientName ?? '',
          m.notes ?? '',
        ]);

    final csvData = const ListToCsvConverter()
        .convert([headers, ...rows]);

    await _shareFile(csvData, 'inventario_movimientos.csv', 'text/csv');
  }

  /// Genera un reporte PDF del inventario.
  static Future<void> exportProductsPdf(List<Product> products) async {
    final pdf = newPdfDoc();
    final dateFormat = DateFormat('dd/MM/yyyy hh:mm a', 'es');
    final now = dateFormat.format(DateTime.now());

    final totalCost = products.fold<double>(
        0, (sum, p) => sum + (p.averageCost * p.quantity));
    final totalValue = products.fold<double>(
        0, (sum, p) => sum + (p.price * p.quantity));

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.letter,
        margin: const pw.EdgeInsets.all(32),
        header: (context) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Text('REPORTE DE INVENTARIO',
                    style: pw.TextStyle(
                        fontSize: 18, fontWeight: pw.FontWeight.bold)),
                pw.Text(now, style: const pw.TextStyle(fontSize: 10)),
              ],
            ),
            pw.SizedBox(height: 4),
            pw.Divider(),
            pw.SizedBox(height: 8),
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Text('Total productos: ${products.length}'),
                pw.Text(
                    'Valor (costo): \$${totalCost.toStringAsFixed(2)}'),
                pw.Text(
                    'Valor (venta): \$${totalValue.toStringAsFixed(2)}'),
              ],
            ),
            pw.SizedBox(height: 12),
          ],
        ),
        build: (context) => [
          pw.TableHelper.fromTextArray(
            headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold),
            headerDecoration:
                const pw.BoxDecoration(color: PdfColors.grey200),
            cellHeight: 28,
            cellAlignments: {
              0: pw.Alignment.centerLeft,
              1: pw.Alignment.centerLeft,
              2: pw.Alignment.centerLeft,
              3: pw.Alignment.centerRight,
              4: pw.Alignment.centerRight,
              5: pw.Alignment.center,
            },
            headers: [
              'Producto',
              'SKU',
              'Categoría',
              'Precio',
              'Costo',
              'Existencia'
            ],
            data: products
                .map((p) => [
                      p.name,
                      p.sku,
                      p.category,
                      '\$${p.price.toStringAsFixed(2)}',
                      '\$${p.averageCost.toStringAsFixed(2)}',
                      '${p.quantity}',
                    ])
                .toList(),
          ),
        ],
      ),
    );

    // Usar printing para preview/compartir
    await Printing.sharePdf(
      bytes: await pdf.save(),
      filename: 'inventario_reporte.pdf',
    );
  }

  /// Genera un PDF de movimientos de stock.
  static Future<void> exportMovementsPdf(
      List<StockMovementDetail> movements) async {
    final pdf = newPdfDoc();
    final dateFormat = DateFormat('dd/MM/yyyy hh:mm a', 'es');
    final now = dateFormat.format(DateTime.now());

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.letter,
        margin: const pw.EdgeInsets.all(32),
        header: (context) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Text('HISTORIAL DE MOVIMIENTOS',
                    style: pw.TextStyle(
                        fontSize: 18, fontWeight: pw.FontWeight.bold)),
                pw.Text(now, style: const pw.TextStyle(fontSize: 10)),
              ],
            ),
            pw.SizedBox(height: 4),
            pw.Divider(),
            pw.SizedBox(height: 8),
          ],
        ),
        build: (context) => [
          pw.TableHelper.fromTextArray(
            headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold),
            headerDecoration:
                const pw.BoxDecoration(color: PdfColors.grey200),
            cellHeight: 26,
            cellAlignments: {
              0: pw.Alignment.centerLeft,
              1: pw.Alignment.centerLeft,
              2: pw.Alignment.center,
              3: pw.Alignment.center,
              4: pw.Alignment.centerRight,
            },
            headers: ['Fecha', 'Producto', 'Tipo', 'Cant.', 'Precio/u'],
            data: movements
                .map((m) => [
                      DateFormat('dd/MM/yy').format(m.timestamp),
                      m.productName,
                      m.type,
                      '${m.quantityChange > 0 ? "+" : ""}${m.quantityChange}',
                      m.unitPrice != null
                          ? '\$${m.unitPrice!.toStringAsFixed(2)}'
                          : '-',
                    ])
                .toList(),
          ),
        ],
      ),
    );

    await Printing.sharePdf(
      bytes: await pdf.save(),
      filename: 'inventario_movimientos.pdf',
    );
  }

  static Future<void> _shareFile(
      String content, String filename, String mimeType) async {
    if (kIsWeb) {
      // En web, compartir directamente el texto
      await Share.share(content, subject: filename);
      return;
    }

    final dir = await getApplicationDocumentsDirectory();
    final file = File('${dir.path}/$filename');
    await file.writeAsString(content);

    await Share.shareXFiles(
      [XFile(file.path, mimeType: mimeType)],
      subject: filename,
    );
  }
}
