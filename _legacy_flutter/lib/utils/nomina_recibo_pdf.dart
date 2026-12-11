import 'dart:typed_data';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'pdf_doc.dart';

final _f2 = NumberFormat('#,##0.00', 'es');
final _f0 = NumberFormat('#,##0', 'es');
final _fechaFmt = DateFormat('dd/MM/yyyy');
double _d(Object? v) => (v as num?)?.toDouble() ?? 0;
String _usd(Object? v) => '\$${_f2.format(_d(v))}';
String _bs(double v) => 'Bs ${_f2.format(v)}';
String _fecha(Object? v) {
  final d = DateTime.tryParse('$v');
  return d == null ? '' : _fechaFmt.format(d);
}

/// Días del periodo de pago, para la fila «Salario Básico» del recibo.
int _diasPeriodo(String? periodicidad) => switch (periodicidad) {
      'semanal' => 7,
      'mensual' => 30,
      _ => 15,
    };

/// Recibos de pago de nómina: por cada empleado salen DOS recibos en la misma hoja, separados por una línea
/// punteada para recortar: arriba lo que se paga en bolívares (el sueldo base), abajo lo que se paga en dólares
/// o pesos (bono, horas extras, feriados, día extra). Cada uno trae su propia tabla legal (Concepto · Cantidad ·
/// Monto · Total) y sus líneas de firma.
///
/// [corrida]: los datos del pago (periodo, fecha, tasas, banco, número). [filas]: los empleados a incluir (cada uno con su detalle).
Future<Uint8List> buildNominaRecibosPdf({
  required Map<String, dynamic> corrida,
  required List<Map<String, dynamic>> filas,
  required String company,
  String rif = '',
  String? logoUrl,
}) async {
  pw.MemoryImage? logo;
  if (logoUrl != null && logoUrl.isNotEmpty) {
    try {
      final r = await http.get(Uri.parse(logoUrl)).timeout(const Duration(seconds: 12));
      if (r.statusCode == 200 && r.bodyBytes.isNotEmpty) logo = pw.MemoryImage(r.bodyBytes);
    } catch (_) {}
  }
  const accent = PdfColor.fromInt(0xFFE96B10);
  const tint = PdfColor.fromInt(0xFFFCEBDD);
  final fecha = DateTime.tryParse('${corrida['fecha_pago']}');
  final fechaTxt = fecha == null ? '' : DateFormat('dd/MM/yyyy').format(fecha);
  final tasaVes = _d(corrida['tasa_ves']);
  final tasaCop = _d(corrida['tasa_cop']);
  final fuente = '${corrida['tasa_ves_fuente'] ?? ''}';
  final numero = corrida['id'] == null ? '' : '${corrida['id']}'.padLeft(4, '0');
  final diasPeriodo = _diasPeriodo('${corrida['periodicidad'] ?? ''}');

  pw.Widget kv(String k, String v, {bool bold = false, PdfColor? color}) => pw.Padding(
        padding: const pw.EdgeInsets.symmetric(vertical: 1.5),
        child: pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
          pw.Expanded(child: pw.Text(k, style: pw.TextStyle(fontSize: 9, fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal))),
          pw.SizedBox(width: 8),
          pw.Text(v, style: pw.TextStyle(fontSize: 9.5, fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal, color: color)),
        ]),
      );

  /// Línea punteada para recortar (un borde normal se ve sólido, así que se arma a mano con segmentos).
  pw.Widget dashedLine() => pw.Row(
        children: List.generate(140, (i) => pw.Expanded(child: pw.Container(height: .7, margin: const pw.EdgeInsets.only(right: 2), color: i.isEven ? PdfColors.grey500 : PdfColors.white))),
      );

  pw.Widget th(String t, {pw.TextAlign align = pw.TextAlign.left}) => pw.Padding(padding: const pw.EdgeInsets.symmetric(vertical: 3), child: pw.Text(t, textAlign: align, style: pw.TextStyle(fontSize: 8, fontWeight: pw.FontWeight.bold, color: PdfColors.grey700)));

  pw.Widget encabezado(Map<String, dynamic> e, int idx, String titulo, String sufijo) => pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.stretch, children: [
        pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, crossAxisAlignment: pw.CrossAxisAlignment.center, children: [
          pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
            if (logo != null)
              pw.Image(logo, width: 110, height: 34, fit: pw.BoxFit.contain, alignment: pw.Alignment.centerLeft)
            else
              pw.Text(company.isEmpty ? 'NÓMINA' : company.toUpperCase(), style: pw.TextStyle(color: accent, fontWeight: pw.FontWeight.bold, fontSize: 12)),
            if (rif.isNotEmpty) pw.Text(rif.startsWith('RIF') ? rif : 'RIF: $rif', style: const pw.TextStyle(color: PdfColors.grey700, fontSize: 8)),
          ]),
          pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.end, children: [
            pw.Text(titulo, style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 11, color: accent)),
            pw.Text('${numero.isEmpty ? '' : 'N° $numero-${(idx + 1).toString().padLeft(2, '0')}$sufijo  ·  '}Fecha de pago: $fechaTxt', style: const pw.TextStyle(fontSize: 8.5, color: PdfColors.grey700)),
          ]),
        ]),
        pw.SizedBox(height: 5),
        pw.Container(
          padding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 5),
          decoration: const pw.BoxDecoration(color: tint, borderRadius: pw.BorderRadius.all(pw.Radius.circular(4))),
          child: pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, children: [
            pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
              pw.Text('${e['nombre']}', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 11)),
              pw.Text([if ('${e['cedula'] ?? ''}'.isNotEmpty) 'C.I. ${e['cedula']}', if ('${e['cargo'] ?? ''}'.isNotEmpty) '${e['cargo']}'].join('  ·  '), style: const pw.TextStyle(fontSize: 8.5, color: PdfColors.grey800)),
            ]),
            pw.Text('${corrida['periodo']}', style: pw.TextStyle(fontSize: 9.5, fontWeight: pw.FontWeight.bold)),
          ]),
        ),
        pw.SizedBox(height: 4),
      ]);

  pw.Widget firmas(Map<String, dynamic> e) => pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.stretch, children: [
        pw.SizedBox(height: 64),
        pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceAround, children: [
          pw.Column(children: [pw.Container(width: 150, height: .6, color: PdfColors.grey700), pw.SizedBox(height: 2), pw.Text('Recibí conforme · ${e['nombre']}', style: const pw.TextStyle(fontSize: 7.5, color: PdfColors.grey700))]),
          pw.Column(children: [pw.Container(width: 130, height: .6, color: PdfColors.grey700), pw.SizedBox(height: 2), pw.Text('Por la empresa', style: const pw.TextStyle(fontSize: 7.5, color: PdfColors.grey700))]),
        ]),
      ]);

  // ---- Recibo 1: lo que se paga en bolívares (solo el sueldo base, menos los descuentos) ----
  pw.Widget reciboBs(Map<String, dynamic> e, int idx) {
    final bs = _d(e['bs']);
    final sueldoUsd = _d(e['sueldo_usd']);
    final bsPct = _d(e['bs_pct']);
    final descuentoUsd = _d(e['descuento_usd']);
    final conceptos = [for (final c in (e['conceptos'] as List? ?? const [])) Map<String, dynamic>.from(c as Map)];
    // «Salario Básico» = el mismo 60 % del sueldo que se entrega en bolívares, antes de descontar lo que corresponda.
    final salarioBasicoBs = sueldoUsd * bsPct / 100 * tasaVes;
    final descuentoBs = descuentoUsd * tasaVes;

    return pw.Container(
      padding: const pw.EdgeInsets.fromLTRB(4, 2, 4, 2),
      child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.stretch, children: [
        encabezado(e, idx, 'RECIBO DE PAGO EN BOLÍVARES', '-BS'),
        for (final c in conceptos) kv('${c['nombre']}${'${c['tipo']}' == 'deduccion' ? ' (deducción)' : ''}', '${'${c['tipo']}' == 'deduccion' ? '-' : ''}${_usd(c['monto_usd'])}'),
        pw.Table(
          columnWidths: const {0: pw.FlexColumnWidth(2.6), 1: pw.FlexColumnWidth(1.1), 2: pw.FlexColumnWidth(1.3), 3: pw.FlexColumnWidth(1.3)},
          border: const pw.TableBorder(horizontalInside: pw.BorderSide(color: PdfColors.grey300, width: .4), bottom: pw.BorderSide(color: PdfColors.grey400, width: .5)),
          children: [
            pw.TableRow(children: [th('Concepto'), th('N° días', align: pw.TextAlign.center), th('Monto diario', align: pw.TextAlign.right), th('Total Bs', align: pw.TextAlign.right)]),
            pw.TableRow(children: [
              pw.Padding(padding: const pw.EdgeInsets.symmetric(vertical: 2), child: pw.Text('Salario Básico', style: const pw.TextStyle(fontSize: 8.5))),
              pw.Padding(padding: const pw.EdgeInsets.symmetric(vertical: 2), child: pw.Text('${diasPeriodo}d', textAlign: pw.TextAlign.center, style: const pw.TextStyle(fontSize: 8.5))),
              pw.Padding(padding: const pw.EdgeInsets.symmetric(vertical: 2), child: pw.Text(_bs(salarioBasicoBs / diasPeriodo), textAlign: pw.TextAlign.right, style: const pw.TextStyle(fontSize: 8.5))),
              pw.Padding(padding: const pw.EdgeInsets.symmetric(vertical: 2), child: pw.Text(_bs(salarioBasicoBs), textAlign: pw.TextAlign.right, style: pw.TextStyle(fontSize: 8.5, fontWeight: pw.FontWeight.bold))),
            ]),
            if (descuentoBs > 0.004)
              pw.TableRow(children: [
                pw.Padding(padding: const pw.EdgeInsets.symmetric(vertical: 2), child: pw.Text('Descuentos${_d(e['dias_descuento']) > 0 ? ': ${_f2.format(_d(e['dias_descuento'])).replaceAll(',00', '')} d no trabajados' : ''}', style: const pw.TextStyle(fontSize: 8.5))),
                pw.Padding(padding: const pw.EdgeInsets.symmetric(vertical: 2), child: pw.Text('—', textAlign: pw.TextAlign.center, style: const pw.TextStyle(fontSize: 8.5))),
                pw.Padding(padding: const pw.EdgeInsets.symmetric(vertical: 2), child: pw.Text('—', textAlign: pw.TextAlign.right, style: const pw.TextStyle(fontSize: 8.5))),
                pw.Padding(padding: const pw.EdgeInsets.symmetric(vertical: 2), child: pw.Text('-${_bs(descuentoBs)}', textAlign: pw.TextAlign.right, style: pw.TextStyle(fontSize: 8.5, fontWeight: pw.FontWeight.bold, color: PdfColors.red700))),
              ]),
          ],
        ),
        pw.Divider(height: 6, thickness: .4, color: PdfColors.grey500),
        kv('Total pagado en bolívares × tasa ${_f2.format(tasaVes)}', _bs(bs), bold: true),
        if (fuente.isNotEmpty) pw.Text('Tasa: $fuente', style: const pw.TextStyle(fontSize: 7.5, color: PdfColors.grey600)),
        pw.SizedBox(height: 2),
        pw.Text(
          'El sueldo base se paga por transferencia${'${corrida['banco_label'] ?? ''}'.isEmpty ? '' : ' desde ${corrida['banco_label']}'}${(() {
            final cuenta = '${e['cuenta'] ?? ''}'.replaceAll(RegExp(r'\D'), '');
            final cuentaTxt = cuenta.length >= 8 ? '****${cuenta.substring(cuenta.length - 4)}' : '';
            return cuentaTxt.isEmpty ? '' : ' a la cuenta $cuentaTxt';
          })()}.',
          style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700),
        ),
        firmas(e),
      ]),
    );
  }

  // ---- Recibo 2: lo que se paga en dólares o pesos (bono, horas extras, feriados, día extra) ----
  pw.Widget reciboUsd(Map<String, dynamic> e, int idx) {
    final usd = _d(e['usd']);
    final copUsd = _d(e['cop_usd']);
    final cop = _d(e['cop']);
    final sueldoUsd = _d(e['sueldo_usd']);
    final bsPct = _d(e['bs_pct']);
    final bonoUsd = (sueldoUsd * (100 - bsPct) / 100 * 100).round() / 100;
    final horasExtras = _d(e['horas_extras']);
    final diasFeriados = _d(e['dias_feriados']);
    final diaExtraHoras = _d(e['dia_extra_horas']);
    final extrasUsd = _d(e['extras_usd']);
    final feriadoUsd = _d(e['feriado_usd']);
    final diaExtraUsd = _d(e['dia_extra_usd']);

    pw.TableRow fila(String concepto, double cantidad, String unidad, double montoUnidad, double total) => pw.TableRow(children: [
          pw.Padding(padding: const pw.EdgeInsets.symmetric(vertical: 2), child: pw.Text(concepto, style: const pw.TextStyle(fontSize: 8.5))),
          pw.Padding(padding: const pw.EdgeInsets.symmetric(vertical: 2), child: pw.Text(cantidad > 0 ? '${_f2.format(cantidad).replaceAll(',00', '')} $unidad' : '—', textAlign: pw.TextAlign.center, style: const pw.TextStyle(fontSize: 8.5))),
          pw.Padding(padding: const pw.EdgeInsets.symmetric(vertical: 2), child: pw.Text(cantidad > 0 ? _usd(montoUnidad) : '—', textAlign: pw.TextAlign.right, style: const pw.TextStyle(fontSize: 8.5))),
          pw.Padding(padding: const pw.EdgeInsets.symmetric(vertical: 2), child: pw.Text(_usd(total), textAlign: pw.TextAlign.right, style: pw.TextStyle(fontSize: 8.5, fontWeight: pw.FontWeight.bold))),
        ]);

    return pw.Container(
      padding: const pw.EdgeInsets.fromLTRB(4, 2, 4, 2),
      child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.stretch, children: [
        encabezado(e, idx, 'RECIBO DE PAGO EN DÓLARES', '-USD'),
        pw.Table(
          columnWidths: const {0: pw.FlexColumnWidth(2.6), 1: pw.FlexColumnWidth(1.1), 2: pw.FlexColumnWidth(1.3), 3: pw.FlexColumnWidth(1.3)},
          border: const pw.TableBorder(horizontalInside: pw.BorderSide(color: PdfColors.grey300, width: .4), bottom: pw.BorderSide(color: PdfColors.grey400, width: .5)),
          children: [
            pw.TableRow(children: [th('Concepto'), th('Cantidad', align: pw.TextAlign.center), th('Monto', align: pw.TextAlign.right), th('Total \$', align: pw.TextAlign.right)]),
            fila('Bono', 0, '', 0, bonoUsd),
            fila('Horas extras', horasExtras, 'h', horasExtras > 0 ? extrasUsd / horasExtras : 0, extrasUsd),
            fila('Días feriados', diasFeriados, 'd', diasFeriados > 0 ? feriadoUsd / diasFeriados : 0, feriadoUsd),
            fila('Días extra x horas', diaExtraHoras, 'h', diaExtraHoras > 0 ? diaExtraUsd / diaExtraHoras : 0, diaExtraUsd),
          ],
        ),
        pw.Divider(height: 6, thickness: .4, color: PdfColors.grey500),
        if (usd > 0.004) kv('Total en dólares (bono + horas extras + feriados + día extra)', _usd(usd), bold: true),
        if (cop > 0) kv('En pesos colombianos: ${_usd(copUsd)} × tasa ${_f0.format(tasaCop)}', 'COP ${_f0.format(cop)}', bold: true),
        pw.SizedBox(height: 2),
        pw.Text('Se entrega en efectivo.', style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700)),
        firmas(e),
      ]),
    );
  }

  final doc = newPdfDoc(title: 'Recibos de nómina');
  for (var i = 0; i < filas.length; i++) {
    final e = filas[i];
    doc.addPage(pw.Page(
      pageFormat: PdfPageFormat.letter,
      margin: const pw.EdgeInsets.fromLTRB(36, 24, 36, 20),
      // la hoja carta se reparte en dos mitades exactas: arriba lo que se paga en bolívares, abajo lo que se
      // paga en dólares o pesos, cortando por la línea punteada del medio.
      build: (ctx) => pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.stretch, children: [
        pw.Expanded(child: pw.Align(alignment: pw.Alignment.topCenter, child: reciboBs(e, i))),
        pw.Column(children: [
          dashedLine(),
          pw.Padding(padding: const pw.EdgeInsets.symmetric(vertical: 1), child: pw.Text('✂  cortar aquí', style: const pw.TextStyle(fontSize: 7, color: PdfColors.grey500))),
          dashedLine(),
        ]),
        pw.Expanded(child: pw.Align(alignment: pw.Alignment.topCenter, child: reciboUsd(e, i))),
      ]),
    ));
  }
  return doc.save();
}

