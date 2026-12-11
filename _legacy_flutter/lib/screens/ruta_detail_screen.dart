import 'package:flutter/material.dart';
import '../models/role_ruta.dart';
import '../services/live_location.dart';
import '../services/offline_store.dart';
import '../services/supabase_service.dart';
import '../widgets/route_stops_map.dart';
import '../widgets/role_sidebar_shell.dart';
import 'despachador_pedido_detail_screen.dart';

/// Ruta del día del Despachador: mapa con las paradas numeradas y lista
/// numerada de paradas (pedidos). Cada parada se abre con la pantalla de
/// entrega ya existente (mapa individual, re-escaneo de verificación, foto).
class RutaDetailScreen extends StatefulWidget {
  final int rutaId;
  final String? zones; // zona(s) de la ruta, p. ej. "San Cristóbal"
  const RutaDetailScreen({super.key, required this.rutaId, this.zones});

  @override
  State<RutaDetailScreen> createState() => _RutaDetailScreenState();
}

class _RutaDetailScreenState extends State<RutaDetailScreen> {
  List<RoleRutaStop> _stops = [];
  RoleWarehouse? _origin;
  Map<String, dynamic>? _plan;
  bool _loading = true;
  String? _loadError;

  final LiveLocation _live = LiveLocation.instance;

  @override
  void initState() {
    super.initState();
    _live.addListener(_onLive);
    _load();
    // si ya hay permiso se retoma solo; si no, se pide con el interruptor (nunca por sorpresa)
    WidgetsBinding.instance.addPostFrameCallback((_) => _live.start());
  }

