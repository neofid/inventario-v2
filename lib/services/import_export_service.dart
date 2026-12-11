import 'package:inventario/utils/pdf_doc.dart';
import 'dart:typed_data';
import 'package:csv/csv.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import '../utils/file_download.dart';
import '../utils/group_same_concept.dart';
import '../utils/csv_bytes.dart';

double _n(dynamic v) => (v as num?)?.toDouble() ?? 0;

final _money = NumberFormat('#,##0.00', 'es');
final _dateFmt = DateFormat('dd/MM/yyyy');

String _m(double v, [String cur = 'USD']) => switch (cur) {
      'VES' => 'Bs ${_money.format(v)}',
      'COP' => 'COP ${_money.format(v)}',
      _ => '\$${_money.format(v)}',
    };

String _d(dynamic v) {
  final d = DateTime.tryParse('$v')?.toLocal();
  return d == null ? '' : _dateFmt.format(d);
}

const _status = {'prefactura': 'Prefactura', 'facturada': 'Facturada', 'en_transito': 'En tránsito', 'recibida': 'Recibida', 'cancelada': 'Cancelada'};

/// Imprimir y exportar las importaciones: la lista y el detalle de una.
class ImportExportService {
  // ───────── lista ─────────

  static Future<Uint8List> listPdf(List<Map<String, dynamic>> rows, String subtitle) async {
    final pdf = newPdfDoc();
    const head = ['N°', 'Proveedor', 'Factura', 'Estatus', 'Unid.', 'Factura \$', 'Pagado', 'Falta', 'Gastos \$', 'Pagado', 'Falta'];
    final data = <List<String>>[];
    double tot = 0, paid = 0, gas = 0, gasPaid = 0;
    for (final r in rows) {
      final t = _n(r['invoice_total']), p = _n(r['invoice_paid']), g = _n(r['expenses_total']), gp = _n(r['expenses_paid']);
      tot += t;
      paid += p;
      gas += g;
      gasPaid += gp;
      data.add([
        '${r['id']}',
        '${r['supplier_name'] ?? ''}',
        '${r['invoice_number'] ?? ''}',
        _status['${r['status']}'] ?? '${r['status']}',
        '${_n(r['units']).toInt()}',
        _m(t),
        _m(p),
        _m((t - p) < 0 ? 0 : t - p),
        _m(g),
        _m(gp),
        _m((g - gp) < 0 ? 0 : g - gp),
      ]);
    }
    data.add(['', 'TOTAL (${rows.length})', '', '', '', _m(tot), _m(paid), _m(tot - paid), _m(gas), _m(gasPaid), _m(gas - gasPaid)]);
    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.letter.landscape,
        margin: const pw.EdgeInsets.all(24),
        header: (_) => pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
          pw.Text('IMPORTACIONES', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 15)),
          pw.Text('$subtitle  ·  ${_dateFmt.format(DateTime.now())}', style: const pw.TextStyle(fontSize: 9)),
          pw.SizedBox(height: 8),
        ]),
        build: (_) => [
          pw.TableHelper.fromTextArray(
            headers: head,
            data: data,
            headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 8.5),
            cellStyle: const pw.TextStyle(fontSize: 8.5),
            headerDecoration: const pw.BoxDecoration(color: PdfColors.grey300),
            cellAlignments: {for (var i = 4; i < head.length; i++) i: pw.Alignment.centerRight},
          ),
        ],
      ),
    );
    return pdf.save();
  }

  static String listCsv(List<Map<String, dynamic>> rows) {
    final out = <List<dynamic>>[
      ['N°', 'Proveedor', 'Factura', 'Estatus', 'Seguimiento', 'Unidades', 'Factura USD', 'Pagado proveedor', 'Falta proveedor', 'Gastos USD', 'Gastos pagados', 'Gastos por pagar'],
    ];
    for (final r in rows) {
      final t = _n(r['invoice_total']), p = _n(r['invoice_paid']), g = _n(r['expenses_total']), gp = _n(r['expenses_paid']);
      out.add([r['id'], r['supplier_name'] ?? '', r['invoice_number'] ?? '', _status['${r['status']}'] ?? r['status'], r['tracking_number'] ?? '', _n(r['units']).toInt(), t.toStringAsFixed(2), p.toStringAsFixed(2), (t - p).toStringAsFixed(2), g.toStringAsFixed(2), gp.toStringAsFixed(2), (g - gp).toStringAsFixed(2)]);
    }
    return const ListToCsvConverter().convert(out);
  }

  // ───────── detalle de una importación ─────────

  static Future<Uint8List> detailPdf(Map<String, dynamic> d) async {
    final im = Map<String, dynamic>.from(d['import'] as Map);
    final items = [for (final x in (d['items'] as List)) Map<String, dynamic>.from(x as Map)];
    final exps = groupBySameConcept([for (final x in (d['expenses'] as List)) Map<String, dynamic>.from(x as Map)], (e) => e['type_name']);
    final pays = [for (final x in (d['payments'] as List)) Map<String, dynamic>.from(x as Map)];
    final trace = _payTrace(d);
    final invTotal = items.fold<double>(0, (s, i) => s + _n(i['quantity']) * _n(i['unit_cost']));
    final invPaid = pays.where((p) => p['expense_id'] == null && p['voided'] != true).fold<double>(0, (s, p) => s + _n(p['amount_usd']));
    final expUsd = exps.fold<double>(0, (s, e) => s + _n(e['usd_value']));
    final expPaid = exps.fold<double>(0, (s, e) => s + _n(e['paid']));
    final units = items.fold<int>(0, (s, i) => s + _n(i['quantity']).toInt());
    final pdf = newPdfDoc();
    pw.Widget title(String t) => pw.Padding(padding: const pw.EdgeInsets.only(top: 12, bottom: 4), child: pw.Text(t, style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 11)));
    pw.Widget table(List<String> h, List<List<String>> rows, {int rightFrom = 1, Map<int, pw.TableColumnWidth>? widths}) => pw.TableHelper.fromTextArray(
          headers: h,
          data: rows,
          headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 8.5),
          cellStyle: const pw.TextStyle(fontSize: 8.5),
          headerDecoration: const pw.BoxDecoration(color: PdfColors.grey300),
          cellAlignments: {for (var i = rightFrom; i < h.length; i++) i: pw.Alignment.centerRight},
          columnWidths: widths,
        );
    // totales (en dólares) que se muestran debajo de cada tabla
    final payInv = pays.where((p) => p['expense_id'] == null && p['voided'] != true).fold<double>(0, (t, p) => t + _n(p['amount_usd']));
    final payExp = pays.where((p) => p['expense_id'] != null && p['voided'] != true).fold<double>(0, (t, p) => t + _n(p['amount_usd']));
    final boxesAll = _boxesTotal(items);
    // Hoja carta: cada bloque (título + tabla + totales) viaja entero; si no cabe en lo que queda de la hoja, pasa completo a la siguiente.
    // (Un bloque muy largo, de más de 14 renglones, sí se puede partir entre hojas.)
    pw.Widget block(bool keep, List<pw.Widget> kids) {
      final col = pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: kids);
      return keep ? pw.Inseparable(child: col) : col; // Inseparable: se queda en una sola hoja; si no cabe, pasa entero a la siguiente
    }
    pw.Widget totals(List<String> lines) => pw.Container(
          margin: const pw.EdgeInsets.only(top: 4),
          padding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 5),
          decoration: pw.BoxDecoration(color: PdfColors.grey200, border: pw.Border.all(color: PdfColors.grey600)),
          child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [for (final l in lines) pw.Text(l, style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9.5))]),
        );
    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.letter,
        margin: const pw.EdgeInsets.all(28),
        build: (_) => [
          pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, children: [
            pw.Text('IMPORTACION N° ${im['id']}', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 15)),
            pw.Text(_status['${im['status']}'] ?? '${im['status']}', style: pw.TextStyle(fontWeight: pw.FontWeight.bold)),
          ]),
          pw.SizedBox(height: 4),
          pw.Text('Proveedor: ${im['supplier_name'] ?? ''}${((im['invoice_number'] as String?) ?? '').isEmpty ? '' : '   ·   Factura ${im['invoice_number']}'}', style: const pw.TextStyle(fontSize: 10)),
          pw.Text(
            [
              if (((im['tracking_number'] as String?) ?? '').isNotEmpty) 'Seguimiento: ${im['tracking_carrier'] ?? ''} ${im['tracking_number']}',
              if (im['expected_date'] != null) 'Llegada estimada: ${_d(im['expected_date'])}',
              if (im['received_at'] != null) 'Recibida: ${_d(im['received_at'])}',
              'Emitido: ${_dateFmt.format(DateTime.now())}',
            ].join('   ·   '),
            style: const pw.TextStyle(fontSize: 9),
          ),
          pw.Divider(),
          if (im['invoice_currency'] == 'COP' && _n(im['invoice_rate']) > 0)
            pw.Text('Factura en pesos: COP ${NumberFormat('#,##0', 'es').format(invTotal * _n(im['invoice_rate']))} cargada a tasa ${NumberFormat('#,##0.##', 'es').format(_n(im['invoice_rate']))} (pesos por \$1)', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 10)),
          pw.Text('Factura ${_m(invTotal)}   ·   pagado ${_m(invPaid)}   ·   falta ${_m(invTotal - invPaid)}', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 10)),
          pw.Text('Gastos ${_m(expUsd)}   ·   pagado ${_m(expPaid)}   ·   falta ${_m((expUsd - expPaid) < 0 ? 0 : expUsd - expPaid)}', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 10)),
          if (units > 0 && _boxesTotal(items) > 0) pw.Text('Los gastos (${_m(expUsd)}) se reparten entre ${_boxesText(_boxesTotal(items))} cajas: ${_m(expUsd / _boxesTotal(items))} por caja en promedio.', style: const pw.TextStyle(fontSize: 9)),
          title('Productos'),
          table(
            ['SKU', 'Producto', 'Cajas', 'Costo x caja', 'Subtotal', 'Costo final x caja'],
            [
              for (final i in items)
                ['${i['sku'] ?? ''}', '${i['product_name'] ?? ''}', _boxed(i).qty, _m(_n(i['unit_cost']) * _boxed(i).f), _m(_n(i['quantity']) * _n(i['unit_cost'])), i['landed_unit_cost'] == null ? '' : _m(_n(i['landed_unit_cost']) * _boxed(i).f)],
            ],
            rightFrom: 2,
            widths: {0: const pw.FixedColumnWidth(62), 1: const pw.FlexColumnWidth(1), 2: const pw.FixedColumnWidth(40), 3: const pw.FixedColumnWidth(58), 4: const pw.FixedColumnWidth(82), 5: const pw.FixedColumnWidth(70)},
          ),
          totals([
            'TOTAL DE LA FACTURA: ${_m(invTotal)}',
            'TOTAL DE CAJAS: ${_boxesText(boxesAll)}   ·   TOTAL DE UNIDADES: ${NumberFormat.decimalPattern('es').format(units)}',
          ]),
          block(exps.length <= 14, [
          title('Gastos'),
          table(
            ['Gasto', 'A quien se paga', 'Monto', 'Equivale', 'Pagado', 'Falta'],
            [
              for (final e in exps)
                [
                  '${e['type_name']}',
                  '${e['payee'] ?? ''}',
                  _m(_n(e['amount']), '${e['currency']}'),
                  _m(_n(e['usd_value'])),
                  _m(_n(e['paid_native']), '${e['currency']}'),
                  _m((_n(e['amount']) - _n(e['paid_native'])) < 0 ? 0 : _n(e['amount']) - _n(e['paid_native']), '${e['currency']}'),
                ],
            ],
            rightFrom: 2,
            widths: {0: const pw.FlexColumnWidth(1.3), 1: const pw.FlexColumnWidth(1.3), 2: const pw.FixedColumnWidth(80), 3: const pw.FixedColumnWidth(70), 4: const pw.FixedColumnWidth(80), 5: const pw.FixedColumnWidth(80)},
          ),
          totals([
            'TOTAL DE GASTOS: ${_m(expUsd)}   ·   pagado ${_m(expPaid)}   ·   falta ${_m((expUsd - expPaid) < 0 ? 0 : expUsd - expPaid)}',
          ]),
          ]),
          block(pays.length <= 14, [
          title('Pagos'),
          table(
            ['Fecha', 'Concepto', 'Sale de', 'Monto', 'En dolares'],
            [
              for (final p in pays)
                [_d(p['paid_at']), '${p['expense_id'] == null ? 'Abono a la factura' : 'Pago de ${p['expense_name']}'}${p['voided'] == true ? ' (ANULADO)' : ''}${trace[(p['id'] as num).toInt()] == null ? '' : '\n${trace[(p['id'] as num).toInt()]}'}', '${p['label'] ?? ''}', _m(_n(p['amount']), '${p['currency']}'), _m(_n(p['amount_usd']))],
            ],
            rightFrom: 3,
            widths: {0: const pw.FixedColumnWidth(58), 1: const pw.FlexColumnWidth(1.4), 2: const pw.FlexColumnWidth(1.2), 3: const pw.FixedColumnWidth(96), 4: const pw.FixedColumnWidth(72)},
          ),
          totals([
            'TOTAL PAGADO: ${_m(payInv + payExp)}',
            'a la factura ${_m(payInv)}   ·   a los gastos ${_m(payExp)}',
          ]),
          ]),
        ],
      ),
    );
    return pdf.save();
  }

  static String detailCsv(Map<String, dynamic> d) {
    final im = Map<String, dynamic>.from(d['import'] as Map);
    final items = [for (final x in (d['items'] as List)) Map<String, dynamic>.from(x as Map)];
    final exps = groupBySameConcept([for (final x in (d['expenses'] as List)) Map<String, dynamic>.from(x as Map)], (e) => e['type_name']);
    final pays = [for (final x in (d['payments'] as List)) Map<String, dynamic>.from(x as Map)];
    final out = <List<dynamic>>[
      ['Importación', im['id'], 'Proveedor', im['supplier_name'] ?? '', 'Factura', im['invoice_number'] ?? '', 'Estatus', _status['${im['status']}'] ?? im['status'], 'Seguimiento', '${im['tracking_carrier'] ?? ''} ${im['tracking_number'] ?? ''}'.trim()],
      [],
      ['PRODUCTOS'],
      ['SKU', 'Producto', 'Cajas', 'Costo x caja', 'Subtotal', 'Costo final x caja'],
      for (final i in items) [i['sku'] ?? '', i['product_name'] ?? '', _boxed(i).qty, (_n(i['unit_cost']) * _boxed(i).f).toStringAsFixed(2), (_n(i['quantity']) * _n(i['unit_cost'])).toStringAsFixed(2), i['landed_unit_cost'] == null ? '' : (_n(i['landed_unit_cost']) * _boxed(i).f).toStringAsFixed(2)],
      ['', 'TOTAL DE LA FACTURA', '', '', items.fold<double>(0, (t, i) => t + _n(i['quantity']) * _n(i['unit_cost'])).toStringAsFixed(2), ''],
      ['', 'TOTAL DE CAJAS', _boxesText(_boxesTotal(items)), '', '', ''],
      ['', 'TOTAL DE UNIDADES', items.fold<int>(0, (t, i) => t + _n(i['quantity']).toInt()), '', '', ''],
      [],
      ['GASTOS'],
      ['Gasto', 'A quién se paga', 'Moneda', 'Monto', 'Tasa', 'Equivale USD', 'Pagado', 'Falta'],
      for (final e in exps) [e['type_name'], e['payee'] ?? '', e['currency'], _n(e['amount']).toStringAsFixed(2), e['rate'] ?? '', _n(e['usd_value']).toStringAsFixed(2), _n(e['paid_native']).toStringAsFixed(2), (_n(e['amount']) - _n(e['paid_native'])).toStringAsFixed(2)],
      ['TOTAL DE GASTOS (USD)', '', '', '', '', exps.fold<double>(0, (t, e) => t + _n(e['usd_value'])).toStringAsFixed(2), exps.fold<double>(0, (t, e) => t + _n(e['paid'])).toStringAsFixed(2), ''],
      [],
      ['PAGOS'],
      ['Fecha', 'Concepto', 'Sale de', 'Moneda', 'Monto', 'Tasa', 'USD', 'Anulado'],
      for (final p in pays) [_d(p['paid_at']), p['expense_id'] == null ? 'Abono a la factura' : 'Pago de ${p['expense_name']}', p['label'] ?? '', p['currency'], _n(p['amount']).toStringAsFixed(2), p['rate'] ?? '', _n(p['amount_usd']).toStringAsFixed(2), p['voided'] == true ? 'sí' : ''],
      ['TOTAL PAGADO (USD)', '', '', '', '', '', pays.where((p) => p['voided'] != true).fold<double>(0, (t, p) => t + _n(p['amount_usd'])).toStringAsFixed(2), ''],
    ];
    return const ListToCsvConverter().convert(out);
  }

  // ───────── comprobante de la carga (prefactura) ─────────

  /// Filas del comprobante: costo del proveedor y costo + gastos (el que lleva el producto al recibirse; antes de recibir, estimado).
  /// Unidades por caja de un renglón (1 si no tiene caja).
  static int _upb(Map<String, dynamic> i) {
    final u = _n(i['units_per_box']).toInt();
    return u < 1 ? 1 : u;
  }

  /// Total de cajas de los renglones (unidades ÷ unidades por caja).
  static double _boxesTotal(List items) => items.fold<double>(0, (t, x) {
        final m = Map<String, dynamic>.from(x as Map);
        return t + _n(m['quantity']) / _upb(m);
      });

  static String _boxesText(double b) => b == b.roundToDouble() ? '${b.toInt()}' : b.toStringAsFixed(1);

  /// Cantidad y factor del renglón en cajas; si las unidades no cuadran en cajas exactas, se dejan en unidades (factor 1).
  static ({String qty, int f}) _boxed(Map<String, dynamic> i) {
    final q = _n(i['quantity']).toInt(), u = _upb(i);
    if (u > 1 && q % u != 0) return (qty: '$q u', f: 1);
    return (qty: '${q ~/ u}', f: u);
  }

  static ({List<List<String>> rows, List<List<dynamic>> raw, double invoice, double withExpenses, double expenses, double extra, int units}) _loadRows(Map<String, dynamic> d) {
    final items = [for (final x in (d['items'] as List)) Map<String, dynamic>.from(x as Map)];
    final exps = [for (final x in (d['expenses'] as List)) Map<String, dynamic>.from(x as Map)];
    final units = items.fold<int>(0, (s, i) => s + _n(i['quantity']).toInt());
    final expUsd = exps.fold<double>(0, (s, e) => s + _n(e['usd_value']));
    final extra = units > 0 ? expUsd / units : 0.0;
    var invoice = 0.0, withExp = 0.0;
    final rows = <List<String>>[];
    final raw = <List<dynamic>>[];
    for (final i in items) {
      final q = _n(i['quantity']), cost = _n(i['unit_cost']);
      final landed = i['landed_unit_cost'] == null ? cost + extra : _n(i['landed_unit_cost']);
      invoice += q * cost;
      withExp += q * landed;
      final bx = _boxed(i);
      rows.add(['${i['sku'] ?? ''}', '${i['product_name'] ?? ''}', bx.qty, _m(cost * bx.f), _m(landed * bx.f), _m(q * cost), _m(q * landed)]);
      raw.add([i['sku'] ?? '', i['product_name'] ?? '', bx.qty, (cost * bx.f).toStringAsFixed(2), (landed * bx.f).toStringAsFixed(2), (q * cost).toStringAsFixed(2), (q * landed).toStringAsFixed(2)]);
    }
    return (rows: rows, raw: raw, invoice: invoice, withExpenses: withExp, expenses: expUsd, extra: extra, units: units);
  }

  /// Comprobante de la carga de la prefactura: código, producto, cantidad, costo, costo + gastos y totales.
  /// El total de la factura (lo que cobra el proveedor) va aparte de los gastos, que se reparten para calcular el costo.
  static Future<Uint8List> loadReceiptPdf(Map<String, dynamic> d) async {
    final im = Map<String, dynamic>.from(d['import'] as Map);
    final r = _loadRows(d);
    final pdf = newPdfDoc();
    final bold = pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 10);
    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.letter.landscape,
        margin: const pw.EdgeInsets.all(28),
        build: (_) => [
          pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, children: [
            pw.Text('COMPROBANTE DE CARGA · IMPORTACION N° ${im['id']}', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 15)),
            pw.Text(_status['${im['status']}'] ?? '${im['status']}', style: pw.TextStyle(fontWeight: pw.FontWeight.bold)),
          ]),
          pw.SizedBox(height: 4),
          pw.Text('Proveedor: ${im['supplier_name'] ?? ''}${((im['invoice_number'] as String?) ?? '').isEmpty ? '' : '   ·   Factura ${im['invoice_number']}'}', style: const pw.TextStyle(fontSize: 10)),
          pw.Text('Cargada: ${_d(im['created_at'])}   ·   Emitido: ${_dateFmt.format(DateTime.now())}', style: const pw.TextStyle(fontSize: 9)),
          pw.SizedBox(height: 10),
          pw.TableHelper.fromTextArray(
            headers: const ['Código', 'Producto', 'Cajas', 'Costo x caja', 'Costo + gastos x caja', 'Total factura', 'Total con gastos'],
            data: r.rows,
            headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 8.5),
            cellStyle: const pw.TextStyle(fontSize: 8.5),
            headerDecoration: const pw.BoxDecoration(color: PdfColors.grey300),
            // columnas del ancho justo de su contenido (el código y el nombre más largo mandan)
            defaultColumnWidth: const pw.IntrinsicColumnWidth(),
            cellPadding: const pw.EdgeInsets.symmetric(horizontal: 5, vertical: 3),
            cellAlignments: {for (var i = 2; i < 7; i++) i: pw.Alignment.centerRight},
          ),
          pw.SizedBox(height: 10),
          pw.Container(
            padding: const pw.EdgeInsets.all(8),
            decoration: pw.BoxDecoration(border: pw.Border.all(color: PdfColors.grey600)),
            child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
              pw.Text('TOTAL DE LA FACTURA DEL PROVEEDOR: ${_m(r.invoice)}   (${_boxesText(_boxesTotal(d['items'] as List))} cajas)', style: bold),
            ]),
          ),
        ],
      ),
    );
    return pdf.save();
  }

  static String loadReceiptCsv(Map<String, dynamic> d) {
    final im = Map<String, dynamic>.from(d['import'] as Map);
    final r = _loadRows(d);
    final out = <List<dynamic>>[
      ['Comprobante de carga', 'Importación', im['id'], 'Proveedor', im['supplier_name'] ?? '', 'Factura', im['invoice_number'] ?? '', 'Estatus', _status['${im['status']}'] ?? im['status']],
      [],
      ['Código', 'Producto', 'Cajas', 'Costo x caja', 'Costo + gastos x caja', 'Total factura', 'Total con gastos'],
      ...r.raw,
      ['', 'TOTAL DE LA FACTURA', _boxesText(_boxesTotal(d['items'] as List)), '', '', r.invoice.toStringAsFixed(2), r.withExpenses.toStringAsFixed(2)],
    ];
    return const ListToCsvConverter().convert(out);
  }

  // ───────── comprobante de gastos ─────────

  static Future<Uint8List> expensesReceiptPdf(Map<String, dynamic> d) async {
    final im = Map<String, dynamic>.from(d['import'] as Map);
    final exps = groupBySameConcept([for (final x in (d['expenses'] as List)) Map<String, dynamic>.from(x as Map)], (e) => e['type_name']);
    final r = _loadRows(d);
    final paid = exps.fold<double>(0, (s, e) => s + _n(e['paid']));
    final pdf = newPdfDoc();
    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.letter.landscape,
        margin: const pw.EdgeInsets.all(28),
        build: (_) => [
          pw.Text('COMPROBANTE DE GASTOS · IMPORTACION N° ${im['id']}', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 15)),
          pw.SizedBox(height: 4),
          pw.Text('Estos gastos no forman parte de la factura del proveedor${((im['invoice_number'] as String?) ?? '').isEmpty ? '' : ' (Factura ${im['invoice_number']})'}. Se reparten entre las cajas para calcular el costo.', style: const pw.TextStyle(fontSize: 10)),
          pw.Text('Proveedor: ${im['supplier_name'] ?? ''}   ·   Emitido: ${_dateFmt.format(DateTime.now())}', style: const pw.TextStyle(fontSize: 9)),
          pw.SizedBox(height: 10),
          if (exps.isEmpty)
            pw.Text('Sin gastos cargados.')
          else
            pw.TableHelper.fromTextArray(
              headers: const ['Gasto', 'A quien se paga', 'Monto', 'Equivale en dólares', 'Pagado', 'Falta'],
              data: [
                for (final e in exps)
                  [
                    '${e['type_name']}',
                    '${e['payee'] ?? ''}',
                    _m(_n(e['amount']), '${e['currency']}'),
                    _m(_n(e['usd_value'])),
                    _m(_n(e['paid_native']), '${e['currency']}'),
                    _m((_n(e['amount']) - _n(e['paid_native'])) < 0 ? 0 : _n(e['amount']) - _n(e['paid_native']), '${e['currency']}'),
                  ],
              ],
              headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 8.5),
              cellStyle: const pw.TextStyle(fontSize: 8.5),
              headerDecoration: const pw.BoxDecoration(color: PdfColors.grey300),
              defaultColumnWidth: const pw.IntrinsicColumnWidth(),
              cellPadding: const pw.EdgeInsets.symmetric(horizontal: 5, vertical: 3),
              cellAlignments: {for (var i = 2; i < 6; i++) i: pw.Alignment.centerRight},
            ),
          pw.SizedBox(height: 8),
          pw.Text('TOTAL DE GASTOS: ${_m(r.expenses)}   ·   pagado ${_m(paid)}   ·   falta ${_m((r.expenses - paid) < 0 ? 0 : r.expenses - paid)}', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 10)),
          pw.Text('Los gastos se reparten entre ${_boxesText(_boxesTotal(d['items'] as List))} cajas: ${_boxesTotal(d['items'] as List) > 0 ? _m(r.expenses / _boxesTotal(d['items'] as List)) : _m(0)} por caja en promedio.', style: const pw.TextStyle(fontSize: 9.5)),
        ],
      ),
    );
    return pdf.save();
  }

  static String expensesReceiptCsv(Map<String, dynamic> d) {
    final im = Map<String, dynamic>.from(d['import'] as Map);
    final exps = groupBySameConcept([for (final x in (d['expenses'] as List)) Map<String, dynamic>.from(x as Map)], (e) => e['type_name']);
    final r = _loadRows(d);
    final out = <List<dynamic>>[
      ['Comprobante de gastos', 'Importación', im['id'], 'Proveedor', im['supplier_name'] ?? '', 'Factura', im['invoice_number'] ?? ''],
      [],
      ['Gasto', 'A quién se paga', 'Moneda', 'Monto', 'Equivale USD', 'Pagado', 'Falta'],
      for (final e in exps) [e['type_name'], e['payee'] ?? '', e['currency'], _n(e['amount']).toStringAsFixed(2), _n(e['usd_value']).toStringAsFixed(2), _n(e['paid_native']).toStringAsFixed(2), (_n(e['amount']) - _n(e['paid_native'])).toStringAsFixed(2)],
      ['Total de gastos', '', '', '', r.expenses.toStringAsFixed(2)],
      ['Gasto por unidad', '', '', '', r.extra.toStringAsFixed(4)],
    ];
    return const ListToCsvConverter().convert(out);
  }

  // ───────── comprobante de pagos ─────────

  /// Qué pasó con cada pago (anulado, modificado, o el que lo reemplaza), con el motivo, tomado del historial de la importación.
  static Map<int, String> _payTrace(Map<String, dynamic> d) {
    final pays = {for (final x in (d['payments'] as List? ?? const [])) (x['id'] as num).toInt(): Map<String, dynamic>.from(x as Map)};
    final out = <int, String>{};
    String why(Map det) {
      final r = '${det['reason'] ?? ''}'.trim();
      return r.isEmpty ? '' : ' · Motivo: $r';
    }
    for (final l in (d['log'] as List? ?? const [])) {
      final det = l['detail'];
      if (det is! Map) continue;
      if (l['kind'] == 'payment_void') {
        final id = (det['payment'] as num?)?.toInt();
        if (id != null) out[id] = 'Anulado el ${_d(l['created_at'])}${why(det)}';
      } else if (l['kind'] == 'payment_edit') {
        final old = (det['old_payment'] as num?)?.toInt();
        final news = <int>[
          for (final x in (det['parts'] as List? ?? const [])) if (x is Map && x['payment'] != null) (x['payment'] as num).toInt(),
          if (det['parts'] == null && det['new_payment'] != null) (det['new_payment'] as num).toInt(),
        ];
        if (old == null) continue;
        out[old] = 'Modificado el ${_d(l['created_at'])}${why(det)}';
        final oldLabel = '${pays[old]?['label'] ?? 'pago anterior'}';
        for (final n in news) {
          out[n] = 'Reemplaza a "$oldLabel" (${_m(_n(pays[old]?['amount_usd']))})${why(det)}';
        }
      }
    }
    return out;
  }

  static Future<Uint8List> paymentsReceiptPdf(Map<String, dynamic> d) async {
    final im = Map<String, dynamic>.from(d['import'] as Map);
    final items = [for (final x in (d['items'] as List)) Map<String, dynamic>.from(x as Map)];
    final exps = [for (final x in (d['expenses'] as List)) Map<String, dynamic>.from(x as Map)];
    final pays = [for (final x in (d['payments'] as List)) Map<String, dynamic>.from(x as Map)]..sort((a, b) => '${a['paid_at']}${a['id']}'.compareTo('${b['paid_at']}${b['id']}'));
    final invTotal = items.fold<double>(0, (s, i) => s + _n(i['quantity']) * _n(i['unit_cost']));
    final valid = pays.where((p) => p['voided'] != true).toList();
    final invPaid = valid.where((p) => p['expense_id'] == null).fold<double>(0, (s, p) => s + _n(p['amount_usd']));
    final expUsd = exps.fold<double>(0, (s, e) => s + _n(e['usd_value']));
    final expPaid = exps.fold<double>(0, (s, e) => s + _n(e['paid']));
    final totalPaid = valid.fold<double>(0, (s, p) => s + _n(p['amount_usd']));
    final tracePay = _payTrace(d);
    final pdf = newPdfDoc();
    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.letter.landscape,
        margin: const pw.EdgeInsets.all(28),
        build: (_) => [
          pw.Text('COMPROBANTE DE PAGOS · IMPORTACION N° ${im['id']}', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 15)),
          pw.SizedBox(height: 4),
          pw.Text('Proveedor: ${im['supplier_name'] ?? ''}${((im['invoice_number'] as String?) ?? '').isEmpty ? '' : '   ·   Factura ${im['invoice_number']}'}   ·   Emitido: ${_dateFmt.format(DateTime.now())}', style: const pw.TextStyle(fontSize: 10)),
          pw.SizedBox(height: 10),
          pw.TableHelper.fromTextArray(
            headers: const ['Fecha', 'Concepto', 'Sale de', 'Monto', 'Tasa', 'En dólares', 'Estado', 'Comprobantes'],
            data: [
              for (final p in pays)
                [
                  _d(p['paid_at']),
                  '${p['expense_id'] == null ? 'Abono a la factura' : 'Pago de ${p['expense_name']}'}${((p['note'] as String?) ?? '').isEmpty ? '' : ' (${p['note']})'}${tracePay[(p['id'] as num).toInt()] == null ? '' : '\n${tracePay[(p['id'] as num).toInt()]}'}',
                  '${p['label'] ?? ''}',
                  // un pago en USD puede traer anotado a qué tasa se convirtió en pesos (ej. Zelle que el
                  // proveedor cambia a su moneda local), aunque el abono en sí quede registrado en dólares.
                  '${_m(_n(p['amount']), '${p['currency']}')}${p['currency'] == 'USD' && p['cop_note_amount'] != null ? '\n≈ ${_m(_n(p['cop_note_amount']), 'COP')}' : ''}',
                  p['currency'] != 'USD' ? (p['rate'] == null ? '' : '${_n(p['rate'])}') : (p['cop_note_rate'] == null ? '' : '${_n(p['cop_note_rate'])}'),
                  _m(_n(p['amount_usd'])),
                  p['voided'] == true ? 'ANULADO' : 'Vigente',
                  '${((p['receipts'] as List?) ?? const []).length} adjunto(s)',
                ],
            ],
            headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 8.5),
            cellStyle: const pw.TextStyle(fontSize: 8.5),
            headerDecoration: const pw.BoxDecoration(color: PdfColors.grey300),
            // anchos fijos para Fecha/Monto/Tasa/En dólares/Estado/Comprobantes y el resto repartido entre
            // Concepto y Sale de: con IntrinsicColumnWidth, un texto largo en "Sale de" (como la nota de un
            // saldo a favor) se llevaba casi todo el ancho y partía "Fecha"/"Estado" letra por letra.
            columnWidths: {
              0: const pw.FixedColumnWidth(50),
              1: const pw.FlexColumnWidth(1.6),
              2: const pw.FlexColumnWidth(1.3),
              3: const pw.FixedColumnWidth(60),
              4: const pw.FixedColumnWidth(38),
              5: const pw.FixedColumnWidth(60),
              6: const pw.FixedColumnWidth(44),
              7: const pw.FixedColumnWidth(58),
            },
            cellAlignments: {3: pw.Alignment.centerRight, 4: pw.Alignment.centerRight, 5: pw.Alignment.centerRight},
          ),
          pw.SizedBox(height: 10),
          pw.Text('TOTAL PAGADO (pagos vigentes): ${_m(totalPaid)}', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 10)),
          pw.SizedBox(height: 6),
          pw.Text('Factura del proveedor: total ${_m(invTotal)}   ·   pagado ${_m(invPaid)}   ·   falta ${_m((invTotal - invPaid) < 0 ? 0 : invTotal - invPaid)}', style: const pw.TextStyle(fontSize: 9.5)),
          pw.Text('Gastos de la importación: total ${_m(expUsd)}   ·   pagado ${_m(expPaid)}   ·   falta ${_m((expUsd - expPaid) < 0 ? 0 : expUsd - expPaid)}', style: const pw.TextStyle(fontSize: 9.5)),
        ],
      ),
    );
    return pdf.save();
  }

  static String paymentsReceiptCsv(Map<String, dynamic> d) {
    final im = Map<String, dynamic>.from(d['import'] as Map);
    final pays = [for (final x in (d['payments'] as List)) Map<String, dynamic>.from(x as Map)]..sort((a, b) => '${a['paid_at']}${a['id']}'.compareTo('${b['paid_at']}${b['id']}'));
    final valid = pays.where((p) => p['voided'] != true);
    final traceCsv = _payTrace(d);
    final out = <List<dynamic>>[
      ['Comprobante de pagos', 'Importación', im['id'], 'Proveedor', im['supplier_name'] ?? '', 'Factura', im['invoice_number'] ?? ''],
      [],
      ['Fecha', 'Concepto', 'Sale de', 'Moneda', 'Monto', 'Tasa', 'USD', 'Monto en pesos', 'Estado', 'Nota', 'Comprobantes'],
      for (final p in pays)
        [
          _d(p['paid_at']),
          p['expense_id'] == null ? 'Abono a la factura' : 'Pago de ${p['expense_name']}',
          p['label'] ?? '',
          p['currency'],
          _n(p['amount']).toStringAsFixed(2),
          p['currency'] != 'USD' ? (p['rate'] ?? '') : (p['cop_note_rate'] ?? ''),
          _n(p['amount_usd']).toStringAsFixed(2),
          p['currency'] == 'USD' && p['cop_note_amount'] != null ? _n(p['cop_note_amount']).toStringAsFixed(2) : '',
          p['voided'] == true ? 'Anulado' : 'Vigente',
          [if (((p['note'] as String?) ?? '').isNotEmpty) p['note'], if (traceCsv[(p['id'] as num).toInt()] != null) traceCsv[(p['id'] as num).toInt()]].join(' · '),
          ((p['receipts'] as List?) ?? const []).join(' '),
        ],
      ['Total pagado (vigentes)', '', '', '', '', '', valid.fold<double>(0, (s, p) => s + _n(p['amount_usd'])).toStringAsFixed(2)],
    ];
    return const ListToCsvConverter().convert(out);
  }

  // ───────── hoja de opciones ─────────

  /// Hoja "Imprimir / Exportar": imprimir, compartir en PDF o bajar a Excel (CSV).
  static Future<void> showSheet(
    BuildContext context, {
    required String title,
    required String filename,
    required Future<Uint8List> Function() pdf,
    required String Function() csv,
  }) {
    return showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) {
        Future<void> run(Future<void> Function() a) async {
          Navigator.pop(ctx);
          try {
            await a();
          } catch (_) {
            if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No se pudo completar la acción')));
          }
        }

        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
              const SizedBox(height: 8),
              ListTile(
                leading: const Icon(Icons.print_rounded),
                title: const Text('Imprimir'),
                onTap: () => run(() async {
                  final b = await pdf();
                  await Printing.layoutPdf(onLayout: (_) async => b, name: title);
                }),
              ),
              ListTile(
                leading: const Icon(Icons.picture_as_pdf_rounded),
                title: const Text('Descargar o compartir PDF'),
                onTap: () => run(() async {
                  final b = await pdf();
                  await Printing.sharePdf(bytes: b, filename: '$filename.pdf');
                }),
              ),
              ListTile(
                leading: const Icon(Icons.table_chart_rounded),
                title: const Text('Exportar a Excel (CSV)'),
                onTap: () => run(() async {
                  await saveBytes(csvBytes(csv()), '$filename.csv', 'text/csv');
                }),
              ),
            ]),
          ),
        );
      },
    );
  }
}
