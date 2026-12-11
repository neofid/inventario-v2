import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import '../services/import_export_service.dart';
import 'pdf_doc.dart';

const _meses = ['enero', 'febrero', 'marzo', 'abril', 'mayo', 'junio', 'julio', 'agosto', 'septiembre', 'octubre', 'noviembre', 'diciembre'];
final _usd = NumberFormat('#,##0.00', 'es');

String comisionMesLabel(Object? periodo) {
  final d = DateTime.tryParse('$periodo');
  return d == null ? '' : '${_meses[d.month - 1]} ${d.year}';
}

String _m(Object? v) => '\$${_usd.format(((v as num?) ?? 0).toDouble())}';
String _d(Object? v) {
  final d = DateTime.tryParse('$v');
  return d == null ? '' : DateFormat('dd/MM/yy').format(d);
}

String _origen(Object? o) => switch ('$o') { 'despachador' => 'despachador', 'oficina' => 'Oficina', _ => 'emisión' };
double _n(Object? v) => ((v as num?) ?? 0).toDouble();

/// Liquidación de comisiones de un aliado comercial, con todo el detalle por factura, para entregar o enviar.
Future<Uint8List> buildComisionPdf(Map<String, dynamic> det, {String companyName = '', String companyRif = ''}) async {
  const red = PdfColor.fromInt(0xFFC2410C);
  final res = Map<String, dynamic>.from(det['resumen'] as Map);
  final regla = Map<String, dynamic>.from(det['regla'] as Map);
  final cobros = [for (final c in (det['cobros'] as List? ?? const [])) Map<String, dynamic>.from(c as Map)];
  final devs = [for (final c in (det['devoluciones'] as List? ?? const [])) Map<String, dynamic>.from(c as Map)];
  final nuevos = [for (final c in (det['cargos_nuevos'] as List? ?? const [])) Map<String, dynamic>.from(c as Map)];
  final exist = [for (final c in (det['cargos_existentes'] as List? ?? const [])) Map<String, dynamic>.from(c as Map)];
  final cruce = [for (final c in (det['cruce'] as List? ?? const [])) Map<String, dynamic>.from(c as Map)];
  final mes = comisionMesLabel(det['periodo']);
  final pdf = newPdfDoc(title: 'Liquidación de comisiones');

  pw.Widget line(String a, String v, {bool bold = false, PdfColor? color, bool top = false}) => pw.Container(
        padding: const pw.EdgeInsets.symmetric(vertical: 3),
        decoration: top ? const pw.BoxDecoration(border: pw.Border(top: pw.BorderSide(width: 0.8))) : null,
        child: pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, children: [
          pw.Text(a, style: pw.TextStyle(fontSize: bold ? 11.5 : 10.5, fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal)),
          pw.Text(v, style: pw.TextStyle(fontSize: bold ? 11.5 : 10.5, fontWeight: pw.FontWeight.bold, color: color)),
        ]),
      );
  pw.Widget title(String t) => pw.Padding(padding: const pw.EdgeInsets.only(top: 12, bottom: 4), child: pw.Text(t, style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 11.5, color: red)));
  pw.Widget table(List<String> h, List<List<String>> rows, {Map<int, pw.TableColumnWidth>? w, Set<int> right = const {}}) => pw.TableHelper.fromTextArray(
        headers: h,
        data: rows,
        headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 8.5, color: PdfColors.white),
        headerDecoration: const pw.BoxDecoration(color: red),
        cellStyle: const pw.TextStyle(fontSize: 8.5),
        oddRowDecoration: const pw.BoxDecoration(color: PdfColor.fromInt(0xFFFFF7ED)),
        columnWidths: w,
        cellPadding: const pw.EdgeInsets.symmetric(horizontal: 3, vertical: 3),
        cellAlignments: {for (final i in right) i: pw.Alignment.centerRight},
      );

  final pagan = cobros.where((c) => c['estado'] == 'paga').toList();
  final retenidas = cobros.where((c) => c['estado'] == 'retenida').toList();

  pdf.addPage(pw.MultiPage(
    pageFormat: PdfPageFormat.letter,
    margin: const pw.EdgeInsets.all(32),
    footer: (ctx) => pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, children: [
      pw.Text('Liquidación de comisiones · ${det['seller_name']} · $mes', style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey600)),
      pw.Text('Página ${ctx.pageNumber} de ${ctx.pagesCount}', style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey600)),
    ]),
    build: (_) => [
      pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
        pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
          pw.Text(companyName.isEmpty ? 'DISERVENCA' : companyName.toUpperCase(), style: pw.TextStyle(fontSize: 15, fontWeight: pw.FontWeight.bold, color: red)),
          if (companyRif.isNotEmpty) pw.Text('RIF: $companyRif', style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey600)),
        ]),
        pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.end, children: [
          pw.Text('LIQUIDACIÓN DE COMISIONES', style: pw.TextStyle(fontSize: 12, fontWeight: pw.FontWeight.bold)),
          pw.Text(mes[0].toUpperCase() + mes.substring(1), style: const pw.TextStyle(fontSize: 10)),
          pw.Text('Emitida: ${DateFormat('dd/MM/yyyy').format(DateTime.now())}${det['estado'] == 'calculo' ? ' · BORRADOR (aún no liquidada)' : ''}', style: const pw.TextStyle(fontSize: 8.5, color: PdfColors.grey600)),
        ]),
      ]),
      pw.Divider(color: red, thickness: 1.2),
      pw.Text('Aliado comercial: ${det['seller_name']}', style: pw.TextStyle(fontSize: 12, fontWeight: pw.FontWeight.bold)),

      title('Resumen'),
      line('Cobrado en el mes (${res['cobros']} cobros)', _m(res['cobrado'])),
      line('Comisión ${_usd.format(_n(regla['porcentaje']))} % sobre lo cobrado', _m(res['comision_generada'])),
      if (_n(res['retenida']) > 0) line('Retenida por mora de más de ${regla['dias_sin_comision']} días (${retenidas.length} cobros)', '- ${_m(res['retenida'])}', color: PdfColors.red800),
      line('Comisión a pagar', _m(res['comision_a_pagar']), bold: true),
      if (_n(res['cruce']) > 0) line('Cruce de cuentas: cargos por facturas vencidas', '- ${_m(res['cruce'])}', color: PdfColors.red800),
      if (_n(res['cruce_prestamos']) > 0) line('Cruce de cuentas: préstamo a socios/personal', '- ${_m(res['cruce_prestamos'])}', color: PdfColors.red800),
      line('NETO A PAGAR', _m(res['neto']), bold: true, color: PdfColors.green800, top: true),

      if (devs.isNotEmpty) ...[
        title('Devoluciones del mes (la comisión se paga solo sobre lo despachado)'),
        table(['N°', 'Factura', 'Cliente', 'Fecha', 'Monto devuelto'], [for (final d in devs) ['${d['numero']}', '${d['factura']}', '${d['cliente'] ?? ''}', _d(d['fecha']), _m(d['monto'])]],
            w: {0: const pw.FixedColumnWidth(40), 1: const pw.FixedColumnWidth(55), 2: const pw.FlexColumnWidth(3), 3: const pw.FixedColumnWidth(55), 4: const pw.FixedColumnWidth(80)}, right: {4}),
      ],

      title('Detalle por factura cobrada · pagan comisión (${pagan.length})'),
      table(
        ['Factura', 'Cliente', 'Entrega', 'Vence', 'Cobro', 'Cobrado', 'Mora', 'Comisión'],
        [for (final c in pagan) ['${c['factura']}', '${c['cliente'] ?? ''}', '${_d(c['entrega'])} (${_origen(c['origen'])})', _d(c['vence']), _d(c['fecha_cobro']), _m(c['cobrado']) + (_n(c['devuelto']) > 0 ? '\n(dev. ${_m(c['devuelto'])})' : ''), '${c['mora']} d', _m(c['comision'])]],
        w: {0: const pw.FixedColumnWidth(40), 1: const pw.FlexColumnWidth(2.6), 2: const pw.FlexColumnWidth(1.5), 3: const pw.FixedColumnWidth(42), 4: const pw.FixedColumnWidth(42), 5: const pw.FixedColumnWidth(58), 6: const pw.FixedColumnWidth(34), 7: const pw.FixedColumnWidth(52)},
        right: {5, 6, 7},
      ),
      if (retenidas.isNotEmpty) ...[
        title('Cobros sin comisión por mora de más de ${regla['dias_sin_comision']} días (${retenidas.length})'),
        table(
          ['Factura', 'Cliente', 'Entrega', 'Vence', 'Cobro', 'Cobrado', 'Mora', 'No se paga'],
          [for (final c in retenidas) ['${c['factura']}', '${c['cliente'] ?? ''}', '${_d(c['entrega'])} (${_origen(c['origen'])})', _d(c['vence']), _d(c['fecha_cobro']), _m(c['cobrado']), '${c['mora']} d', _m(c['comision'])]],
          w: {0: const pw.FixedColumnWidth(40), 1: const pw.FlexColumnWidth(2.6), 2: const pw.FlexColumnWidth(1.5), 3: const pw.FixedColumnWidth(42), 4: const pw.FixedColumnWidth(42), 5: const pw.FixedColumnWidth(58), 6: const pw.FixedColumnWidth(34), 7: const pw.FixedColumnWidth(52)},
          right: {5, 6, 7},
        ),
      ],
      if (nuevos.isNotEmpty || exist.isNotEmpty) ...[
        title('Cargos al aliado y plan de pagos (se descuentan de la comisión)'),
        table(
          ['Factura', 'Cliente', 'Mora', 'Saldo a cargo', 'Cuotas', 'Cuota', 'Descontado este mes', 'Pendiente'],
          [
            for (final c in nuevos)
              () {
                final x = cruce.where((e) => '${e['cuenta_id']}' == '${c['cuenta_id']}').firstOrNull;
                return ['${c['factura']}', '${c['cliente'] ?? ''}', '${c['mora']} d', _m(c['saldo']), '${c['cuotas']}', _m(_n(c['saldo']) / (c['cuotas'] as num)), _m(x?['descontado']), _m(_n(c['saldo']) - _n(x?['descontado']))];
              }(),
            for (final c in exist)
              () {
                final x = cruce.where((e) => '${e['cargo_id']}' == '${c['cargo_id']}').firstOrNull;
                return ['${c['factura']}', '${c['cliente'] ?? ''}', 'plan', _m(c['saldo']), '${c['cuotas']}', _m(c['cuota_mensual']), _m(x?['descontado']), _m(_n(c['saldo']) - _n(x?['descontado']))];
              }(),
          ],
          w: {0: const pw.FixedColumnWidth(40), 1: const pw.FlexColumnWidth(2.4), 2: const pw.FixedColumnWidth(34), 3: const pw.FixedColumnWidth(56), 4: const pw.FixedColumnWidth(34), 5: const pw.FixedColumnWidth(48), 6: const pw.FixedColumnWidth(62), 7: const pw.FixedColumnWidth(52)},
          right: {2, 3, 4, 5, 6, 7},
        ),
        pw.Padding(padding: const pw.EdgeInsets.only(top: 3), child: pw.Text('Lo que la comisión no alcanza a cubrir sigue como saldo pendiente y se descuenta en los meses siguientes, según el plan.', style: const pw.TextStyle(fontSize: 8.5, color: PdfColors.grey700))),
      ],

      pw.SizedBox(height: 14),
      pw.Container(
        padding: const pw.EdgeInsets.all(8),
        decoration: pw.BoxDecoration(color: PdfColors.grey200, borderRadius: pw.BorderRadius.circular(4)),
        child: pw.Text(
          'Reglas aplicadas: comisión ${_usd.format(_n(regla['porcentaje']))} % sobre lo cobrado · sin comisión con más de ${regla['dias_sin_comision']} días de mora · cargo al aliado con más de ${regla['dias_cargo']} días de mora. '
          'La mora cuenta desde la fecha de entrega más los días de crédito. Fecha de entrega: la que marca el despachador; si no hay, cuando Oficina pasó el pedido a Entregado; si no hay, la fecha de emisión de la factura.',
          style: const pw.TextStyle(fontSize: 8.5, color: PdfColors.grey800),
        ),
      ),
      pw.SizedBox(height: 28),
      pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceAround, children: [
        pw.Column(children: [pw.Container(width: 170, height: 0.8, color: PdfColors.black), pw.SizedBox(height: 3), pw.Text('Entrega', style: const pw.TextStyle(fontSize: 9))]),
        pw.Column(children: [pw.Container(width: 170, height: 0.8, color: PdfColors.black), pw.SizedBox(height: 3), pw.Text('Recibe: ${det['seller_name']}', style: const pw.TextStyle(fontSize: 9))]),
      ]),
    ],
  ));
  return pdf.save();
}