/// Resumen de un pago de nómina para imprimir: una tabla con el monto de cada empleado (sueldo neto, bolívares,
/// dólares y pesos) y el total al pie. A diferencia de los recibos, va en una sola hoja (o varias, si no caben
/// todos los empleados) con todos juntos, para archivo o revisión rápida.
Future<Uint8List> buildNominaResumenPdf({
  required Map<String, dynamic> corrida,
  required List<Map<String, dynamic>> filas,
  required String company,
  String rif = '',
  String? logoUrl,
}) async {
  pw.MemoryImage? logo;
  if (logoUrl != null && logoUrl.isNotEmpty) {
    try {
      final r = await http.get(Uri.parse(logoUrl)).timeout(const Duration(seconds: 12));
      if (r.statusCode == 200 && r.bodyBytes.isNotEmpty) logo = pw.MemoryImage(r.bodyBytes);
    } catch (_) {}
  }
  const accent = PdfColor.fromInt(0xFFE96B10);
  final fecha = DateTime.tryParse('${corrida['fecha_pago']}');
  final fechaTxt = fecha == null ? '' : DateFormat('dd/MM/yyyy').format(fecha);
  final tasaVes = _d(corrida['tasa_ves']);
  final tasaCop = _d(corrida['tasa_cop']);
  final numero = corrida['id'] == null ? '' : '${corrida['id']}'.padLeft(4, '0');

  double sum(String k) => filas.fold<double>(0, (s, e) => s + _d(e[k]));
  final totNeto = sum('neto_usd'), totBs = sum('bs'), totUsd = sum('usd'), totCop = sum('cop');
  final totHoras = sum('horas_extras'), totExtras = sum('extras_usd');
  String extrasLabel(Map<String, dynamic> e) {
    final h = _d(e['horas_extras']);
    return h > 0 ? '${_f2.format(h).replaceAll(',00', '')} h / ${_usd(e['extras_usd'])}' : '—';
  }

  pw.Widget th(String t, {pw.TextAlign align = pw.TextAlign.left}) =>
      pw.Padding(padding: const pw.EdgeInsets.symmetric(vertical: 4, horizontal: 3), child: pw.Text(t, textAlign: align, style: pw.TextStyle(fontSize: 8.5, fontWeight: pw.FontWeight.bold, color: PdfColors.white)));
  pw.Widget td(String t, {pw.TextAlign align = pw.TextAlign.left, bool bold = false}) =>
      pw.Padding(padding: const pw.EdgeInsets.symmetric(vertical: 3, horizontal: 3), child: pw.Text(t, textAlign: align, style: pw.TextStyle(fontSize: 8.5, fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal)));

  final doc = newPdfDoc(title: 'Resumen de nómina');
  doc.addPage(pw.MultiPage(
    pageFormat: PdfPageFormat.letter,
    margin: const pw.EdgeInsets.fromLTRB(28, 24, 28, 24),
    header: (ctx) => ctx.pageNumber == 1
        ? pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.stretch, children: [
            pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
              pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
                if (logo != null)
                  pw.Image(logo, width: 110, height: 34, fit: pw.BoxFit.contain, alignment: pw.Alignment.centerLeft)
                else
                  pw.Text(company.isEmpty ? 'NÓMINA' : company.toUpperCase(), style: pw.TextStyle(color: accent, fontWeight: pw.FontWeight.bold, fontSize: 13)),
                if (rif.isNotEmpty) pw.Text(rif.startsWith('RIF') ? rif : 'RIF: $rif', style: const pw.TextStyle(color: PdfColors.grey700, fontSize: 8)),
              ]),
              pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.end, children: [
                pw.Text('RESUMEN DE NÓMINA', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 12, color: accent)),
                pw.Text('${numero.isEmpty ? '' : 'N° $numero  ·  '}${corrida['periodo']}  ·  $fechaTxt', style: const pw.TextStyle(fontSize: 8.5, color: PdfColors.grey700)),
              ]),
            ]),
            pw.SizedBox(height: 4),
            pw.Text('Tasa Bs: ${_f2.format(tasaVes)}   ·   Tasa pesos: ${_f0.format(tasaCop)}   ·   ${filas.length} ${filas.length == 1 ? 'empleado' : 'empleados'}', style: const pw.TextStyle(fontSize: 8.5, color: PdfColors.grey700)),
            pw.SizedBox(height: 8),
          ])
        : pw.SizedBox.shrink(),
    build: (ctx) => [
      pw.Table(
        columnWidths: const {0: pw.FlexColumnWidth(2.3), 1: pw.FlexColumnWidth(1.4), 2: pw.FlexColumnWidth(1.3), 3: pw.FlexColumnWidth(1.3), 4: pw.FlexColumnWidth(1.1), 5: pw.FlexColumnWidth(1.1)},
        border: const pw.TableBorder(horizontalInside: pw.BorderSide(color: PdfColors.grey300, width: .4), bottom: pw.BorderSide(color: PdfColors.grey400, width: .5)),
        children: [
          pw.TableRow(decoration: const pw.BoxDecoration(color: accent), children: [
            th('Empleado'),
            th('Sueldo neto', align: pw.TextAlign.right),
            th('Horas extras', align: pw.TextAlign.right),
            th('Bolívares', align: pw.TextAlign.right),
            th('Dólares', align: pw.TextAlign.right),
            th('Pesos', align: pw.TextAlign.right),
          ]),
          for (final e in filas)
            pw.TableRow(children: [
              td('${e['nombre']}'),
              td(_usd(e['neto_usd']), align: pw.TextAlign.right),
              td(extrasLabel(e), align: pw.TextAlign.right),
              td(_d(e['bs']) > 0 ? _bs(_d(e['bs'])) : '—', align: pw.TextAlign.right),
              td(_d(e['usd']) > 0 ? _usd(e['usd']) : '—', align: pw.TextAlign.right),
              td(_d(e['cop']) > 0 ? 'COP ${_f0.format(_d(e['cop']))}' : '—', align: pw.TextAlign.right),
            ]),
          pw.TableRow(decoration: const pw.BoxDecoration(color: PdfColors.grey100), children: [
            td('Total', bold: true),
            td(_usd(totNeto), align: pw.TextAlign.right, bold: true),
            td('${_f2.format(totHoras).replaceAll(',00', '')} h / ${_usd(totExtras)}', align: pw.TextAlign.right, bold: true),
            td(_bs(totBs), align: pw.TextAlign.right, bold: true),
            td(_usd(totUsd), align: pw.TextAlign.right, bold: true),
            td('COP ${_f0.format(totCop)}', align: pw.TextAlign.right, bold: true),
          ]),
        ],
      ),
      if (('${corrida['nota'] ?? ''}').trim().isNotEmpty) ...[
        pw.SizedBox(height: 10),
        pw.Text('Nota: ${corrida['nota']}', style: const pw.TextStyle(fontSize: 8.5, color: PdfColors.grey700)),
      ],
    ],
  ));
  return doc.save();
}

