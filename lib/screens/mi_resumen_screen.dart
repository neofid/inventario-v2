import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../models/cobranza.dart';
import '../utils/cobranza_list_export.dart';
import 'cobranza_register_screen.dart' show fmtMoney;

bool _isConf(CobranzaPago p) => p.status == 'recibido' || p.status == 'confirmado';
bool _isPend(CobranzaPago p) => p.status == 'en_transito' || p.status == 'por_confirmar';
final _dt = DateFormat('dd/MM/yyyy HH:mm');

/// Pestaña «Resumen» de Mis cobros: tres cuadros (confirmado, por confirmar, cobros) y, debajo, lo cobrado separado por método de pago.
/// Si un método tiene varias cuentas, estas salen debajo de él. Tocar un método lo usa como filtro.
class ResumenPorMetodo extends StatelessWidget {
  final List<CobranzaPago> pagos;
  final String? selectedMethod;
  final ValueChanged<String?> onMethod;
  const ResumenPorMetodo({super.key, required this.pagos, required this.selectedMethod, required this.onMethod});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final conf = pagos.where(_isConf).fold<double>(0, (a, p) => a + p.amountUsd);
    final pend = pagos.where(_isPend).fold<double>(0, (a, p) => a + p.amountUsd);
    final rows = cobranzaSummaryRows(pagos);
    Widget stat(String t, String v, Color c) => Expanded(
          child: Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: c.withAlpha(24), borderRadius: BorderRadius.circular(12), border: Border.all(color: c.withAlpha(80))),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(t, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: cs.onSurfaceVariant)),
              const SizedBox(height: 3),
              FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text(v, style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900, color: c))),
            ]),
          ),
        );
    return ListView(padding: const EdgeInsets.fromLTRB(14, 6, 14, 28), children: [
      Row(children: [
        stat('Confirmado', fmtMoney(conf, 'USD'), Colors.green.shade700),
        const SizedBox(width: 8),
        stat('Por confirmar', fmtMoney(pend, 'USD'), Colors.orange.shade800),
        const SizedBox(width: 8),
        stat('Cobros', '${pagos.length}', cs.primary),
      ]),
      const SizedBox(height: 16),
      Text('Por método de pago', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: cs.onSurfaceVariant)),
      const SizedBox(height: 6),
      if (rows.isEmpty)
        Padding(padding: const EdgeInsets.all(12), child: Text('No hay cobros con estos filtros.', style: TextStyle(color: cs.onSurfaceVariant)))
      else
        for (final r in rows)
          Padding(
            padding: EdgeInsets.only(left: r[5] == 'cuenta' ? 18 : 0, top: 2, bottom: 2),
            child: InkWell(
              onTap: r[5] == 'metodo' ? () => onMethod(selectedMethod == r[0] ? null : r[0]) : null,
              borderRadius: BorderRadius.circular(10),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                decoration: BoxDecoration(
                  color: r[5] == 'cuenta' ? null : cs.surfaceContainerHighest.withAlpha(90),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: r[5] == 'metodo' && selectedMethod == r[0] ? cs.primary : cs.outlineVariant.withAlpha(120)),
                ),
                child: Row(children: [
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(r[0].trim(), style: TextStyle(fontWeight: r[5] == 'cuenta' ? FontWeight.w600 : FontWeight.w800, fontSize: r[5] == 'cuenta' ? 12.5 : 14)),
                      Text('${r[1]} ${r[1] == '1' ? 'cobro' : 'cobros'}${r[4] == '-' ? '' : '  ·  Por confirmar ${r[4]}'}', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                    ]),
                  ),
                  Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                    Text(r[2], style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5)),
                    if (r[3] != '-' && r[3] != r[2]) Text('≈ ${r[3]}', style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
                  ]),
                ]),
              ),
            ),
          ),
    ]);
  }
}

/// Pestaña «Por factura» de Mis cobros: una tarjeta por pedido que se abre y muestra todos sus ingresos
/// (método, cuenta, fecha, referencia, monto, equivalente y estado).
class IngresosPorFactura extends StatelessWidget {
  final List<CobranzaPago> pagos;
  /// Abre esa factura en Cuentas por cobrar (recibe el id de la cuenta).
  final ValueChanged<int>? onOpenInvoice;
  const IngresosPorFactura({super.key, required this.pagos, this.onOpenInvoice});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final byInv = <String, List<CobranzaPago>>{};
    for (final p in pagos) {
      byInv.putIfAbsent('${p.saleNumber ?? p.cuentaId}', () => []).add(p);
    }
    final keys = byInv.keys.toList()..sort((a, b) => (int.tryParse(b) ?? 0).compareTo(int.tryParse(a) ?? 0));
    if (keys.isEmpty) return Center(child: Text('No hay cobros con estos filtros.', style: TextStyle(color: cs.onSurfaceVariant)));
    return ListView(padding: const EdgeInsets.fromLTRB(14, 6, 14, 28), children: [
      Text('Ingresos por factura (${keys.length})', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: cs.onSurfaceVariant)),
      const SizedBox(height: 6),
      for (final k in keys)
        Builder(builder: (_) {
          final l = byInv[k]!..sort((a, b) => a.createdAt.compareTo(b.createdAt));
          final c = l.where(_isConf).fold<double>(0, (a, p) => a + p.amountUsd);
          final pe = l.where(_isPend).fold<double>(0, (a, p) => a + p.amountUsd);
          return Card(
            margin: const EdgeInsets.only(bottom: 8),
            child: ExpansionTile(
              tilePadding: const EdgeInsets.symmetric(horizontal: 12),
              childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
              title: Text('#$k · ${l.first.clientName}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5)),
              subtitle: Text('${l.length} ${l.length == 1 ? 'cobro' : 'cobros'}  ·  Confirmado ${fmtMoney(c, 'USD')}${pe > 0.004 ? '  ·  Por confirmar ${fmtMoney(pe, 'USD')}' : ''}', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
              children: [
                for (final p in l)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 5),
                    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text('${p.methodLabel}${(p.accountLabel ?? '').isEmpty ? '' : ' · ${p.accountLabel}'}', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                          Text('${_dt.format(p.createdAt)}${(p.reference ?? '').isEmpty ? '' : '  ·  Ref. ${p.reference}'}', style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
                        ]),
                      ),
                      Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                        Text(fmtMoney(p.amount, p.currency), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
                        if (p.currency != 'USD') Text('≈ ${fmtMoney(p.amountUsd, 'USD')}', style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
                        Text(p.statusLabel, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: p.status == 'rechazado' ? cs.error : (_isConf(p) ? Colors.green.shade700 : Colors.orange.shade800))),
                      ]),
                    ]),
                  ),
                if (onOpenInvoice != null)
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton.icon(
                      onPressed: () => onOpenInvoice!(l.first.cuentaId),
                      icon: const Icon(Icons.receipt_long_outlined, size: 18),
                      label: const Text('Ver factura'),
                    ),
                  ),
              ],
            ),
          );
        }),
    ]);
  }
}
