import 'package:inventario/utils/pdf_doc.dart';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:provider/provider.dart';
import '../models/devolucion.dart';
import '../providers/currency_provider.dart';
import '../services/supabase_service.dart';
import '../widgets/approve_code_dialog.dart';

final _n2 = NumberFormat('#,##0.00', 'es');
final _day = DateFormat('dd/MM/yyyy');

String ncLabel(int n) => 'NC-${n.toString().padLeft(4, '0')}';

/// Pestaña "Notas de crédito" de Devoluciones: devoluciones por acreditar y notas ya emitidas.
/// Una nota de crédito es de control interno: descuenta el saldo de la factura del cliente y, si ya la pagó, le deja el resto como saldo a favor.
class NotasCreditoTab extends StatefulWidget {
  const NotasCreditoTab({super.key});

  @override
  State<NotasCreditoTab> createState() => _NotasCreditoTabState();
}

class _NotasCreditoTabState extends State<NotasCreditoTab> {
  List<Map<String, dynamic>> _notas = [];
  List<Devolucion> _pending = [];
  bool _loading = true;
  String? _error;
  final _search = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final (notas, devs) = await (SupabaseService.getNotasCredito(), SupabaseService.getDevoluciones()).wait;
      final done = {for (final n in notas) (n['devolucion_id'] as num).toInt()};
      if (!mounted) return;
      setState(() {
        _notas = notas;
        _pending = [for (final d in devs) if (d.id != null && !done.contains(d.id)) d];
        _loading = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = 'No se pudieron cargar las notas de crédito';
          _loading = false;
        });
      }
    }
  }

  /// Emite la nota de crédito de una devolución: pide la autorización (mismo código OTP de las devoluciones) y la registra.
  Future<void> _emit(Devolucion d) async {
    final amount = '\$${_n2.format(d.totalAmount)}';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Emitir nota de crédito · Devolución N° ${d.devolucionNumber.toString().padLeft(4, '0')}'),
        content: SizedBox(
          width: 440,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${d.clientName ?? 'Sin cliente'}${d.saleNumber != null ? ' · venta N° ${d.saleNumber}' : ''}', style: const TextStyle(fontWeight: FontWeight.w800)),
            const SizedBox(height: 4),
            Text('Monto a acreditar: $amount', style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
            const SizedBox(height: 10),
            const Text('Se descuenta del saldo de esa factura. Si la factura ya está pagada (o el monto es mayor que lo que debe), el resto queda como saldo a favor del cliente para sus próximos pedidos. No se devuelve dinero.', style: TextStyle(fontSize: 13)),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Continuar')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    String? approverId, approverName;
    try {
      final approvers = await SupabaseService.getDevolucionApprovers();
      if (approvers.isNotEmpty) {
        if (!mounted) return;
        final ref = 'nc_dev_${d.id}';
        final codeId = await showDialog<String>(
          context: context,
          barrierDismissible: false,
          builder: (_) => ApproveCodeDialog(
            isDevolucion: true,
            approvers: approvers,
            payload: {'kind': 'devolucion', 'ref': ref},
            summary: {
              'what': 'Nota de crédito de la devolución N° ${d.devolucionNumber.toString().padLeft(4, '0')}',
              'client': d.clientName ?? 'Sin cliente',
              'amount': amount,
              'reason': 'Descontar de la factura / saldo a favor',
            },
            headline: 'Nota de crédito · devolución N° ${d.devolucionNumber.toString().padLeft(4, '0')}\n$amount · ${d.clientName ?? 'Sin cliente'}',
          ),
        );
        if (codeId == null) return;
        final used = await SupabaseService.devolucionUseCode(codeId, ref);
        approverId = used.approverId;
        approverName = used.approverName;
      }
      final id = await SupabaseService.emitNotaCredito(d.id!, approverId: approverId, approverName: approverName);
      await _load();
      if (!mounted) return;
      final n = _notas.where((x) => (x['id'] as num).toInt() == id).firstOrNull;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Nota de crédito ${n == null ? '' : ncLabel((n['nc_number'] as num).toInt())} emitida')));
      if (n != null) _open(n);
    } catch (e) {
      if (!mounted) return;
      final t = '$e';
      final m = t.contains('message: ') ? t.split('message: ').last.split(', code').first : 'No se pudo emitir la nota de crédito.';
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
    }
  }

  void _open(Map<String, dynamic> n) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => NotaCreditoScreen(nota: n)));

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) return Center(child: Text(_error!));
    final q = _search.text.trim().toLowerCase();
    final notas = [
      for (final n in _notas)
        if (q.isEmpty || '${n['client_name'] ?? ''} ${ncLabel((n['nc_number'] as num).toInt())} ${n['sale_number'] ?? ''}'.toLowerCase().contains(q)) n
    ];
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(padding: const EdgeInsets.all(16), children: [
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 900),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (_pending.isNotEmpty) ...[
                Text('Devoluciones por acreditar (${_pending.length})', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                const SizedBox(height: 2),
                Text('Devoluciones registradas que todavía no tienen nota de crédito.', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
                const SizedBox(height: 8),
                for (final d in _pending)
                  Card(
                    margin: const EdgeInsets.only(bottom: 8),
                    elevation: 0,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: BorderSide(color: cs.outlineVariant.withAlpha(150))),
                    child: ListTile(
                      title: Text('Devolución N° ${d.devolucionNumber.toString().padLeft(4, '0')} · ${d.clientName ?? 'Sin cliente'}', style: const TextStyle(fontWeight: FontWeight.w700)),
                      subtitle: Text('${_day.format(d.createdAt)}${d.saleNumber != null ? ' · venta N° ${d.saleNumber}' : ''} · \$${_n2.format(d.totalAmount)}'),
                      trailing: FilledButton.tonal(onPressed: () => _emit(d), child: const Text('Emitir NC')),
                    ),
                  ),
                const SizedBox(height: 16),
              ],
              Row(children: [
                Expanded(child: Text('Notas de crédito emitidas (${_notas.length})', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15))),
                SizedBox(
                  width: 240,
                  child: TextField(
                    controller: _search,
                    onChanged: (_) => setState(() {}),
                    decoration: const InputDecoration(prefixIcon: Icon(Icons.search_rounded), hintText: 'Buscar', isDense: true, border: OutlineInputBorder()),
                  ),
                ),
              ]),
              const SizedBox(height: 8),
              if (notas.isEmpty)
                Padding(padding: const EdgeInsets.all(24), child: Center(child: Text('Todavía no hay notas de crédito.', style: TextStyle(color: cs.onSurfaceVariant))))
              else
                for (final n in notas)
                  Card(
                    margin: const EdgeInsets.only(bottom: 8),
                    elevation: 0,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: BorderSide(color: cs.outlineVariant.withAlpha(150))),
                    child: ListTile(
                      onTap: () => _open(n),
                      title: Row(children: [
                        Text(ncLabel((n['nc_number'] as num).toInt()), style: const TextStyle(fontWeight: FontWeight.w800)),
                        const SizedBox(width: 8),
                        Expanded(child: Text('${n['client_name'] ?? 'Sin cliente'}', maxLines: 1, overflow: TextOverflow.ellipsis)),
                        Text('\$${_n2.format((n['total_amount'] as num).toDouble())}', style: TextStyle(fontWeight: FontWeight.w800, color: cs.primary)),
                      ]),
                      subtitle: Text(
                        '${_day.format(DateTime.parse('${n['created_at']}').toLocal())}${n['sale_number'] != null ? ' · venta N° ${n['sale_number']}' : ''}'
                        ' · descontó \$${_n2.format((n['applied_amount'] as num).toDouble())} de la factura'
                        '${(n['credit_amount'] as num) > 0 ? ' · saldo a favor \$${_n2.format((n['credit_amount'] as num).toDouble())}' : ''}',
                        style: const TextStyle(fontSize: 12.5),
                      ),
                      trailing: const Icon(Icons.chevron_right_rounded),
                    ),
                  ),
            ]),
          ),
        ),
      ]),
    );
  }
}

