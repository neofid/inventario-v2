import 'cobranza_receipt_buttons.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import '../models/cobranza.dart';
import '../services/supabase_service.dart';
import 'product_gallery.dart';

final _money = NumberFormat('#,##0.00', 'es');
final _date = DateFormat('dd/MM/yyyy');

/// Abre el detalle completo de un cobro (método, cuenta, quién envía, referencia, comprobante, a qué pedidos aplica) en una hoja.
Future<void> showCobranzaPagoDetail(BuildContext context, int pagoId) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.9, maxWidth: 640),
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
    builder: (ctx) => SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
        child: CobranzaPagosSection(pagoId: pagoId),
      ),
    ),
  );
}

/// Cobros registrados de una factura (estado, método, referencia, quién envía y comprobante),
/// o el detalle de un solo pago (con [pagoId]). Para Oficina / panel completo; carga sus datos al abrirse.
class CobranzaPagosSection extends StatefulWidget {
  final int? cuentaId;
  final int? pagoId;
  const CobranzaPagosSection({super.key, this.cuentaId, this.pagoId});

  @override
  State<CobranzaPagosSection> createState() => _CobranzaPagosSectionState();
}

class _CobranzaPagosSectionState extends State<CobranzaPagosSection> {
  List<({CobranzaPago pago, double usd})>? _items;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final all = await SupabaseService.getRoleCobranzas();
      final out = <({CobranzaPago pago, double usd})>[];
      for (final p in all) {
        if (widget.pagoId != null) {
          if (p.id == widget.pagoId) out.add((pago: p, usd: p.amountUsd));
          continue;
        }
        if (p.invoices.isEmpty) {
          if (p.cuentaId == widget.cuentaId) out.add((pago: p, usd: p.amountUsd));
        } else {
          for (final i in p.invoices) {
            if (i.cuentaId == widget.cuentaId) out.add((pago: p, usd: i.usd));
          }
        }
      }
      if (mounted) setState(() => _items = out);
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  static String _statusText(String st) => switch (st) {
        'por_confirmar' => 'Por aprobar',
        'en_transito' => 'En tránsito',
        'recibido' || 'confirmado' => 'Aprobado',
        'rechazado' => 'Rechazado',
        _ => st,
      };

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final items = _items;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(widget.pagoId != null ? 'Detalle del pago' : 'Cobranzas registradas', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
        const SizedBox(height: 8),
        if (_failed)
          Text('No se pudieron cargar las cobranzas.', style: TextStyle(color: cs.error, fontSize: 12.5))
        else if (items == null)
          const Padding(padding: EdgeInsets.all(8), child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)))
        else if (items.isEmpty)
          Text(widget.pagoId != null ? 'No se encontró el detalle de este pago.' : 'Todavía no se ha registrado ninguna cobranza de este pedido.',
              style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant))
        else
          for (final x in items) _tile(x, cs),
      ],
    );
  }

  Widget _tile(({CobranzaPago pago, double usd}) x, ColorScheme cs) {
    final p = x.pago;
    final lines = <String>[
      '${p.methodLabel} · ${p.currency == 'USD' ? '\$' : ''}${_money.format(p.amount)}${p.currency == 'USD' ? '' : ' ${p.currency}'}',
      if (p.currency != 'USD') '≈ \$${_money.format(p.amountUsd)} (tasa ${_money.format(p.rate)})',
      if (p.coversSeveral) 'Pago que cubre varios pedidos: ${p.invoices.map((i) => '#${i.saleNumber ?? i.cuentaId} \$${i.usd.toStringAsFixed(2)}').join(' · ')}',
      if ((p.sellerName ?? '').isNotEmpty) 'Vendedor: ${p.sellerName}',
      if ((p.accountLabel ?? '').isNotEmpty) 'Cuenta: ${p.accountLabel}',
      if ((p.senderName ?? '').isNotEmpty) 'Envía: ${p.senderName}',
      if ((p.reference ?? '').isNotEmpty) 'Referencia: ${p.reference}',
      if (p.proofDate != null) 'Fecha del comprobante: ${_date.format(p.proofDate!)}',
      'Registrado: ${_date.format(p.createdAt)}',
      if (p.excessAppliedText != null) 'Excedente aplicado a: ${p.excessAppliedText}',
      if (p.creditShown > 0.004) 'Quedó a favor del cliente: \$${_money.format(p.creditShown)}',
      if ((p.rejectReason ?? '').isNotEmpty) 'Motivo del rechazo: ${p.rejectReason}',
      if ((p.authorizedNote ?? '').isNotEmpty) 'Diferencia autorizada: ${p.authorizedNote}',
    ];
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(color: p.statusColor.withAlpha(14), borderRadius: BorderRadius.circular(10), border: Border.all(color: p.statusColor.withAlpha(90))),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: widget.pagoId != null ? null : () => showCobranzaPagoDetail(context, p.id),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                  decoration: BoxDecoration(color: p.statusColor.withAlpha(32), borderRadius: BorderRadius.circular(8)),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Text(_statusText(p.status), style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: p.statusColor)),
                    if (widget.pagoId == null) Icon(Icons.chevron_right_rounded, size: 14, color: p.statusColor),
                  ]),
                ),
              ),
              const Spacer(),
              Text(widget.pagoId != null ? '\$${_money.format(x.usd)}' : '\$${_money.format(x.usd)} a este pedido', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800)),
            ],
          ),
          const SizedBox(height: 6),
          // cada dato se puede copiar al portapapeles (se copia el valor, sin el título)
          for (final l in lines)
            Builder(builder: (context) {
              final isRef = l.startsWith('Referencia: ');
              final sep = l.indexOf(': ');
              final value = sep > 0 ? l.substring(sep + 2) : l;
              return InkWell(
                borderRadius: BorderRadius.circular(6),
                onTap: () {
                  Clipboard.setData(ClipboardData(text: value));
                  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Copiado: $value'), duration: const Duration(seconds: 2)));
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(
                    children: [
                      Flexible(
                        child: Text(l,
                            style: isRef
                                ? TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: cs.onSurface)
                                : TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                      ),
                      const SizedBox(width: 6),
                      Icon(Icons.copy_rounded, size: 14, color: cs.outline),
                    ],
                  ),
                ),
              );
            }),
          CobranzaReceiptButtons(pago: p),
          if (p.photos.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (var i = 0; i < p.photos.length; i++)
                  InkWell(
                    onTap: () => showProductGallery(context,
                        name: p.isCash ? 'Billetes cobrados' : 'Comprobante de pago', urls: p.photos, subtitle: p.clientName, initialIndex: i),
                    child: Container(
                      width: 72,
                      height: 72,
                      decoration: BoxDecoration(borderRadius: BorderRadius.circular(8), border: Border.all(color: cs.outlineVariant)),
                      clipBehavior: Clip.antiAlias,
                      child: Image.network(p.photos[i], fit: BoxFit.cover, errorBuilder: (_, __, ___) => const Icon(Icons.image_outlined)),
                    ),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