  void _onLive() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _live.removeListener(_onLive); // la ubicación sigue compartiéndose mientras la ruta esté en curso
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final (data, origin, plan) = await (
        SupabaseService.getRoleRutaStops(widget.rutaId),
        SupabaseService.getRoleRutaWarehouse(widget.rutaId).catchError((_) => null),
        SupabaseService.getRoleRutaPlan(widget.rutaId).catchError((_) => null),
      ).wait;
      if (!mounted) return;
      setState(() {
        _stops = data;
        _origin = origin;
        _plan = plan;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadError = OfflineStore.isNetworkError(e)
            ? 'Sin señal y todavía no hay una copia guardada de esta ruta en el teléfono. Ábrela una vez con señal para que quede disponible sin conexión.'
            : '$e'.replaceFirst(RegExp(r'^.*?message: '), '').replaceAll(RegExp(r', code:.*$'), '');
      });
    }
  }

  static const _statusLabels = {
    'listo_despacho': 'Listo',
    'en_ruta': 'En ruta',
    'entregado': 'Entregado',
  };

  static const _statusColors = {
    'listo_despacho': Color(0xFF0EA5E9),
    'en_ruta': Color(0xFFF59E0B),
    'entregado': Color(0xFF10B981),
  };

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final active = _stops.where((s) => !s.isRemoved).toList();
    final delivered = active.where((s) => s.isDelivered).length;
    return Scaffold(
      appBar: AppBar(
        title: Text((widget.zones ?? '').isEmpty ? 'Ruta #${widget.rutaId}' : 'Ruta #${widget.rutaId} · ${widget.zones}'),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : (_stops.isEmpty && _loadError != null)
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      Icon(Icons.cloud_off_rounded, size: 40, color: cs.onSurfaceVariant),
                      const SizedBox(height: 12),
                      Text(_loadError!, textAlign: TextAlign.center),
                      const SizedBox(height: 16),
                      FilledButton.icon(onPressed: _load, icon: const Icon(Icons.refresh_rounded), label: const Text('Reintentar')),
                    ]),
                  ),
                )
              : RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  RouteStopsMap(
                    stops: active,
                    origin: _origin,
                    truck: _live.sharing ? _live.last : null,
                    onTapStop: (s) async {
                      await pushRoleScreen(context, DespachadorPedidoDetailScreen(pedidoId: s.pedidoId));
                      await _load();
                    },
                  ),
                  const SizedBox(height: 8),
                  const LiveLocationStatus(),
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: cs.primaryContainer.withAlpha(60),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.route_outlined, color: cs.primary),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text('$delivered de ${active.length} paradas entregadas', style: const TextStyle(fontWeight: FontWeight.w700)),
                            if (_plan != null && _plan!['total'] is Map)
                              Text(
                                'Recorrido ${_plan!['method'] == 'calles' ? 'por calles' : 'estimado'}: '
                                '${((_plan!['total'] as Map)['km'] as num).toStringAsFixed(1).replaceAll('.', ',')} km · ${(_plan!['total'] as Map)['min']} min',
                                style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                              ),
                          ]),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  ..._stops.map((s) {
                    final removed = s.isRemoved;
                    final color = removed ? cs.onSurfaceVariant : (_statusColors[s.status] ?? cs.primary);
                    // mismo cliente con mas de un pedido en esta ruta: si uno se entrega y el otro se pasa por alto,
                    // no se nota porque son dos tarjetas iguales. Se avisa en las dos para que no vuelva a pasar.
                    final siblings = removed
                        ? const <RoleRutaStop>[]
                        : _stops.where((o) => !o.isRemoved && o.pedidoId != s.pedidoId && (o.clientName ?? '').trim().toLowerCase() == (s.clientName ?? '').trim().toLowerCase() && (s.clientName ?? '').trim().isNotEmpty).toList();
                    // igual que en Oficina: si el cliente tiene varios pedidos en la ruta, se ve cual es
                    // este dentro del grupo (1/2, 2/2...) para que se note que faltan los demas.
                    final siblingGroup = siblings.isEmpty ? const <RoleRutaStop>[] : ([s, ...siblings]..sort((a, b) => (a.stopNumber ?? 0).compareTo(b.stopNumber ?? 0)));
                    final siblingIndex = siblingGroup.isEmpty ? null : siblingGroup.indexOf(s) + 1;
                    return Container(
                      margin: const EdgeInsets.only(bottom: 8),
                      decoration: BoxDecoration(
                        color: removed ? cs.surfaceContainerHighest.withAlpha(120) : (s.isDelivered ? const Color(0xFFEAF8EF) : cs.surface),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: color.withAlpha(150)),
                      ),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: removed
                            ? () => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(
                                'Pedido retirado${(s.removedReason ?? '').isEmpty ? '' : ': ${s.removedReason}'}')))
                            : () async {
                                await pushRoleScreen(
                                  context,
                                  DespachadorPedidoDetailScreen(
                                    pedidoId: s.pedidoId,
                                    otherOrdersSameClient: [for (final sib in siblings) 'Pedido #${sib.pedidoId} · ${sib.isRemoved ? 'Retirado' : (_statusLabels[sib.status] ?? sib.status)}'],
                                  ),
                                );
                                await _load();
                              },
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Row(
                            children: [
                              CircleAvatar(
                                radius: 16,
                                backgroundColor: color,
                                foregroundColor: Colors.white,
                                child: removed
                                    ? const Icon(Icons.block_rounded, size: 16)
                                    : (s.isDelivered
                                        ? const Icon(Icons.check_rounded, size: 18)
                                        : Text('${s.stopNumber ?? '?'}', style: const TextStyle(fontWeight: FontWeight.w800))),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(children: [
                                      Flexible(
                                        child: Text(s.clientName ?? 'Cliente',
                                            style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13, decoration: removed ? TextDecoration.lineThrough : null, color: removed ? cs.onSurfaceVariant : null)),
                                      ),
                                      if (!removed && (s.addedNote ?? '').isNotEmpty) ...[
                                        const SizedBox(width: 6),
                                        Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                                          decoration: BoxDecoration(color: cs.primary.withAlpha(30), borderRadius: BorderRadius.circular(8)),
                                          child: Text('Agregado', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w800, color: cs.primary)),
                                        ),
                                      ],
                                    ]),
                                    if (s.clientAddress != null && s.clientAddress!.isNotEmpty)
                                      Text(s.clientAddress!, style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
                                          maxLines: 1, overflow: TextOverflow.ellipsis),
                                    const SizedBox(height: 2),
                                    Row(children: [
                                      Text(removed ? 'Retirado' : (_statusLabels[s.status] ?? s.status),
                                          style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: color)),
                                      if (siblingIndex != null) ...[
                                        const SizedBox(width: 8),
                                        Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                                          decoration: BoxDecoration(color: const Color(0xFFFFF3CD), borderRadius: BorderRadius.circular(8)),
                                          child: Text('$siblingIndex/${siblingGroup.length}', style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w800, color: Color(0xFF8A6D00))),
                                        ),
                                      ],
                                    ]),
                                    if (removed && (s.removedReason ?? '').isNotEmpty)
                                      Text(s.removedReason!, style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
                                    if (!removed && (s.addedNote ?? '').isNotEmpty)
                                      Text(s.addedNote!, style: TextStyle(fontSize: 11, color: cs.primary)),
                                    if (siblings.isNotEmpty) ...[
                                      const SizedBox(height: 4),
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                                        decoration: BoxDecoration(color: const Color(0xFFFFF3CD), borderRadius: BorderRadius.circular(6)),
                                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                                          const Icon(Icons.warning_amber_rounded, size: 13, color: Color(0xFF8A6D00)),
                                          const SizedBox(width: 4),
                                          Flexible(
                                            child: Text(
                                              'Mismo cliente: ${siblings.map((sib) => 'pedido #${sib.pedidoId}').join(', ')} — no lo dejes sin entregar',
                                              style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: Color(0xFF8A6D00)),
                                            ),
                                          ),
                                        ]),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                              if (!removed) Icon(Icons.chevron_right_rounded, color: cs.onSurfaceVariant),
                            ],
                          ),
                        ),
                      ),
                    );
                  }),
                ],
              ),
            ),
    );
  }
}