/// Recibo individual de Utilidades (bono de fin de año, Art. 132 L.O.T.T.T.): uno por hoja, firmable, con el
/// desglose de días trabajados en el año, los días de utilidades que le corresponden y el monto.
Future<Uint8List> buildUtilidadesRecibosPdf({
  required int anio,
  required DateTime fechaPago,
  required List<Map<String, dynamic>> filas,
  required String company,
  String rif = '',
  String? logoUrl,
}) async {
  pw.MemoryImage? logo;
  if (logoUrl != null && logoUrl.isNotEmpty) {
    try {
      final r = await http.get(Uri.parse(logoUrl)).timeout(const Duration(seconds: 12));
      if (r.statusCode == 200 && r.bodyBytes.isNotEmpty) logo = pw.MemoryImage(r.bodyBytes);
    } catch (_) {}
  }
  const accent = PdfColor.fromInt(0xFFE96B10);
  const tint = PdfColor.fromInt(0xFFFCEBDD);
  final fechaTxt = _fechaFmt.format(fechaPago);

  pw.Widget th(String t, {pw.TextAlign align = pw.TextAlign.left}) =>
      pw.Padding(padding: const pw.EdgeInsets.symmetric(vertical: 4), child: pw.Text(t, textAlign: align, style: pw.TextStyle(fontSize: 8.5, fontWeight: pw.FontWeight.bold, color: PdfColors.grey700)));
  pw.Widget td(String t, {pw.TextAlign align = pw.TextAlign.left, bool bold = false}) =>
      pw.Padding(padding: const pw.EdgeInsets.symmetric(vertical: 4), child: pw.Text(t, textAlign: align, style: pw.TextStyle(fontSize: 9.5, fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal)));

  final doc = newPdfDoc(title: 'Recibos de utilidades $anio');
  for (final e in filas) {
    final salarioDiario = _d(e['sueldo_usd']) / 30;
    final diasUtilidades = _d(e['dias_utilidades']);
    final monto = _d(e['monto_usd']);
    doc.addPage(pw.Page(
      pageFormat: PdfPageFormat.letter,
      margin: const pw.EdgeInsets.fromLTRB(40, 36, 40, 30),
      build: (ctx) => pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.stretch, children: [
        pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
          pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
            if (logo != null)
              pw.Image(logo, width: 130, height: 40, fit: pw.BoxFit.contain, alignment: pw.Alignment.centerLeft)
            else
              pw.Text(company.isEmpty ? 'NÓMINA' : company.toUpperCase(), style: pw.TextStyle(color: accent, fontWeight: pw.FontWeight.bold, fontSize: 14)),
            if (rif.isNotEmpty) pw.Text(rif.startsWith('RIF') ? rif : 'RIF: $rif', style: const pw.TextStyle(color: PdfColors.grey700, fontSize: 9)),
          ]),
          pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.end, children: [
            pw.Text('RECIBO DE UTILIDADES', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 13, color: accent)),
            pw.Text('Año $anio  ·  Pagado el $fechaTxt', style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey700)),
          ]),
        ]),
        pw.SizedBox(height: 10),
        pw.Text('Según lo previsto en el Art. 132 de la Ley Orgánica del Trabajo, los Trabajadores y las Trabajadoras (L.O.T.T.T.).',
            style: const pw.TextStyle(fontSize: 8.5, color: PdfColors.grey700)),
        pw.SizedBox(height: 10),
        pw.Container(
          padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: const pw.BoxDecoration(color: tint, borderRadius: pw.BorderRadius.all(pw.Radius.circular(5))),
          child: pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, children: [
            pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
              pw.Text('${e['nombre']}', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 12)),
              pw.Text(
                  [if ('${e['cedula'] ?? ''}'.isNotEmpty) 'C.I. ${e['cedula']}', if ('${e['cargo'] ?? ''}'.isNotEmpty) '${e['cargo']}'].join('  ·  '),
                  style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey800)),
            ]),
            pw.Text('${e['dias_trabajados']} días trabajados en $anio', style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey800)),
          ]),
        ),
        pw.SizedBox(height: 10),
        pw.Table(
          columnWidths: const {0: pw.FlexColumnWidth(2.4), 1: pw.FlexColumnWidth(1.2), 2: pw.FlexColumnWidth(1.3), 3: pw.FlexColumnWidth(1.3)},
          border: const pw.TableBorder(horizontalInside: pw.BorderSide(color: PdfColors.grey300, width: .4), bottom: pw.BorderSide(color: PdfColors.grey400, width: .5)),
          children: [
            pw.TableRow(children: [th('Concepto'), th('Días', align: pw.TextAlign.center), th('Salario diario', align: pw.TextAlign.right), th('Total', align: pw.TextAlign.right)]),
            pw.TableRow(children: [
              td('Utilidades año $anio (Art. 132 L.O.T.T.T.)'),
              td(_f2.format(diasUtilidades).replaceAll(',00', ''), align: pw.TextAlign.center),
              td(_usd(salarioDiario), align: pw.TextAlign.right),
              td(_usd(monto), align: pw.TextAlign.right, bold: true),
            ]),
          ],
        ),
        pw.Divider(height: 10, thickness: .5, color: PdfColors.grey500),
        pw.Align(alignment: pw.Alignment.centerRight, child: pw.Text('Total a pagar: ${_usd(monto)}', style: pw.TextStyle(fontSize: 12, fontWeight: pw.FontWeight.bold, color: accent))),
        pw.SizedBox(height: 18),
        pw.Text(
          'El suscrito trabajador declara haber recibido a su entera y total satisfacción la cantidad de ${_usd(monto)}, por concepto de utilidades correspondientes al año $anio, '
          'no quedando nada que reclamar a la empresa por este concepto.',
          style: const pw.TextStyle(fontSize: 8.5, color: PdfColors.grey700),
        ),
        pw.SizedBox(height: 60),
        pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceAround, children: [
          pw.Column(children: [pw.Container(width: 160, height: .6, color: PdfColors.grey700), pw.SizedBox(height: 2), pw.Text('Recibí conforme · ${e['nombre']}', style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700))]),
          pw.Column(children: [pw.Container(width: 140, height: .6, color: PdfColors.grey700), pw.SizedBox(height: 2), pw.Text('Por la empresa', style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700))]),
        ]),
      ]),
    ));
  }
  return doc.save();
}

