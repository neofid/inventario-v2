import 'package:inventario/utils/pdf_doc.dart';
import 'dart:typed_data';
import 'package:csv/csv.dart';
import 'package:excel/excel.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import '../models/pedido.dart';
import '../models/role_pedido.dart';
import '../utils/file_download.dart';
import '../utils/csv_bytes.dart';

/// Imprime o exporta la lista de pedidos tal como está filtrada en pantalla (estado, fechas, vendedor y orden).
class PedidosExportService {
  PedidosExportService._();

  static final _day = DateFormat('dd/MM/yyyy');
  static final _stamp = DateFormat('dd/MM/yyyy HH:mm');
  static final _money = NumberFormat('#,##0.00', 'es');

  static String _kg(Pedido p) => p.totalWeightKg > 0 ? '${NumberFormat('#,##0.##', 'es').format(p.totalWeightKg)}${p.itemsWithoutWeight > 0 ? ' *' : ''}' : '—';
  static String _num(Pedido p) => '#${(p.id ?? 0).toString().padLeft(4, '0')}';
  static String _name(String base) => '${base}_${DateFormat('yyyyMMdd_HHmm').format(DateTime.now())}';

  static Future<Uint8List> pdfBytes({
    required String company,
    required String filters,
    required List<Pedido> rows,
    required String Function(String) statusLabel,
    String? sellerFilterName, // si ya está filtrado por un solo vendedor, no hace falta repetir la columna
  }) async {
    final doc = newPdfDoc();
    final bold = pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9);
    final total = rows.fold<double>(0, (s, p) => s + p.total);
    final totalKg = rows.fold<double>(0, (s, p) => s + p.totalWeightKg);
    final anyMissingWeight = rows.any((p) => p.itemsWithoutWeight > 0);
    final showSeller = sellerFilterName == null;
    // sin Correo (no se usa en este reporte); Vendedor se omite si ya está filtrado por uno solo.
    final headers = ['N°', 'Fecha', 'Cliente', 'RIF', 'Teléfono', if (showSeller) 'Vendedor', 'Estatus', 'Prod.', 'Unid.', 'Peso (kg)', 'Total'];
    final widths = <int, pw.TableColumnWidth>{
      0: const pw.FixedColumnWidth(38),
      1: const pw.FixedColumnWidth(50),
      2: const pw.FlexColumnWidth(3.4),
      3: const pw.FixedColumnWidth(70),
      4: const pw.FixedColumnWidth(88),
      if (showSeller) 5: const pw.FlexColumnWidth(1.4),
      5 + (showSeller ? 1 : 0): const pw.FixedColumnWidth(54),
      6 + (showSeller ? 1 : 0): const pw.FixedColumnWidth(28),
      7 + (showSeller ? 1 : 0): const pw.FixedColumnWidth(30),
      8 + (showSeller ? 1 : 0): const pw.FixedColumnWidth(40),
      9 + (showSeller ? 1 : 0): const pw.FixedColumnWidth(56),
    };
    final rightCols = [for (var c = 6 + (showSeller ? 1 : 0); c <= 9 + (showSeller ? 1 : 0); c++) c];
    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.letter.landscape,
        margin: const pw.EdgeInsets.all(28),
        footer: (ctx) => pw.Align(
          alignment: pw.Alignment.centerRight,
          child: pw.Text('Página ${ctx.pageNumber} de ${ctx.pagesCount}', style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700)),
        ),
        build: (ctx) => [
          pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, children: [
            pw.Text('${company.isEmpty ? '' : '${company.toUpperCase()} · '}PEDIDOS', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 15)),
            pw.Text('Emitido: ${_stamp.format(DateTime.now())}', style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey700)),
          ]),
          pw.SizedBox(height: 4),
          pw.Text('Filtros: $filters', style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey800)),
          pw.SizedBox(height: 10),
          if (rows.isEmpty)
            pw.Text('No hay pedidos con estos filtros.', style: const pw.TextStyle(fontSize: 10))
          else
            pw.TableHelper.fromTextArray(
              headers: headers,
              columnWidths: widths,
              data: [
                for (final p in rows)
                  [_num(p), _day.format(p.createdAt.toLocal()), p.clientName ?? '', p.clientRif ?? '', p.clientPhone ?? '', if (showSeller) p.sellerName ?? '', statusLabel(p.status), '${p.productCount}', '${p.unitCount}', _kg(p), '\$${_money.format(p.total)}'],
              ],
              headerStyle: bold,
              cellStyle: const pw.TextStyle(fontSize: 7.5),
              headerDecoration: const pw.BoxDecoration(color: PdfColors.grey200),
              cellAlignments: {for (final c in rightCols) c: pw.Alignment.centerRight},
            ),
          pw.SizedBox(height: 8),
          pw.Align(
            alignment: pw.Alignment.centerRight,
            child: pw.Text(
              '${rows.length} pedido${rows.length == 1 ? '' : 's'}'
              '  ·  Peso total ${NumberFormat('#,##0.##', 'es').format(totalKg)} kg${anyMissingWeight ? ' *' : ''}'
              '  ·  Total \$${_money.format(total)}',
              style: bold,
            ),
          ),
          if (anyMissingWeight) pw.Text('* hay productos sin peso registrado: el total puede quedar por debajo del real.', style: const pw.TextStyle(fontSize: 7.5, color: PdfColors.grey700)),
        ],
      ),
    );
    return doc.save();
  }

  static Future<void> printPdf({required String company, required String filters, required List<Pedido> rows, required String Function(String) statusLabel, String? sellerFilterName}) async {
    final bytes = await pdfBytes(company: company, filters: filters, rows: rows, statusLabel: statusLabel, sellerFilterName: sellerFilterName);
    await Printing.layoutPdf(onLayout: (_) async => bytes, name: 'Pedidos');
  }

  static Future<void> downloadPdf({required String company, required String filters, required List<Pedido> rows, required String Function(String) statusLabel, String? sellerFilterName}) async {
    final bytes = await pdfBytes(company: company, filters: filters, rows: rows, statusLabel: statusLabel, sellerFilterName: sellerFilterName);
    await saveBytes(bytes, '${_name('pedidos')}.pdf', 'application/pdf');
  }

  static Future<void> exportXlsx({required String filters, required List<Pedido> rows, required String Function(String) statusLabel}) async {
    final excel = Excel.createExcel();
    final s = excel['Pedidos'];
    excel.delete('Sheet1');
    s.appendRow([TextCellValue('Pedidos · Filtros: $filters')]);
    s.appendRow([]);
    s.appendRow([for (final h in ['N°', 'Fecha', 'Cliente', 'RIF', 'Teléfono', 'Correo', 'Vendedor', 'Estatus', 'Productos', 'Unidades', 'Peso (kg)', 'Total (USD)']) TextCellValue(h)]);
    final head = CellStyle(bold: true, backgroundColorHex: ExcelColor.fromHexString('#E5E7EB'));
    for (var c = 0; c < 12; c++) {
      s.cell(CellIndex.indexByColumnRow(columnIndex: c, rowIndex: 2)).cellStyle = head;
    }
    for (final p in rows) {
      final d = p.createdAt.toLocal();
      s.appendRow([
        IntCellValue(p.id ?? 0),
        DateCellValue(year: d.year, month: d.month, day: d.day),
        TextCellValue(p.clientName ?? ''),
        TextCellValue(p.clientRif ?? ''),
        TextCellValue(p.clientPhone ?? ''),
        TextCellValue(p.clientEmail ?? ''),
        TextCellValue(p.sellerName ?? ''),
        TextCellValue(statusLabel(p.status)),
        IntCellValue(p.productCount),
        IntCellValue(p.unitCount),
        DoubleCellValue(double.parse(p.totalWeightKg.toStringAsFixed(2))),
        DoubleCellValue(p.total),
      ]);
    }
    final bytes = excel.encode();
    if (bytes == null) return;
    await saveBytes(Uint8List.fromList(bytes), '${_name('pedidos')}.xlsx', 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet');
  }

  static Future<void> exportCsv({required List<Pedido> rows, required String Function(String) statusLabel}) async {
    final data = <List<dynamic>>[
      ['N°', 'Fecha', 'Cliente', 'RIF', 'Teléfono', 'Correo', 'Vendedor', 'Estatus', 'Productos', 'Unidades', 'Peso (kg)', 'Total (USD)'],
      for (final p in rows) [p.id ?? '', _day.format(p.createdAt.toLocal()), p.clientName ?? '', p.clientRif ?? '', p.clientPhone ?? '', p.clientEmail ?? '', p.sellerName ?? '', statusLabel(p.status), p.productCount, p.unitCount, p.totalWeightKg.toStringAsFixed(2), p.total.toStringAsFixed(2)],
    ];
    final csv = const ListToCsvConverter().convert(data);
    await saveBytes(csvBytes(csv), '${_name('pedidos')}.csv', 'text/csv');
  }

  /// Hoja de control para el despachador: los pedidos ya planificados en una ruta (agrupados por
  /// ruta/camión/despachador), con dirección y peso, para que sepa a qué clientes va a entregar
  /// antes de salir. Pensado para imprimirse en papel.
  static Future<Uint8List> routeManifestPdfBytes({
    required String company,
    required String filters,
    required List<({String rutaLabel, List<Pedido> pedidos})> groups,
  }) async {
    final doc = newPdfDoc();
    final bold = pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9);
    final allPedidos = [for (final g in groups) ...g.pedidos];
    final grandTotal = allPedidos.fold<double>(0, (s, p) => s + p.total);
    final grandKg = allPedidos.fold<double>(0, (s, p) => s + p.totalWeightKg);
    final anyMissingWeight = allPedidos.any((p) => p.itemsWithoutWeight > 0);
    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.letter.landscape,
        margin: const pw.EdgeInsets.all(28),
        footer: (ctx) => pw.Align(
          alignment: pw.Alignment.centerRight,
          child: pw.Text('Página ${ctx.pageNumber} de ${ctx.pagesCount}', style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700)),
        ),
        build: (ctx) => [
          pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, children: [
            pw.Text('${company.isEmpty ? '' : '${company.toUpperCase()} · '}PEDIDOS PLANIFICADOS EN RUTA', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 15)),
            pw.Text('Emitido: ${_stamp.format(DateTime.now())}', style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey700)),
          ]),
          pw.SizedBox(height: 4),
          pw.Text('Filtros: $filters', style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey800)),
          pw.SizedBox(height: 10),
          if (groups.isEmpty)
            pw.Text('No hay pedidos planificados en ruta con estos filtros.', style: const pw.TextStyle(fontSize: 10))
          else
            for (final g in groups) ...[
              pw.Container(
                padding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                color: PdfColors.grey200,
                child: pw.Text(g.rutaLabel, style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 11)),
              ),
              pw.SizedBox(height: 4),
              pw.TableHelper.fromTextArray(
                headers: ['N°', 'Cliente', 'RIF', 'Teléfono', 'Dirección', 'Prod.', 'Unid.', 'Peso (kg)', 'Total'],
                columnWidths: {
                  0: const pw.FixedColumnWidth(38),
                  1: const pw.FlexColumnWidth(2.6),
                  2: const pw.FixedColumnWidth(70),
                  3: const pw.FixedColumnWidth(88),
                  4: const pw.FlexColumnWidth(2.6),
                  5: const pw.FixedColumnWidth(28),
                  6: const pw.FixedColumnWidth(30),
                  7: const pw.FixedColumnWidth(40),
                  8: const pw.FixedColumnWidth(56),
                },
                data: [
                  for (final p in g.pedidos)
                    [_num(p), p.clientName ?? '', p.clientRif ?? '', p.clientPhone ?? '', p.clientDeliveryAddress ?? p.clientAddress ?? '', '${p.productCount}', '${p.unitCount}', _kg(p), '\$${_money.format(p.total)}'],
                ],
                headerStyle: bold,
                cellStyle: const pw.TextStyle(fontSize: 7.5),
                headerDecoration: const pw.BoxDecoration(color: PdfColors.grey100),
                cellAlignments: {5: pw.Alignment.centerRight, 6: pw.Alignment.centerRight, 7: pw.Alignment.centerRight, 8: pw.Alignment.centerRight},
              ),
              pw.SizedBox(height: 4),
              pw.Align(
                alignment: pw.Alignment.centerRight,
                child: pw.Text(
                  '${g.pedidos.length} pedido${g.pedidos.length == 1 ? '' : 's'}  ·  Peso ${NumberFormat('#,##0.##', 'es').format(g.pedidos.fold<double>(0, (s, p) => s + p.totalWeightKg))} kg  ·  Total \$${_money.format(g.pedidos.fold<double>(0, (s, p) => s + p.total))}',
                  style: pw.TextStyle(fontSize: 8.5, fontWeight: pw.FontWeight.bold),
                ),
              ),
              pw.SizedBox(height: 14),
            ],
          if (groups.length > 1) ...[
            pw.Divider(),
            pw.Align(
              alignment: pw.Alignment.centerRight,
              child: pw.Text(
                '${allPedidos.length} pedido${allPedidos.length == 1 ? '' : 's'} en total  ·  Peso total ${NumberFormat('#,##0.##', 'es').format(grandKg)} kg${anyMissingWeight ? ' *' : ''}  ·  Total \$${_money.format(grandTotal)}',
                style: bold,
              ),
            ),
          ],
          if (anyMissingWeight) pw.Text('* hay productos sin peso registrado: el total puede quedar por debajo del real.', style: const pw.TextStyle(fontSize: 7.5, color: PdfColors.grey700)),
        ],
      ),
    );
    return doc.save();
  }

  static Future<void> printRouteManifest({required String company, required String filters, required List<({String rutaLabel, List<Pedido> pedidos})> groups}) async {
    final bytes = await routeManifestPdfBytes(company: company, filters: filters, groups: groups);
    await Printing.layoutPdf(onLayout: (_) async => bytes, name: 'Pedidos en ruta');
  }

  static Future<void> downloadRouteManifest({required String company, required String filters, required List<({String rutaLabel, List<Pedido> pedidos})> groups}) async {
    final bytes = await routeManifestPdfBytes(company: company, filters: filters, groups: groups);
    await saveBytes(bytes, '${_name('pedidos_en_ruta')}.pdf', 'application/pdf');
  }

  /// Lista de los pedidos marcados en el simulador de carga (Planificar ruta → Simular carga): solo
  /// los seleccionados, con su peso, para que Oficina tenga en papel cuáles quedaron en la simulación.
  static Future<Uint8List> simuladoPdfBytes({
    required String company,
    required String truckLabel,
    double? truckCapacityKg,
    required List<RolePedido> pedidos,
  }) async {
    final doc = newPdfDoc();
    final bold = pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9);
    final total = pedidos.fold<double>(0, (s, p) => s + p.total);
    final totalKg = pedidos.fold<double>(0, (s, p) => s + p.weightKg);
    final anyMissingWeight = pedidos.any((p) => p.missingWeight > 0);
    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.letter.landscape,
        margin: const pw.EdgeInsets.all(28),
        footer: (ctx) => pw.Align(
          alignment: pw.Alignment.centerRight,
          child: pw.Text('Página ${ctx.pageNumber} de ${ctx.pagesCount}', style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700)),
        ),
        build: (ctx) => [
          pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, children: [
            pw.Text('${company.isEmpty ? '' : '${company.toUpperCase()} · '}SIMULACIÓN DE CARGA', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 15)),
            pw.Text('Emitido: ${_stamp.format(DateTime.now())}', style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey700)),
          ]),
          pw.SizedBox(height: 4),
          pw.Text(
            'Camión: $truckLabel${truckCapacityKg != null ? ' · Capacidad ${NumberFormat('#,##0.##', 'es').format(truckCapacityKg)} kg' : ''} · Pedidos seleccionados en la simulación (no cambia nada en el sistema)',
            style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey800),
          ),
          pw.SizedBox(height: 10),
          if (pedidos.isEmpty)
            pw.Text('No hay pedidos seleccionados.', style: const pw.TextStyle(fontSize: 10))
          else
            pw.TableHelper.fromTextArray(
              headers: ['N°', 'Cliente', 'RIF', 'Teléfono', 'Zona', 'Estatus', 'Ítems', 'Peso (kg)', 'Total'],
              columnWidths: {
                0: const pw.FixedColumnWidth(38),
                1: const pw.FlexColumnWidth(3.4),
                2: const pw.FixedColumnWidth(70),
                3: const pw.FixedColumnWidth(88),
                4: const pw.FlexColumnWidth(1.6),
                5: const pw.FixedColumnWidth(60),
                6: const pw.FixedColumnWidth(32),
                7: const pw.FixedColumnWidth(44),
                8: const pw.FixedColumnWidth(56),
              },
              data: [
                for (final p in pedidos)
                  [
                    '#${p.id.toString().padLeft(4, '0')}',
                    p.clientName ?? '',
                    p.clientRif ?? '',
                    p.clientPhone ?? '',
                    p.zoneName ?? 'Sin zona',
                    _labels[p.status] ?? p.status,
                    '${p.itemCount}',
                    '${NumberFormat('#,##0.##', 'es').format(p.weightKg)}${p.missingWeight > 0 ? ' *' : ''}',
                    '\$${_money.format(p.total)}',
                  ],
              ],
              headerStyle: bold,
              cellStyle: const pw.TextStyle(fontSize: 7.5),
              headerDecoration: const pw.BoxDecoration(color: PdfColors.grey200),
              cellAlignments: {6: pw.Alignment.centerRight, 7: pw.Alignment.centerRight, 8: pw.Alignment.centerRight},
            ),
          pw.SizedBox(height: 8),
          pw.Align(
            alignment: pw.Alignment.centerRight,
            child: pw.Text(
              '${pedidos.length} pedido${pedidos.length == 1 ? '' : 's'}  ·  Peso ${NumberFormat('#,##0.##', 'es').format(totalKg)} kg${anyMissingWeight ? ' *' : ''}  ·  Total \$${_money.format(total)}',
              style: bold,
            ),
          ),
          if (anyMissingWeight) pw.Text('* hay productos sin peso registrado: el total puede quedar por debajo del real.', style: const pw.TextStyle(fontSize: 7.5, color: PdfColors.grey700)),
        ],
      ),
    );
    return doc.save();
  }

  static const _labels = {
    'nuevo': 'Nuevo',
    'aprobado': 'Aprobado',
    'preparando': 'Preparando',
    'preparado': 'Preparado',
    'listo_despacho': 'Facturado',
  };

  static Future<void> printSimulado({required String company, required String truckLabel, double? truckCapacityKg, required List<RolePedido> pedidos}) async {
    final bytes = await simuladoPdfBytes(company: company, truckLabel: truckLabel, truckCapacityKg: truckCapacityKg, pedidos: pedidos);
    await Printing.layoutPdf(onLayout: (_) async => bytes, name: 'Simulacion de carga');
  }
}
