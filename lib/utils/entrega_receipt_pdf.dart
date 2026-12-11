import 'package:inventario/utils/pdf_doc.dart';
import 'dart:typed_data';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import '../services/role_session.dart';
import '../services/supabase_service.dart';

final _usd = NumberFormat('#,##0.00', 'es');
final _cop = NumberFormat('#,##0', 'es');
final _stamp0 = DateFormat('dd/MM/yyyy hh:mm a', 'es');

String _stamp(DateTime d) => _stamp0.format(d).replaceAll(' ', ' ').replaceAll(' ', ' ');
String _ing(Object? n) => n == null ? '-' : '${n}'.padLeft(4, '0');
double _d(Object? v) => (v as num?)?.toDouble() ?? 0;

/// Recibo de la entrega de efectivo del vendedor a Cobranza: por cliente, las facturas que abona, los dólares y los pesos entregados
/// (solo el monto de cada moneda), el saldo que le queda por pagar al cliente y el número de ingreso de Caja.
Future<Uint8List> buildEntregaReceiptPdf(Map<String, dynamic> data, {required String company, String rif = '', String? logoUrl, String issuer = ''}) async {
  // el VENDEDOR entrega el efectivo y COBRANZA (quien lo cuenta y lo recibe) firma el recibo.
  // Quien recibió es el que quedó registrado en la entrega (no quien reimprime el recibo después).
  final entregadoPor = '${data['seller']}';
  final recibidoPor = ('${data['received_by'] ?? ''}').trim().isNotEmpty ? '${data['received_by']}' : issuer;
  pw.MemoryImage? logo;
  if (logoUrl != null && logoUrl.isNotEmpty) {
    try {
      final r = await http.get(Uri.parse(logoUrl)).timeout(const Duration(seconds: 12));
      if (r.statusCode == 200 && r.bodyBytes.isNotEmpty) logo = pw.MemoryImage(r.bodyBytes);
    } catch (_) {}
  }
  const accent = PdfColor.fromInt(0xFFE96B10);
  const tint = PdfColor.fromInt(0xFFFCEBDD);

  final lines = [for (final l in (data['lines'] as List? ?? const [])) Map<String, dynamic>.from(l as Map)];
  // un renglón por cliente: sus ingresos, facturas, dólares, pesos y lo que aún debe
  final byClient = <String, Map<String, dynamic>>{};
  for (final l in lines) {
    final key = '${l['client_id'] ?? l['client_name']}';
    final g = byClient.putIfAbsent(key, () => {
          'name': '${l['client_name']}',
          'usd': 0.0,
          'cop': 0.0,
          'ingresos': <String>[],
          'facturas': <String, double>{},
          'saldo': _d(l['saldo_cliente']),
        });
    if (l['currency'] == 'USD') g['usd'] = (g['usd'] as double) + _d(l['amount']);
    if (l['currency'] == 'COP') g['cop'] = (g['cop'] as double) + _d(l['amount']);
    final ing = _ing(l['ingreso']);
    if (!(g['ingresos'] as List<String>).contains(ing)) (g['ingresos'] as List<String>).add(ing);
    for (final f in (l['facturas'] as List? ?? const [])) {
      final m = Map<String, dynamic>.from(f as Map);
      final k = '#${m['sale_number']}';
      (g['facturas'] as Map<String, double>)[k] = ((g['facturas'] as Map<String, double>)[k] ?? 0) + _d(m['aplicado_usd']);
    }
  }
  final rows = byClient.values.toList();
  final totUsd = rows.fold(0.0, (s, g) => s + (g['usd'] as double));
  final totCop = rows.fold(0.0, (s, g) => s + (g['cop'] as double));
  final created = DateTime.tryParse('${data['created_at']}')?.toLocal() ?? DateTime.now();
  final vuelto = [for (final v in (data['vuelto_ingresos'] as List? ?? const [])) Map<String, dynamic>.from(v as Map)];
  final retiros = vuelto.where((v) => v['type'] == 'retiro').toList();
  final numero = '${data['entrega_id']}'.padLeft(4, '0');

  final doc = newPdfDoc();
  doc.addPage(
    pw.MultiPage(
      pageFormat: PdfPageFormat.letter,
      margin: const pw.EdgeInsets.all(32),
      footer: (c) => pw.Align(alignment: pw.Alignment.centerRight, child: pw.Text('Página ${c.pageNumber} de ${c.pagesCount}', style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey600))),
      build: (ctx) => [
        pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, crossAxisAlignment: pw.CrossAxisAlignment.center, children: [
          pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
            if (logo != null)
              pw.Image(logo, width: 150, height: 52, fit: pw.BoxFit.contain, alignment: pw.Alignment.centerLeft)
            else
              pw.Text(company.isEmpty ? 'RECIBO DE ENTREGA' : company.toUpperCase(), style: pw.TextStyle(color: accent, fontWeight: pw.FontWeight.bold, fontSize: 15)),
            if (rif.isNotEmpty) pw.Text(rif.startsWith('RIF') ? rif : 'RIF: $rif', style: const pw.TextStyle(color: PdfColors.grey700, fontSize: 9)),
          ]),
          pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.end, children: [
            pw.Text('RECIBO DE ENTREGA DE EFECTIVO', style: pw.TextStyle(color: accent, fontWeight: pw.FontWeight.bold, fontSize: 13)),
            pw.Text('N° de entrega $numero', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 11)),
            pw.Text(_stamp(created), style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey700)),
          ]),
        ]),
        pw.SizedBox(height: 6),
        pw.Container(height: 2, color: accent),
        pw.SizedBox(height: 10),
        pw.Row(children: [
          pw.Expanded(child: pw.Text('Entregado por (vendedor): $entregadoPor', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 11))),
          pw.Expanded(child: pw.Text('Recibido por (Cobranza): $recibidoPor', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 11))),
        ]),
        pw.SizedBox(height: 10),
        pw.TableHelper.fromTextArray(
          headers: ['Ingreso N°', 'Cliente', 'Facturas que abona', 'Dólares', 'Pesos', 'Saldo del cliente'],
          data: [
            for (final g in rows)
              [
                (g['ingresos'] as List<String>).join(', '),
                g['name'] as String,
                (g['facturas'] as Map<String, double>).entries.map((e) => '${e.key} (\$${_usd.format(e.value)})').join('\n'),
                (g['usd'] as double) > 0 ? '\$${_usd.format(g['usd'])}' : '-',
                (g['cop'] as double) > 0 ? 'COP ${_cop.format(g['cop'])}' : '-',
                '\$${_usd.format(g['saldo'])}',
              ],
          ],
          headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9),
          cellStyle: const pw.TextStyle(fontSize: 9),
          headerDecoration: const pw.BoxDecoration(color: tint),
          cellAlignments: {0: pw.Alignment.centerLeft, 1: pw.Alignment.centerLeft, 2: pw.Alignment.centerLeft, 3: pw.Alignment.centerRight, 4: pw.Alignment.centerRight, 5: pw.Alignment.centerRight},
          columnWidths: {
            0: const pw.FixedColumnWidth(54),
            1: const pw.FlexColumnWidth(2.6),
            2: const pw.FlexColumnWidth(2.2),
            3: const pw.FixedColumnWidth(62),
            4: const pw.FixedColumnWidth(74),
            5: const pw.FixedColumnWidth(66),
          },
          border: pw.TableBorder.all(color: tint, width: 0.8),
          cellPadding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 4),
        ),
        pw.SizedBox(height: 10),
        pw.Container(
          padding: const pw.EdgeInsets.all(10),
          decoration: pw.BoxDecoration(color: tint, borderRadius: pw.BorderRadius.circular(6)),
          child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
            pw.Text('TOTAL ENTREGADO', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 11, color: accent)),
            pw.SizedBox(height: 3),
            pw.Text('Dólares: \$${_usd.format(totUsd)}', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 13)),
            pw.Text('Pesos: COP ${_cop.format(totCop)}', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 13)),
          ]),
        ),
        if (retiros.isNotEmpty || _d(data['change_usd']) > 0) ...[
          pw.SizedBox(height: 8),
          pw.Text(
            'Vuelto entregado al vendedor: ${[
              if (_d(data['change_usd']) > 0) '\$${_usd.format(_d(data['change_usd']))}',
              for (final r in retiros.where((r) => r['currency'] == 'COP')) 'COP ${_cop.format(_d(r['amount']))}',
            ].join(' + ')}',
            style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold),
          ),
        ],
        if ((data['note'] ?? '').toString().trim().isNotEmpty) ...[
          pw.SizedBox(height: 8),
          pw.Text('Nota: ${'${data['note']}'.replaceAll('→', ':')}', style: const pw.TextStyle(fontSize: 8.5, color: PdfColors.grey800)),
        ],
        pw.SizedBox(height: 46),
        pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceAround, children: [
          pw.Column(children: [pw.Container(width: 190, height: 1, color: PdfColors.grey700), pw.SizedBox(height: 3), pw.Text('Entregado por (vendedor) · $entregadoPor', style: const pw.TextStyle(fontSize: 9))]),
          pw.Column(children: [pw.Container(width: 190, height: 1, color: PdfColors.grey700), pw.SizedBox(height: 3), pw.Text('Recibido por (Cobranza) · $recibidoPor', style: const pw.TextStyle(fontSize: 9))]),
        ]),
      ],
    ),
  );
  return doc.save();
}

/// Abre el cuadro de impresión (o la descarga del PDF en la web) con el recibo de una entrega.
Future<void> printEntregaReceipt(int entregaId, {required String company, String rif = '', String? logoUrl}) async {
  final data = await SupabaseService.getEntregaReceipt(entregaId);
  String issuer = RoleSession.displayName;
  if (issuer.isEmpty) {
    try {
      issuer = await SupabaseService.currentUserLabel();
    } catch (_) {}
  }
  final bytes = await buildEntregaReceiptPdf(data, company: company, rif: rif, logoUrl: logoUrl, issuer: issuer);
  await Printing.layoutPdf(name: 'recibo-entrega-${'$entregaId'.padLeft(4, '0')}.pdf', onLayout: (_) async => bytes);
}