String buildComisionCsv(Map<String, dynamic> det) {
  final b = StringBuffer('Liquidación de comisiones;${det['seller_name']};${comisionMesLabel(det['periodo'])}\n');
  b.writeln('Factura;Cliente;Entrega;Origen de la fecha;Vence;Fecha de cobro;Cobrado;Mora (días);Estado;Comisión');
  for (final c in (det['cobros'] as List? ?? const [])) {
    final m = Map<String, dynamic>.from(c as Map);
    b.writeln('${m['factura']};${'${m['cliente'] ?? ''}'.replaceAll(';', ',')};${m['entrega']};${m['origen']};${m['vence']};${m['fecha_cobro']};${m['cobrado']};${m['mora']};${m['estado']};${m['comision']}');
  }
  final r = Map<String, dynamic>.from(det['resumen'] as Map);
  b.writeln('Cobrado;${r['cobrado']};Comisión;${r['comision_generada']};Retenida;${r['retenida']};Cruce;${r['cruce']};Neto;${r['neto']}');
  return b.toString();
}

Future<void> showComisionPrintSheet(BuildContext context, Map<String, dynamic> det, {String companyName = '', String companyRif = ''}) {
  final name = 'Comisiones ${det['seller_name']} ${comisionMesLabel(det['periodo'])}';
  return ImportExportService.showSheet(
    context,
    title: name,
    filename: name.replaceAll(' ', '-').toLowerCase(),
    pdf: () => buildComisionPdf(det, companyName: companyName, companyRif: companyRif),
    csv: () => buildComisionCsv(det),
  );
}

