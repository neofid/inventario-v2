import 'package:inventario/utils/pdf_doc.dart';
import '../utils/file_download.dart';
import 'dart:typed_data';
import 'dart:convert';
import 'dart:io';
import 'package:excel/excel.dart' hide Border;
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

/// Agrupación disponible para el reporte de Inventario.
enum ProductGroupBy { categoria, marca, estado, stock, ninguno }

/// Columnas del reporte de Inventario que se pueden elegir (SKU y Producto siempre van).
enum ExportCol { categoria, marca, existencia, detallados, costoCaja, costoU, mayor1, mayor2, gran, mayor1U, mayor2U, granU }

extension ExportColInfo on ExportCol {
  String get label => switch (this) {
        ExportCol.categoria => 'Categoría',
        ExportCol.marca => 'Marca',
        ExportCol.existencia => 'Existencia',
        ExportCol.detallados => 'Detallados',
        ExportCol.costoCaja => 'Costo caja',
        ExportCol.costoU => 'Costo u.',
        ExportCol.mayor1 => 'Mayor 1',
        ExportCol.mayor2 => 'Mayor 2',
        ExportCol.gran => 'Gran mayor',
        ExportCol.mayor1U => 'Mayor 1 u.',
        ExportCol.mayor2U => 'Mayor 2 u.',
        ExportCol.granU => 'Gran mayor u.',
      };
  bool get numeric => index >= ExportCol.existencia.index;
}

/// Una fila ya "aplanada" y lista para exportar, tomada tal cual del
/// listado ya filtrado en pantalla (mismos filtros/búsqueda que se estén
/// usando en ese momento).
class ProductExportRow {
  const ProductExportRow({
    required this.sku,
    required this.name,
    required this.category,
    required this.marca,
    required this.quantity,
    required this.minStock,
    required this.price,
    required this.active,
    this.unitCost = 0,
    this.unitsPerBox = 1,
    this.soldByUnit = false,
    this.looseUnits,
    this.price2 = 0,
    this.priceGran = 0,
  });

  final String sku;
  final String name;
  final String category;
  final String marca;
  final int quantity;
  final int minStock;
  final double price;
  final bool active;
  final double unitCost; // costo promedio por unidad para valorar el inventario
  final int unitsPerBox;
  final bool soldByUnit; // presentación «UNIDAD»: su existencia se ve como unidades sueltas
  final int? looseUnits; // unidades sueltas del mostrario (almacén secundario); null = quien imprime no lo ve
  final double price2; // Mayor 2 (por caja, o por unidad si no tiene caja)
  final double priceGran; // Gran mayor

  /// Existencia como se ve en pantalla: cajas completas y, aparte, las unidades detalladas (sueltas).
  int get _loose => looseUnits ?? (unitsPerBox > 1 ? quantity % unitsPerBox : 0);
  /// Unidades totales: las del almacén principal más las sueltas del mostrario.
  int get totalUnits => quantity + (looseUnits ?? 0);
  String get cajasText => unitsPerBox > 1 ? _fmtI(quantity ~/ unitsPerBox) : (soldByUnit ? '0' : _fmtI(quantity));
  String get sueltasText => unitsPerBox > 1 ? (_loose == 0 ? '0' : _fmtI(_loose)) : (soldByUnit ? _fmtI(quantity) : '0');
  static String _fmtI(int v) => NumberFormat('#,##0', 'es').format(v);
  static final _money = NumberFormat('#,##0.00', 'es');
  double get value => totalUnits * unitCost;

  /// Precio como se lista: por caja si se vende por caja, si no por unidad.
  double get displayPrice => price;
  bool get hasUnit => unitsPerBox > 1;
  /// Costo y precio de una unidad suelta (detallado): el de la caja entre las unidades por caja.
  String get unitCostText => hasUnit ? '\$${_money.format(unitCost)}' : '-';
  String get unitPriceText => hasUnit ? '\$${_money.format(price / unitsPerBox)}' : '-';

  static String _p(double v) => v > 0 ? '\$${_money.format(v)}' : '-';
  static String _pu(double v, int upb) => v > 0 && upb > 1 ? '\$${_money.format(v / upb)}' : '-';

