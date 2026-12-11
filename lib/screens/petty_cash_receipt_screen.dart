import 'package:inventario/utils/pdf_doc.dart';
import '../utils/document_email.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import '../models/petty_cash_movement.dart';
import '../services/supabase_service.dart';
import '../widgets/cobranza_pagos_section.dart';
import '../widgets/movement_receipts.dart';

final _dateFmt = DateFormat('dd/MM/yyyy');
final _numFmt = NumberFormat('#,##0.00', 'es');
final _intFmt = NumberFormat('#,##0', 'es');

class PettyCashReceiptScreen extends StatelessWidget {
  final PettyCashMovement movement;
  PettyCashReceiptScreen({super.key, required this.movement});

  /// Quién recibe, si se corrigió desde esta pantalla (el comprobante y el PDF usan este nombre).
  final ValueNotifier<String?> _received = ValueNotifier<String?>(null);

  /// A quién se le carga la deuda del préstamo, si es distinto de quien recibe y se corrigió desde aquí.
  final ValueNotifier<String?> _debtor = ValueNotifier<String?>(null);

  bool get _isIngreso => movement.type == PettyCashType.ingreso;

  /// Préstamos a socios/personal: el dinero lo puede recibir alguien distinto de quien queda debiendo.
  bool get _isLoanConcept => (movement.concept ?? '').startsWith('Préstamos socios y tipo de personal');

  String get _formattedAmount {
    final symbol = movement.currency == 'COP' ? 'COP \$' : '\$';
    return '$symbol${_numFmt.format(movement.amount)}';
  }

  String get _deliveredByName =>
      movement.deliveredBy ?? movement.deliveredBySellerName ?? movement.sellerName ?? '-';

  String get _receivedByName =>
      _received.value ?? movement.receivedBy ?? movement.receivedBySellerName ?? '-';

  String get _debtorName => _debtor.value ?? movement.debtorName ?? '-';