(String, PdfColor) _estadoLiqPdf(String e) => switch (e) {
      'pagada' => ('Pagada', PdfColors.green800),
      'liquidada' => ('Liquidada', PdfColors.indigo),
      _ => ('En cálculo', PdfColors.blueGrey700),
    };

/// Resumen de comisiones del mes de todos los aliados comerciales (una fila por aliado), para imprimir o exportar.
Future<Uint8List> buildComisionesMesPdf(List<Map<String, dynamic>> aliados, DateTime mes, {String companyName = '', String companyRif = ''}) async {
  const red = PdfColor.fromInt(0xFFC2410C);
  final mesLabel = comisionMesLabel(mes.toIso8601String().substring(0, 10));
  final pdf = newPdfDoc(title: 'Comisiones del mes');

  double sum(String k) => aliados.fold(0.0, (s, a) => s + _n((a['resumen'] as Map)[k]));

  pdf.addPage(pw.MultiPage(
    pageFormat: PdfPageFormat.letter.landscape,
    margin: const pw.EdgeInsets.all(28),
    header: (_) => pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
      pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
        pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
          pw.Text(companyName.isEmpty ? 'DISERVENCA' : companyName.toUpperCase(), style: pw.TextStyle(fontSize: 15, fontWeight: pw.FontWeight.bold, color: red)),
          if (companyRif.isNotEmpty) pw.Text('RIF: $companyRif', style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey600)),
        ]),
        pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.end, children: [
          pw.Text('COMISIONES DE ALIADOS COMERCIALES', style: pw.TextStyle(fontSize: 12, fontWeight: pw.FontWeight.bold)),
          pw.Text(mesLabel[0].toUpperCase() + mesLabel.substring(1), style: const pw.TextStyle(fontSize: 10)),
          pw.Text('Emitida: ${DateFormat('dd/MM/yyyy').format(DateTime.now())}', style: const pw.TextStyle(fontSize: 8.5, color: PdfColors.grey600)),
        ]),
      ]),
      pw.Divider(color: red, thickness: 1.2),
    ]),
    footer: (ctx) => pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, children: [
      pw.Text('Comisiones del mes · $mesLabel', style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey600)),
      pw.Text('Página ${ctx.pageNumber} de ${ctx.pagesCount}', style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey600)),
    ]),
    build: (_) => [
      pw.TableHelper.fromTextArray(
        headers: const ['Aliado', 'Estado', 'Cobros', 'Cobrado', 'Comisión', 'Retenida', 'Cargos', 'Neto a pagar'],
        data: [
          for (final a in aliados)
            () {
              final r = Map<String, dynamic>.from(a['resumen'] as Map);
              final (txt, _) = _estadoLiqPdf('${a['estado']}');
              return ['${a['seller_name']}', txt, '${r['cobros']}', _m(r['cobrado']), _m(r['comision_a_pagar']), _n(r['retenida']) > 0 ? _m(r['retenida']) : '—', _n(r['cruce']) > 0 ? '- ${_m(r['cruce'])}' : '—', _m(r['neto'])];
            }(),
        ],
        headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9, color: PdfColors.white),
        headerDecoration: const pw.BoxDecoration(color: red),
        cellStyle: const pw.TextStyle(fontSize: 8.5),
        oddRowDecoration: const pw.BoxDecoration(color: PdfColor.fromInt(0xFFFFF7ED)),
        cellPadding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 4),
        columnWidths: {
          0: const pw.FlexColumnWidth(2.4),
          1: const pw.FixedColumnWidth(66),
          2: const pw.FixedColumnWidth(44),
          3: const pw.FixedColumnWidth(70),
          4: const pw.FixedColumnWidth(70),
          5: const pw.FixedColumnWidth(70),
          6: const pw.FixedColumnWidth(70),
          7: const pw.FixedColumnWidth(78),
        },
        cellAlignments: {2: pw.Alignment.centerRight, 3: pw.Alignment.centerRight, 4: pw.Alignment.centerRight, 5: pw.Alignment.centerRight, 6: pw.Alignment.centerRight, 7: pw.Alignment.centerRight},
      ),
      pw.SizedBox(height: 10),
      pw.Container(
        padding: const pw.EdgeInsets.all(8),
        decoration: pw.BoxDecoration(color: PdfColors.grey200, borderRadius: pw.BorderRadius.circular(4)),
        child: pw.Row(mainAxisAlignment: pw.MainAxisAlignment.end, children: [
          pw.Text('Cobrado: ${_m(sum('cobrado'))}   ·   Comisión: ${_m(sum('comision_a_pagar'))}   ·   Retenida: ${_m(sum('retenida'))}   ·   Cargos: ${_m(sum('cruce'))}   ·   ', style: const pw.TextStyle(fontSize: 9.5)),
          pw.Text('Neto a pagar: ${_m(sum('neto'))}', style: pw.TextStyle(fontSize: 10.5, fontWeight: pw.FontWeight.bold, color: PdfColors.green800)),
        ]),
      ),
    ],
  ));
  return pdf.save();
}