/// Documento de la nota de crédito (interno): se ve, se imprime y se guarda en PDF.
class NotaCreditoScreen extends StatefulWidget {
  final Map<String, dynamic> nota;
  /// Si ya se tienen los ítems (p. ej. desde Cuentas por cobrar del vendedor, que no puede leer
  /// la tabla "devoluciones" directamente), se pasan aquí y no hace falta volver a buscarlos.
  final List<Map<String, dynamic>>? items;
  /// Número de la devolución, cuando se pasa `items` y no hay forma de buscarlo en `_dev`.
  final int? devolucionNumber;
  const NotaCreditoScreen({super.key, required this.nota, this.items, this.devolucionNumber});

  @override
  State<NotaCreditoScreen> createState() => _NotaCreditoScreenState();
}

class _NotaCreditoScreenState extends State<NotaCreditoScreen> {
  List<Map<String, dynamic>> _items = [];
  int? _devNumber;

  @override
  void initState() {
    super.initState();
    if (widget.items != null) {
      _items = widget.items!;
      _devNumber = widget.devolucionNumber;
    } else {
      _loadItems();
    }
  }

  Future<void> _loadItems() async {
    try {
      final devs = await SupabaseService.getDevoluciones();
      final id = (widget.nota['devolucion_id'] as num).toInt();
      final d = devs.where((x) => x.id == id).firstOrNull;
      if (mounted && d != null) {
        setState(() {
          _devNumber = d.devolucionNumber;
          _items = [for (final i in d.items) {'sku': i.productSku ?? '', 'name': i.productName, 'qty': i.quantity, 'price': i.unitPrice, 'sub': i.subtotal}];
        });
      }
    } catch (_) {}
  }

