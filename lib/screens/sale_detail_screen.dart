import 'package:inventario/utils/pdf_doc.dart';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:provider/provider.dart';
import '../models/devolucion.dart';
import '../models/stock_movement_detail.dart';
import '../providers/currency_provider.dart';
import '../services/supabase_service.dart';
import '../utils/document_email.dart';
import '../utils/whatsapp_pdf.dart';

final _day = DateFormat('dd/MM/yyyy');

/// Detalle de una venta en pantalla completa: se ve, se imprime, se guarda en PDF, se envía por correo o WhatsApp y desde aquí se devuelve.
class SaleDetailScreen extends StatefulWidget {
  final List<StockMovementDetail> items;
  final Future<void> Function()? onReturn;
  const SaleDetailScreen({super.key, required this.items, this.onReturn});

  @override
  State<SaleDetailScreen> createState() => _SaleDetailScreenState();
}

class _SaleLine {
  final String sku, name, qtyText, note;
  final int units;
  final double price, subtotal;
  final int returned;
  _SaleLine(this.sku, this.name, this.qtyText, this.units, this.price, this.subtotal, this.note, this.returned);
}

class _SaleDetailScreenState extends State<SaleDetailScreen> {
  Map<String, dynamic>? _acct;
  final Map<String, int> _returned = {};
  List<Devolucion> _prev = [];
  bool _loading = true;