  /// Se puede escribir o corregir quién recibe (no en la entrega a Caja mayor, que tiene su propio recibo).
  Future<void> _editReceivedBy(BuildContext context) async {
    final ctrl = TextEditingController(text: _receivedByName == '-' ? '' : _receivedByName);
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Quién recibe'),
        content: TextField(controller: ctrl, autofocus: true, textCapitalization: TextCapitalization.characters, decoration: const InputDecoration(labelText: 'Nombre de quien recibe', border: OutlineInputBorder())),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text.trim()), child: const Text('Guardar')),
        ],
      ),
    );
    if (name == null || name.isEmpty || movement.id == null) return;
    try {
      await SupabaseService.setPettyCashReceivedBy(movement.id!, name);
      _received.value = name;
    } catch (e) {
      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('No se pudo guardar: $e')));
    }
  }

  /// Se puede escribir o corregir a quién se le carga la deuda del préstamo (si es distinto de quien recibe).
  /// Corrige también la cuenta por cobrar ya creada (nombre y, si corresponde, si es socio o personal).
  Future<void> _editDebtorName(BuildContext context) async {
    final ctrl = TextEditingController(text: _debtorName == '-' ? '' : _debtorName);
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('A quién se le carga el préstamo'),
        content: TextField(controller: ctrl, autofocus: true, textCapitalization: TextCapitalization.words, decoration: const InputDecoration(labelText: 'Nombre de quien queda debiendo', border: OutlineInputBorder())),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text.trim()), child: const Text('Guardar')),
        ],
      ),
    );
    if (name == null || name.isEmpty || movement.id == null) return;
    try {
      await SupabaseService.setPettyCashDebtorName(movement.id!, name);
      _debtor.value = name;
    } catch (e) {
      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('No se pudo guardar: $e')));
    }
  }

  bool get _isEntrega => movement.type == PettyCashType.depositoCajaFuerte;

  String get _title => _isIngreso ? 'Comprobante de Ingreso' : (_isEntrega ? 'Entrega a Caja Mayor' : 'Comprobante de Retiro');

  String _money(num v) => '${movement.currency == 'COP' ? 'COP \$' : '\$'}${_numFmt.format(v)}';

  /// Cuadre del día de una entrega a caja mayor: saldo inicial, ingresos, retiros, saldo final y lo que queda en la caja principal.
  Future<Map<String, dynamic>?> _cuadre() => _isEntrega ? SupabaseService.getCashReconciliation(movement.movementDate, movement.currency) : Future.value(null);

  List<(String, String, bool)> _cuadreRows(Map<String, dynamic> r) {
    num n(String k) => (r[k] as num?) ?? 0;
    final queda = n('closing_balance') - n('amount_to_safe');
    return [
      ('Saldo inicial', _money(n('opening_balance')), false),
      ('+ Ingresos del día', _money(n('total_ingresos')), false),
      ('- Retiros del día', _money(n('total_retiros')), false),
      ('Saldo final de la caja', _money(n('closing_balance')), true),
      ('Entregado a caja mayor', _money(n('amount_to_safe')), false),
      ('Queda en la caja principal', _money(queda), true),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: Text(_title),
        actions: [
          Tooltip(
            message: 'Enviar por correo',
            child: IconButton(onPressed: () => _emailPdf(context), icon: const Icon(Icons.mail_outline_rounded)),
          ),
          Tooltip(
            message: 'Imprimir',
            child: IconButton(onPressed: _printPdf, icon: const Icon(Icons.print_rounded)),
          ),
          const SizedBox(width: 8),
        ],
      ),
      backgroundColor: colorScheme.surfaceContainerLow,
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Column(children: [
            Container(
              padding: const EdgeInsets.all(28),
              decoration: BoxDecoration(
                color: colorScheme.surface,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: colorScheme.outlineVariant),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(_title.toUpperCase(),
                          style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                      if (movement.receiptNumber != null)
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                          decoration: BoxDecoration(
                              color: colorScheme.primaryContainer,
                              borderRadius: BorderRadius.circular(8)),
                          child: Text(
                              'N° ${movement.receiptNumber!.toString().padLeft(4, '0')}',
                              style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  color: colorScheme.onPrimaryContainer)),
                        ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(_dateFmt.format(movement.movementDate),
                      style: TextStyle(color: colorScheme.onSurfaceVariant, fontSize: 12)),
                  const Divider(height: 28),
                  Text('Monto', style: TextStyle(fontSize: 12, color: colorScheme.onSurfaceVariant)),
                  Text(_formattedAmount,
                      style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w900)),
                  if (movement.currency == 'COP' && movement.exchangeRate != null) ...[
                    const SizedBox(height: 2),
                    Text(
                      'Tasa: ${_intFmt.format(movement.exchangeRate)} COP/USD  ·  ≈ \$${_numFmt.format(movement.amount / movement.exchangeRate!)}',
                      style: TextStyle(fontSize: 12, color: colorScheme.onSurfaceVariant),
                    ),
                  ],
                  if (movement.amountInWords != null) ...[
                    const SizedBox(height: 14),
                    Text('SON:',
                        style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: colorScheme.onSurfaceVariant,
                            letterSpacing: 1)),
                    const SizedBox(height: 4),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                      decoration: BoxDecoration(
                        border: Border(
                          top: BorderSide(color: colorScheme.onSurface, width: 1),
                          bottom: BorderSide(color: colorScheme.onSurface, width: 1),
                        ),
                      ),
                      child: Text(
                        movement.amountInWords!,
                        style: const TextStyle(
                            fontWeight: FontWeight.w700, fontSize: 15, letterSpacing: 0.3),
                      ),
                    ),
                  ],
                  if (movement.billBreakdown != null && movement.billBreakdown!.isNotEmpty) ...[
                    const SizedBox(height: 16),
                    Text('Detalle de billetes',
                        style: TextStyle(fontSize: 12, color: colorScheme.onSurfaceVariant)),
                    const SizedBox(height: 4),
                    ..._sortedBreakdown().map((e) {
                      final symbol = movement.currency == 'COP' ? 'COP \$' : '\$';
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: Text(
                          '${e.value} × $symbol${_intFmt.format(e.key)}',
                          style: const TextStyle(fontSize: 12.5),
                        ),
                      );
                    }),
                  ],
                  if (_isEntrega)
                    FutureBuilder<Map<String, dynamic>?>(
                      future: _cuadre(),
                      builder: (context, snap) {
                        final r = snap.data;
                        if (r == null) return const SizedBox.shrink();
                        return Padding(
                          padding: const EdgeInsets.only(top: 16),
                          child: Column(children: [
                            for (final row in _cuadreRows(r))
                              Padding(
                                padding: const EdgeInsets.symmetric(vertical: 2),
                                child: Row(children: [
                                  Expanded(child: Text(row.$1, style: TextStyle(fontSize: 13, fontWeight: row.$3 ? FontWeight.w800 : FontWeight.w500))),
                                  Text(row.$2, style: TextStyle(fontSize: 13, fontWeight: row.$3 ? FontWeight.w800 : FontWeight.w600)),
                                ]),
                              ),
                          ]),
                        );
                      },
                    ),
                  const SizedBox(height: 20),
                  if (movement.concept != null && movement.concept!.isNotEmpty) ...[
                    _Field('Concepto', movement.concept!),
                    const SizedBox(height: 12),
                  ],
                  if (movement.notes != null && movement.notes!.isNotEmpty) ...[
                    _Field('Observación', movement.notes!),
                    const SizedBox(height: 12),
                  ],
                  _Field('Entregado por', _deliveredByName),
                  const SizedBox(height: 12),
                  ValueListenableBuilder<String?>(
                    valueListenable: _received,
                    builder: (context, _, __) => Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                      Expanded(child: _Field('Recibido por', _receivedByName)),
                      if (!_isEntrega && movement.id != null)
                        IconButton(tooltip: 'Escribir o corregir quién recibe', icon: Icon(Icons.edit_outlined, size: 18, color: colorScheme.primary), onPressed: () => _editReceivedBy(context)),
                    ]),
                  ),
                  if (_isLoanConcept) ...[
                    const SizedBox(height: 12),
                    ValueListenableBuilder<String?>(
                      valueListenable: _debtor,
                      builder: (context, _, __) => Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                        Expanded(child: _Field('Cargado a (queda debiendo)', _debtorName)),
                        if (movement.id != null)
                          IconButton(tooltip: 'Escribir o corregir a quién se le carga', icon: Icon(Icons.edit_outlined, size: 18, color: colorScheme.primary), onPressed: () => _editDebtorName(context)),
                      ]),
                    ),
                  ],
                  const SizedBox(height: 32),
                  Row(
                    children: [
                      Expanded(
                        child: Column(children: [
                          const Divider(),
                          const SizedBox(height: 4),
                          Text('Firma de quien entrega',
                              style: TextStyle(fontSize: 11, color: colorScheme.onSurfaceVariant)),
                        ]),
                      ),
                      const SizedBox(width: 24),
                      Expanded(
                        child: Column(children: [
                          const Divider(),
                          const SizedBox(height: 4),
                          Text('Firma de quien recibe',
                              style: TextStyle(fontSize: 11, color: colorScheme.onSurfaceVariant)),
                        ]),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            if (movement.id != null && (movement.concept ?? '').startsWith('Cobranza'))
              Padding(
                padding: const EdgeInsets.only(top: 16),
                child: _CobranzaDetail(movementId: movement.id!),
              ),
            if (movement.entregaId != null)
              Padding(
                padding: const EdgeInsets.only(top: 16),
                child: _EntregaDetail(entregaId: movement.entregaId!),
              ),
            if (movement.id != null)
              Container(
                width: double.infinity,
                margin: const EdgeInsets.only(top: 16),
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(color: colorScheme.surface, borderRadius: BorderRadius.circular(16), border: Border.all(color: colorScheme.outlineVariant)),
                child: MovementReceipts(kind: 'caja', movementId: movement.id!, initial: movement.receipts),
              ),
            ]),
          ),
        ),
      ),
    );
  }

  List<MapEntry<int, int>> _sortedBreakdown() {
    final entries = movement.billBreakdown!.entries
        .map((e) => MapEntry(int.parse(e.key), e.value))
        .toList();
    entries.sort((a, b) => b.key.compareTo(a.key));
    return entries;
  }

  Future<pw.Document> _buildPdfDoc() async {
    final pdf = newPdfDoc();
    final cuadre = await _cuadre();
    // MultiPage (no Page): si el contenido no cabe en una sola hoja A5 -por ejemplo, cuando se suma la línea
    // "Cargado a"-, pasa a una segunda página en vez de recortarse en silencio y perder la firma.
    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a5,
        margin: const pw.EdgeInsets.all(28),
        build: (context) => [
              pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Text(_title.toUpperCase(),
                      style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 14)),
                  if (movement.receiptNumber != null)
                    pw.Text('N° ${movement.receiptNumber!.toString().padLeft(4, '0')}',
                        style: pw.TextStyle(fontWeight: pw.FontWeight.bold)),
                ],
              ),
              pw.SizedBox(height: 2),
              pw.Text(_dateFmt.format(movement.movementDate), style: const pw.TextStyle(fontSize: 10)),
              pw.Divider(),
              pw.SizedBox(height: 8),
              pw.Text('Monto', style: const pw.TextStyle(fontSize: 10)),
              pw.Text(_formattedAmount, style: pw.TextStyle(fontSize: 26, fontWeight: pw.FontWeight.bold)),
              if (movement.currency == 'COP' && movement.exchangeRate != null)
                pw.Text(
                  'Tasa: ${_intFmt.format(movement.exchangeRate)} COP/USD  -  aprox. \$${_numFmt.format(movement.amount / movement.exchangeRate!)}',
                  style: const pw.TextStyle(fontSize: 9),
                ),
              if (movement.amountInWords != null) ...[
                pw.SizedBox(height: 10),
                pw.Text('SON:', style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold)),
                pw.SizedBox(height: 3),
                pw.Container(
                  width: double.infinity,
                  padding: const pw.EdgeInsets.symmetric(vertical: 8),
                  decoration: const pw.BoxDecoration(
                    border: pw.Border(top: pw.BorderSide(), bottom: pw.BorderSide()),
                  ),
                  child: pw.Text(movement.amountInWords!,
                      style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 12)),
                ),
              ],
              if (movement.billBreakdown != null && movement.billBreakdown!.isNotEmpty) ...[
                pw.SizedBox(height: 10),
                pw.Text('Detalle de billetes', style: const pw.TextStyle(fontSize: 10)),
                ..._sortedBreakdown().map((e) {
                  final symbol = movement.currency == 'COP' ? 'COP \$' : '\$';
                  return pw.Text('${e.value} x $symbol${_intFmt.format(e.key)}',
                      style: const pw.TextStyle(fontSize: 10));
                }),
              ],
              if (cuadre != null) ...[
                pw.SizedBox(height: 10),
                for (final row in _cuadreRows(cuadre))
                  pw.Row(children: [
                    pw.Expanded(child: pw.Text(row.$1, style: pw.TextStyle(fontSize: 10, fontWeight: row.$3 ? pw.FontWeight.bold : pw.FontWeight.normal))),
                    pw.Text(row.$2, style: pw.TextStyle(fontSize: 10, fontWeight: row.$3 ? pw.FontWeight.bold : pw.FontWeight.normal)),
                  ]),
              ],
              pw.SizedBox(height: 14),
              if (movement.concept != null && movement.concept!.isNotEmpty) ...[
                pw.Text('Concepto: ${movement.concept}', style: const pw.TextStyle(fontSize: 11)),
                pw.SizedBox(height: 8),
              ],
              if (movement.notes != null && movement.notes!.isNotEmpty) ...[
                pw.Text('Observación: ${movement.notes}', style: const pw.TextStyle(fontSize: 11)),
                pw.SizedBox(height: 8),
              ],
              pw.Text('Entregado por: $_deliveredByName', style: const pw.TextStyle(fontSize: 11)),
              pw.SizedBox(height: 8),
              pw.Text('Recibido por: $_receivedByName', style: const pw.TextStyle(fontSize: 11)),
              if (_isLoanConcept) ...[
                pw.SizedBox(height: 8),
                pw.Text('Cargado a: $_debtorName', style: const pw.TextStyle(fontSize: 11)),
              ],
              pw.SizedBox(height: 40),
              pw.Row(
                children: [
                  pw.Expanded(
                    child: pw.Column(children: [
                      pw.Divider(),
                      pw.Text('Firma de quien entrega', style: const pw.TextStyle(fontSize: 9)),
                    ]),
                  ),
                  pw.SizedBox(width: 24),
                  pw.Expanded(
                    child: pw.Column(children: [
                      pw.Divider(),
                      pw.Text('Firma de quien recibe', style: const pw.TextStyle(fontSize: 9)),
                    ]),
                  ),
                ],
              ),
            ],
      ),
    );
    return pdf;
  }

  Future<void> _printPdf() async {
    final doc = await _buildPdfDoc();
    await Printing.layoutPdf(onLayout: (_) => doc.save());
  }

  /// Envía el recibo en PDF por correo (se escribe el correo; también el propio).
  Future<void> _emailPdf(BuildContext context) {
    final bytes = _buildPdfDoc().then((d) => d.save())..ignore();
    return showEmailPdf(context, docTitle: _title, pdf: bytes, filename: 'recibo.pdf');
  }
}

