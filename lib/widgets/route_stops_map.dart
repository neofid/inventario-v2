import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import '../models/role_ruta.dart';

/// Mapa de la ruta con las paradas marcadas en círculos numerados (1, 2, 3...),
/// en verde cuando ya fueron entregadas. Usa OpenStreetMap (sin clave/API key).
/// Las paradas sin coordenadas registradas no se dibujan.
///
/// Entre cada parada se dibuja un tramo recto (no el recorrido real por calles, para no
/// ensuciar el mapa): verde sólido si esa parada ya se entregó, gris punteado si todavía falta.
class RouteStopsMap extends StatefulWidget {
  final List<RoleRutaStop> stops;
  final double height;
  final void Function(RoleRutaStop stop)? onTapStop;

  /// Almacén de salida: se marca en el mapa y entra en el encuadre de la ruta.
  final RoleWarehouse? origin;

  /// Ubicación en vivo del camión (se mueve suave de una señal a la siguiente).
  final RutaPosition? truck;

  const RouteStopsMap({super.key, required this.stops, this.height = 420, this.onTapStop, this.origin, this.truck});

  @override
  State<RouteStopsMap> createState() => _RouteStopsMapState();
}

class _RouteStopsMapState extends State<RouteStopsMap> with SingleTickerProviderStateMixin {
  final MapController _controller = MapController();
  late final AnimationController _anim = AnimationController(vsync: this, duration: const Duration(milliseconds: 3500));
  LatLng? _from;
  LatLng? _to;
  bool _follow = false;
  late double _height = widget.height;

  LatLng? get _truckNow {
    if (_to == null) return null;
    if (_from == null) return _to;
    final t = Curves.easeInOut.transform(_anim.value);
    return LatLng(_from!.latitude + (_to!.latitude - _from!.latitude) * t, _from!.longitude + (_to!.longitude - _from!.longitude) * t);
  }

  @override
  void initState() {
    super.initState();
    if (widget.truck != null) _to = LatLng(widget.truck!.lat, widget.truck!.lng);
    _anim.addListener(() {
      if (_follow && _truckNow != null) {
        try {
          _controller.move(_truckNow!, _controller.camera.zoom);
        } catch (_) {}
      }
    });
  }

