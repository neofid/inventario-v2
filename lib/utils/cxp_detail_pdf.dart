import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import '../models/cuenta_por_pagar.dart';
import '../services/supabase_service.dart';
import 'pdf_doc.dart';

/// Imprime el detalle completo de UNA cuenta por pagar: su número de factura, los productos (si es una importación), el total,
/// los abonos a la factura, los pagos de gastos descontados y los gastos de la importación con sus pagos, y el saldo.
Future<void> printCppDetail(BuildContext context, CuentaPorPagar c) async {
  final messenger = ScaffoldMessenger.of(context);
  try {
    final pid = c.purchaseId ?? '';
    List<_Item> items = [];
    List<_ExpPay> expPays = [];
    String? importLabel;
    double? invRate; // tasa (pesos por dólar) de una factura en pesos
    if (pid.startsWith('imp-')) {
      final impId = int.tryParse(pid.substring(4));
      final d = impId == null ? null : await SupabaseService.getImport(impId);
      if (d != null) {
        importLabel = 'Importación N°$impId';
        items = [
          for (final x in (d['items'] as List? ?? const []))
            _Item('${(x as Map)['sku'] ?? ''}', '${x['product_name'] ?? ''}', (x['quantity'] as num?)?.toInt() ?? 0, (x['unit_cost'] as num?)?.toDouble() ?? 0, upb: (x['units_per_box'] as num?)?.toInt() ?? 1)
        ];
        // factura en pesos: se deja a la vista el monto original y la tasa a la que quedó anclada
        final im = d['import'] as Map?;
        final rate = (im?['invoice_rate'] as num?)?.toDouble();
        if (im?['invoice_currency'] == 'COP' && rate != null && rate > 0) {
          invRate = rate;
          final usd = items.fold<double>(0, (s, i) => s + i.qty * i.cost);
          importLabel = '$importLabel  ·  Factura en pesos: COP ${NumberFormat('#,##0', 'es').format(usd * rate)} cargada a tasa ${NumberFormat('#,##0.##', 'es').format(rate)}';
        }
        final payments = [for (final x in (d['payments'] as List? ?? const [])) Map<String, dynamic>.from(x as Map)];
        for (final e in (d['expenses'] as List? ?? const [])) {
          final ex = Map<String, dynamic>.from(e as Map);
          final id = (ex['id'] as num).toInt();
          final pays = payments.where((x) => (x['expense_id'] as num?)?.toInt() == id && x['voided'] != true).toList();
          expPays.add(_ExpPay(
            '${ex['type_name'] ?? 'Gasto'}',
            '${ex['payee'] ?? ''}',
            (ex['usd_value'] as num?)?.toDouble() ?? 0,
            [for (final x in pays) (DateTime.tryParse('${x['paid_at']}') ?? DateTime.now(), '${x['label'] ?? ''}', (x['amount_usd'] as num?)?.toDouble() ?? 0)],
          ));
        }
      }
    }
    final bytes = await _build(c, importLabel, items, expPays, invRate);
    await Printing.layoutPdf(onLayout: (_) async => bytes, name: 'Detalle ${c.invoiceNumber ?? c.supplierName ?? ''}');
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text('No se pudo preparar la impresión: $e')));
  }
}

class _Item {
  final String sku;
  final String name;
  final int qty;
  final double cost;
  final int upb;
  _Item(this.sku, this.name, this.qty, this.cost, {int upb = 1}) : upb = upb < 1 ? 1 : upb;

  /// Se muestra en cajas si las unidades cuadran en cajas exactas; si no, en unidades.
  bool get boxed => upb > 1 && qty % upb == 0;
  int get factor => boxed || upb == 1 ? upb : 1;
  String get qtyText => upb > 1 && !boxed ? '$qty u' : '${qty ~/ upb}';
}

class _ExpPay {
  final String type;
  final String payee;
  final double total;
  final List<(DateTime, String, double)> pays;
  _ExpPay(this.type, this.payee, this.total, this.pays);
}

final _m = NumberFormat('#,##0.00', 'es');
final _d = DateFormat('dd/MM/yyyy');
String _money(double v) => '\$${_m.format(v)}';