/// Resumen de Utilidades de un año: una sola tabla con todos los empleados y el total al pie, para archivo o
/// revisión rápida (a diferencia de los recibos individuales, que son uno por hoja para firmar).
Future<Uint8List> buildUtilidadesResumenPdf({
  required int anio,
  required DateTime fechaPago,
  required List<Map<String, dynamic>> filas,
  required String company,
  String rif = '',
  String? logoUrl,
}) async {
  pw.MemoryImage? logo;
  if (logoUrl != null && logoUrl.isNotEmpty) {
    try {
      final r = await http.get(Uri.parse(logoUrl)).timeout(const Duration(seconds: 12));
      if (r.statusCode == 200 && r.bodyBytes.isNotEmpty) logo = pw.MemoryImage(r.bodyBytes);
    } catch (_) {}
  }
  const accent = PdfColor.fromInt(0xFFE96B10);
  final fechaTxt = _fechaFmt.format(fechaPago);
  double sum(String k) => filas.fold<double>(0, (s, e) => s + _d(e[k]));
  final totMonto = sum('monto_usd');

  pw.Widget th(String t, {pw.TextAlign align = pw.TextAlign.left}) =>
      pw.Padding(padding: const pw.EdgeInsets.symmetric(vertical: 4, horizontal: 3), child: pw.Text(t, textAlign: align, style: pw.TextStyle(fontSize: 8.5, fontWeight: pw.FontWeight.bold, color: PdfColors.white)));
  pw.Widget td(String t, {pw.TextAlign align = pw.TextAlign.left, bool bold = false}) =>
      pw.Padding(padding: const pw.EdgeInsets.symmetric(vertical: 3, horizontal: 3), child: pw.Text(t, textAlign: align, style: pw.TextStyle(fontSize: 8.5, fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal)));

  final doc = newPdfDoc(title: 'Resumen de utilidades $anio');
  doc.addPage(pw.MultiPage(
    pageFormat: PdfPageFormat.letter,
    margin: const pw.EdgeInsets.fromLTRB(28, 24, 28, 24),
    header: (ctx) => ctx.pageNumber == 1
        ? pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.stretch, children: [
            pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
              pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
                if (logo != null)
                  pw.Image(logo, width: 110, height: 34, fit: pw.BoxFit.contain, alignment: pw.Alignment.centerLeft)
                else
                  pw.Text(company.isEmpty ? 'NÓMINA' : company.toUpperCase(), style: pw.TextStyle(color: accent, fontWeight: pw.FontWeight.bold, fontSize: 13)),
                if (rif.isNotEmpty) pw.Text(rif.startsWith('RIF') ? rif : 'RIF: $rif', style: const pw.TextStyle(color: PdfColors.grey700, fontSize: 8)),
              ]),
              pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.end, children: [
                pw.Text('RESUMEN DE UTILIDADES', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 12, color: accent)),
                pw.Text('Año $anio  ·  $fechaTxt  ·  ${filas.length} ${filas.length == 1 ? 'empleado' : 'empleados'}', style: const pw.TextStyle(fontSize: 8.5, color: PdfColors.grey700)),
              ]),
            ]),
            pw.SizedBox(height: 8),
          ])
        : pw.SizedBox.shrink(),
    build: (ctx) => [
      pw.Table(
        columnWidths: const {0: pw.FlexColumnWidth(2.3), 1: pw.FlexColumnWidth(1.2), 2: pw.FlexColumnWidth(1.3), 3: pw.FlexColumnWidth(1.4), 4: pw.FlexColumnWidth(1.4)},
        border: const pw.TableBorder(horizontalInside: pw.BorderSide(color: PdfColors.grey300, width: .4), bottom: pw.BorderSide(color: PdfColors.grey400, width: .5)),
        children: [
          pw.TableRow(decoration: const pw.BoxDecoration(color: accent), children: [
            th('Empleado'),
            th('Días trabajados', align: pw.TextAlign.right),
            th('Días utilidades', align: pw.TextAlign.right),
            th('Salario base', align: pw.TextAlign.right),
            th('Total', align: pw.TextAlign.right),
          ]),
          for (final e in filas)
            pw.TableRow(children: [
              td('${e['nombre']}'),
              td(_f0.format(_d(e['dias_trabajados'])), align: pw.TextAlign.right),
              td(_f2.format(_d(e['dias_utilidades'])).replaceAll(',00', ''), align: pw.TextAlign.right),
              td(_usd(e['sueldo_usd']), align: pw.TextAlign.right),
              td(_usd(e['monto_usd']), align: pw.TextAlign.right, bold: true),
            ]),
          pw.TableRow(decoration: const pw.BoxDecoration(color: PdfColors.grey100), children: [
            td('Total', bold: true),
            td(''),
            td(''),
            td(''),
            td(_usd(totMonto), align: pw.TextAlign.right, bold: true),
          ]),
        ],
      ),
    ],
  ));
  return doc.save();
}

