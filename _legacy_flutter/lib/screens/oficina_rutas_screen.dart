import '../utils/app_visible.dart';
import '../widgets/image_viewer.dart';
import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;
import '../models/pedido.dart';
import '../models/role_pedido.dart';
import '../models/role_ruta.dart';
import '../providers/currency_provider.dart';
import '../services/pedidos_export_service.dart';
import '../services/supabase_service.dart';
import '../utils/notification_helper.dart';
import '../widgets/route_stops_map.dart';
import '../widgets/pager_bar.dart';
import '../widgets/route_plan_dialog.dart';
import '../widgets/warehouses_manager.dart';

/// Oficina: lista de todas las rutas creadas, con su estatus y
/// despachador asignado. Permite ver las paradas, quitar una que
/// todavía no salió a ruta, o eliminar la ruta completa.
class OficinaRutasScreen extends StatelessWidget {
  const OficinaRutasScreen({super.key});

  @override
  Widget build(BuildContext context) =>
      Scaffold(appBar: AppBar(title: const Text('Rutas')), body: const OficinaRutasPanel());
}

/// Rutas sin Scaffold propio: se incrusta en la pantalla de Pedidos (centrada) para ver
/// el mapa y las paradas de cada ruta sin salir de ahí. Cada ruta se despliega en su tarjeta.
class OficinaRutasPanel extends StatefulWidget {
  /// Se avisa cuando se quita una parada o se elimina una ruta (los pedidos cambian de estado).
  final VoidCallback? onChanged;

  /// Cuántas rutas se ven a la vez a lo ancho (null = automático según el ancho de la pantalla).
  final int? columns;
  const OficinaRutasPanel({super.key, this.onChanged, this.columns});

  @override
  State<OficinaRutasPanel> createState() => _OficinaRutasPanelState();
}

class _OficinaRutasPanelState extends State<OficinaRutasPanel> {
  /// null = automático: tantas rutas por página como columnas caben a lo ancho (cada ruta trae su mapa y pesa más).
  int? _pageSize;
  static const double _minCardWidth = 420;
  int _page = 0;
  List<RoleRutaAdmin> _rutas = [];
  bool _loading = true;
  int _refresh = 0; // sube cuando se mueve un cliente: las tarjetas abiertas recargan sus paradas
  Map<int, RutaPosition> _positions = {}; // ubicación en vivo de los camiones
  Timer? _posTimer;

  // Filtros (se aplican en el cliente antes de paginar)
  DateTimeRange? _range;
  String _rangeLabel = 'Todas';
  String? _progress; // sin_salir | en_curso | completada
  int? _truckId;
  String? _driverId;
  String _locMode = 'vivo'; // cada cuánto comparten su ubicación los despachadores (lo elige Oficina)

  static const _locModes = {'vivo': 'En vivo', '2m': 'Cada 2 min', '5m': 'Cada 5 min', '10m': 'Cada 10 min'};