String buildComisionesMesCsv(List<Map<String, dynamic>> aliados, DateTime mes) {
  final mesLabel = comisionMesLabel(mes.toIso8601String().substring(0, 10));
  final b = StringBuffer('Comisiones de aliados comerciales;$mesLabel\n');
  b.writeln('Aliado;Estado;Cobros;Cobrado;Comisión;Retenida;Cargos;Neto a pagar');
  for (final a in aliados) {
    final r = Map<String, dynamic>.from(a['resumen'] as Map);
    final (txt, _) = _estadoLiqPdf('${a['estado']}');
    b.writeln('${'${a['seller_name']}'.replaceAll(';', ',')};$txt;${r['cobros']};${r['cobrado']};${r['comision_a_pagar']};${r['retenida']};${r['cruce']};${r['neto']}');
  }
  return b.toString();
}

Future<void> showComisionesMesPrintSheet(BuildContext context, List<Map<String, dynamic>> aliados, DateTime mes, {String companyName = '', String companyRif = ''}) {
  final name = 'Comisiones del mes ${comisionMesLabel(mes.toIso8601String().substring(0, 10))}';
  return ImportExportService.showSheet(
    context,
    title: name,
    filename: name.replaceAll(' ', '-').toLowerCase(),
    pdf: () => buildComisionesMesPdf(aliados, mes, companyName: companyName, companyRif: companyRif),
    csv: () => buildComisionesMesCsv(aliados, mes),
  );
}