/// Horas extras ya pagadas de una quincena: el detalle día a día de cada empleado (con la nota de por qué se
/// trabajó esa hora, si la apuntaron) y el total de horas de cada uno, con el total general al pie.
Future<Uint8List> buildHorasExtrasPdf({
  required String periodo,
  required int pagoId,
  required List<Map<String, dynamic>> registros,
  required String company,
  String rif = '',
  String? logoUrl,
}) async {
  pw.MemoryImage? logo;
  if (logoUrl != null && logoUrl.isNotEmpty) {
    try {
      final r = await http.get(Uri.parse(logoUrl)).timeout(const Duration(seconds: 12));
      if (r.statusCode == 200 && r.bodyBytes.isNotEmpty) logo = pw.MemoryImage(r.bodyBytes);
    } catch (_) {}
  }
  const accent = PdfColor.fromInt(0xFFE96B10);
  final porEmpleado = <String, List<Map<String, dynamic>>>{};
  for (final r in registros) {
    porEmpleado.putIfAbsent('${r['nombre']}', () => []).add(r);
  }
  final nombres = porEmpleado.keys.toList()..sort();
  double totalHoras(List<Map<String, dynamic>> l) => l.fold<double>(0, (s, r) => s + _d(r['horas']));
  final totalGeneral = totalHoras(registros);

  pw.Widget th(String t, {pw.TextAlign align = pw.TextAlign.left}) =>
      pw.Padding(padding: const pw.EdgeInsets.symmetric(vertical: 4, horizontal: 3), child: pw.Text(t, textAlign: align, style: pw.TextStyle(fontSize: 8.5, fontWeight: pw.FontWeight.bold, color: PdfColors.white)));
  pw.Widget td(String t, {pw.TextAlign align = pw.TextAlign.left, bool bold = false, PdfColor? color}) =>
      pw.Padding(padding: const pw.EdgeInsets.symmetric(vertical: 3, horizontal: 3), child: pw.Text(t, textAlign: align, style: pw.TextStyle(fontSize: 8.5, fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal, color: color)));

  final doc = newPdfDoc(title: 'Horas extras pagadas');
  doc.addPage(pw.MultiPage(
    pageFormat: PdfPageFormat.letter,
    margin: const pw.EdgeInsets.fromLTRB(28, 24, 28, 24),
    header: (ctx) => ctx.pageNumber == 1
        ? pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.stretch, children: [
            pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
              pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
                if (logo != null)
                  pw.Image(logo, width: 110, height: 34, fit: pw.BoxFit.contain, alignment: pw.Alignment.centerLeft)
                else
                  pw.Text(company.isEmpty ? 'NÓMINA' : company.toUpperCase(), style: pw.TextStyle(color: accent, fontWeight: pw.FontWeight.bold, fontSize: 13)),
                if (rif.isNotEmpty) pw.Text(rif.startsWith('RIF') ? rif : 'RIF: $rif', style: const pw.TextStyle(color: PdfColors.grey700, fontSize: 8)),
              ]),
              pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.end, children: [
                pw.Text('HORAS EXTRAS PAGADAS', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 12, color: accent)),
                pw.Text('Pago N° ${pagoId.toString().padLeft(4, '0')}  ·  $periodo', style: const pw.TextStyle(fontSize: 8.5, color: PdfColors.grey700)),
              ]),
            ]),
            pw.SizedBox(height: 8),
          ])
        : pw.SizedBox.shrink(),
    build: (ctx) => [
      pw.Table(
        columnWidths: const {0: pw.FlexColumnWidth(1.3), 1: pw.FlexColumnWidth(0.9), 2: pw.FlexColumnWidth(2.8)},
        border: const pw.TableBorder(horizontalInside: pw.BorderSide(color: PdfColors.grey300, width: .4), bottom: pw.BorderSide(color: PdfColors.grey400, width: .5)),
        children: [
          pw.TableRow(decoration: const pw.BoxDecoration(color: accent), children: [
            th('Fecha'),
            th('Horas', align: pw.TextAlign.right),
            th('Nota'),
          ]),
          for (final nombre in nombres) ...[
            pw.TableRow(decoration: const pw.BoxDecoration(color: PdfColors.grey200), children: [
              pw.Padding(padding: const pw.EdgeInsets.symmetric(vertical: 4, horizontal: 3), child: pw.Text(nombre, style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold))),
              td(''),
              td(''),
            ]),
            for (final r in porEmpleado[nombre]!)
              pw.TableRow(children: [
                td(_fecha(r['fecha'])),
                td(_f2.format(_d(r['horas'])), align: pw.TextAlign.right),
                td('${r['nota'] ?? ''}'.trim().isEmpty ? '—' : '${r['nota']}', color: PdfColors.grey700),
              ]),
            pw.TableRow(children: [
              td('Subtotal $nombre', bold: true),
              td(_f2.format(totalHoras(porEmpleado[nombre]!)), align: pw.TextAlign.right, bold: true),
              td(''),
            ]),
          ],
          pw.TableRow(decoration: const pw.BoxDecoration(color: PdfColors.grey100), children: [
            td('Total general', bold: true),
            td('${_f2.format(totalGeneral)} h', align: pw.TextAlign.right, bold: true),
            td(''),
          ]),
        ],
      ),
    ],
  ));
  return doc.save();
}
