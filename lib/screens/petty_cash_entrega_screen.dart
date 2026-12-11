import 'package:inventario/utils/pdf_doc.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import '../models/petty_cash_movement.dart';
import '../services/supabase_service.dart';
import '../utils/document_email.dart';

final _dateFmt = DateFormat('dd/MM/yyyy');
final _numFmt = NumberFormat('#,##0.00', 'es');
final _intFmt = NumberFormat('#,##0', 'es');

/// Comprobante de lo que se entrega a caja mayor en un cuadre: una sección por moneda con el monto, el cuadre del día
/// (lo que queda en la caja principal) y, si se contaron, los billetes por denominación. Sirve para cotejar montos.
class PettyCashEntregaScreen extends StatefulWidget {
  final List<PettyCashMovement> movements; // una entrega por moneda, del mismo cuadre
  const PettyCashEntregaScreen({super.key, required this.movements});

  @override
  State<PettyCashEntregaScreen> createState() => _PettyCashEntregaScreenState();
}

class _PettyCashEntregaScreenState extends State<PettyCashEntregaScreen> {
  late final Future<List<Map<String, dynamic>?>> _cuadres = Future.wait([
    for (final m in widget.movements) SupabaseService.getCashReconciliation(m.movementDate, m.currency),
  ]);

  PettyCashMovement get _first => widget.movements.first;
  // quien entrega el efectivo es el vendedor y quien lo recibe es Cobranza: se toma del ingreso de la entrega
  // (el vuelto que Cobranza le devuelve al vendedor va al revés, así que no se usa para este dato)
  PettyCashMovement get _ingreso => widget.movements.firstWhere((m) => m.type == PettyCashType.ingreso, orElse: () => _first);
  String get _by => _ingreso.deliveredBy ?? _ingreso.deliveredBySellerName ?? '-';
  String get _to => _ingreso.receivedBy ?? _ingreso.receivedBySellerName ?? '-';

  static String _money(String cur, num v) => '${cur == 'COP' ? 'COP \$' : '\$'}${_numFmt.format(v)}';

  static List<(String, String, bool)> _rows(String cur, PettyCashMovement m, Map<String, dynamic>? r) {
    num n(String k) => (r?[k] as num?) ?? 0;
    if (r == null) return [('Entregado a caja mayor', _money(cur, m.amount), true)];
    return [
      ('Saldo inicial', _money(cur, n('opening_balance')), false),
      ('+ Ingresos del día', _money(cur, n('total_ingresos')), false),
      ('- Retiros del día', _money(cur, n('total_retiros')), false),
      ('Saldo final de la caja', _money(cur, n('closing_balance')), true),
      ('Entregado a caja mayor', _money(cur, m.amount), true),
      ('Queda en la caja principal', _money(cur, n('closing_balance') - m.amount), true),
    ];
  }

  static List<MapEntry<int, int>> _bills(PettyCashMovement m) {
    final l = (m.billBreakdown ?? const <String, int>{}).entries.map((e) => MapEntry(int.parse(e.key), e.value)).toList();
    l.sort((a, b) => b.key.compareTo(a.key));
    return l;
  }