class _Field extends StatelessWidget {
  final String label;
  final String value;
  const _Field(this.label, this.value);

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
        Text(value, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
      ],
    );
  }
}

/// Entrega de efectivo del vendedor a la que pertenece este ingreso: lo esperado, lo contado y los billetes por denominación.
class _EntregaDetail extends StatelessWidget {
  final int entregaId;
  const _EntregaDetail({required this.entregaId});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return FutureBuilder<Map<String, dynamic>?>(
      future: SupabaseService.getCobranzaEntrega(entregaId),
      builder: (context, snap) {
        final e = snap.data;
        if (snap.connectionState != ConnectionState.done || e == null) return const SizedBox.shrink();
        final fmt = NumberFormat('#,##0', 'es');
        final dec = NumberFormat('#,##0.00', 'es');
        String money(String cur, num v) => cur == 'COP' ? 'COP \$${fmt.format(v)}' : '\$${dec.format(v)}';
        final expected = Map<String, dynamic>.from(e['expected'] as Map? ?? {});
        final counted = Map<String, dynamic>.from(e['counted'] as Map? ?? {});
        final breakdown = e['breakdown'] is Map ? Map<String, dynamic>.from(e['breakdown'] as Map) : <String, dynamic>{};
        final when = DateTime.tryParse('${e['created_at']}')?.toLocal();
        return Container(
          width: double.infinity,
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(color: cs.surface, borderRadius: BorderRadius.circular(16), border: Border.all(color: cs.outlineVariant)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Entrega de efectivo${e['seller'] != null ? ' · ${e['seller']}' : ''}', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
            Text('Recibió ${e['received_by'] ?? 'Oficina'}${when == null ? '' : ' · ${DateFormat('dd/MM/yyyy HH:mm').format(when)}'}', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
            for (final cur in const ['USD', 'COP'])
              if (((expected[cur] as num?) ?? 0) > 0 || ((counted[cur] as num?) ?? 0) > 0) ...[
                const SizedBox(height: 10),
                Text('${cur == 'USD' ? 'Dólares' : 'Pesos'}: esperado ${money(cur, (expected[cur] as num?) ?? 0)} · contado ${money(cur, (counted[cur] as num?) ?? 0)}',
                    style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                if (breakdown[cur] is Map)
                  for (final b in (Map<String, dynamic>.from(breakdown[cur] as Map).entries.toList()..sort((a, b) => int.parse(b.key).compareTo(int.parse(a.key)))))
                    Text('${b.value} × ${cur == 'COP' ? 'COP \$' : '\$'}${fmt.format(int.parse(b.key))}', style: const TextStyle(fontSize: 12.5)),
              ],
            if ((e['note'] ?? '').toString().isNotEmpty) ...[
              const SizedBox(height: 8),
              Text('Nota: ${e['note']}', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
            ],
          ]),
        );
      },
    );
  }
}

/// Detalle del cobro de vendedor que originó este ingreso de Caja (fotos de los billetes, método, factura).
class _CobranzaDetail extends StatelessWidget {
  final int movementId;
  const _CobranzaDetail({required this.movementId});

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<int?>(
      future: SupabaseService.getCobranzaPagoIdByCajaMovement(movementId),
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return const Padding(padding: EdgeInsets.all(12), child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)));
        }
        final id = snap.data;
        if (id == null) return const SizedBox.shrink();
        return Container(
          width: double.infinity,
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
          ),
          child: CobranzaPagosSection(pagoId: id),
        );
      },
    );
  }
}