  /// Texto de una columna elegible del reporte.
  String cellText(ExportCol c) => switch (c) {
        ExportCol.categoria => category,
        ExportCol.marca => marca,
        ExportCol.existencia => cajasText,
        ExportCol.detallados => sueltasText,
        ExportCol.costoCaja => '\$${_money.format(displayCost)}',
        ExportCol.costoU => hasUnit ? '\$${_money.format(unitCost)}' : '-',
        ExportCol.mayor1 => _p(price),
        ExportCol.mayor2 => _p(price2),
        ExportCol.gran => _p(priceGran),
        ExportCol.mayor1U => _pu(price, unitsPerBox),
        ExportCol.mayor2U => _pu(price2, unitsPerBox),
        ExportCol.granU => _pu(priceGran, unitsPerBox),
      };

  /// Valor numérico (sin símbolo) de una columna, para CSV/Excel.
  String cellRaw(ExportCol c) => switch (c) {
        ExportCol.categoria => category,
        ExportCol.marca => marca,
        ExportCol.existencia => cajasText,
        ExportCol.detallados => sueltasText,
        ExportCol.costoCaja => displayCost.toStringAsFixed(2),
        ExportCol.costoU => hasUnit ? unitCost.toStringAsFixed(2) : '',
        ExportCol.mayor1 => price.toStringAsFixed(2),
        ExportCol.mayor2 => price2 > 0 ? price2.toStringAsFixed(2) : '',
        ExportCol.gran => priceGran > 0 ? priceGran.toStringAsFixed(2) : '',
        ExportCol.mayor1U => hasUnit ? (price / unitsPerBox).toStringAsFixed(2) : '',
        ExportCol.mayor2U => hasUnit && price2 > 0 ? (price2 / unitsPerBox).toStringAsFixed(2) : '',
        ExportCol.granU => hasUnit && priceGran > 0 ? (priceGran / unitsPerBox).toStringAsFixed(2) : '',
      };

  /// Costo como lo muestra el reporte del otro sistema: por caja si se vende por caja, si no por unidad.
  double get displayCost => unitCost * (unitsPerBox > 1 ? unitsPerBox : 1);

  /// Mismo criterio de nivel de existencia usado en los filtros de la
  /// pantalla de Inventario (Agotado / Existencia baja / Normal).
  String get stockLevel {
    if (quantity <= 0) return 'Agotado';
    if (quantity <= minStock) return 'Existencia baja';
    return 'Normal';
  }
}

class ProductExportService {
  static final _currFmt = NumberFormat('#,##0.00', 'es');
  static final _intFmt = NumberFormat('#,##0', 'es');

  /// Orden de los productos dentro del reporte: por nombre (por defecto) o por SKU.
  static bool sortBySku = false;

  /// Columnas elegidas para el reporte (SKU y Producto siempre van).
  static Set<ExportCol> selectedCols = {ExportCol.categoria, ExportCol.marca, ExportCol.existencia, ExportCol.detallados, ExportCol.costoCaja, ExportCol.costoU, ExportCol.mayor1};

  static List<ExportCol> get _cols => [for (final c in ExportCol.values) if (selectedCols.contains(c)) c];

  /// Ancho aproximado (en puntos) que necesita un texto para no partirse en dos líneas.
  static double _w(String t, double fs, {bool bold = false}) => t.length * fs * (bold ? 0.58 : 0.52) + 6;

  static int _cmp(ProductExportRow a, ProductExportRow b) => sortBySku
      ? a.sku.toLowerCase().compareTo(b.sku.toLowerCase())
      : a.name.toLowerCase().compareTo(b.name.toLowerCase());

  static Map<String, List<ProductExportRow>> _group(
      List<ProductExportRow> rows, ProductGroupBy groupBy) {
    if (groupBy == ProductGroupBy.ninguno) {
      final sorted = [...rows]..sort(_cmp);
      return {'': sorted};
    }
    final map = <String, List<ProductExportRow>>{};
    for (final r in rows) {
      final key = switch (groupBy) {
        ProductGroupBy.categoria => r.category.isNotEmpty ? r.category : 'Sin categoría',
        ProductGroupBy.marca => r.marca.isNotEmpty ? r.marca : 'Sin marca',
        ProductGroupBy.estado => r.active ? 'Activo' : 'Inactivo',
        ProductGroupBy.stock => r.stockLevel,
        ProductGroupBy.ninguno => '',
      };
      map.putIfAbsent(key, () => []).add(r);
    }
    // Para "Nivel de existencia" el orden natural (Agotado, Existencia
    // baja, Normal) importa más que el alfabético.
    final keys = groupBy == ProductGroupBy.stock
        ? (['Agotado', 'Existencia baja', 'Normal']..retainWhere(map.containsKey))
        : (map.keys.toList()..sort());
    final result = <String, List<ProductExportRow>>{};
    for (final k in keys) {
      result[k] = map[k]!..sort(_cmp);
    }
    return result;
  }