  Future<void> _setLocMode(String m) async {
    final old = _locMode;
    setState(() => _locMode = m);
    try {
      await SupabaseService.setDriverLocationMode(m);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(
          m == 'vivo' ? 'Ubicación en vivo: aplicada ahora a los despachadores que están compartiendo.' : 'Ubicación cada ${_locModes[m]!.replaceFirst('Cada ', '')}: aplicada ahora a los despachadores que están compartiendo (ahorra batería y datos).')));
    } catch (e) {
      if (!mounted) return;
      setState(() => _locMode = old);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  static const _quickLabels = ['Todas', 'Hoy', 'Mañana', 'Esta semana'];

  bool get _filtering => _range != null || _progress != null || _truckId != null || _driverId != null;

  List<RoleRutaAdmin> get _filtered {
    DateTime d(DateTime x) => DateTime(x.year, x.month, x.day);
    return _rutas.where((r) {
      if (_range != null && (d(r.fecha).isBefore(d(_range!.start)) || d(r.fecha).isAfter(d(_range!.end)))) return false;
      if (_progress != null && r.progress != _progress) return false;
      if (_truckId != null && r.truckId != _truckId) return false;
      if (_driverId != null && r.driverId != _driverId) return false;
      return true;
    }).toList();
  }

  void _quickRange(String label) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    setState(() {
      _page = 0;
      _rangeLabel = label;
      switch (label) {
        case 'Hoy':
          _range = DateTimeRange(start: today, end: today);
        case 'Mañana':
          final t = today.add(const Duration(days: 1));
          _range = DateTimeRange(start: t, end: t);
        case 'Esta semana':
          final mon = today.subtract(Duration(days: today.weekday - 1));
          _range = DateTimeRange(start: mon, end: mon.add(const Duration(days: 6)));
        default:
          _range = null;
          _rangeLabel = 'Todas';
      }
    });
  }

  Future<void> _pickRange() async {
    final now = DateTime.now();
    final r = await showDateRangePicker(
      context: context,
      firstDate: DateTime(now.year - 2),
      lastDate: DateTime(now.year + 2),
      initialDateRange: _range,
      helpText: 'Fechas de las rutas',
    );
    if (r == null || !mounted) return;
    String f(DateTime x) => '${x.day.toString().padLeft(2, '0')}/${x.month.toString().padLeft(2, '0')}';
    setState(() {
      _page = 0;
      _range = r;
      _rangeLabel = r.start == r.end ? f(r.start) : '${f(r.start)} – ${f(r.end)}';
    });
  }

  bool _printing = false;

  /// Hoja de control para el despachador: los pedidos de las rutas que se ven con los filtros
  /// actuales (por defecto, todas), agrupados por ruta, con dirección y peso.
  Future<void> _printManifest() async {
    final targetRutas = _filtered;
    if (targetRutas.isEmpty) {
      NotificationHelper.showError(context, message: 'No hay rutas con estos filtros.');
      return;
    }
    setState(() => _printing = true);
    try {
      final rutaIds = targetRutas.map((r) => r.id).toSet();
      final pedidos = await SupabaseService.getPedidos();
      final byRuta = <int, List<Pedido>>{};
      for (final p in pedidos) {
        if (p.rutaId != null && rutaIds.contains(p.rutaId)) {
          byRuta.putIfAbsent(p.rutaId!, () => []).add(p);
        }
      }
      String f(DateTime d) => '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}';
      final groups = [
        for (final r in targetRutas)
          if ((byRuta[r.id] ?? const []).isNotEmpty)
            (
              rutaLabel: 'Ruta #${r.id} · ${f(r.fecha)}${r.truckName != null ? ' · ${r.truckName}' : ''}${r.driverName != null ? ' · ${r.driverName}' : ''}',
              pedidos: byRuta[r.id]!,
            ),
      ];
      if (!mounted) return;
      final company = context.read<CurrencyProvider>().companyName;
      final filtersText = [
        _rangeLabel == 'Todas' ? 'Todas las fechas' : 'Fechas: $_rangeLabel',
        if (_progress != null) 'Estatus: ${const {'sin_salir': 'Sin salir', 'en_curso': 'En curso', 'completada': 'Completada'}[_progress]}',
      ].join(' · ');
      await PedidosExportService.printRouteManifest(company: company, filters: filtersText, groups: groups);
    } catch (e) {
      if (mounted) NotificationHelper.showError(context, message: 'No se pudo generar el listado.');
    } finally {
      if (mounted) setState(() => _printing = false);
    }
  }

  void _clearFilters() => setState(() {
        _page = 0;
        _range = null;
        _rangeLabel = 'Todas';
        _progress = null;
        _truckId = null;
        _driverId = null;
      });

  Widget _filterBar(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final trucks = <int, String>{};
    final drivers = <String, String>{};
    for (final r in _rutas) {
      if (r.truckId != null) trucks[r.truckId!] = r.truckName ?? 'Camión ${r.truckId}';
      if (r.driverId != null) drivers[r.driverId!] = r.driverName ?? 'Despachador';
    }
    Widget dropdown<T>(String hint, T? value, Map<T, String> options, ValueChanged<T?> onChanged) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          border: Border.all(color: value == null ? cs.outlineVariant : cs.primary),
          borderRadius: BorderRadius.circular(10),
        ),
        child: DropdownButtonHideUnderline(
          child: DropdownButton<T?>(
            value: value,
            isDense: true,
            items: [
              DropdownMenuItem<T?>(value: null, child: Text('$hint: todos', style: const TextStyle(fontSize: 13))),
              for (final e in options.entries) DropdownMenuItem<T?>(value: e.key, child: Text(e.value, style: const TextStyle(fontSize: 13))),
            ],
            onChanged: (v) => setState(() {
              _page = 0;
              onChanged(v);
            }),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          if (_filtering) TextButton(onPressed: _clearFilters, child: const Text('Limpiar')),
          const Spacer(),
          PopupMenuButton<String>(
            tooltip: 'Cada cuánto comparten su ubicación los despachadores',
            onSelected: _setLocMode,
            itemBuilder: (_) => [
              for (final e in _locModes.entries)
                CheckedPopupMenuItem(value: e.key, checked: _locMode == e.key, child: Text(e.value)),
            ],
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(Icons.my_location_rounded, size: 16, color: cs.primary),
                const SizedBox(width: 6),
                Text('Ubicación: ${_locModes[_locMode]}', style: TextStyle(fontSize: 12.5, color: cs.primary, fontWeight: FontWeight.w600)),
                Icon(Icons.arrow_drop_down_rounded, color: cs.primary),
              ]),
            ),
          ),
          if (_filtering) Text('${_filtered.length} de ${_rutas.length} rutas', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
        ]),
        const SizedBox(height: 4),
        // todos los filtros en una sola línea; si no caben, se desliza hacia los lados en vez de saltar de renglón.
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
            for (final l in _quickLabels) Padding(padding: const EdgeInsets.only(right: 8), child: ChoiceChip(label: Text(l), selected: _rangeLabel == l, onSelected: (_) => _quickRange(l))),
            Padding(
              padding: const EdgeInsets.only(right: 16),
              child: ActionChip(
                avatar: const Icon(Icons.date_range_rounded, size: 18),
                label: Text(_quickLabels.contains(_rangeLabel) ? 'Elegir fechas' : _rangeLabel),
                onPressed: _pickRange,
              ),
            ),
            Padding(padding: const EdgeInsets.only(right: 8), child: dropdown<String>('Estatus', _progress, const {'sin_salir': 'Sin salir', 'en_curso': 'En curso', 'completada': 'Completada'}, (v) => _progress = v)),
            Padding(padding: const EdgeInsets.only(right: 8), child: dropdown<int>('Camión', _truckId, trucks, (v) => _truckId = v)),
            Padding(padding: const EdgeInsets.only(right: 12), child: dropdown<String>('Despachador', _driverId, drivers, (v) => _driverId = v)),
            TextButton.icon(
              onPressed: _printing ? null : _printManifest,
              icon: _printing ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.print_rounded, size: 18),
              label: const Text('Imprimir'),
            ),
          ]),
        ),
        const SizedBox(height: 8),
      ]),
    );
  }

  @override
  void initState() {
    super.initState();
    _load();
    SupabaseService.getDriverLocationMode().then((m) {
      if (mounted) setState(() => _locMode = m);
    }).catchError((_) {});
    _loadPositions();
    _posTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (appIsVisible()) _loadPositions();
    });
  }

  @override
  void didUpdateWidget(covariant OficinaRutasPanel old) {
    super.didUpdateWidget(old);
    if (old.columns != widget.columns) {
      _pageSize = null;
      _page = 0;
    }
  }

  @override
  void dispose() {
    _posTimer?.cancel();
    super.dispose();
  }

  Future<void> _loadPositions() async {
    try {
      final p = await SupabaseService.getRutaPositions();
      if (mounted) setState(() => _positions = p);
    } catch (_) {/* sin señal: se reintenta en el siguiente ciclo */}
  }

  Future<void> _load({bool silent = false}) async {
    if (!silent) setState(() => _loading = true);
    final data = await SupabaseService.getRoleRutasAll();
    if (!mounted) return;
    setState(() {
      _rutas = data;
      _loading = false;
    });
  }

  /// Arrastrar un cliente a otra ruta (o a otra posición de la misma): cambia de camión y de despachador.
  Future<void> _move(_StopDrag d, int toRutaId, int position) async {
    try {
      await SupabaseService.moveRoleRutaStop(pedidoId: d.pedidoId, toRutaId: toRutaId, position: position);
      await _load(silent: true);
      if (!mounted) return;
      setState(() => _refresh++);
      widget.onChanged?.call();
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(d.fromRutaId == toRutaId ? '${d.name}: orden actualizado' : '${d.name} pasó a la ruta #$toRutaId'),
        duration: const Duration(seconds: 3),
      ));
    } catch (e) {
      if (!mounted) return;
      final msg = e is PostgrestException ? e.message : '$e';
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return LayoutBuilder(builder: (context, box) {
      // Responsive: tantas rutas una al lado de la otra como quepan (1 en celular, 2-3 en laptop, 4+ en pantallas anchas),
      // para poder arrastrar un cliente de una ruta a otra sin salir de la vista.
      final auto = ((box.maxWidth - 24) / _minCardWidth).floor().clamp(1, 6);
      final fit = ((box.maxWidth - 24) / 300).floor().clamp(1, 6); // máximo que cabe sin apretar demasiado
      final cols = widget.columns == null ? auto : widget.columns!.clamp(1, fit);
      final size = _pageSize ?? cols;
      final list = _filtered;
      final page = PagerBar.clampPage(_page, list.length, size);
      final shown = list.skip(page * size).take(size).toList();
      final sizes = {cols, cols * 2, cols * 3, cols * 5}.toList()..sort();
      Widget card(int k) => _RutaCard(
            key: ValueKey(shown[k].id),
            ruta: shown[k],
            initiallyOpen: cols > 1 || (k == 0 && page == 0),
            refreshToken: _refresh,
            truck: _positions[shown[k].id],
            onMove: _move,
            onChanged: () {
              widget.onChanged?.call();
              _load();
            },
          );
      return Column(children: [
        if (!_loading && _rutas.isNotEmpty) _filterBar(context),
        Expanded(
          child: RefreshIndicator(
            onRefresh: _load,
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _rutas.isEmpty
                    ? ListView(
                        children: [
                          const SizedBox(height: 120),
                          Center(
                            child: Column(
                              children: [
                                Icon(Icons.route_outlined, size: 56, color: cs.outlineVariant),
                                const SizedBox(height: 12),
                                Text('Todavía no has creado ninguna ruta.', style: TextStyle(color: cs.onSurfaceVariant)),
                              ],
                            ),
                          ),
                        ],
                      )
                    : list.isEmpty
                        ? ListView(children: [
                            const SizedBox(height: 80),
                            Center(child: Text('Ninguna ruta coincide con los filtros.', style: TextStyle(color: cs.onSurfaceVariant))),
                            Center(child: TextButton(onPressed: _clearFilters, child: const Text('Limpiar filtros'))),
                          ])
                        : ListView(
                        padding: const EdgeInsets.all(12),
                        children: [
                          for (var k = 0; k < shown.length; k += cols)
                            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              for (var c = 0; c < cols; c++) ...[
                                if (c > 0) const SizedBox(width: 12),
                                Expanded(child: k + c < shown.length ? card(k + c) : const SizedBox()),
                              ],
                            ]),
                        ],
                      ),
          ),
        ),
        if (!_loading && list.isNotEmpty)
          PagerBar(
            total: list.length,
            pageSize: size,
            page: page,
            itemsLabel: 'Rutas',
            sizes: sizes,
            onPageSizeChanged: (v) => setState(() {
              _pageSize = v;
              _page = 0;
            }),
            onPageChanged: (pg) => setState(() => _page = pg),
          ),
      ]);
    });
  }
}

