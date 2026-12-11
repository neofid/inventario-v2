import '../utils/sku_label.dart';
import 'client_favor.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../models/role_pedido.dart';
import '../models/pedido_bulto.dart';
import '../models/role_pedido_item.dart';
import '../services/role_session.dart';
import '../utils/open_pedido_document.dart';
import '../services/supabase_service.dart';
import 'draggable_sheet.dart';

/// Hoja de consulta (solo lectura) de un pedido para el vendedor: en qué
/// paso va y qué artículos lleva. Se abre sobre la misma pantalla.
Future<void> showPedidoStatusSheet(BuildContext context, RolePedido p) {
  return showDraggableSheet(context, (ctrl) => _PedidoStatusSheet(pedido: p, controller: ctrl));
}

class _PedidoStatusSheet extends StatefulWidget {
  final RolePedido pedido;
  final ScrollController controller;
  const _PedidoStatusSheet({required this.pedido, required this.controller});

  @override
  State<_PedidoStatusSheet> createState() => _PedidoStatusSheetState();
}

class _PedidoStatusSheetState extends State<_PedidoStatusSheet> {
  static final _money = NumberFormat('#,##0.00', 'es');
  static final _date = DateFormat('dd/MM/yyyy HH:mm');

  // Pasos que ve el vendedor y los estados internos que cubre cada uno.
  static const _steps = <({String label, List<String> statuses})>[
    (label: 'Recibido', statuses: ['nuevo']),
    (label: 'En preparación', statuses: ['aprobado', 'preparando', 'preparado']),
    (label: 'Facturado', statuses: ['listo_despacho']),
    (label: 'En ruta', statuses: ['en_ruta']),
    (label: 'Entregado', statuses: ['entregado']),
  ];

  List<RolePedidoItem> _items = [];
  List<PedidoBulto> _bultos = [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (RoleSession.role == 'almacen') {
      SupabaseService.getRolePedidoBultos(widget.pedido.id).then((b) {
        if (mounted) setState(() => _bultos = b);
      }).catchError((_) {});
    }
    SupabaseService.getRolePedidoItems(widget.pedido.id).then((l) {
      if (mounted) setState(() {
        _items = l;
        _loading = false;
      });
    }).catchError((e) {
      if (mounted) setState(() {
        _error = '$e';
        _loading = false;
      });
    });
  }