  static String _groupLabel(ProductGroupBy g) {
    switch (g) {
      case ProductGroupBy.categoria:
        return 'Categoría';
      case ProductGroupBy.marca:
        return 'Marca';
      case ProductGroupBy.estado:
        return 'Estado';
      case ProductGroupBy.stock:
        return 'Nivel de existencia';
      case ProductGroupBy.ninguno:
        return 'Sin agrupar';
    }
  }

  // ==================== PDF ====================

  /// PDF del listado (se usa para enviarlo por correo).
  static Future<Uint8List> pdfBytes({
    required String title,
    required List<ProductExportRow> rows,
    required ProductGroupBy groupBy,
  }) =>
      _buildPdfBytes(title: title, rows: rows, groupBy: groupBy);

  static Future<Uint8List> _buildPdfBytes({
    required String title,
    required List<ProductExportRow> rows,
    required ProductGroupBy groupBy,
  }) async {
    final pdf = newPdfDoc();
    final grouped = _group(rows, groupBy);
    final now = DateFormat('dd/MM/yyyy hh:mm a', 'es').format(DateTime.now());
    final totalUnidades = rows.fold<int>(0, (s, r) => s + r.totalUnits);

    final cols = _cols;
    // ancho que necesita cada columna para que se vea completa (encabezado y datos en una sola línea)
    double fs = 7.5;
    Map<String, double> widths(double f) {
      double colW(String head, String Function(ProductExportRow) cell) {
        var w = _w(head, f, bold: true);
        for (final r in rows) {
          final cw = _w(cell(r), f);
          if (cw > w) w = cw;
        }
        return w;
      }

      return {
        'SKU': colW('SKU', (r) => r.sku),
        for (final c in cols) c.name: colW(c.label, (r) => r.cellText(c)),
      };
    }

    var w = widths(fs);
    const minProduct = 150.0;
    const portraitW = 612 - 56.0, landscapeW = 792 - 56.0;
    double need() => w.values.fold<double>(0, (t, x) => t + x) + minProduct;
    // carta vertical solo si caben las columnas elegidas; si no, horizontal (y si aún no caben, letra un poco menor)
    var landscape = need() > portraitW;
    if (landscape && need() > landscapeW) {
      fs = 6.8;
      w = widths(fs);
    }
    final format = landscape ? PdfPageFormat.letter.landscape : PdfPageFormat.letter;

    pw.Widget groupTable(List<ProductExportRow> group) {
      return pw.TableHelper.fromTextArray(
        headerDecoration: const pw.BoxDecoration(color: PdfColors.grey200),
        cellHeight: 18,
        cellAlignments: {
          0: pw.Alignment.centerLeft,
          1: pw.Alignment.centerLeft,
          for (var i = 0; i < cols.length; i++) i + 2: cols[i].numeric ? pw.Alignment.centerRight : pw.Alignment.centerLeft,
        },
        columnWidths: {
          0: pw.FixedColumnWidth(w['SKU']!),
          1: const pw.FlexColumnWidth(1),
          for (var i = 0; i < cols.length; i++) i + 2: pw.FixedColumnWidth(w[cols[i].name]!),
        },
        headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: fs),
        cellStyle: pw.TextStyle(fontSize: fs),
        cellPadding: const pw.EdgeInsets.symmetric(horizontal: 3, vertical: 3),
        headers: ['SKU', 'Producto', for (final c in cols) c.label],
        data: group.map((r) => [r.sku, r.active ? r.name : '${r.name} (Inactivo)', for (final c in cols) r.cellText(c)]).toList(),
      );
    }