/// Tarjeta de una ruta: resumen y, al abrirla, mapa + paradas (quitar parada / eliminar ruta).
enum _StopSort { predeterminado, entregados, porEntregar }

class _RutaCard extends StatefulWidget {
  final RoleRutaAdmin ruta;
  final bool initiallyOpen;
  final VoidCallback onChanged;
  final int refreshToken;
  final RutaPosition? truck;
  final Future<void> Function(_StopDrag drag, int toRutaId, int position) onMove;
  const _RutaCard({super.key, required this.ruta, required this.initiallyOpen, required this.onChanged, required this.refreshToken, required this.onMove, this.truck});

  @override
  State<_RutaCard> createState() => _RutaCardState();
}

class _RutaCardState extends State<_RutaCard> {
  List<RoleRutaStop> _stops = [];
  RoleWarehouse? _origin;
  Map<String, dynamic>? _plan; // recorrido calculado por calles (km y minutos por tramo)
  bool _open = false;
  final Set<int> _expanded = {}; // paradas con el detalle abierto (pedido)
  bool _loading = false;
  bool _busy = false;
  _StopSort _sortMode = _StopSort.predeterminado;

  /// Vista de _stops según el orden elegido. El orden real (el de la ruta) no cambia:
  /// solo se reacomoda cómo se ve. "Entregados" primero: los entregados del primero al
  /// último que se entregó; "Por entregar" primero: los que faltan, en el orden de la ruta.
  List<RoleRutaStop> _sortedStops() {
    if (_sortMode == _StopSort.predeterminado) return _stops;
    final indexed = _stops.indexed.toList();
    indexed.sort((a, b) {
      final (aIdx, aStop) = a;
      final (bIdx, bStop) = b;
      final aDone = aStop.isDelivered, bDone = bStop.isDelivered;
      if (aDone != bDone) {
        final doneFirst = _sortMode == _StopSort.entregados;
        if (aDone) return doneFirst ? -1 : 1;
        return doneFirst ? 1 : -1;
      }
      if (aDone && bDone) {
        final at = (aStop.deliveredAt ?? DateTime(0)).compareTo(bStop.deliveredAt ?? DateTime(0));
        if (at != 0) return at;
      }
      return aIdx.compareTo(bIdx);
    });
    return indexed.map((e) => e.$2).toList();
  }

  @override
  void initState() {
    super.initState();
    if (widget.initiallyOpen) {
      _open = true;
      _loadStops();
    }
  }

  @override
  void didUpdateWidget(covariant _RutaCard old) {
    super.didUpdateWidget(old);
    if (old.refreshToken != widget.refreshToken && _open) _loadStops(silent: true);
  }

  Future<void> _loadStops({bool silent = false}) async {
    if (!silent) setState(() => _loading = true);
    final (data, origin, plan) = await (
      SupabaseService.getRoleRutaStopsOficina(widget.ruta.id),
      SupabaseService.getRoleRutaWarehouse(widget.ruta.id).catchError((_) => null),
      SupabaseService.getRoleRutaPlan(widget.ruta.id).catchError((_) => null),
    ).wait;
    if (!mounted) return;
    setState(() {
      _stops = data;
      _origin = origin;
      _plan = plan;
      _loading = false;
    });
  }

  /// Km y minutos del tramo hacia la parada [i] (desde el almacén o la parada anterior).
  /// Por calles si la ruta fue calculada; si no, en línea recta (marcado con `road: false`).
  ({String text, bool road})? _leg(int i) {
    final leg = (_plan?['legs'] as Map?)?['${_stops[i].pedidoId}'];
    if (leg is Map && _plan?['method'] == 'calles') {
      return (text: '${(leg['km'] as num).toStringAsFixed(1).replaceAll('.', ',')} km · ${leg['min']} min por calles', road: true);
    }
    final km = _km(i);
    return km == null ? null : (text: '${km.toStringAsFixed(1).replaceAll('.', ',')} km en línea recta', road: false);
  }

