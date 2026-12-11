import 'package:flutter/material.dart';
import '../models/pedido_item.dart';
import '../services/supabase_service.dart';
import '../screens/devoluciones_screen.dart';
import 'image_viewer.dart';

/// Detalle de una entrega para Oficina: ruta, camión, despachador, fecha y hora, quién recibió, firma y foto.
/// La foto y la firma no se descargan hasta que se elige verlas. [items] (opcional): artículos del pedido, para
/// avisar si alguno no se entregó completo y por qué (lo escribe el despachador al entregar).
Future<void> showDeliveryDetail(BuildContext context, int pedidoId, {List<PedidoItem>? items, int? saleNumber}) {
  return showDialog<void>(context: context, builder: (_) => _DeliveryDetailDialog(pedidoId: pedidoId, items: items, saleNumber: saleNumber));
}

class _DeliveryDetailDialog extends StatefulWidget {
  final int pedidoId;
  final List<PedidoItem>? items;
  final int? saleNumber;
  const _DeliveryDetailDialog({required this.pedidoId, this.items, this.saleNumber});

  @override
  State<_DeliveryDetailDialog> createState() => _DeliveryDetailDialogState();
}

class _DeliveryDetailDialogState extends State<_DeliveryDetailDialog> {
  Map<String, dynamic>? _d;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    SupabaseService.getPedidoDeliveryDetail(widget.pedidoId).then((d) {
      if (!mounted) return;
      setState(() {
        _d = d;
        _loading = false;
      });
    }).catchError((Object e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    });
  }

  String _when(DateTime d) {
    String two(int n) => n.toString().padLeft(2, '0');
    final h = d.hour % 12 == 0 ? 12 : d.hour % 12;
    return '${two(d.day)}/${two(d.month)}/${d.year}  ·  $h:${two(d.minute)} ${d.hour >= 12 ? 'p. m.' : 'a. m.'}';
  }

  void _image(String url, String title, {bool white = false}) => showImageViewer(context, url, title, white: white);

  List<PedidoItem> get _shortfallItems => widget.items?.where((i) => i.isShortfall).toList() ?? const [];

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    Widget row(IconData icon, String label, String? value) => (value == null || value.isEmpty)
        ? const SizedBox.shrink()
        : Padding(
            padding: const EdgeInsets.symmetric(vertical: 5),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(icon, size: 18, color: cs.primary),
              const SizedBox(width: 10),
              SizedBox(width: 104, child: Text(label, style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant))),
              Expanded(child: Text(value, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600))),
            ]),
          );
    final d = _d;
    final delivered = d?['delivered_at'] == null ? null : DateTime.parse(d!['delivered_at'] as String).toLocal();
    final fecha = d?['ruta_fecha'] == null ? null : DateTime.parse(d!['ruta_fecha'] as String);
    final plate = (d?['truck_plate'] ?? '').toString();
    final truck = d == null ? null : '${d['truck_name'] ?? ''}${plate.isEmpty ? '' : ' · $plate'}';
    final hasPhoto = (d?['delivery_photo_url'] ?? '').toString().isNotEmpty;
    final hasSign = (d?['delivery_signature_url'] ?? '').toString().isNotEmpty;
    return AlertDialog(
      title: Row(children: [
        const Icon(Icons.local_shipping_rounded, color: Color(0xFF10B981)),
        const SizedBox(width: 10),
        Expanded(
          child: Text('Entrega · Pedido #${widget.pedidoId.toString().padLeft(4, '0')}', style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
        ),
      ]),
      content: SizedBox(
        width: 420,
        child: _loading
            ? const SizedBox(height: 120, child: Center(child: CircularProgressIndicator()))
            : (_error != null || d == null)
                ? Text(_error ?? 'No hay datos de entrega para este pedido.')
                : SingleChildScrollView(
                    child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(d['client_name'] as String? ?? '', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                      if ((d['client_address'] ?? '').toString().isNotEmpty)
                        Text(d['client_address'] as String, style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                      const Divider(height: 22),
                      row(Icons.event_available_rounded, 'Fecha y hora', delivered == null ? 'Aún sin entregar' : _when(delivered)),
                      row(
                        Icons.route_outlined,
                        'Ruta',
                        d['ruta_id'] == null
                            ? 'Sin ruta'
                            : 'Ruta #${d['ruta_id']}${fecha == null ? '' : ' · ${fecha.day}/${fecha.month}/${fecha.year}'}${d['stop_number'] == null ? '' : ' · parada ${d['stop_number']}'}',
                      ),
                      row(Icons.local_shipping_outlined, 'Camión', (truck ?? '').isEmpty ? 'Sin camión' : truck),
                      row(Icons.badge_outlined, 'Despachador', d['driver_name'] as String?),
                      row(Icons.person_outline_rounded, 'Recibió', d['delivery_received_by'] as String?),
                      row(Icons.flag_outlined, 'Referencia', d['delivery_reference'] as String?),
                      const SizedBox(height: 10),
                      Wrap(spacing: 8, runSpacing: 6, children: [
                        if (hasPhoto)
                          FilledButton.tonalIcon(
                            onPressed: () => _image(d['delivery_photo_url'] as String, 'Foto de la entrega'),
                            icon: const Icon(Icons.photo_camera_outlined, size: 18),
                            label: const Text('Ver foto'),
                          ),
                        if (hasSign)
                          FilledButton.tonalIcon(
                            onPressed: () => _image(d['delivery_signature_url'] as String, 'Firma del cliente', white: true),
                            icon: const Icon(Icons.draw_outlined, size: 18),
                            label: const Text('Ver firma'),
                          ),
                        if (!hasPhoto && !hasSign) Text('Sin foto ni firma registradas', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                      ]),
                      if (_shortfallItems.isNotEmpty) ...[
                        const Divider(height: 22),
                        Row(children: [
                          const Icon(Icons.warning_amber_rounded, size: 18, color: Color(0xFFB45309)),
                          const SizedBox(width: 8),
                          const Expanded(child: Text('Entrega incompleta', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5, color: Color(0xFFB45309)))),
                        ]),
                        const SizedBox(height: 8),
                        ..._shortfallItems.map((it) => Container(
                              margin: const EdgeInsets.only(bottom: 6),
                              padding: const EdgeInsets.all(8),
                              decoration: BoxDecoration(color: const Color(0xFFFFF3E0), borderRadius: BorderRadius.circular(8)),
                              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                Text('${it.productSku} · ${it.productName} — entregado ${it.deliveredQty} de ${it.quantity}',
                                    style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                                if ((it.noEntregaReason ?? '').isNotEmpty)
                                  Text('Motivo: ${it.noEntregaReason}', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                              ]),
                            )),
                        const SizedBox(height: 4),
                        OutlinedButton.icon(
                          onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const DevolucionesScreen())),
                          icon: const Icon(Icons.undo_rounded, size: 18),
                          label: Text(widget.saleNumber != null
                              ? 'Procesar devolución (Venta N° ${widget.saleNumber.toString().padLeft(4, '0')})'
                              : 'Procesar devolución'),
                        ),
                        Text('Busca la venta de este pedido en la pestaña "Nueva Devolución" y elige ahí las cantidades que faltaron; pide el código OTP igual que cualquier otra devolución.',
                            style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
                      ],
                    ]),
                  ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cerrar'))],
    );
  }
}