  Future<List<int>> _pdf(CurrencyProvider cp) async {
    final n = widget.nota;
    final doc = newPdfDoc();
    String m(num v) => '\$${_n2.format(v)}';
    final created = DateTime.parse('${n['created_at']}').toLocal();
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
          pw.Text('NOTA DE CRÉDITO ${ncLabel((n['nc_number'] as num).toInt())}', style: pw.TextStyle(fontSize: 15, fontWeight: pw.FontWeight.bold)),
        ]),
        pw.SizedBox(height: 4),
        pw.Text('Documento de control interno', style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey600)),
        pw.SizedBox(height: 14),
        pw.Divider(),
        pw.SizedBox(height: 8),
        pw.Row(children: [
          pw.Expanded(
            child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
              pw.Text('CLIENTE', style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold, color: PdfColors.grey600)),
              pw.Text('${n['client_name'] ?? 'Sin cliente'}', style: pw.TextStyle(fontSize: 13, fontWeight: pw.FontWeight.bold)),
              if ((n['client_rif'] ?? '').toString().isNotEmpty) pw.Text('RIF: ${n['client_rif']}', style: const pw.TextStyle(fontSize: 10)),
            ]),
          ),
          pw.Expanded(
            child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
              pw.Text('FECHA', style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold, color: PdfColors.grey600)),
              pw.Text(DateFormat('dd/MM/yyyy hh:mm a', 'es').format(created), style: const pw.TextStyle(fontSize: 11)),
              pw.SizedBox(height: 4),
              pw.Text('REFERENCIA', style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold, color: PdfColors.grey600)),
              pw.Text('${n['sale_number'] != null ? 'Venta N° ${n['sale_number']} · ' : ''}${_devNumber != null ? 'Devolución N° ${_devNumber!.toString().padLeft(4, '0')}' : ''}', style: const pw.TextStyle(fontSize: 10)),
            ]),
          ),
        ]),
        pw.SizedBox(height: 16),
        if (_items.isNotEmpty)
          pw.Table(
            columnWidths: {0: const pw.FixedColumnWidth(60), 1: const pw.FlexColumnWidth(4), 2: const pw.FixedColumnWidth(50), 3: const pw.FixedColumnWidth(70), 4: const pw.FixedColumnWidth(80)},
            children: [
              pw.TableRow(children: [
                for (final h in ['CÓDIGO', 'PRODUCTO', 'CANT.', 'P. UNIT.', 'SUBTOTAL'])
                  pw.Padding(padding: const pw.EdgeInsets.symmetric(vertical: 4), child: pw.Text(h, style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 10))),
              ]),
              for (final i in _items)
                pw.TableRow(children: [
                  pw.Padding(padding: const pw.EdgeInsets.symmetric(vertical: 2), child: pw.Text('${i['sku']}', style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold))),
                  pw.Padding(padding: const pw.EdgeInsets.symmetric(vertical: 2), child: pw.Text('${i['name']}', style: const pw.TextStyle(fontSize: 10))),
                  pw.Padding(padding: const pw.EdgeInsets.symmetric(vertical: 2), child: pw.Text('${i['qty']}', style: const pw.TextStyle(fontSize: 10), textAlign: pw.TextAlign.center)),
                  pw.Padding(padding: const pw.EdgeInsets.symmetric(vertical: 2), child: pw.Text(m(i['price'] as num), style: const pw.TextStyle(fontSize: 10), textAlign: pw.TextAlign.right)),
                  pw.Padding(padding: const pw.EdgeInsets.symmetric(vertical: 2), child: pw.Text(m(i['sub'] as num), style: const pw.TextStyle(fontSize: 10), textAlign: pw.TextAlign.right)),
                ]),
            ],
          ),
        pw.SizedBox(height: 14),
        pw.Align(
          alignment: pw.Alignment.centerRight,
          child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.end, children: [
            pw.Text('TOTAL ACREDITADO  ${m(n['total_amount'] as num)}', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 16)),
            pw.SizedBox(height: 4),
            pw.Text('Descontado de la factura: ${m(n['applied_amount'] as num)}', style: const pw.TextStyle(fontSize: 10)),
            if ((n['credit_amount'] as num) > 0) pw.Text('Saldo a favor del cliente: ${m(n['credit_amount'] as num)}', style: const pw.TextStyle(fontSize: 10)),
          ]),
        ),
        if ((n['notes'] ?? '').toString().isNotEmpty) ...[
          pw.SizedBox(height: 12),
          pw.Text('MOTIVO: ${n['notes']}', style: const pw.TextStyle(fontSize: 10)),
        ],
        pw.SizedBox(height: 12),
        pw.Text('Emitida por ${n['created_by_name'] ?? '—'}${(n['approved_by_name'] ?? '').toString().isNotEmpty ? ' · autorizada por ${n['approved_by_name']}' : ''}', style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey700)),
        pw.SizedBox(height: 26),
        pw.Text('OBSERVACIONES', style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold, color: PdfColors.grey700)),
        pw.SizedBox(height: 26),
        pw.Divider(thickness: 0.6),
      ],
    ));
    return doc.save();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final cp = Provider.of<CurrencyProvider>(context);
    final n = widget.nota;
    final created = DateTime.parse('${n['created_at']}').toLocal();
    Widget kv(String k, String v) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(width: 150, child: Text(k, style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant))),
            Expanded(child: Text(v, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600))),
          ]),
        );
    return Scaffold(
      backgroundColor: cs.surfaceContainerLowest,
      appBar: AppBar(title: Text('Nota de crédito ${ncLabel((n['nc_number'] as num).toInt())}'), actions: [
        IconButton(
          tooltip: 'Imprimir o guardar PDF',
          icon: const Icon(Icons.print_rounded),
          onPressed: () async {
            final bytes = await _pdf(cp);
            await Printing.layoutPdf(onLayout: (_) async => Uint8List.fromList(bytes), name: 'Nota_credito_${ncLabel((n['nc_number'] as num).toInt())}.pdf');
          },
        ),
      ]),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: ListView(padding: const EdgeInsets.all(16), children: [
            Card(
              child: Padding(
                padding: const EdgeInsets.all(18),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(cp.companyName.isNotEmpty ? cp.companyName : 'Diservenca', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w900, color: cs.primary)),
                  if (cp.companyRif.isNotEmpty) Text('RIF: ${cp.companyRif}', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                  const SizedBox(height: 4),
                  Text('Nota de crédito ${ncLabel((n['nc_number'] as num).toInt())} · documento de control interno', style: const TextStyle(fontWeight: FontWeight.w800)),
                  const Divider(height: 24),
                  kv('Cliente', '${n['client_name'] ?? 'Sin cliente'}${(n['client_rif'] ?? '').toString().isNotEmpty ? ' · ${n['client_rif']}' : ''}'),
                  kv('Fecha', DateFormat('dd/MM/yyyy hh:mm a', 'es').format(created)),
                  kv('Venta', n['sale_number'] != null ? 'N° ${n['sale_number']}' : '—'),
                  if (_devNumber != null) kv('Devolución', 'N° ${_devNumber!.toString().padLeft(4, '0')}'),
                  if ((n['notes'] ?? '').toString().isNotEmpty) kv('Motivo', '${n['notes']}'),
                  const SizedBox(height: 8),
                  if (_items.isNotEmpty) ...[
                    const Text('Mercancía devuelta', style: TextStyle(fontWeight: FontWeight.w800)),
                    for (final i in _items)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 3),
                        child: Row(children: [
                          Expanded(
                            child: Text.rich(TextSpan(children: [
                              if ((i['sku'] as String).isNotEmpty)
                                TextSpan(text: '${i['sku']}  ', style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800)),
                              TextSpan(text: '${i['name']}', style: const TextStyle(fontSize: 13)),
                            ])),
                          ),
                          Text('${i['qty']} × \$${_n2.format(i['price'] as num)}', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
                          const SizedBox(width: 12),
                          Text('\$${_n2.format(i['sub'] as num)}', style: const TextStyle(fontWeight: FontWeight.w700)),
                        ]),
                      ),
                    const Divider(height: 24),
                  ],
                  Align(alignment: Alignment.centerRight, child: Text('Total acreditado  \$${_n2.format((n['total_amount'] as num).toDouble())}', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w900, color: cs.primary))),
                  const SizedBox(height: 6),
                  Align(alignment: Alignment.centerRight, child: Text('Descontado de la factura: \$${_n2.format((n['applied_amount'] as num).toDouble())}', style: const TextStyle(fontSize: 13))),
                  if ((n['credit_amount'] as num) > 0)
                    Align(alignment: Alignment.centerRight, child: Text('Saldo a favor del cliente: \$${_n2.format((n['credit_amount'] as num).toDouble())}', style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700))),
                  const SizedBox(height: 10),
                  Text('Emitida por ${n['created_by_name'] ?? '—'}${(n['approved_by_name'] ?? '').toString().isNotEmpty ? ' · autorizada por ${n['approved_by_name']}' : ''}', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                ]),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}