  /// Distancia en línea recta (km) desde el punto anterior de la ruta (el almacén para la 1ª parada,
  /// la parada previa para las demás) hasta la parada [i]; null si falta algún dato.
  double? _km(int i) {
    final s = _stops[i];
    double? fromLat, fromLng;
    if (i == 0) {
      fromLat = _origin?.lat;
      fromLng = _origin?.lng;
    } else {
      fromLat = _stops[i - 1].clientLat;
      fromLng = _stops[i - 1].clientLng;
    }
    if (fromLat == null || fromLng == null || s.clientLat == null || s.clientLng == null) return null;
    const r = 6371.0;
    double rad(double d) => d * math.pi / 180;
    final dLat = rad(s.clientLat! - fromLat), dLng = rad(s.clientLng! - fromLng);
    final a = math.pow(math.sin(dLat / 2), 2) + math.cos(rad(fromLat)) * math.cos(rad(s.clientLat!)) * math.pow(math.sin(dLng / 2), 2);
    return 2 * r * math.asin(math.sqrt(a.toDouble()));
  }

  /// Reordena las paradas de la más cercana a la más lejana de un almacén.
  Future<void> _reorder() async {
    List<RoleWarehouse> ws;
    try {
      ws = await SupabaseService.getRoleWarehouses();
    } catch (e) {
      _err(e);
      return;
    }
    if (!mounted) return;
    if (ws.isEmpty) {
      await showWarehousesSheet(context);
      return;
    }
    var chosen = ws.where((w) => w.id == _origin?.id).firstOrNull ?? ws.where((w) => w.isDefault).firstOrNull ?? ws.first;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: const Text('Optimizar ruta', textAlign: TextAlign.center),
          icon: Icon(Icons.route_rounded, size: 40, color: Theme.of(ctx).colorScheme.primary),
          content: SizedBox(
            width: 400,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text(
                'Calcula por calles el orden que recorre lo menos posible. La primera parada es la más cercana al almacén y las demás se acomodan para evitar vueltas.',
                style: TextStyle(fontSize: 13, color: Theme.of(ctx).colorScheme.onSurfaceVariant),
              ),
              const SizedBox(height: 16),
              DropdownButtonFormField<int>(
                initialValue: chosen.id,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Almacén de salida', border: OutlineInputBorder()),
                items: [for (final w in ws) DropdownMenuItem(value: w.id, child: Text(w.name))],
                onChanged: (v) => setD(() => chosen = ws.firstWhere((w) => w.id == v)),
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Optimizar')),
          ],
        ),
      ),
    );
    if (ok != true) return;
    setState(() => _busy = true);
    try {
      // 1) cálculo por calles  2) se guarda el orden y el recorrido en la ruta
      final plan = await SupabaseService.optimizeRoute(warehouseId: chosen.id, pedidoIds: [for (final s in _stops) s.pedidoId]);
      await SupabaseService.setRoleRutaOrder(rutaId: widget.ruta.id, ids: plan.order, warehouseId: chosen.id, routeInfo: plan.routeInfo);
      await _loadStops();
      widget.onChanged();
      if (mounted) await showRoutePlanDialog(context, plan);
    } catch (e) {
      _err(e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Cambia el camión y/o el despachador de la ruta (solo si todavía no salió).
  Future<void> _changeAssignment() async {
    final r = widget.ruta;
    List<RoleTruck> trucks;
    List<RoleDriver> drivers;
    try {
      (trucks, drivers) = await (SupabaseService.getRoleTrucks(), SupabaseService.getRoleDrivers()).wait;
    } catch (e) {
      _err(e);
      return;
    }
    if (!mounted) return;
    int? truckId = trucks.any((t) => t.id == r.truckId) ? r.truckId : null;
    String? driverId = drivers.any((d) => d.accountId == r.driverId) ? r.driverId : null;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setD) {
        final t = trucks.where((x) => x.id == truckId).firstOrNull;
        final over = t != null && r.weightKg > t.capacityKg;
        return AlertDialog(
          icon: Icon(Icons.local_shipping_rounded, size: 36, color: Theme.of(ctx).colorScheme.primary),
          title: Text('Ruta #${r.id}: camión y despachador', textAlign: TextAlign.center),
          content: SizedBox(
            width: 400,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              DropdownButtonFormField<int?>(
                value: truckId,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Camión', border: OutlineInputBorder()),
                items: [
                  const DropdownMenuItem<int?>(value: null, child: Text('Sin camión')),
                  for (final x in trucks)
                    DropdownMenuItem<int?>(value: x.id, child: Text('${x.label} · ${fmtKg(x.capacityKg)}', overflow: TextOverflow.ellipsis)),
                ],
                onChanged: (v) => setD(() {
                  truckId = v;
                  // al elegir camión se propone su despachador
                  final d = trucks.where((x) => x.id == v).firstOrNull?.driverAccountId;
                  if (d != null && drivers.any((x) => x.accountId == d)) driverId = d;
                }),
              ),
              const SizedBox(height: 6),
              Text(
                over
                    ? 'La ruta pesa ${fmtKg(r.weightKg)} y este camión carga ${fmtKg(t.capacityKg)}: no cabe.'
                    : 'Carga actual de la ruta: ${fmtKg(r.weightKg)}',
                style: TextStyle(fontSize: 12, fontWeight: over ? FontWeight.w700 : FontWeight.w400, color: over ? Theme.of(ctx).colorScheme.error : Theme.of(ctx).colorScheme.onSurfaceVariant),
              ),
              const SizedBox(height: 14),
              DropdownButtonFormField<String?>(
                value: driverId,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Despachador', border: OutlineInputBorder()),
                items: [for (final d in drivers) DropdownMenuItem<String?>(value: d.accountId, child: Text(d.displayName, overflow: TextOverflow.ellipsis))],
                onChanged: (v) => setD(() => driverId = v),
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
            FilledButton(onPressed: over || driverId == null ? null : () => Navigator.pop(ctx, true), child: const Text('Guardar')),
          ],
        );
      }),
    );
    if (ok != true) return;
    setState(() => _busy = true);
    try {
      await SupabaseService.setRoleRutaAssignment(rutaId: r.id, truckId: truckId, driverId: driverId);
      widget.onChanged();
    } catch (e) {
      _err(e is PostgrestException ? e.message : e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _toggle() {
    setState(() => _open = !_open);
    if (_open && _stops.isEmpty) _loadStops();
  }

  void _err(Object e) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error: $e')));
  }

  Future<void> _removeStop(RoleRutaStop s) async {
    final reasonCtrl = TextEditingController();
    final alreadyOut = s.status != 'listo_despacho';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Retirar parada'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('${s.clientName ?? 'Cliente'} · Pedido #${s.pedidoId}'),
          if (alreadyOut) ...[
            const SizedBox(height: 10),
            const Text('Esta parada ya salió a reparto. Se le va a avisar al despachador.', style: TextStyle(fontSize: 12.5)),
          ],
          const SizedBox(height: 14),
          TextField(controller: reasonCtrl, maxLines: 2, decoration: const InputDecoration(labelText: 'Motivo', hintText: 'Ej.: cliente pidió reprogramar', border: OutlineInputBorder())),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Retirar')),
        ],
      ),
    );
    if (ok != true) return;
    setState(() => _busy = true);
    try {
      await SupabaseService.removeRoleRutaStop(rutaId: widget.ruta.id, pedidoId: s.pedidoId, reason: reasonCtrl.text.trim().isEmpty ? null : reasonCtrl.text.trim());
      await _loadStops();
      widget.onChanged();
    } catch (e) {
      _err(e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Elimina esta ruta si no tiene ningún pedido (el servidor lo vuelve a comprobar y rechaza si sí tiene).
  Future<void> _deleteRuta() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('¿Eliminar esta ruta?'),
        content: Text('Ruta #${widget.ruta.id}, que no tiene pedidos. Esto no se puede deshacer.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Eliminar')),
        ],
      ),
    );
    if (ok != true) return;
    setState(() => _busy = true);
    try {
      await SupabaseService.deleteRoleRuta(widget.ruta.id);
      widget.onChanged();
    } catch (e) {
      _err(e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Añade a esta ruta un pedido que todavía no está en ninguna (listo para despacho).
  Future<void> _addStop() async {
    List<RolePedido> pedidos;
    try {
      pedidos = await SupabaseService.getRolePedidosListosParaRuta();
    } catch (e) {
      _err(e);
      return;
    }
    if (!mounted) return;
    final alreadyOut = _stops.isNotEmpty && !_stops.every((x) => x.status == 'listo_despacho');
    final searchCtrl = TextEditingController();
    final noteCtrl = TextEditingController(text: alreadyOut ? 'Pedido agregado luego de salir: pasar a retirarlo.' : '');
    RolePedido? chosen;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setD) {
        final q = searchCtrl.text.trim().toLowerCase();
        final list = q.isEmpty ? pedidos : pedidos.where((p) => (p.clientName ?? '').toLowerCase().contains(q) || '${p.id}'.contains(q)).toList();
        return AlertDialog(
          title: Text('Añadir pedido a la ruta #${widget.ruta.id}'),
          content: SizedBox(
            width: 420,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              TextField(
                controller: searchCtrl,
                decoration: const InputDecoration(labelText: 'Buscar pedido por cliente o número', prefixIcon: Icon(Icons.search_rounded), border: OutlineInputBorder()),
                onChanged: (_) => setD(() {}),
              ),
              const SizedBox(height: 10),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 260),
                child: list.isEmpty
                    ? const Padding(padding: EdgeInsets.all(16), child: Text('No hay pedidos listos para despacho que coincidan.'))
                    : ListView(shrinkWrap: true, children: [
                        for (final p in list)
                          RadioListTile<int>(
                            value: p.id,
                            groupValue: chosen?.id,
                            dense: true,
                            title: Text(p.clientName ?? 'Cliente', style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
                            subtitle: Text('Pedido #${p.id} · \$${p.total.toStringAsFixed(2)}', style: const TextStyle(fontSize: 12)),
                            onChanged: (_) => setD(() => chosen = p),
                          ),
                      ]),
              ),
              if (alreadyOut) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(color: Theme.of(ctx).colorScheme.tertiaryContainer.withAlpha(90), borderRadius: BorderRadius.circular(8)),
                  child: const Row(children: [
                    Icon(Icons.info_outline_rounded, size: 18),
                    SizedBox(width: 8),
                    Expanded(child: Text('Esta ruta ya salió a reparto. Se le va a avisar al despachador con una nota.', style: TextStyle(fontSize: 12.5))),
                  ]),
                ),
                const SizedBox(height: 10),
                TextField(controller: noteCtrl, maxLines: 2, decoration: const InputDecoration(labelText: 'Nota para el despachador', border: OutlineInputBorder())),
              ],
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
            FilledButton(onPressed: chosen == null ? null : () => Navigator.pop(ctx, true), child: const Text('Añadir a la ruta')),
          ],
        );
      }),
    );
    if (ok != true || chosen == null) return;
    setState(() => _busy = true);
    try {
      await SupabaseService.addRoleRutaStop(pedidoId: chosen!.id, rutaId: widget.ruta.id, note: noteCtrl.text.trim().isEmpty ? null : noteCtrl.text.trim());
      await _loadStops();
      widget.onChanged();
    } catch (e) {
      _err(e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Fila de una parada: se puede soltar otro cliente encima (queda antes de ella) y, si todavía
  /// no salió a ruta, se arrastra desde el asa de la derecha hacia esta u otra ruta.
  Widget _stopTile(BuildContext context, int i, RoleRutaStop s) {
    final cs = Theme.of(context).colorScheme;
    final isOpen = _expanded.contains(s.pedidoId);
    final drag = _StopDrag(pedidoId: s.pedidoId, fromRutaId: widget.ruta.id, fromIndex: i, name: s.clientName ?? 'Cliente');
    final done = s.isDelivered;
    final removed = s.isRemoved;
    final onWay = s.status == 'en_ruta';
    final accent = removed ? cs.onSurfaceVariant : (done ? const Color(0xFF10B981) : (onWay ? const Color(0xFFF59E0B) : const Color(0xFF0EA5E9)));
    // más corto que antes ("Pendiente de salir"): en la tarjeta de una sola línea no dejaba espacio para el nombre del cliente.
    final statusLabel = removed ? 'Retirado' : (done ? 'Entregado' : (onWay ? 'En camino' : 'Pendiente'));
    // mismo cliente con mas de un pedido en esta ruta: si uno se entrega y el otro se pasa por alto,
    // no se nota porque son dos tarjetas iguales. Se avisa en las dos para que no vuelva a pasar.
    final siblings = removed
        ? const <RoleRutaStop>[]
        : _stops.where((o) => !o.isRemoved && o.pedidoId != s.pedidoId && (o.clientName ?? '').trim().toLowerCase() == (s.clientName ?? '').trim().toLowerCase() && (s.clientName ?? '').trim().isNotEmpty).toList();
    String two(int n) => n.toString().padLeft(2, '0');
    String when(DateTime d) {
      final h = d.hour % 12 == 0 ? 12 : d.hour % 12;
      return '${d.day}/${d.month}/${d.year} ${h}:${two(d.minute)} ${d.hour >= 12 ? 'p. m.' : 'a. m.'}';
    }

    Widget meta(IconData icon, String text) => Padding(
          padding: const EdgeInsets.only(top: 3),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(icon, size: 13, color: cs.onSurfaceVariant),
            const SizedBox(width: 5),
            Expanded(child: Text(text, style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant))),
          ]),
        );
    // misma idea que la de "siblings": si el cliente tiene varios pedidos en la ruta, se ve cual es
    // este dentro del grupo (1/2, 2/2...) para que se note que faltan los demas.
    final statusChip = Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(color: accent.withAlpha(30), borderRadius: BorderRadius.circular(10)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(removed ? Icons.block_rounded : (done ? Icons.check_circle_rounded : (onWay ? Icons.local_shipping_rounded : Icons.schedule_rounded)), size: 12, color: accent),
        const SizedBox(width: 4),
        Text(statusLabel, style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: accent)),
      ]),
    );
    final siblingGroup = siblings.isEmpty ? const <RoleRutaStop>[] : ([s, ...siblings]..sort((a, b) => (a.stopNumber ?? 0).compareTo(b.stopNumber ?? 0)));
    final siblingIndex = siblingGroup.isEmpty ? null : siblingGroup.indexOf(s) + 1;
    final siblingChip = siblingIndex == null
        ? null
        : Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
            decoration: BoxDecoration(color: const Color(0xFFFDE2E1), borderRadius: BorderRadius.circular(8)),
            child: Text('$siblingIndex/${siblingGroup.length}', style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w800, color: Color(0xFFC62828))),
          );
    // Fila 1 del cuerpo expandido: teléfono y fecha/entregador en una sola línea (antes cada uno en la suya).
    final whenText = done && s.deliveredAt != null ? 'Entregado el ${when(s.deliveredAt!)}${(s.driverName ?? '').isEmpty ? '' : ' · por ${s.driverName}'}' : (!done && _leg(i) != null ? '${_leg(i)!.text} ${i == 0 ? 'desde el almacén' : 'desde la parada anterior'}' : null);
    final hasPhone = (s.clientPhone ?? '').isNotEmpty;
    final actionButtons = !done || ((s.deliveryPhotoUrl ?? '').isEmpty && (s.deliverySignatureUrl ?? '').isEmpty)
        ? null
        : Wrap(spacing: 6, runSpacing: 4, children: [
            if ((s.deliveryPhotoUrl ?? '').isNotEmpty)
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact, padding: const EdgeInsets.symmetric(horizontal: 8)),
                onPressed: () => _showImage(s, s.deliveryPhotoUrl!, 'Foto de la entrega'),
                icon: const Icon(Icons.photo_camera_outlined, size: 15),
                label: const Text('Foto', style: TextStyle(fontSize: 11.5)),
              ),
            if ((s.deliverySignatureUrl ?? '').isNotEmpty)
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact, padding: const EdgeInsets.symmetric(horizontal: 8)),
                onPressed: () => _showImage(s, s.deliverySignatureUrl!, 'Firma del cliente', white: true),
                icon: const Icon(Icons.draw_outlined, size: 15),
                label: const Text('Firma', style: TextStyle(fontSize: 11.5)),
              ),
          ]);
    final tile = Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(12, 9, 6, 9),
      decoration: BoxDecoration(
        color: removed ? cs.surfaceContainerHighest.withAlpha(120) : (done ? const Color(0xFFF0FAF5) : cs.surface),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: done || onWay ? accent.withAlpha(160) : cs.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Cabecera en una sola fila: nombre + # de pedido a la izquierda, estado + monto + flecha a la
          // derecha (como eje visual para sumar montos de un vistazo hacia abajo).
          InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () => setState(() => isOpen ? _expanded.remove(s.pedidoId) : _expanded.add(s.pedidoId)),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                CircleAvatar(
                  radius: 13,
                  backgroundColor: accent,
                  foregroundColor: Colors.white,
                  child: Text('${s.stopNumber ?? i + 1}', style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800)),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text.rich(
                    TextSpan(children: [
                      TextSpan(
                        text: s.clientName ?? 'Cliente',
                        style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13, decoration: removed ? TextDecoration.lineThrough : null, color: removed ? cs.onSurfaceVariant : null),
                      ),
                      TextSpan(text: ' · #${s.pedidoId}', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 11.5, color: cs.onSurfaceVariant)),
                    ]),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 8),
                statusChip,
                const SizedBox(width: 8),
                Text('\$${s.total.toStringAsFixed(2)}', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: cs.onSurfaceVariant)),
                const SizedBox(width: 4),
                Icon(isOpen ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: 20, color: cs.onSurfaceVariant),
              ],
            ),
          ),
          // Indicador de mismo cliente (si lo hay) + acciones, compacto y sin alarmar si ya se entregó.
          if (siblingChip != null || (!removed && !done) || (s.status == 'listo_despacho' && !removed)) ...[
            const SizedBox(height: 3),
            Row(
              children: [
                const SizedBox(width: 36),
                if (siblingChip != null) ...[
                  const Icon(Icons.warning_amber_rounded, size: 15, color: Color(0xFFC62828)),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      '$siblingIndex/${siblingGroup.length} · Mismo cliente que ${siblings.map((sib) => '#${sib.pedidoId}').join(', ')}',
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: Color(0xFFC62828)),
                    ),
                  ),
                ],
                const Spacer(),
                if (!removed && !done)
                  IconButton(
                    onPressed: _busy ? null : () => _removeStop(s),
                    icon: const Icon(Icons.delete_outline_rounded, size: 18),
                    tooltip: 'Quitar',
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                  ),
                if (s.status == 'listo_despacho' && !removed) _DragHandle(drag: drag),
              ],
            ),
          ],
          if (!removed && (s.addedNote ?? '').isNotEmpty) ...[
            const SizedBox(height: 4),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(color: cs.primary.withAlpha(30), borderRadius: BorderRadius.circular(10)),
              child: Text('Agregado: ${s.addedNote}', style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: cs.primary)),
            ),
          ],
          if (removed && (s.removedReason ?? '').isNotEmpty) meta(Icons.info_outline_rounded, 'Motivo: ${s.removedReason}'),
          if (isOpen) ...[
            const Padding(padding: EdgeInsets.symmetric(vertical: 6), child: Divider(height: 1)),
            // Fila 1: teléfono y fecha/entregador juntos en una sola línea.
            if (hasPhone || whenText != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 3),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  if (hasPhone) ...[
                    Icon(Icons.phone_outlined, size: 13, color: cs.onSurfaceVariant),
                    const SizedBox(width: 5),
                    Text(s.clientPhone!, style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
                  ],
                  if (hasPhone && whenText != null) Padding(padding: const EdgeInsets.symmetric(horizontal: 8), child: Text('•', style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant))),
                  if (whenText != null) ...[
                    Icon(done ? Icons.event_available_rounded : Icons.alt_route_rounded, size: 13, color: cs.onSurfaceVariant),
                    const SizedBox(width: 5),
                    Expanded(child: Text(whenText, style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant))),
                  ],
                ]),
              ),
            // Fila 2: dirección a la izquierda y, si hay foto/firma, los botones abajo a la derecha.
            if ((s.clientAddress ?? '').isNotEmpty || actionButtons != null)
              Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                if ((s.clientAddress ?? '').isNotEmpty)
                  Expanded(
                    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Icon(Icons.place_outlined, size: 13, color: cs.onSurfaceVariant),
                      const SizedBox(width: 5),
                      Expanded(child: Text(s.clientAddress!, style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant))),
                    ]),
                  ),
                if (actionButtons != null) ...[const SizedBox(width: 8), actionButtons],
              ]),
            if (done && (s.deliveryReceivedBy ?? '').isNotEmpty) meta(Icons.person_outline_rounded, 'Recibió: ${s.deliveryReceivedBy}'),
            if (done && (s.deliveryReference ?? '').isNotEmpty) meta(Icons.flag_outlined, 'Punto de referencia: ${s.deliveryReference}'),
            if (done && actionButtons == null) meta(Icons.no_photography_outlined, 'Entregado sin foto ni firma'),
          ],
        ],
      ),
    );
    return DragTarget<_StopDrag>(
      onWillAcceptWithDetails: (d) => d.data.pedidoId != s.pedidoId,
      onAcceptWithDetails: (d) =>
          widget.onMove(d.data, widget.ruta.id, (d.data.fromRutaId == widget.ruta.id && d.data.fromIndex < i) ? i - 1 : i),
      builder: (ctx, cand, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (cand.isNotEmpty)
            Container(height: 3, margin: const EdgeInsets.only(bottom: 5), decoration: BoxDecoration(color: cs.primary, borderRadius: BorderRadius.circular(2))),
          tile,
        ],
      ),
    );
  }

  /// Foto o firma de la entrega en un visor que se ajusta a la forma de la imagen.
  void _showImage(RoleRutaStop s, String url, String title, {bool white = false}) {
    String two(int n) => n.toString().padLeft(2, '0');
    final when = s.deliveredAt == null ? '' : ' · ${two(s.deliveredAt!.day)}/${two(s.deliveredAt!.month)}/${s.deliveredAt!.year} ${two(s.deliveredAt!.hour)}:${two(s.deliveredAt!.minute)}';
    showImageViewer(context, url, '$title · ${s.clientName ?? 'Cliente'} · parada ${s.stopNumber ?? ''}$when', white: white);
  }

  /// Zona al final de la lista: soltar aquí agrega el cliente como última parada (sirve también para rutas vacías).
  Widget _endDropZone(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return DragTarget<_StopDrag>(
      onWillAcceptWithDetails: (_) => true,
      onAcceptWithDetails: (d) => widget.onMove(d.data, widget.ruta.id, _stops.length),
      builder: (ctx, cand, _) {
        final hot = cand.isNotEmpty;
        return Container(
          margin: const EdgeInsets.only(bottom: 4),
          padding: const EdgeInsets.symmetric(vertical: 10),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: hot ? cs.primaryContainer : null,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: hot ? cs.primary : cs.outlineVariant.withAlpha(130), width: hot ? 2 : 1),
          ),
          child: Text(
            hot ? 'Suelta para agregarlo al final de esta ruta' : 'Arrastra aquí un cliente para agregarlo a esta ruta',
            style: TextStyle(fontSize: 11.5, color: hot ? cs.primary : cs.onSurfaceVariant, fontWeight: hot ? FontWeight.w700 : FontWeight.w400),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final r = widget.ruta;
    final allDone = r.totalParadas > 0 && r.paradasEntregadas == r.totalParadas;
    final color = allDone ? const Color(0xFF10B981) : cs.primary;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border(left: BorderSide(color: color, width: 4)),
        boxShadow: const [BoxShadow(color: Color(0x0F000000), blurRadius: 4, offset: Offset(0, 1))],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: _toggle,
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.route_outlined, color: color),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text('Ruta #${r.id} · ${r.driverName ?? '—'}',
                            style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14), overflow: TextOverflow.ellipsis),
                      ),
                      Text('${r.fecha.day}/${r.fecha.month}/${r.fecha.year}', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                      if (r.totalParadas == 0)
                        IconButton(
                          tooltip: 'Eliminar ruta vacía',
                          icon: Icon(Icons.delete_outline_rounded, size: 20, color: cs.error),
                          onPressed: _busy ? null : _deleteRuta,
                        ),
                      Icon(_open ? Icons.expand_less_rounded : Icons.expand_more_rounded, color: cs.onSurfaceVariant),
                    ],
                  ),
                  if (r.totalParadas > 0) ...[
                    const SizedBox(height: 8),
                    Row(children: [
                      Expanded(
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(3),
                          child: LinearProgressIndicator(
                            value: r.paradasEntregadas / r.totalParadas,
                            minHeight: 5,
                            backgroundColor: cs.surfaceContainerHighest,
                            color: color,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text('${r.paradasEntregadas}/${r.totalParadas}', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                    ]),
                  ],
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 14,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Row(mainAxisSize: MainAxisSize.min, children: [
                        Icon(Icons.local_shipping_outlined, size: 14, color: (r.truckName ?? '').isEmpty ? cs.error : cs.onSurfaceVariant),
                        const SizedBox(width: 4),
                        Text(
                          (r.truckName ?? '').isEmpty
                              ? 'Sin camión asignado'
                              : '${r.truckName}${r.capacityKg == null ? '' : ' · ${fmtKg(r.weightKg)}/${fmtKg(r.capacityKg!)}'}',
                          style: TextStyle(fontSize: 12, color: (r.truckName ?? '').isEmpty ? cs.error : cs.onSurfaceVariant),
                        ),
                        if (!allDone)
                          InkWell(
                            borderRadius: BorderRadius.circular(6),
                            onTap: _busy ? null : _changeAssignment,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                              child: Text('Cambiar', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: cs.primary)),
                            ),
                          ),
                      ]),
                      if ((r.zones ?? '').isNotEmpty)
                        Row(mainAxisSize: MainAxisSize.min, children: [
                          Icon(Icons.place_outlined, size: 14, color: color),
                          const SizedBox(width: 3),
                          Text(r.zones!, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: color)),
                        ]),
                      if (widget.truck != null)
                        Row(mainAxisSize: MainAxisSize.min, children: [
                          Icon(widget.truck!.isLive ? Icons.sensors_rounded : Icons.sensors_off_rounded,
                              size: 14, color: widget.truck!.isLive ? const Color(0xFF10B981) : cs.onSurfaceVariant),
                          const SizedBox(width: 4),
                          Text(
                            widget.truck!.isLive ? 'En vivo' : 'Señal ${widget.truck!.ageLabel}',
                            style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: widget.truck!.isLive ? const Color(0xFF10B981) : cs.onSurfaceVariant),
                          ),
                        ]),
                    ],
                  ),
                ],
              ),
            ),
          ),
          if (_open)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
              child: _loading
                  ? const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()))
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        RouteStopsMap(stops: _stops.where((x) => !x.isRemoved).toList(), origin: _origin, truck: widget.truck),
                        const SizedBox(height: 8),
                        if (_plan != null && _plan!['total'] is Map)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 4),
                            child: Text(
                              'Recorrido ${_plan!['method'] == 'calles' ? 'por calles' : 'en línea recta (estimado)'}: '
                              '${((_plan!['total'] as Map)['km'] as num).toStringAsFixed(1).replaceAll('.', ',')} km · ${(_plan!['total'] as Map)['min']} min',
                              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13),
                            ),
                          ),
                        Row(children: [
                          Icon(Icons.warehouse_outlined, size: 16, color: cs.onSurfaceVariant),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              _origin == null ? 'Sin almacén de salida (orden manual)' : 'Sale de: ${_origin!.name}',
                              style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                            ),
                          ),
                          // solo mientras nadie haya salido: con paradas en camino o entregadas la ruta ya no se reordena
                          if (_stops.isNotEmpty && _stops.where((x) => !x.isRemoved).every((x) => x.status == 'listo_despacho'))
                            TextButton.icon(
                              onPressed: _busy ? null : _reorder,
                              icon: const Icon(Icons.sort_rounded, size: 18),
                              label: Text(_busy ? 'Calculando…' : 'Optimizar ruta'),
                            ),
                          if (!widget.ruta.allDone)
                            TextButton.icon(
                              onPressed: _busy ? null : _addStop,
                              icon: const Icon(Icons.add_rounded, size: 18),
                              label: const Text('Añadir pedido'),
                            ),
                          PopupMenuButton<_StopSort>(
                            tooltip: 'Ordenar paradas',
                            initialValue: _sortMode,
                            onSelected: (v) => setState(() => _sortMode = v),
                            itemBuilder: (_) => const [
                              PopupMenuItem(value: _StopSort.predeterminado, child: Text('Predeterminado')),
                              PopupMenuItem(value: _StopSort.entregados, child: Text('Entregados')),
                              PopupMenuItem(value: _StopSort.porEntregar, child: Text('Por entregar')),
                            ],
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
                              child: Row(mainAxisSize: MainAxisSize.min, children: [
                                const Icon(Icons.swap_vert_rounded, size: 18),
                                const SizedBox(width: 4),
                                Text(switch (_sortMode) {
                                  _StopSort.predeterminado => 'Predeterminado',
                                  _StopSort.entregados => 'Entregados',
                                  _StopSort.porEntregar => 'Por entregar',
                                }, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                              ]),
                            ),
                          ),
                        ]),
                        const SizedBox(height: 4),
                        // con muchas paradas la lista se desplaza dentro de la tarjeta (el mapa y el encabezado no se mueven)
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxHeight: 440),
                          child: SingleChildScrollView(
                            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                              for (final s in _sortedStops()) _stopTile(context, _stops.indexOf(s), s),
                              _endDropZone(context),
                            ]),
                          ),
                        ),
                      ],
                    ),
            ),
        ],
      ),
    );
  }
}