  @override
  void didUpdateWidget(covariant RouteStopsMap old) {
    super.didUpdateWidget(old);
    final t = widget.truck;
    if (t == null) {
      _from = _to = null;
      return;
    }
    final next = LatLng(t.lat, t.lng);
    if (_to == null || (_to!.latitude != next.latitude || _to!.longitude != next.longitude)) {
      _from = _truckNow ?? next;
      _to = next;
      _anim.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _anim.dispose();
    super.dispose();
  }

  List<RoleRutaStop> get stops => widget.stops;
  double get height => _height;
  void Function(RoleRutaStop stop)? get onTapStop => widget.onTapStop;
  RoleWarehouse? get origin => widget.origin;

  List<RoleRutaStop> get _located =>
      stops.where((s) => s.clientLat != null && s.clientLng != null).toList();

  @override
  Widget build(BuildContext context) {
    final located = _located;
    if (located.isEmpty) {
      return Container(
        height: height,
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surfaceContainerHighest.withAlpha(120),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.map_outlined, color: Theme.of(context).colorScheme.outline, size: 32),
              const SizedBox(height: 8),
              Text('Ninguna parada tiene ubicación registrada todavía.',
                  style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant),
                  textAlign: TextAlign.center),
            ],
          ),
        ),
      );
    }

    final points = located.map((s) => LatLng(s.clientLat!, s.clientLng!)).toList();
    final bounds = LatLngBounds.fromPoints([...points, if (origin != null) LatLng(origin!.lat, origin!.lng)]);
    final spread = _spread(points);

    return ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: SizedBox(
        height: height,
        child: Stack(children: [
        FlutterMap(
          mapController: _controller,
          options: MapOptions(
            initialCameraFit: CameraFit.bounds(
              bounds: bounds,
              padding: const EdgeInsets.all(40),
            ),
            interactionOptions: const InteractionOptions(
              flags: InteractiveFlag.pinchZoom | InteractiveFlag.drag | InteractiveFlag.doubleTapZoom | InteractiveFlag.scrollWheelZoom,
            ),
          ),
          children: [
            TileLayer(
              urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
              userAgentPackageName: 'com.diservenca.inventario',
            ),
            PolylineLayer(polylines: _buildRouteLines(spread, located)),
            MarkerLayer(
              markers: [
                if (origin != null)
                  Marker(
                    point: LatLng(origin!.lat, origin!.lng),
                    width: 40,
                    height: 40,
                    child: Tooltip(
                      message: origin!.name,
                      child: Container(
                        decoration: BoxDecoration(
                          color: const Color(0xFF1E1B4A),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: Colors.white, width: 2.5),
                          boxShadow: const [BoxShadow(color: Color(0x55000000), blurRadius: 4, offset: Offset(0, 2))],
                        ),
                        child: const Icon(Icons.warehouse_rounded, color: Colors.white, size: 22),
                      ),
                    ),
                  ),
                for (final (i, s) in located.indexed)
                  Marker(
                    point: spread[i],
                    width: 36,
                    height: 36,
                    child: GestureDetector(
                      onTap: onTapStop != null ? () => onTapStop!(s) : null,
                      child: _StopPin(stop: s),
                    ),
                  ),
              ],
            ),
            if (widget.truck != null)
              AnimatedBuilder(
                animation: _anim,
                builder: (_, __) => MarkerLayer(markers: [
                  Marker(
                    point: _truckNow ?? LatLng(widget.truck!.lat, widget.truck!.lng),
                    width: 46,
                    height: 46,
                    child: Tooltip(
                      message: widget.truck!.isLive ? 'Camión en vivo' : 'Camión · última señal ${widget.truck!.ageLabel}',
                      child: _TruckPin(live: widget.truck!.isLive),
                    ),
                  ),
                ]),
              ),
          ],
        ),
        Positioned(
          right: 8,
          top: 8,
          child: Column(children: [
            if (widget.truck != null) ...[
              _MapBtn(
                icon: _follow ? Icons.gps_fixed_rounded : Icons.local_shipping_outlined,
                tooltip: _follow ? 'Dejar de seguir el camión' : 'Seguir el camión',
                onTap: () {
                  setState(() => _follow = !_follow);
                  if (_follow && _truckNow != null) _controller.move(_truckNow!, math.max(_controller.camera.zoom, 15));
                },
              ),
              const SizedBox(height: 6),
            ],
            _MapBtn(icon: Icons.add_rounded, tooltip: 'Acercar', onTap: () => _zoom(1)),
            const SizedBox(height: 6),
            _MapBtn(icon: Icons.remove_rounded, tooltip: 'Alejar', onTap: () => _zoom(-1)),
            const SizedBox(height: 6),
            _MapBtn(
              icon: Icons.fit_screen_rounded,
              tooltip: 'Ver toda la ruta',
              onTap: () => _controller.fitCamera(CameraFit.bounds(bounds: bounds, padding: const EdgeInsets.all(40))),
            ),
          ]),
        ),
        // Arrastrar desde la esquina inferior derecha agranda o achica el mapa (la altura por defecto ya
        // es más alta, pero cada quien puede ajustarla a su gusto).
        Positioned(
          right: 0,
          bottom: 0,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onPanUpdate: (d) => setState(() => _height = (_height + d.delta.dy).clamp(220, 900)),
            child: MouseRegion(
              cursor: SystemMouseCursors.resizeUpDown,
              child: Container(
                width: 34,
                height: 34,
                padding: const EdgeInsets.all(8),
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [Colors.transparent, Color(0x55000000)],
                  ),
                ),
                child: Icon(Icons.height_rounded, size: 18, color: Colors.white.withValues(alpha: .9)),
              ),
            ),
          ),
        ),
        ]),
      ),
    );
  }

  /// Tramo recto hacia cada parada (origen → parada 1 → parada 2 → ...), no el recorrido real
  /// por calles: verde sólido si esa parada ya se entregó, gris punteado si todavía falta.
  List<Polyline> _buildRouteLines(List<LatLng> spreadPts, List<RoleRutaStop> located) {
    final lines = <Polyline>[];
    LatLng? prev = origin != null ? LatLng(origin!.lat, origin!.lng) : null;
    for (var i = 0; i < located.length; i++) {
      final pt = spreadPts[i];
      if (prev != null) {
        final delivered = located[i].isDelivered;
        lines.add(Polyline(
          points: [prev, pt],
          strokeWidth: 3,
          color: delivered ? const Color(0xFF10B981) : const Color(0xFF9AA0A6),
          pattern: delivered ? const StrokePattern.solid() : StrokePattern.dashed(segments: const [1, 10]),
          strokeCap: StrokeCap.round,
        ));
      }
      prev = pt;
    }
    return lines;
  }

  /// Paradas con la misma ubicación (clientes en el mismo punto) se separan unos ~30 m en círculo
  /// para que ningún número quede tapado por otro.
  List<LatLng> _spread(List<LatLng> pts) {
    final groups = <String, List<int>>{};
    for (var i = 0; i < pts.length; i++) {
      groups.putIfAbsent('${pts[i].latitude.toStringAsFixed(4)},${pts[i].longitude.toStringAsFixed(4)}', () => []).add(i);
    }
    final out = List<LatLng>.of(pts);
    for (final idx in groups.values) {
      if (idx.length < 2) continue;
      for (var k = 0; k < idx.length; k++) {
        final ang = 2 * math.pi * k / idx.length;
        const r = 0.00028; // ~30 m
        out[idx[k]] = LatLng(pts[idx[k]].latitude + r * math.sin(ang), pts[idx[k]].longitude + r * math.cos(ang));
      }
    }
    return out;
  }

  void _zoom(double delta) {
    final cam = _controller.camera;
    _controller.move(cam.center, (cam.zoom + delta).clamp(3, 19).toDouble());
  }
}