  Future<pw.Document> _pdf() async {
    final cuadres = await _cuadres;
    final doc = newPdfDoc();
    pw.TextStyle b(double s) => pw.TextStyle(fontSize: s, fontWeight: pw.FontWeight.bold);
    pw.TextStyle t(double s) => pw.TextStyle(fontSize: s);
    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.letter,
        margin: const pw.EdgeInsets.all(36),
        build: (_) => [
          pw.Text('ENTREGA A CAJA MAYOR', style: b(16)),
          pw.Text(_dateFmt.format(_first.movementDate), style: t(10)),
          pw.Divider(),
          for (var i = 0; i < widget.movements.length; i++) ...[
            pw.SizedBox(height: 8),
            pw.Text(widget.movements[i].currency == 'COP' ? 'Pesos colombianos' : 'Dólares', style: b(12)),
            pw.Text(_money(widget.movements[i].currency, widget.movements[i].amount), style: b(22)),
            pw.SizedBox(height: 4),
            for (final r in _rows(widget.movements[i].currency, widget.movements[i], cuadres[i]))
              pw.Row(children: [
                pw.Expanded(child: pw.Text(r.$1, style: r.$3 ? b(10) : t(10))),
                pw.Text(r.$2, style: r.$3 ? b(10) : t(10)),
              ]),
            if (_bills(widget.movements[i]).isNotEmpty) ...[
              pw.SizedBox(height: 6),
              pw.Text('Detalle de billetes', style: b(10)),
              for (final e in _bills(widget.movements[i]))
                pw.Row(children: [
                  pw.Expanded(child: pw.Text('${e.value} x ${widget.movements[i].currency == 'COP' ? 'COP \$' : '\$'}${_intFmt.format(e.key)}', style: t(10))),
                  pw.Text(_money(widget.movements[i].currency, e.key * e.value), style: t(10)),
                ]),
            ],
            pw.SizedBox(height: 8),
            pw.Divider(),
          ],
          pw.SizedBox(height: 8),
          pw.Text('Entregado por: $_by', style: t(11)),
          pw.SizedBox(height: 6),
          pw.Text('Recibido por: $_to', style: t(11)),
          pw.SizedBox(height: 50),
          pw.Row(children: [
            pw.Expanded(child: pw.Column(children: [pw.Divider(), pw.Text('Firma de quien entrega', style: t(9))])),
            pw.SizedBox(width: 24),
            pw.Expanded(child: pw.Column(children: [pw.Divider(), pw.Text('Firma de quien recibe', style: t(9))])),
          ]),
        ],
      ),
    );
    return doc;
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    Widget row((String, String, bool) r) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(children: [
            Expanded(child: Text(r.$1, style: TextStyle(fontSize: 13, fontWeight: r.$3 ? FontWeight.w800 : FontWeight.w500))),
            Text(r.$2, style: TextStyle(fontSize: 13, fontWeight: r.$3 ? FontWeight.w800 : FontWeight.w600)),
          ]),
        );
    return Scaffold(
      appBar: AppBar(
        title: const Text('Entrega a Caja Mayor'),
        actions: [
          Tooltip(
            message: 'Enviar por correo',
            child: IconButton(
              icon: const Icon(Icons.mail_outline_rounded),
              onPressed: () {
                final bytes = _pdf().then((d) => d.save())..ignore();
                showEmailPdf(context, docTitle: 'Entrega a Caja Mayor', pdf: bytes, filename: 'entrega_caja_mayor.pdf');
              },
            ),
          ),
          Tooltip(
            message: 'Imprimir',
            child: IconButton(icon: const Icon(Icons.print_rounded), onPressed: () async => Printing.layoutPdf(onLayout: (_) async => (await _pdf()).save())),
          ),
          const SizedBox(width: 8),
        ],
      ),
      backgroundColor: cs.surfaceContainerLow,
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Container(
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(color: cs.surface, borderRadius: BorderRadius.circular(16), border: Border.all(color: cs.outlineVariant)),
              child: FutureBuilder<List<Map<String, dynamic>?>>(
                future: _cuadres,
                builder: (context, snap) {
                  final cuadres = snap.data;
                  return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    const Text('ENTREGA A CAJA MAYOR', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                    Text(_dateFmt.format(_first.movementDate), style: TextStyle(color: cs.onSurfaceVariant, fontSize: 12)),
                    const Divider(height: 28),
                    if (cuadres == null) const Padding(padding: EdgeInsets.all(20), child: Center(child: CircularProgressIndicator())),
                    if (cuadres != null)
                      for (var i = 0; i < widget.movements.length; i++) ...[
                        Text(widget.movements[i].currency == 'COP' ? 'Pesos colombianos' : 'Dólares', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                        Text(_money(widget.movements[i].currency, widget.movements[i].amount), style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w900)),
                        const SizedBox(height: 6),
                        for (final r in _rows(widget.movements[i].currency, widget.movements[i], cuadres[i])) row(r),
                        if (_bills(widget.movements[i]).isNotEmpty) ...[
                          const SizedBox(height: 8),
                          Text('Detalle de billetes', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                          for (final e in _bills(widget.movements[i]))
                            row(('${e.value} × ${widget.movements[i].currency == 'COP' ? 'COP \$' : '\$'}${_intFmt.format(e.key)}', _money(widget.movements[i].currency, e.key * e.value), false)),
                        ],
                        const Divider(height: 28),
                      ],
                    Text('Entregado por', style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
                    Text(_by, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
                    const SizedBox(height: 12),
                    Text('Recibido por', style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
                    Text(_to, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
                    const SizedBox(height: 32),
                    Row(children: [
                      Expanded(child: Column(children: [const Divider(), Text('Firma de quien entrega', style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant))])),
                      const SizedBox(width: 24),
                      Expanded(child: Column(children: [const Divider(), Text('Firma de quien recibe', style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant))])),
                    ]),
                  ]);
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}