/// Cliente que se está arrastrando entre rutas.
class _StopDrag {
  final int pedidoId;
  final int fromRutaId;
  final int fromIndex;
  final String name;
  const _StopDrag({required this.pedidoId, required this.fromRutaId, required this.fromIndex, required this.name});
}

/// Etiqueta que acompaña al puntero mientras se arrastra un cliente.
class _DragChip extends StatelessWidget {
  final String label;
  const _DragChip({required this.label});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Material(
      elevation: 6,
      borderRadius: BorderRadius.circular(12),
      color: cs.primaryContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.open_with_rounded, size: 16, color: cs.primary),
          const SizedBox(width: 8),
          Text(label, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
        ]),
      ),
    );
  }
}

/// Asa para arrastrar un cliente. Con mouse se arrastra al instante; en pantalla táctil hay que
/// mantener presionado un instante y arrastrar (si no, el dedo solo desplaza la lista).
class _DragHandle extends StatefulWidget {
  final _StopDrag drag;
  const _DragHandle({required this.drag});

  @override
  State<_DragHandle> createState() => _DragHandleState();
}

class _DragHandleState extends State<_DragHandle> {
  bool _mouse = false; // se activa al pasar el mouse por encima (el táctil nunca dispara "hover")

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final drag = widget.drag;
    final feedback = Material(color: Colors.transparent, child: _DragChip(label: drag.name));
    final ghost = Padding(padding: const EdgeInsets.all(12), child: Icon(Icons.drag_handle_rounded, color: cs.outlineVariant));
    final handle = Tooltip(
      message: 'Arrastra (en pantalla táctil, mantén presionado) para moverlo a otra ruta o camión',
      child: Padding(padding: const EdgeInsets.all(12), child: Icon(Icons.drag_handle_rounded, color: cs.onSurfaceVariant)),
    );
    return Listener(
      onPointerDown: (e) {
        if (e.kind == PointerDeviceKind.touch && _mouse) setState(() => _mouse = false);
      },
      child: MouseRegion(
        cursor: SystemMouseCursors.grab,
        onEnter: (_) {
          if (!_mouse) setState(() => _mouse = true);
        },
        child: _mouse
            ? Draggable<_StopDrag>(
                data: drag,
                dragAnchorStrategy: pointerDragAnchorStrategy,
                feedback: feedback,
                childWhenDragging: ghost,
                child: handle,
              )
            : LongPressDraggable<_StopDrag>(
                data: drag,
                delay: const Duration(milliseconds: 200),
                hapticFeedbackOnStart: true,
                dragAnchorStrategy: pointerDragAnchorStrategy,
                feedback: feedback,
                childWhenDragging: ghost,
                child: handle,
              ),
      ),
    );
  }
}