final _cop = NumberFormat('#,##0.00', 'es');
String _pesos(double v) => 'COP ${_cop.format(v)}';

/// Pesos y tasa que dice el detalle de un abono («… · COP 99.800.999,11 a tasa 3.039,97»), si los trae.
({double cop, double rate})? _copFromNote(String? note) {
  if (note == null) return null;
  final m = RegExp(r'COP\s*([\d\.]+(?:,\d+)?)\s*a tasa\s*([\d\.]+(?:,\d+)?)').firstMatch(note);
  if (m == null) return null;
  double p(String s) => double.tryParse(s.replaceAll('.', '').replaceAll(',', '.')) ?? 0;
  final cop = p(m.group(1)!), rate = p(m.group(2)!);
  return cop > 0 && rate > 0 ? (cop: cop, rate: rate) : null;
}

Future<Uint8List> _build(CuentaPorPagar c, String? importLabel, List<_Item> items, List<_ExpPay> expPays, double? invRate) async {
  final doc = newPdfDoc();
  const head = PdfColors.grey200;
  final bold = pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9);
  const small = pw.TextStyle(fontSize: 9);
  const dateW = 66.0; // ancho para que la fecha no se parta en dos líneas
  const moneyW = 74.0;

  final facturaAbonos = c.abonos.where((a) => a.kind != 'gasto').toList();
  final gastoAbonos = c.abonos.where((a) => a.kind == 'gasto').toList();
  final abonado = facturaAbonos.fold<double>(0, (s, a) => s + a.amount);
  final gastosDesc = gastoAbonos.fold<double>(0, (s, a) => s + a.amount);
  final saldo = c.totalAmount - abonado - gastosDesc;
  final expTotal = expPays.fold<double>(0, (s, e) => s + e.total);
  final expPaid = expPays.fold<double>(0, (s, e) => s + e.pays.fold<double>(0, (t, p) => t + p.$3));

  // pesos de un abono: los de su detalle (con su propia tasa) o, si no los trae, los dólares a la tasa de la factura
  ({double cop, double rate}) copOf(dynamic a) =>
      _copFromNote(a.notes as String?) ?? (cop: (a.amount as double) * (invRate ?? 0), rate: invRate ?? 0);
  final totalCop = invRate == null ? 0.0 : c.totalAmount * invRate;
  final copPaid = invRate == null ? 0.0 : facturaAbonos.fold<double>(0, (s, a) => s + copOf(a).cop);

  pw.Widget payTable(List<dynamic> rows, {required String title, bool cop = false}) {
    return pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
      pw.SizedBox(height: 8),
      pw.Text(title, style: bold),
      pw.SizedBox(height: 2),
      if (rows.isEmpty)
        pw.Text('Sin registros.', style: small)
      else if (cop && invRate != null)
        pw.TableHelper.fromTextArray(
          headers: ['Fecha', 'Detalle', 'Tasa', 'Pesos (COP)', 'Monto USD'],
          data: [
            for (final a in rows)
              [
                _d.format(a.paymentDate as DateTime),
                (a.notes ?? '') as String,
                _cop.format(copOf(a).rate),
                _cop.format(copOf(a).cop),
                _money(a.amount as double),
              ]
          ],
          headerStyle: bold,
          headerDecoration: const pw.BoxDecoration(color: head),
          cellStyle: small,
          cellAlignments: {0: pw.Alignment.centerLeft, 1: pw.Alignment.centerLeft, 2: pw.Alignment.centerRight, 3: pw.Alignment.centerRight, 4: pw.Alignment.centerRight},
          columnWidths: {0: const pw.FixedColumnWidth(dateW), 1: const pw.FlexColumnWidth(1), 2: const pw.FixedColumnWidth(58), 3: const pw.FixedColumnWidth(92), 4: const pw.FixedColumnWidth(moneyW)},
        )
      else
        pw.TableHelper.fromTextArray(
          headers: ['Fecha', 'Detalle', 'Monto'],
          data: [for (final a in rows) [_d.format(a.paymentDate as DateTime), (a.notes ?? '') as String, _money(a.amount as double)]],
          headerStyle: bold,
          headerDecoration: const pw.BoxDecoration(color: head),
          cellStyle: small,
          cellAlignments: {0: pw.Alignment.centerLeft, 1: pw.Alignment.centerLeft, 2: pw.Alignment.centerRight},
          columnWidths: {0: const pw.FixedColumnWidth(dateW), 1: const pw.FlexColumnWidth(1), 2: const pw.FixedColumnWidth(moneyW)},
        ),
    ]);
  }

  doc.addPage(pw.MultiPage(
    pageFormat: PdfPageFormat.letter,
    margin: const pw.EdgeInsets.all(32),
    header: (_) => pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
      pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
        pw.Expanded(child: pw.Text('Detalle de cuenta · ${c.supplierName ?? ''}', style: pw.TextStyle(fontSize: 14, fontWeight: pw.FontWeight.bold))),
        pw.SizedBox(width: 10),
        pw.Text(DateFormat('dd/MM/yyyy hh:mm a', 'es').format(DateTime.now()), style: small),
      ]),
      pw.SizedBox(height: 2),
      pw.Text('Factura: ${c.invoiceNumber ?? '—'}${importLabel == null ? '' : '  ·  $importLabel'}  ·  Emitida ${_d.format(c.issueDate)}', style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold)),
      pw.Divider(),
    ]),
    build: (_) => [
      if (items.isNotEmpty) ...[
        pw.SizedBox(height: 4),
        pw.Text('PRODUCTOS', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 12)),
        pw.SizedBox(height: 4),
        if (invRate != null)
          pw.TableHelper.fromTextArray(
            headers: ['SKU', 'Producto', 'Cajas', 'Costo x caja COP', 'Total COP', 'Total USD'],
            data: [for (final i in items) [i.sku, i.name, i.qtyText, _cop.format(i.cost * i.factor * invRate), _cop.format(i.qty * i.cost * invRate), _money(i.qty * i.cost)]],
            headerStyle: bold,
            headerDecoration: const pw.BoxDecoration(color: head),
            cellStyle: small,
            cellAlignments: {0: pw.Alignment.centerLeft, 1: pw.Alignment.centerLeft, 2: pw.Alignment.centerRight, 3: pw.Alignment.centerRight, 4: pw.Alignment.centerRight, 5: pw.Alignment.centerRight},
            columnWidths: {0: const pw.FixedColumnWidth(58), 1: const pw.FlexColumnWidth(1), 2: const pw.FixedColumnWidth(36), 3: const pw.FixedColumnWidth(66), 4: const pw.FixedColumnWidth(82), 5: const pw.FixedColumnWidth(72)},
          )
        else
          pw.TableHelper.fromTextArray(
            headers: ['SKU', 'Producto', 'Cajas', 'Costo x caja', 'Total'],
            data: [for (final i in items) [i.sku, i.name, i.qtyText, _money(i.cost * i.factor), _money(i.qty * i.cost)]],
            headerStyle: bold,
            headerDecoration: const pw.BoxDecoration(color: head),
            cellStyle: small,
            cellAlignments: {0: pw.Alignment.centerLeft, 1: pw.Alignment.centerLeft, 2: pw.Alignment.centerRight, 3: pw.Alignment.centerRight, 4: pw.Alignment.centerRight},
            columnWidths: {0: const pw.FixedColumnWidth(64), 1: const pw.FlexColumnWidth(1), 2: const pw.FixedColumnWidth(54), 3: const pw.FixedColumnWidth(moneyW), 4: const pw.FixedColumnWidth(moneyW)},
          ),
        pw.SizedBox(height: 10),
      ],
      pw.Text('FACTURA Y ABONOS', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 12)),
      pw.SizedBox(height: 4),
      pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, children: [
        pw.Text('Total de la factura ${c.invoiceNumber ?? ''}${invRate == null ? '' : '  ·  cargada a tasa ${_cop.format(invRate)}'}', style: bold),
        pw.Text(invRate == null ? _money(c.totalAmount) : '${_pesos(totalCop)}  =  ${_money(c.totalAmount)}', style: bold),
      ]),
      payTable(facturaAbonos, title: 'Abonos a la factura', cop: true),
      pw.Align(
          alignment: pw.Alignment.centerRight,
          child: pw.Padding(
              padding: const pw.EdgeInsets.only(top: 3),
              child: pw.Text('Total abonado: ${invRate == null ? '' : '${_pesos(copPaid)}  =  '}${_money(abonado)}', style: bold))),
      if (gastoAbonos.isNotEmpty) ...[
        payTable(gastoAbonos, title: 'Pagos de gastos descontados de esta factura'),
        pw.Align(alignment: pw.Alignment.centerRight, child: pw.Padding(padding: const pw.EdgeInsets.only(top: 3), child: pw.Text('Total descontado por gastos: ${_money(gastosDesc)}', style: bold))),
      ],
      if (expPays.isNotEmpty) ...[
        pw.SizedBox(height: 14),
        pw.Text('GASTOS DE LA IMPORTACIÓN Y SUS PAGOS', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 12)),
        for (final e in expPays) ...[
          pw.SizedBox(height: 8),
          pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, children: [
            pw.Expanded(child: pw.Text('${e.type}${e.payee.isEmpty ? '' : ' · ${e.payee}'}', style: bold)),
            pw.Text('Total ${_money(e.total)}', style: bold),
          ]),
          if (e.pays.isEmpty)
            pw.Text('Sin pagos todavía.', style: small)
          else
            pw.TableHelper.fromTextArray(
              headers: ['Fecha', 'Detalle', 'Monto'],
              data: [for (final p in e.pays) [_d.format(p.$1), p.$2, _money(p.$3)]],
              headerStyle: bold,
              headerDecoration: const pw.BoxDecoration(color: head),
              cellStyle: small,
              cellAlignments: {0: pw.Alignment.centerLeft, 1: pw.Alignment.centerLeft, 2: pw.Alignment.centerRight},
              columnWidths: {0: const pw.FixedColumnWidth(dateW), 1: const pw.FlexColumnWidth(1), 2: const pw.FixedColumnWidth(moneyW)},
            ),
          pw.Align(
            alignment: pw.Alignment.centerRight,
            child: pw.Text('Pagado ${_money(e.pays.fold<double>(0, (t, p) => t + p.$3))} · Por pagar ${_money(e.total - e.pays.fold<double>(0, (t, p) => t + p.$3))}', style: small),
          ),
        ],
      ],
      pw.SizedBox(height: 16),
      pw.Divider(),
      pw.Text('RESUMEN · Factura ${c.invoiceNumber ?? ''}', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 12)),
      pw.SizedBox(height: 4),
      if (invRate != null) pw.Text('Factura en pesos cargada a tasa ${_cop.format(invRate)} (pesos por \$1)', style: small),
      pw.Text('Total de la factura: ${invRate == null ? '' : '${_pesos(totalCop)}  =  '}${_money(c.totalAmount)}', style: small),
      pw.Text('Abonos a la factura: ${invRate == null ? '' : '${_pesos(copPaid)}  =  '}${_money(abonado)}', style: small),
      if (gastosDesc > 0.004) pw.Text('Pagos de gastos descontados de la factura: ${_money(gastosDesc)}', style: small),
      pw.Text(
          '${saldo < -0.004 ? 'Saldo a favor' : 'Saldo por pagar'} de la factura: ${invRate == null ? '' : '${_pesos((totalCop - copPaid - gastosDesc * invRate).abs())}  =  '}${_money(saldo.abs())}',
          style: bold),
      if (invRate != null)
        pw.Text('El saldo en pesos es lo que falta en pesos (total - pesos ya abonados); cada abono en pesos va a la tasa de su día.', style: const pw.TextStyle(fontSize: 8)),
      if (expPays.isNotEmpty) pw.SizedBox(height: 4),
      if (expPays.isNotEmpty) pw.Text('Gastos de la importación: ${_money(expTotal)} · pagados ${_money(expPaid)} · por pagar ${_money(expTotal - expPaid)}', style: small),
    ],
  ));
  return doc.save();
}