  StockMovementDetail get _first => widget.items.first;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await Future.wait<Object?>([
        _first.purchaseId == null ? Future.value(null) : SupabaseService.getSaleAccountInfo(_first.purchaseId!),
        SupabaseService.getDevoluciones(),
      ]);
      final prev = [for (final d in (r[1] as List<Devolucion>)) if (_first.purchaseId != null && d.salePurchaseId == _first.purchaseId) d];
      for (final d in prev) {
        for (final i in d.items) {
          _returned[i.productName] = (_returned[i.productName] ?? 0) + i.quantity;
        }
      }
      if (mounted) {
        setState(() {
          _acct = r[0] as Map<String, dynamic>?;
          _prev = prev;
        });
      }
    } catch (_) {}
    if (mounted) setState(() => _loading = false);
  }

  String? _tag(String? notes, String key) {
    if (notes == null) return null;
    for (final part in notes.split('|')) {
      if (part.startsWith('$key:')) return part.substring(key.length + 1);
    }
    return null;
  }

  List<_SaleLine> _lines(CurrencyProvider cp) => [
        for (final m in widget.items)
          () {
            final units = m.quantityChange.abs();
            final box = int.tryParse(_tag(m.notes, 'box') ?? '') ?? 1;
            final byBox = _tag(m.notes, 'mode') == 'caja' && box > 1;
            final qtyTxt = byBox ? '${units ~/ box} caja${units ~/ box == 1 ? '' : 's'}' : '$units u';
            final orig = double.tryParse(_tag(m.notes, 'orig') ?? '');
            final price = m.unitPrice ?? 0;
            final note = (orig != null && orig > price + 0.0001) ? 'Precio de lista ${cp.formatFixed(orig, decimals: 2)} · con descuento' : '';
            return _SaleLine(m.productSku ?? '', m.productName, qtyTxt, units, price, price * units, note, _returned[m.productName] ?? 0);
          }()
      ];

  double get _total => widget.items.fold(0.0, (s, m) => s + (m.unitPrice ?? 0) * m.quantityChange.abs());

  String get _pay {
    final a = _acct;
    if (a == null) return 'Contado${(_first.paymentMethod ?? '').isNotEmpty ? ' · ${_first.paymentMethod}' : ''}';
    if (a['payment_type'] == 'contado') return 'Contado (se cobra al entregar)';
    return 'Crédito a ${a['credit_days'] ?? 0} días';
  }

  String get _num => _first.saleNumber != null ? 'N° ${_first.saleNumber!.toString().padLeft(4, '0')}' : 'sin número';

  Future<pw.Document> _buildPdf(CurrencyProvider cp) async {
    final doc = newPdfDoc();
    final lines = _lines(cp);
    String m(num v) => cp.formatFixed(v.toDouble(), decimals: 2);
    doc.addPage(pw.MultiPage(
      pageFormat: PdfPageFormat.letter,
      margin: const pw.EdgeInsets.symmetric(horizontal: 24, vertical: 36),
      build: (_) => [
        pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
          pw.Expanded(
            child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
              pw.Text(cp.companyName.isNotEmpty ? cp.companyName : 'Diservenca', style: pw.TextStyle(fontSize: 20, fontWeight: pw.FontWeight.bold)),
              if (cp.companyRif.isNotEmpty) pw.Text('RIF: ${cp.companyRif}', style: const pw.TextStyle(fontSize: 10)),
            ]),
          ),
          pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.end, children: [
            pw.Text('VENTA $_num', style: pw.TextStyle(fontSize: 15, fontWeight: pw.FontWeight.bold)),
            if (widget.onReturn != null) pw.Text('Detalle para devolución', style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey700)),
          ]),
        ]),
        pw.SizedBox(height: 14),
        pw.Divider(),
        pw.SizedBox(height: 8),
        pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
          pw.Expanded(
            child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
              pw.Text('CLIENTE', style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold, color: PdfColors.grey600)),
              pw.Text(_first.clientName ?? 'Sin cliente', style: pw.TextStyle(fontSize: 13, fontWeight: pw.FontWeight.bold)),
              if ((_first.clientRif ?? '').isNotEmpty) pw.Text('RIF: ${_first.clientRif}', style: const pw.TextStyle(fontSize: 10)),
            ]),
          ),
          pw.Expanded(
            child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
              pw.Text('FECHA', style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold, color: PdfColors.grey600)),
              pw.Text(DateFormat('dd/MM/yyyy hh:mm a', 'es').format(_first.timestamp), style: const pw.TextStyle(fontSize: 11)),
              if ((_first.sellerName ?? '').isNotEmpty) ...[
                pw.SizedBox(height: 4),
                pw.Text('VENDEDOR', style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold, color: PdfColors.grey600)),
                pw.Text(_first.sellerName!, style: const pw.TextStyle(fontSize: 11)),
              ],
              pw.SizedBox(height: 4),
              pw.Text('CONDICIÓN DE PAGO', style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold, color: PdfColors.grey600)),
              pw.Text(_pay, style: const pw.TextStyle(fontSize: 11)),
            ]),
          ),
        ]),
        pw.SizedBox(height: 14),
        pw.TableHelper.fromTextArray(
          headers: ['CÓDIGO', 'PRODUCTO', 'CANT.', 'P. UNIT.', 'SUBTOTAL'],
          data: [for (final l in lines) [l.sku, l.note.isEmpty ? l.name : '${l.name}\n${l.note}', l.qtyText, m(l.price), m(l.subtotal)]],
          headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 10),
          headerDecoration: const pw.BoxDecoration(),
          cellStyle: const pw.TextStyle(fontSize: 10),
          columnWidths: {0: const pw.FixedColumnWidth(60), 1: const pw.FlexColumnWidth(4), 2: const pw.FixedColumnWidth(54), 3: const pw.FixedColumnWidth(62), 4: const pw.FixedColumnWidth(70)},
          cellAlignments: {0: pw.Alignment.centerLeft, 1: pw.Alignment.centerLeft, 2: pw.Alignment.center, 3: pw.Alignment.centerRight, 4: pw.Alignment.centerRight},
        ),
        pw.SizedBox(height: 12),
        pw.Align(alignment: pw.Alignment.centerRight, child: pw.Text('TOTAL  ${m(_total)}', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 16))),
        if (_prev.isNotEmpty) ...[
          pw.SizedBox(height: 12),
          pw.Text('DEVOLUCIONES DE ESTA VENTA', style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold, color: PdfColors.grey700)),
          for (final d in _prev) pw.Text('N° ${d.devolucionNumber.toString().padLeft(4, '0')} · ${_day.format(d.createdAt)} · ${m(d.totalAmount)}${(d.notes ?? '').isNotEmpty ? ' · ${d.notes}' : ''}', style: const pw.TextStyle(fontSize: 10)),
        ],
        pw.SizedBox(height: 26),
        pw.Text('OBSERVACIONES', style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold, color: PdfColors.grey700)),
        pw.SizedBox(height: 26),
        pw.Divider(thickness: 0.6),
      ],
    ));
    return doc;
  }

  Future<Uint8List> _bytes(CurrencyProvider cp) async => Uint8List.fromList(await (await _buildPdf(cp)).save());

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final cp = Provider.of<CurrencyProvider>(context);
    final lines = _lines(cp);
    final a = _acct;
    Widget kv(String k, String v) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(width: 150, child: Text(k, style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant))),
            Expanded(child: Text(v, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600))),
          ]),
        );
    final head = TextStyle(fontSize: 11, fontWeight: FontWeight.w800, letterSpacing: 0.4, color: cs.onSurfaceVariant);
    return Scaffold(
      backgroundColor: cs.surfaceContainerLowest,
      appBar: AppBar(title: Text(widget.onReturn != null ? 'Devolución · venta $_num' : 'Venta $_num'), actions: [
        IconButton(tooltip: 'Imprimir', icon: const Icon(Icons.print_rounded), onPressed: () async => Printing.layoutPdf(onLayout: (_) => _bytes(cp), name: 'Venta_${_first.saleNumber ?? ''}.pdf')),
        IconButton(tooltip: 'Guardar PDF', icon: const Icon(Icons.picture_as_pdf_outlined), onPressed: () async => Printing.sharePdf(bytes: await _bytes(cp), filename: 'Venta_${_first.saleNumber ?? ''}.pdf')),
        IconButton(
          tooltip: 'Enviar por correo',
          icon: const Icon(Icons.mail_outline_rounded),
          onPressed: () => showEmailPdf(context, docTitle: 'Venta $_num', pdf: _bytes(cp), filename: 'Venta_${_first.saleNumber ?? ''}.pdf', summary: [if ((_first.clientName ?? '').isNotEmpty) ['Cliente', _first.clientName!]]),
        ),
        IconButton(
          tooltip: 'Compartir por WhatsApp',
          icon: const Icon(Icons.share_outlined),
          onPressed: () async => shareWhatsAppPdf(context, bytes: await _bytes(cp), filename: 'Venta_${_first.saleNumber ?? ''}.pdf', message: 'Venta $_num${cp.companyName.isNotEmpty ? ' - ${cp.companyName}' : ''}'),
        ),
        if (widget.onReturn != null)
          Padding(
            padding: const EdgeInsets.only(left: 4, right: 12),
            child: FilledButton.icon(
              onPressed: () async {
                await widget.onReturn!();
                if (context.mounted) Navigator.pop(context);
              },
              icon: const Icon(Icons.undo_rounded, size: 18),
              label: const Text('Devolver'),
              style: FilledButton.styleFrom(backgroundColor: const Color(0xFFD32F2F)),
            ),
          ),
      ]),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 900),
                child: ListView(padding: const EdgeInsets.all(16), children: [
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(cp.companyName.isNotEmpty ? cp.companyName : 'Diservenca', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w900, color: cs.primary)),
                        if (cp.companyRif.isNotEmpty) Text('RIF: ${cp.companyRif}', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                        if (widget.onReturn != null)
                          Container(
                            width: double.infinity,
                            margin: const EdgeInsets.only(top: 12),
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                            decoration: BoxDecoration(color: const Color(0xFFD32F2F).withAlpha(24), borderRadius: BorderRadius.circular(10)),
                            child: Row(children: [
                              const Icon(Icons.undo_rounded, size: 18, color: Color(0xFFD32F2F)),
                              const SizedBox(width: 8),
                              Expanded(child: Text('DEVOLUCIÓN · venta original $_num. Revisa lo que se vendió y pulsa Devolver para elegir qué regresa.', style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: Color(0xFFB71C1C)))),
                            ]),
                          ),
                        const Divider(height: 28),
                        Wrap(spacing: 40, runSpacing: 4, children: [
                          SizedBox(
                            width: 400,
                            child: Column(children: [
                              kv('Cliente', '${_first.clientName ?? 'Sin cliente'}${(_first.clientRif ?? '').isNotEmpty ? ' · ${_first.clientRif}' : ''}'),
                              kv('Fecha', DateFormat('dd/MM/yyyy hh:mm a', 'es').format(_first.timestamp)),
                              if ((_first.sellerName ?? '').isNotEmpty) kv('Vendedor', _first.sellerName!),
                            ]),
                          ),
                          SizedBox(
                            width: 400,
                            child: Column(children: [
                              kv('Condición de pago', _pay),
                              if (a != null) kv('Factura', 'Total ${cp.formatFixed((a['total_amount'] as num).toDouble(), decimals: 2)} · cobrado ${cp.formatFixed((a['paid_amount'] as num).toDouble(), decimals: 2)}'),
                              kv('Artículos', '${lines.length} producto${lines.length == 1 ? '' : 's'}'),
                            ]),
                          ),
                        ]),
                        const SizedBox(height: 18),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                          decoration: BoxDecoration(color: cs.primaryContainer.withAlpha(110), borderRadius: BorderRadius.circular(10)),
                          child: Row(children: [
                            SizedBox(width: 90, child: Text('CÓDIGO', style: head)),
                            Expanded(child: Text('PRODUCTO', style: head)),
                            SizedBox(width: 90, child: Text('CANT.', textAlign: TextAlign.right, style: head)),
                            SizedBox(width: 100, child: Text('PRECIO U.', textAlign: TextAlign.right, style: head)),
                            SizedBox(width: 110, child: Text('SUBTOTAL', textAlign: TextAlign.right, style: head)),
                          ]),
                        ),
                        for (final l in lines)
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                            decoration: BoxDecoration(border: Border(bottom: BorderSide(color: cs.outlineVariant.withAlpha(110)))),
                            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              SizedBox(width: 90, child: Text(l.sku, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700))),
                              Expanded(
                                child: Padding(
                                  padding: const EdgeInsets.only(right: 12),
                                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                    Text(l.name, style: const TextStyle(fontSize: 13.5)),
                                    if (l.note.isNotEmpty) Text(l.note, style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
                                    if (l.returned > 0) Text('Ya devuelto: ${l.returned} u', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: cs.error)),
                                  ]),
                                ),
                              ),
                              SizedBox(width: 90, child: Text(l.qtyText, textAlign: TextAlign.right, style: const TextStyle(fontSize: 13.5))),
                              SizedBox(width: 100, child: Text(cp.formatFixed(l.price, decimals: 2), textAlign: TextAlign.right, style: const TextStyle(fontSize: 13.5))),
                              SizedBox(width: 110, child: Text(cp.formatFixed(l.subtotal, decimals: 2), textAlign: TextAlign.right, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700))),
                            ]),
                          ),
                        const SizedBox(height: 14),
                        Align(alignment: Alignment.centerRight, child: Text('Total  ${cp.formatFixed(_total, decimals: 2)}', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w900, color: cs.primary))),
                        if (_prev.isNotEmpty) ...[
                          const Divider(height: 30),
                          const Text('Devoluciones de esta venta', style: TextStyle(fontWeight: FontWeight.w800)),
                          const SizedBox(height: 4),
                          for (final d in _prev)
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 2),
                              child: Text('N° ${d.devolucionNumber.toString().padLeft(4, '0')} · ${_day.format(d.createdAt)} · ${cp.formatFixed(d.totalAmount, decimals: 2)}${(d.notes ?? '').isNotEmpty ? ' · ${d.notes}' : ''}', style: const TextStyle(fontSize: 13)),
                            ),
                        ],
                      ]),
                    ),
                  ),
                ]),
              ),
            ),
    );
  }
}