    pdf.addPage(
      pw.MultiPage(
        pageFormat: format,
        margin: const pw.EdgeInsets.all(28),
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
                  pw.Text('Agrupado por: ${_groupLabel(groupBy)}',
                      style: const pw.TextStyle(fontSize: 10, color: PdfColors.grey700)),
                  pw.SizedBox(height: 6),
                  pw.Divider(),
                ],
              )
            : pw.SizedBox(),
        build: (context) => [
          for (final entry in grouped.entries) ...[
            if (groupBy != ProductGroupBy.ninguno) ...[
              pw.SizedBox(height: 8),
              pw.Text(entry.key,
                  style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold)),
              pw.SizedBox(height: 4),
            ],
            groupTable(entry.value),
          ],
          pw.SizedBox(height: 14),
          pw.Divider(thickness: 1.2),
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text('TOTAL (${rows.length} productos)',
                  style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold)),
              pw.Text('${_intFmt.format(totalUnidades)} unidades',
                  style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold)),
            ],
          ),
          pw.SizedBox(height: 4),
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text('VALOR DEL INVENTARIO (a costo)',
                  style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold)),
              pw.Text('\$${_currFmt.format(rows.fold<double>(0, (s, r) => s + r.value))}',
                  style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold)),
            ],
          ),
        ],
      ),
    );

    return pdf.save();
  }

  static Future<void> printPdf({
    required String title,
    required List<ProductExportRow> rows,
    required ProductGroupBy groupBy,
  }) async {
    final bytes = await _buildPdfBytes(title: title, rows: rows, groupBy: groupBy);
    await Printing.layoutPdf(onLayout: (_) async => bytes, name: title);
  }

  static Future<void> sharePdf({
    required String title,
    required List<ProductExportRow> rows,
    required ProductGroupBy groupBy,
    required String filename,
  }) async {
    final bytes = await _buildPdfBytes(title: title, rows: rows, groupBy: groupBy);
    await Printing.sharePdf(bytes: bytes, filename: filename);
  }

  // ==================== CSV (Excel) ====================

  static Future<void> exportCsv({
    required List<ProductExportRow> rows,
    required ProductGroupBy groupBy,
    required String filename,
  }) async {
    final grouped = _group(rows, groupBy);
    final cols = _cols;
    final headers = [
      if (groupBy != ProductGroupBy.ninguno) _groupLabel(groupBy),
      'SKU',
      'Producto',
      for (final c in cols) c.label,
      'Estado',
    ];
    final excel = Excel.createExcel();
    final sheet = excel['Inventario'];
    excel.delete('Sheet1');
    final head = CellStyle(bold: true, backgroundColorHex: ExcelColor.fromHexString('#FCEBDD'));
    sheet.appendRow([for (final h in headers) TextCellValue(h)]);
    for (var c = 0; c < headers.length; c++) {
      sheet.cell(CellIndex.indexByColumnRow(columnIndex: c, rowIndex: 0)).cellStyle = head;
    }
    for (final entry in grouped.entries) {
      for (final r in entry.value) {
        sheet.appendRow([
          if (groupBy != ProductGroupBy.ninguno) TextCellValue(entry.key),
          TextCellValue(r.sku),
          TextCellValue(r.name),
          for (final c in cols) TextCellValue(r.cellRaw(c)),
          TextCellValue(r.active ? 'Activo' : 'Inactivo'),
        ]);
      }
    }
    final totalUnidades = rows.fold<int>(0, (s, r) => s + r.totalUnits);
    sheet.appendRow([TextCellValue('TOTAL (${rows.length}) · ${_intFmt.format(totalUnidades)} unidades')]);
    final totalStyle = CellStyle(bold: true);
    sheet.cell(CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: sheet.maxRows - 1)).cellStyle = totalStyle;

    final bytes = excel.encode();
    if (bytes == null) return;
    await saveBytes(Uint8List.fromList(bytes), filename, 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet');
  }

  // ==================== TXT ====================

  static Future<void> exportTxt({
    required String title,
    required List<ProductExportRow> rows,
    required ProductGroupBy groupBy,
    required String filename,
  }) async {
    final text = _buildPlainText(title: title, rows: rows, groupBy: groupBy);
    await _shareFile(text, filename, 'text/plain');
  }

  static String _buildPlainText({
    required String title,
    required List<ProductExportRow> rows,
    required ProductGroupBy groupBy,
  }) {
    final grouped = _group(rows, groupBy);
    final sb = StringBuffer();
    sb.writeln(title.toUpperCase());
    sb.writeln('Agrupado por: ${_groupLabel(groupBy)}');
    sb.writeln(DateFormat('dd/MM/yyyy hh:mm a', 'es').format(DateTime.now()));
    sb.writeln('=' * 40);
    for (final entry in grouped.entries) {
      if (groupBy != ProductGroupBy.ninguno) {
        sb.writeln();
        sb.writeln(entry.key);
        sb.writeln('-' * 40);
      }
      int subtotalUnidades = 0;
      for (final r in entry.value) {
        sb.writeln('${r.sku}  ${r.name}${r.active ? '' : ' (Inactivo)'}');
        sb.writeln('   Existencia: ${r.cajasText}   Detallados: ${r.sueltasText}   Costo: \$${_currFmt.format(r.displayCost)}   Precio: \$${_currFmt.format(r.displayPrice)}${r.hasUnit ? '   (por unidad: costo ${r.unitCostText}  precio ${r.unitPriceText})' : ''}');
        subtotalUnidades += r.totalUnits;
      }
      if (groupBy != ProductGroupBy.ninguno) {
        sb.writeln('Subtotal (${entry.value.length}): ${_intFmt.format(subtotalUnidades)} unidades');
      }
    }
    sb.writeln();
    sb.writeln('=' * 40);
    final totalUnidades = rows.fold<int>(0, (s, r) => s + r.totalUnits);
    sb.writeln('TOTAL (${rows.length} productos): ${_intFmt.format(totalUnidades)} unidades');
    sb.writeln('VALOR DEL INVENTARIO (a costo): \$${_currFmt.format(rows.fold<double>(0, (s, r) => s + r.value))}');
    return sb.toString();
  }

  // ==================== Comparación entre depósitos (Inventario / En tránsito / Muestras por vendedor) ====================
  //
  // Reporte reducido (SKU, Producto, una columna por depósito elegido y, si son 2 o más, el Total) que se usa
  // cuando en "Imprimir / Exportar" se eligen 2 o 3 depósitos a la vez; `headers` y `rows` ya vienen formateados
  // como texto (incluida la última fila de TOTAL) desde quien arma la tabla.

  static Future<Uint8List> inventoryComparisonPdfBytes({
    required String title,
    required List<String> headers,
    required List<List<String>> rows,
  }) =>
      _buildInventoryComparisonPdfBytes(title: title, headers: headers, rows: rows);

  static Future<Uint8List> _buildInventoryComparisonPdfBytes({
    required String title,
    required List<String> headers,
    required List<List<String>> rows,
  }) async {
    final pdf = newPdfDoc();
    final now = DateFormat('dd/MM/yyyy hh:mm a', 'es').format(DateTime.now());

    const fs = 9.0;
    final widths = <double>[];
    for (var i = 0; i < headers.length; i++) {
      // El ancho siempre considera su propio encabezado (que ya viene en una sola palabra corta para las
      // columnas de cantidad, salvo "DETALLADOS"), más un poco de más margen (acentos y negrita pueden
      // pesar más de lo que calcula _w) para que nunca se parta en varias líneas.
      var w = _w(headers[i], fs, bold: true) + 8;
      for (final r in rows) {
        final cw = _w(r[i], fs);
        if (cw > w) w = cw;
      }
      widths.add(i == 1 ? (w < 160 ? 160 : w) : w);
    }
    // Siempre horizontal: con 3 depósitos + Detallados + Total, vertical queda muy apretado.
    final format = PdfPageFormat.letter.landscape;

    pdf.addPage(
      pw.MultiPage(
        pageFormat: format,
        margin: const pw.EdgeInsets.all(28),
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
                  pw.SizedBox(height: 6),
                  pw.Divider(),
                ],
              )
            : pw.SizedBox(),
        build: (context) => [
          pw.TableHelper.fromTextArray(
            headerDecoration: const pw.BoxDecoration(color: PdfColors.grey200),
            cellHeight: 18,
            cellAlignments: {0: pw.Alignment.centerLeft, 1: pw.Alignment.centerLeft, for (var i = 2; i < headers.length; i++) i: pw.Alignment.centerRight},
            columnWidths: {for (var i = 0; i < headers.length; i++) i: pw.FixedColumnWidth(widths[i])},
            headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: fs),
            cellStyle: pw.TextStyle(fontSize: fs),
            cellPadding: const pw.EdgeInsets.symmetric(horizontal: 3, vertical: 3),
            headers: headers,
            data: rows,
          ),
        ],
      ),
    );

    return pdf.save();
  }

  static Future<void> printInventoryComparison({
    required String title,
    required List<String> headers,
    required List<List<String>> rows,
  }) async {
    final bytes = await _buildInventoryComparisonPdfBytes(title: title, headers: headers, rows: rows);
    await Printing.layoutPdf(onLayout: (_) async => bytes, name: title);
  }

  static Future<void> shareInventoryComparisonPdf({
    required String title,
    required List<String> headers,
    required List<List<String>> rows,
    required String filename,
  }) async {
    final bytes = await _buildInventoryComparisonPdfBytes(title: title, headers: headers, rows: rows);
    await Printing.sharePdf(bytes: bytes, filename: filename);
  }

  static Future<void> exportInventoryComparisonCsv({
    required List<String> headers,
    required List<List<String>> rows,
    required String filename,
  }) async {
    // Antes esto se exportaba como CSV con los números ya formateados en texto (con punto de miles,
    // pensado para el PDF/TXT/WhatsApp) -- pero un CSV no distingue columnas de forma confiable en todas
    // las configuraciones de Excel del personal, y esos números con punto se podían releer mal (3.600
    // como 3,6) según el idioma regional. Un .xlsx real no tiene ninguno de los dos problemas.
    int? asInt(String s) => int.tryParse(s.replaceAll('.', ''));
    final excel = Excel.createExcel();
    final sheet = excel['Inventario'];
    excel.delete('Sheet1');
    final head = CellStyle(bold: true, backgroundColorHex: ExcelColor.fromHexString('#FCEBDD'));
    sheet.appendRow([for (final h in headers) TextCellValue(h)]);
    for (var c = 0; c < headers.length; c++) {
      sheet.cell(CellIndex.indexByColumnRow(columnIndex: c, rowIndex: 0)).cellStyle = head;
    }
    for (final r in rows) {
      sheet.appendRow([
        TextCellValue(r[0]),
        TextCellValue(r[1]),
        for (var i = 2; i < r.length; i++) () { final n = asInt(r[i]); return n == null ? TextCellValue(r[i]) : IntCellValue(n); }(),
      ]);
    }
    final totalStyle = CellStyle(bold: true);
    for (var c = 0; c < headers.length; c++) {
      sheet.cell(CellIndex.indexByColumnRow(columnIndex: c, rowIndex: sheet.maxRows - 1)).cellStyle = totalStyle;
    }
    sheet.setColumnWidth(1, 42.0);
    final bytes = excel.encode();
    if (bytes == null) return;
    await saveBytes(Uint8List.fromList(bytes), filename, 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet');
  }

  static Future<void> exportInventoryComparisonTxt({
    required String title,
    required List<String> headers,
    required List<List<String>> rows,
    required String filename,
  }) async {
    final widths = [for (var i = 0; i < headers.length; i++) i == 1 ? 32 : 14];
    String pad(String t, int w) => t.length >= w ? '$t ' : t.padRight(w);
    final sb = StringBuffer();
    sb.writeln(title.toUpperCase());
    sb.writeln(DateFormat('dd/MM/yyyy hh:mm a', 'es').format(DateTime.now()));
    sb.writeln('=' * 40);
    sb.writeln([for (var i = 0; i < headers.length; i++) pad(headers[i], widths[i])].join());
    for (final r in rows) {
      sb.writeln([for (var i = 0; i < r.length; i++) pad(r[i], widths[i])].join());
    }
    await _shareFile(sb.toString(), filename, 'text/plain');
  }

  static Future<void> shareInventoryComparisonWhatsApp({
    required BuildContext context,
    required String title,
    required List<String> headers,
    required List<List<String>> rows,
  }) async {
    final bytes = await _buildInventoryComparisonPdfBytes(title: title, headers: headers, rows: rows);
    await shareWhatsAppPdf(context, bytes: bytes, filename: '${title.replaceAll(' ', '_')}.pdf', message: title);
  }

  // ==================== WhatsApp ====================

  static Future<void> shareWhatsApp({
    required BuildContext context,
    required String title,
    required List<ProductExportRow> rows,
    required ProductGroupBy groupBy,
  }) async {
    final bytes = await _buildPdfBytes(title: title, rows: rows, groupBy: groupBy);
    await shareWhatsAppPdf(context, bytes: bytes, filename: '${title.replaceAll(' ', '_')}.pdf', message: title);
  }

  static Future<void> _shareFile(
      String content, String filename, String mimeType) async {
    // Descarga real del archivo (antes, en la web, se compartía como texto).
    await saveBytes(Uint8List.fromList(utf8.encode(content)), filename, mimeType);
  }
}
