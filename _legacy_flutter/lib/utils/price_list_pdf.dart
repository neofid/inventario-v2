import 'dart:typed_data';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'pdf_doc.dart';

/// Listas de precio que se pueden imprimir (clave → rótulo). Los precios son por caja, o por unidad si el producto no viene en cajas.
const kPrintLists = <String, String>{'mayor1': 'Mayor 1', 'mayor2': 'Mayor 2', 'gran': 'Gran mayor', 'pdv': 'PDV'};

final _money = NumberFormat('#,##0.00', 'es');

double? priceOf(Map<String, dynamic> r, String key) {
  final v = switch (key) {
    'mayor1' => r['price'],
    'mayor2' => r['price_mayor2'],
    'gran' => r['price_gran_mayor'],
    _ => r['price_pdv'],
  };
  return v == null ? null : (v as num).toDouble();
}

String presentationOf(Map<String, dynamic> r) {
  final u = ((r['units_per_box'] as num?) ?? 1).toInt();
  return u > 1 ? 'Caja x$u' : 'Unidad';
}

String _p(double? v) => v == null || v <= 0 ? '—' : '\$${_money.format(v)}';

class PriceListOptions {
  final String title;
  final String note;
  final List<String> lists; // claves de kPrintLists, en ese orden
  final bool groupByCategory;
  final bool showSku;
  final bool showMarca;
  final bool showPresentation;
  final bool showCategory; // columna Categoría (cuando la lista no va separada por categoría)
  final String companyName;
  final String companyRif;
  const PriceListOptions({
    required this.title,
    this.note = '',
    required this.lists,
    this.groupByCategory = true,
    this.showSku = true,
    this.showMarca = true,
    this.showPresentation = true,
    this.showCategory = true,
    this.companyName = '',
    this.companyRif = '',
  });
}

String _cat(Map<String, dynamic> r) {
  final c = '${r['category'] ?? ''}'.trim();
  return c.isEmpty ? 'Sin categoría' : c;
}

Future<Uint8List> buildPriceListPdf(List<Map<String, dynamic>> rows, PriceListOptions o) async {
  const red = PdfColor.fromInt(0xFFC2410C);
  final pdf = newPdfDoc(title: o.title);
  final catCol = !o.groupByCategory && o.showCategory;
  final headers = [
    if (o.showSku) 'SKU',
    'Producto',
    if (catCol) 'Categoría',
    if (o.showMarca) 'Marca',
    if (o.showPresentation) 'Present.',
    for (final k in o.lists) kPrintLists[k]!,
  ];
  final firstPrice = headers.length - o.lists.length;
  final widths = <int, pw.TableColumnWidth>{};
  var i = 0;
  if (o.showSku) widths[i++] = const pw.FlexColumnWidth(1.5);
  widths[i++] = const pw.FlexColumnWidth(4);
  if (catCol) widths[i++] = const pw.FlexColumnWidth(1.5);
  if (o.showMarca) widths[i++] = const pw.FlexColumnWidth(1.4);
  if (o.showPresentation) widths[i++] = const pw.FlexColumnWidth(1.1);
  for (var k = 0; k < o.lists.length; k++) {
    widths[i++] = const pw.FlexColumnWidth(1.2);
  }

  List<String> line(Map<String, dynamic> r) => [
        if (o.showSku) '${r['sku'] ?? ''}',
        '${r['name'] ?? ''}',
        if (catCol) _cat(r),
        if (o.showMarca) '${r['marca'] ?? ''}',
        if (o.showPresentation) presentationOf(r),
        for (final k in o.lists) _p(priceOf(r, k)),
      ];

  pw.Widget table(List<Map<String, dynamic>> items) => pw.TableHelper.fromTextArray(
        headers: headers,
        data: [for (final r in items) line(r)],
        headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9, color: PdfColors.white),
        headerDecoration: const pw.BoxDecoration(color: red),
        cellStyle: const pw.TextStyle(fontSize: 8.5),
        oddRowDecoration: const pw.BoxDecoration(color: PdfColor.fromInt(0xFFFFF7ED)),
        columnWidths: widths,
        cellAlignments: {for (var c = firstPrice; c < headers.length; c++) c: pw.Alignment.centerRight},
        cellPadding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 3),
      );

  final body = <pw.Widget>[];
  if (o.groupByCategory) {
    final by = <String, List<Map<String, dynamic>>>{};
    for (final r in rows) {
      by.putIfAbsent(_cat(r), () => []).add(r);
    }
    for (final e in by.entries) {
      body.add(pw.Padding(padding: const pw.EdgeInsets.only(top: 10, bottom: 3), child: pw.Text(e.key.toUpperCase(), style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 10.5, color: red))));
      body.add(table(e.value));
    }
  } else {
    body.add(table(rows));
  }

  pdf.addPage(pw.MultiPage(
    pageFormat: PdfPageFormat.letter,
    margin: const pw.EdgeInsets.all(34),
    header: (_) => pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
      pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
        pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
          pw.Text(o.companyName.isNotEmpty ? o.companyName.toUpperCase() : o.title.toUpperCase(), style: pw.TextStyle(fontSize: 15, fontWeight: pw.FontWeight.bold, color: red)),
          if (o.companyRif.isNotEmpty) pw.Text('RIF: ${o.companyRif}', style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey600)),
        ]),
        pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.end, children: [
          pw.Text(o.title.toUpperCase(), style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold)),
          pw.Text(DateFormat('dd/MM/yyyy').format(DateTime.now()), style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey600)),
        ]),
      ]),
      pw.Divider(color: red, thickness: 1.2),
      if (o.note.trim().isNotEmpty) pw.Padding(padding: const pw.EdgeInsets.only(bottom: 4), child: pw.Text(o.note.trim(), style: const pw.TextStyle(fontSize: 9))),
    ]),
    footer: (ctx) => pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, children: [
      pw.Text(
        'Precios en dólares por caja (o por unidad si el producto no viene en cajas).',
        style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey600),
      ),
      pw.Text('Página ${ctx.pageNumber} de ${ctx.pagesCount}', style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey600)),
    ]),
    build: (_) => body,
  ));
  return pdf.save();
}

String buildPriceListCsv(List<Map<String, dynamic>> rows, PriceListOptions o) {
  final b = StringBuffer(['Categoría', 'SKU', 'Producto', 'Marca', 'Presentación', for (final k in o.lists) kPrintLists[k]!].join(';'));
  b.writeln();
  for (final r in rows) {
    b.writeln([_cat(r), r['sku'] ?? '', '${r['name'] ?? ''}'.replaceAll(';', ','), r['marca'] ?? '', presentationOf(r), for (final k in o.lists) priceOf(r, k)?.toStringAsFixed(2) ?? ''].join(';'));
  }
  return b.toString();
}