class _MapBtn extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  const _MapBtn({required this.icon, required this.tooltip, required this.onTap});

  @override
  Widget build(BuildContext context) => Tooltip(
        message: tooltip,
        child: Material(
          color: Colors.white,
          elevation: 2,
          borderRadius: BorderRadius.circular(8),
          child: InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: onTap,
            child: SizedBox(width: 34, height: 34, child: Icon(icon, size: 20, color: Colors.black87)),
          ),
        ),
      );
}

class _StopPin extends StatelessWidget {
  final RoleRutaStop stop;
  const _StopPin({required this.stop});

  @override
  Widget build(BuildContext context) {
    final color = stop.isDelivered
        ? const Color(0xFF10B981)
        : (stop.status == 'en_ruta' ? const Color(0xFFF59E0B) : const Color(0xFF0EA5E9));
    final label = '${stop.stopNumber ?? '?'}';
    final status = stop.isDelivered ? 'Entregado' : (stop.status == 'en_ruta' ? 'En camino' : 'Pendiente');
    return Tooltip(
      message: 'Parada $label · ${stop.clientName ?? 'Cliente'} · $status',
      child: Stack(clipBehavior: Clip.none, alignment: Alignment.center, children: [
        Container(
          decoration: BoxDecoration(
            color: color,
            shape: BoxShape.circle,
            border: Border.all(color: Colors.white, width: 2.5),
            boxShadow: const [BoxShadow(color: Color(0x55000000), blurRadius: 4, offset: Offset(0, 2))],
          ),
          alignment: Alignment.center,
          child: Text(label, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 14)),
        ),
        if (stop.isDelivered)
          Positioned(
            right: -5,
            top: -5,
            child: Container(
              width: 17,
              height: 17,
              decoration: BoxDecoration(color: const Color(0xFF047857), shape: BoxShape.circle, border: Border.all(color: Colors.white, width: 1.5)),
              child: const Icon(Icons.check_rounded, color: Colors.white, size: 12),
            ),
          ),
      ]),
    );
  }
}

/// Camión en vivo: círculo naranja con aro que late; gris si la señal es vieja.
class _TruckPin extends StatefulWidget {
  final bool live;
  const _TruckPin({required this.live});

  @override
  State<_TruckPin> createState() => _TruckPinState();
}

class _TruckPinState extends State<_TruckPin> with SingleTickerProviderStateMixin {
  late final AnimationController _pulse = AnimationController(vsync: this, duration: const Duration(milliseconds: 1400))..repeat();

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = widget.live ? const Color(0xFFE96B10) : const Color(0xFF8A8F98);
    return Stack(alignment: Alignment.center, children: [
      if (widget.live)
        AnimatedBuilder(
          animation: _pulse,
          builder: (_, __) => Container(
            width: 46 * (0.55 + 0.45 * _pulse.value),
            height: 46 * (0.55 + 0.45 * _pulse.value),
            decoration: BoxDecoration(shape: BoxShape.circle, color: color.withAlpha((90 * (1 - _pulse.value)).round())),
          ),
        ),
      Container(
        width: 34,
        height: 34,
        decoration: BoxDecoration(
          color: color,
          shape: BoxShape.circle,
          border: Border.all(color: Colors.white, width: 2.5),
          boxShadow: const [BoxShadow(color: Color(0x66000000), blurRadius: 5, offset: Offset(0, 2))],
        ),
        child: const Icon(Icons.local_shipping_rounded, color: Colors.white, size: 18),
      ),
    ]);
  }
}