  /// Almacén: totales del pedido y cómo quedó empacado (bultos y paquetes con varios artículos).
  Widget _almacenSummary(ColorScheme cs) {
    final pedidas = _items.fold<int>(0, (a, i) => a + i.quantity);
    final despachadas = _items.fold<int>(0, (a, i) => a + i.scannedQty);
    final paquetes = _bultos.where((b) => b.isPackage).toList();
    final small = TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant);
    Widget row(String label, String value) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
            Text(label, style: const TextStyle(fontSize: 13)),
            Text(value, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800)),
          ]),
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        row('Artículos (líneas)', '${_items.length}'),
        row('Unidades pedidas', '$pedidas'),
        row('Unidades despachadas', '$despachadas'),
        row('Bultos', '${_bultos.length}'),
        const SizedBox(height: 6),
        if (paquetes.isEmpty)
          Text('Sin paquetes: cada bulto lleva un solo artículo.', style: small)
        else ...[
          const Text('Empacados juntos (un bulto con varios artículos)', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
          for (final b in paquetes)
            Container(
              width: double.infinity,
              margin: const EdgeInsets.only(bottom: 6),
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(color: const Color(0xFF2563EB).withAlpha(18), borderRadius: BorderRadius.circular(8)),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Bulto ${b.number}', style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: Color(0xFF2563EB))),
                  for (final l in b.lines)
                    Text('• ${l.name}  (SKU ${l.sku}) · ${l.qtyText}', style: const TextStyle(fontSize: 12.5)),
                ],
              ),
            ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final p = widget.pedido;
    final cancelled = p.status == 'cancelado';
    final current = _steps.indexWhere((s) => s.statuses.contains(p.status));
    return SingleChildScrollView(
      controller: widget.controller,
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('Pedido #${p.id}', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
          const SizedBox(height: 2),
          Text('${p.clientName ?? 'Sin cliente'} · ${_date.format(p.createdAt.toLocal())}',
              style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
          if (p.packedAt != null)
            Text('Preparado en Almacén: ${_date.format(p.packedAt!.toLocal())}',
                style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
          if (p.deliveredAt != null)
            Text('Entregado: ${_date.format(p.deliveredAt!.toLocal())}',
                style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
          const SizedBox(height: 16),
          if (cancelled)
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(color: cs.error.withAlpha(25), borderRadius: BorderRadius.circular(10)),
              child: Text('Este pedido fue cancelado.', style: TextStyle(color: cs.error, fontWeight: FontWeight.w700)),
            )
          else
            Row(
              children: [
                for (var i = 0; i < _steps.length; i++) ...[
                  Expanded(
                    child: Column(
                      children: [
                        Container(
                          width: 26,
                          height: 26,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: i <= current ? const Color(0xFF10B981) : cs.surfaceContainerHighest,
                          ),
                          child: Icon(i < current || p.status == 'entregado' ? Icons.check_rounded : Icons.circle,
                              size: i == current && p.status != 'entregado' ? 9 : 16,
                              color: i <= current ? Colors.white : cs.outlineVariant),
                        ),
                        const SizedBox(height: 4),
                        Text(_steps[i].label,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: i == current ? FontWeight.w800 : FontWeight.w500,
                                color: i <= current ? null : cs.onSurfaceVariant)),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          const Divider(height: 28),
          const Text('Artículos', style: TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 6),
          if (_loading)
            const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator()))
          else if (_error != null)
            Text('No se pudo cargar el detalle.', style: TextStyle(color: cs.error))
          else if (RoleSession.role == 'almacen') ...[
            // Almacén: solo qué se pidió y qué se despachó, sin costos
            Row(children: [
              Expanded(child: Text('SKU / Producto', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: cs.onSurfaceVariant))),
              SizedBox(width: 54, child: Text('Pedida', textAlign: TextAlign.center, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: cs.onSurfaceVariant))),
              SizedBox(width: 84, child: Text('Despachada', textAlign: TextAlign.center, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: cs.onSurfaceVariant))),
            ]),
            const Divider(height: 10),
            for (final it in _items)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 5),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SkuNameText(sku: it.productSku, name: it.productName),
                        ],
                      ),
                    ),
                    SizedBox(width: 54, child: Text('${it.quantity}', textAlign: TextAlign.center, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700))),
                    SizedBox(
                      width: 84,
                      child: Text('${it.scannedQty}',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w800,
                              color: it.scannedQty >= it.quantity ? const Color(0xFF047857) : const Color(0xFFB45309))),
                    ),
                  ],
                ),
              ),
            const Divider(height: 20),
            _almacenSummary(cs),
          ] else ...[
            for (final it in _items)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 7),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(
                          width: 68,
                          child: Padding(
                            padding: const EdgeInsets.only(top: 1),
                            child: Text(it.productSku.trim(),
                                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: cs.primary)),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(child: Text(it.productName, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600))),
                        Container(
                          width: 74,
                          margin: const EdgeInsets.only(left: 8),
                          padding: const EdgeInsets.only(left: 8),
                          decoration: BoxDecoration(border: Border(left: BorderSide(color: cs.outlineVariant))),
                          child: Text('\$${_money.format(it.quantity * it.unitPrice)}',
                              textAlign: TextAlign.right, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700)),
                        ),
                      ],
                    ),
                    Padding(
                      padding: const EdgeInsets.only(left: 76, top: 3),
                      child: Text('${it.quantity} × \$${_money.format(it.unitPrice)}',
                          style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
                    ),
                  ],
                ),
              ),
            const Divider(height: 20),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text('Total', style: TextStyle(fontWeight: FontWeight.w800)),
                Text('\$${_money.format(p.total)}', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
              ],
            ),
            PedidoFavorBanner(pedidoId: p.id, margin: const EdgeInsets.only(top: 10)),
          ],
          if ((p.notes ?? '').isNotEmpty) ...[
            const SizedBox(height: 10),
            Text('Notas: ${p.notes}', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
          ],
          if (RoleSession.role == 'vendedor') ...[
            const SizedBox(height: 14),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: () => openPedidoDocument(context, p),
                icon: const Icon(Icons.description_outlined, size: 18),
                label: Text(p.status == 'entregado' ? 'Ver pedido · PDF / WhatsApp' : 'Ver orden de pedido · PDF / WhatsApp'),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
