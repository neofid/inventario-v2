import 'dart:async';
import 'package:flutter/material.dart';
import '../models/role_pedido.dart';
import '../utils/rif_search.dart' show textMatches;
import '../models/role_ruta.dart';
import '../services/supabase_service.dart';
import '../widgets/route_plan_dialog.dart';
import 'oficina_simular_carga_screen.dart';
import '../widgets/warehouses_manager.dart';

/// Oficina arma la ruta del día: elige un camión (con su despachador), una fecha, y los
/// pedidos "Facturado" que van en esa ruta (en el orden en
/// que se van a visitar).
class OficinaPlanRutaScreen extends StatefulWidget {
  /// Incrustada en otra pantalla (Rutas): sin barra propia; al crear la ruta avisa con [onDone] en vez de cerrar la pantalla.
  final bool embedded;
  final ValueChanged<int>? onDone;
  const OficinaPlanRutaScreen({super.key, this.embedded = false, this.onDone});

  @override
  State<OficinaPlanRutaScreen> createState() => _OficinaPlanRutaScreenState();
}

class _OficinaPlanRutaScreenState extends State<OficinaPlanRutaScreen> {
  List<RolePedido> _pedidos = [];
  List<RoleTruck> _trucks = [];
  bool _loading = true;
  bool _saving = false;
  RoleTruck? _truck; // la ruta va anclada a un camión; el despachador es el del camión
  List<RoleWarehouse> _warehouses = [];
  RoleWarehouse? _warehouse; // null = sin orden automático (queda el orden en que se eligieron)
  DateTime _fecha = DateTime.now();
  /// Zonas que se están planificando (un despachador puede cubrir varias): vacío = todas. -1 = clientes sin zona.
  /// No es una restricción: los pedidos de otras zonas se pueden elegir igual (solo se avisa).
  final Set<int> _zoneIds = {};

  /// Vendedores elegidos para armar la ruta: vacío = todos. -1 = pedidos sin vendedor.
  /// Filtra la lista (lo ya elegido se queda visible) y permite agregar todos sus pedidos de una vez.
  final Set<int> _sellerIds = {};
  final _searchCtrl = TextEditingController();
  String _search = ''; // buscador de clientes de la lista de pedidos
  final List<int> _all = []; // TODOS los pedidos listos, en el orden de la lista (se arrastran todos)
  final Set<int> _sel = {}; // los elegidos para la ruta
  List<int> _initialOrder = []; // orden con el que llegó la lista (para restablecer)
  /// Paradas de la ruta: los elegidos, en el orden en que aparecen en la lista.
  List<int> get _selectedOrder => [for (final id in _all) if (_sel.contains(id)) id];
  bool _dirty = false; // el usuario movió paradas a mano: no se vuelve a sugerir solo hasta que pulse "Sugerir orden"
  bool _suggesting = false;
  RoutePlan? _lastPlan; // último orden sugerido por calles (si no se tocó, se guarda con su resumen)
  Timer? _suggestTimer;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final (pedidos, trucks, warehouses) = await (
      SupabaseService.getRolePedidosListosParaRuta(),
      SupabaseService.getRoleTrucks(),
      SupabaseService.getRoleWarehouses().catchError((_) => <RoleWarehouse>[]),
    ).wait;
    if (!mounted) return;
    setState(() {
      _pedidos = pedidos;
      _all
        ..clear()
        ..addAll(pedidos.where((e) => e.invoiced).map((e) => e.id)); // solo los facturados pueden ir en la ruta
      _initialOrder = pedidos.where((e) => e.invoiced).map((e) => e.id).toList();
      _trucks = trucks;
      _warehouses = warehouses;
      // conserva el elegido si sigue existiendo; si no, propone el predeterminado
      _warehouse = warehouses.where((w) => w.id == _warehouse?.id).firstOrNull ??
          (_warehouse == null && _warehouses.isNotEmpty && warehouses.isNotEmpty ? warehouses.where((w) => w.isDefault).firstOrNull ?? warehouses.first : null);
      _truck = trucks.where((t) => t.id == _truck?.id).firstOrNull ?? trucks.where((t) => t.driverAccountId != null).firstOrNull ?? trucks.firstOrNull;
      _loading = false;
    });
  }

  @override
  void dispose() {
    _suggestTimer?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  bool _inZone(RolePedido p) => _zoneIds.isEmpty || _zoneIds.contains(p.zoneId ?? -1);
  bool _sellerOk(RolePedido p) => _sellerIds.isEmpty || _sellerIds.contains(p.sellerId ?? -1);

  /// Vendedores con pedidos listos (nombre y cantidad), para el filtro de vendedores.
  List<({int id, String name, int count})> get _sellerOptions {
    final m = <int, ({String name, int count})>{};
    for (final p in _pedidos.where((p) => p.invoiced)) {
      final id = p.sellerId ?? -1;
      final cur = m[id];
      m[id] = (name: p.sellerName ?? 'Sin vendedor', count: (cur?.count ?? 0) + 1);
    }
    final l = [for (final e in m.entries) (id: e.key, name: e.value.name, count: e.value.count)];
    l.sort((a, b) => a.id == -1 ? 1 : (b.id == -1 ? -1 : a.name.compareTo(b.name)));
    return l;
  }

  /// Pedidos que se ven: los del vendedor elegido (y los ya elegidos para la ruta, para no perderlos de vista).
  List<int> get _shownIds => [
        for (final id in _all)
          if (_pedById[id] != null && _searchOk(_pedById[id]!) && (_sel.contains(id) || _sellerOk(_pedById[id]!))) id
      ];

  /// Buscador: el nombre del cliente (palabras en cualquier orden, sin importar acentos), el número de pedido o la zona.
  bool _searchOk(RolePedido p) {
    final q = _search.trim();
    if (q.isEmpty) return true;
    return textMatches(p.clientName, q) || '${p.id}'.contains(q.replaceAll('#', '')) || textMatches(p.zoneName, q);
  }

  /// Pedidos de los vendedores y zonas elegidos que todavía no están en la ruta.
  List<int> get _matchingNotSelected => [for (final id in _shownIds) if (!_sel.contains(id) && _inZone(_pedById[id]!)) id];

  void _toggleSeller(int id) {
    setState(() => _sellerIds.contains(id) ? _sellerIds.remove(id) : _sellerIds.add(id));
  }

  /// Agrega a la ruta todos los pedidos que se ven (vendedores y zonas elegidos), hasta donde llegue la capacidad del camión.
  void _addMatching() {
    final ids = _matchingNotSelected;
    var skipped = 0;
    setState(() {
      for (final id in ids) {
        final w = _pedById[id]?.weightKg ?? 0;
        if (_truck != null && _selWeight + w > _truck!.capacityKg + 0.0001) {
          skipped++;
          continue;
        }
        _sel.add(id);
        if (!_dirty) {
          _all.remove(id);
          final last = _all.lastIndexWhere((x) => _sel.contains(x));
          _all.insert(last + 1, id);
        }
      }
      _lastPlan = null;
    });
    if (skipped > 0) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$skipped pedido${skipped == 1 ? '' : 's'} no cupo${skipped == 1 ? '' : 'n'}: se superaría la capacidad de ${_truck!.name}.')));
    }
    if (!_dirty) _scheduleSuggest();
  }

  /// Zonas con pedidos listos (nombre y cantidad), para el selector de zona.
  List<({int id, String name, int count})> get _zoneOptions {
    final m = <int, ({String name, int count})>{};
    for (final p in _pedidos.where((p) => p.invoiced)) {
      final id = p.zoneId ?? -1;
      final cur = m[id];
      m[id] = (name: p.zoneName ?? 'Sin zona', count: (cur?.count ?? 0) + 1);
    }
    final l = [for (final e in m.entries) (id: e.key, name: e.value.name, count: e.value.count)];
    l.sort((a, b) => a.id == -1 ? 1 : (b.id == -1 ? -1 : a.name.compareTo(b.name)));
    return l;
  }

  /// Pedidos elegidos que no son de la zona elegida (aviso, no bloqueo).
  List<RolePedido> get _outsideSelected => _zoneIds.isEmpty ? const [] : [for (final id in _sel) if (_pedById[id] != null && !_inZone(_pedById[id]!)) _pedById[id]!];

  /// Al elegir la zona, sus pedidos suben al principio de la lista (el resto sigue disponible debajo).
  void _setZone(int? z) {
    setState(() {
      if (z == null) {
        _zoneIds.clear();
      } else if (!_zoneIds.remove(z)) {
        _zoneIds.add(z);
      }
      if (!_dirty) {
        final inZ = _all.where((id) => _pedById[id] != null && _inZone(_pedById[id]!)).toList();
        final out = _all.where((id) => !inZ.contains(id)).toList();
        _all
          ..clear()
          ..addAll(inZ)
          ..addAll(out);
      }
    });
  }

  Map<int, RolePedido> get _pedById => {for (final p in _pedidos) p.id: p};

  /// Peso de las paradas elegidas.
  double get _selWeight => _sel.fold<double>(0, (s, id) => s + (_pedById[id]?.weightKg ?? 0));
  bool get _over => _truck != null && _selWeight > _truck!.capacityKg + 0.0001;

  void _toggle(int pedidoId) {
    // no se permite pasar la capacidad del camión
    if (!_sel.contains(pedidoId) && _truck != null) {
      final w = _pedById[pedidoId]?.weightKg ?? 0;
      if (_selWeight + w > _truck!.capacityKg + 0.0001) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Se superó la capacidad del camión: con este pedido serían ${fmtKg(_selWeight + w)} y ${_truck!.name} carga máximo ${fmtKg(_truck!.capacityKg)}.'),
        ));
        return;
      }
    }
    var added = false;
    setState(() {
      if (_sel.contains(pedidoId)) {
        _sel.remove(pedidoId);
        _lastPlan = null;
      } else {
        _sel.add(pedidoId);
        added = true;
        if (!_dirty) {
          // sin orden propio: la parada nueva queda a continuación de las ya elegidas
          _all.remove(pedidoId);
          final last = _all.lastIndexWhere((x) => _sel.contains(x));
          _all.insert(last + 1, pedidoId);
        }
      }
    });
    // la ruta sugerida se muestra siempre: al agregar una parada se recalcula (salvo que ya se haya movido a mano)
    if (added && !_dirty) _scheduleSuggest();
  }

  /// Restablece el orden: con almacén y 2+ paradas elegidas, al sugerido por calles; si no, al orden original de la lista.
  Future<void> _resetOrder() async {
    if (_warehouse != null && _sel.length > 1) {
      await _suggestOrder();
      return;
    }
    setState(() {
      final known = _initialOrder.where(_all.contains).toList();
      final extra = _all.where((x) => !known.contains(x)).toList();
      _all
        ..clear()
        ..addAll(known)
        ..addAll(extra);
      _dirty = false;
      _lastPlan = null;
    });
  }

  void _scheduleSuggest() {
    _suggestTimer?.cancel();
    _suggestTimer = Timer(const Duration(milliseconds: 500), () => _suggestOrder(silent: true));
  }

  /// Calcula el mejor orden por calles y lo deja como punto de partida (se puede ajustar arrastrando).
  Future<void> _suggestOrder({bool silent = false}) async {
    if (_warehouse == null || _selectedOrder.length < 2) return;
    setState(() => _suggesting = true);
    try {
      final plan = await SupabaseService.optimizeRoute(warehouseId: _warehouse!.id, pedidoIds: _selectedOrder);
      if (!mounted) return;
      setState(() {
        final rest = _all.where((x) => !plan.order.contains(x)).toList();
        _all
          ..clear()
          ..addAll(plan.order)
          ..addAll(rest);
        _lastPlan = plan;
        _dirty = false;
      });
    } catch (e) {
      if (!mounted) return;
      if (!silent) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No se pudo calcular el orden sugerido.')));
    } finally {
      if (mounted) setState(() => _suggesting = false);
    }
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _fecha,
      firstDate: DateTime.now().subtract(const Duration(days: 1)),
      lastDate: DateTime.now().add(const Duration(days: 60)),
    );
    if (picked != null) setState(() => _fecha = picked);
  }

  Future<void> _createRuta() async {
    if (_truck == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Elige un camión. Si no hay, créalo en Pedidos → Camiones.')));
      return;
    }
    if (_truck!.driverAccountId == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('${_truck!.name} no tiene despachador asignado. Asígnalo en Pedidos → Despachadores.')));
      return;
    }
    if (_over) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Se superó la capacidad del camión: ${fmtKg(_selWeight)} de ${fmtKg(_truck!.capacityKg)}. Quita pedidos o elige otro camión.')));
      return;
    }
    if (_selectedOrder.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Elige al menos una parada.')));
      return;
    }
    setState(() => _saving = true);
    try {
      int id;
      // si el orden sugerido no se tocó, se guarda con su resumen de kilómetros y minutos; si se movió a mano, se respeta tal cual
      final plan = (!_dirty && _lastPlan != null && _lastPlan!.order.length == _selectedOrder.length) ? _lastPlan : null;
      id = await SupabaseService.createRoleRuta(
        truckId: _truck!.id,
        fecha: _fecha,
        pedidoIds: _selectedOrder,
        warehouseId: _warehouse?.id,
        autoOrder: false,
        routeInfo: plan?.routeInfo,
      );
      if (!mounted) return;
      if (plan != null) await showRoutePlanDialog(context, plan, title: 'Ruta creada');
      if (!mounted) return;
      if (widget.embedded) {
        widget.onDone?.call(id);
      } else {
        Navigator.of(context).pop(id);
      }
    } catch (e) {
      if (!mounted) return;
      final msg = '$e'.replaceFirst(RegExp(r'^.*?message: '), '').replaceAll(RegExp(r', code:.*$'), '');
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg.contains('capacidad') ? msg : 'Error: $msg')));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// Medidor de capacidad: se llena al agregar pedidos y se vacía al quitarlos.
  Widget _capacityMeter(ColorScheme cs) {
    final t = _truck;
    if (t == null) return const SizedBox.shrink();
    final cap = t.capacityKg;
    final used = _selWeight;
    final pct = cap <= 0 ? 0.0 : used / cap;
    final color = pct > 1.0001 ? cs.error : (pct >= 0.85 ? Colors.orange.shade800 : const Color(0xFF16A34A));
    final missing = _sel.where((id) => (_pedById[id]?.missingWeight ?? 0) > 0).length;
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(Icons.scale_outlined, size: 16, color: color),
          const SizedBox(width: 6),
          Expanded(
            child: Text('Carga: ${fmtKg(used)} de ${fmtKg(cap)} (${(pct * 100).clamp(0, 999).toStringAsFixed(0)}%)',
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13, color: color)),
          ),
          Text('Libre: ${fmtKg((cap - used).clamp(0, double.infinity))}', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
        ]),
        const SizedBox(height: 5),
        ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: LinearProgressIndicator(value: pct.clamp(0.0, 1.0), minHeight: 10, color: color, backgroundColor: color.withAlpha(35)),
        ),
        if (pct > 1.0001)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text('Superó la capacidad del camión: quita pedidos o elige otro camión.', style: TextStyle(fontSize: 12, color: cs.error, fontWeight: FontWeight.w700)),
          ),
        if (missing > 0)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text('$missing pedido${missing == 1 ? '' : 's'} con productos sin peso registrado: ese peso no cuenta en el medidor (se carga en Inventario).',
                style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
          ),
      ]),
    );
  }

  Widget _tile(RolePedido p, ColorScheme cs, {Widget? handle}) {
    final order = _selectedOrder.indexOf(p.id);
    final selected = order != -1;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: selected ? cs.primaryContainer.withAlpha(80) : cs.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: selected ? (_inZone(p) ? cs.primary : const Color(0xFFD97706)) : cs.outlineVariant),
      ),
      child: ListTile(
        onTap: () => _toggle(p.id),
        leading: CircleAvatar(
          backgroundColor: selected ? cs.primary : cs.surfaceContainerHighest,
          foregroundColor: selected ? Colors.white : cs.onSurfaceVariant,
          child: FittedBox(fit: BoxFit.scaleDown, child: Padding(padding: const EdgeInsets.symmetric(horizontal: 2), child: Text(selected ? '${order + 1}' : '#${p.id}', maxLines: 1, style: const TextStyle(fontSize: 12)))),
        ),
        title: Text(p.clientName ?? 'Sin cliente'),
        subtitle: Text('${p.zoneName ?? 'Sin zona'} · ${p.itemCount} artículos · \$${p.total.toStringAsFixed(2)} · ${p.weightKg > 0 ? fmtKg(p.weightKg) : 'sin peso'}',
            style: _inZone(p) ? null : const TextStyle(color: Color(0xFFB45309))),
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(selected ? Icons.check_circle_rounded : Icons.radio_button_unchecked, color: selected ? cs.primary : cs.outlineVariant),
          if (handle != null) handle,
        ]),
      ),
    );
  }

  /// Lista única de pedidos listos: todos se arrastran con ≡ (elegidos o no); el orden de la ruta es el de los elegidos.
  Widget _manualList(ColorScheme cs, {Widget? top}) {
    final byId = {for (final p in _pedidos) p.id: p};
    final shownIds = _shownIds.toSet();
    final items = [for (final id in _all) if (byId[id] != null && shownIds.contains(id)) byId[id]!];
    final unbilled = _pedidos.where((p) => !p.invoiced).toList();
    final chosenCount = _sel.length;
    // SelectionContainer.disabled: si no, arrastrar en pantalla de escritorio selecciona texto en vez de mover la parada
    return SelectionContainer.disabled(
      child: ReorderableListView(
        padding: const EdgeInsets.all(16),
        buildDefaultDragHandles: false,
        header: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (top != null) top,
          Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Row(children: [
            Expanded(child: Text('Toca para elegir · arrastra ≡ para mover', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant))),
            if (_dirty || (_warehouse != null && chosenCount > 1))
              TextButton.icon(
                onPressed: _suggesting ? null : _resetOrder,
                icon: _suggesting
                    ? const SizedBox(height: 14, width: 14, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.auto_fix_high_rounded, size: 16),
                label: Text(_dirty ? 'Restablecer orden' : 'Sugerir orden'),
              ),
          ]),
        ),
        ]),
        footer: unbilled.isEmpty
            ? null
            : Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Falta facturar (no pueden ir en la ruta hasta facturarlos en Pedidos)', style: TextStyle(fontSize: 12, color: cs.error, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 6),
                  for (final p in unbilled)
                    Opacity(
                      opacity: 0.6,
                      child: Container(
                        margin: const EdgeInsets.only(bottom: 6),
                        decoration: BoxDecoration(borderRadius: BorderRadius.circular(12), border: Border.all(color: cs.outlineVariant)),
                        child: ListTile(
                          dense: true,
                          leading: CircleAvatar(
                            backgroundColor: cs.surfaceContainerHighest,
                            foregroundColor: cs.onSurfaceVariant,
                            child: FittedBox(fit: BoxFit.scaleDown, child: Padding(padding: const EdgeInsets.symmetric(horizontal: 2), child: Text('#${p.id}', maxLines: 1, style: const TextStyle(fontSize: 11)))),
                          ),
                          title: Text(p.clientName ?? 'Sin cliente'),
                          subtitle: Text('${p.itemCount} artículos · \$${p.total.toStringAsFixed(2)}'),
                          trailing: Icon(Icons.lock_outline_rounded, color: cs.onSurfaceVariant, size: 18),
                        ),
                      ),
                    ),
                ]),
              ),
        onReorder: (o, n) => setState(() {
          if (n > o) n -= 1;
          // el orden se mueve entre los pedidos que se ven; los ocultos por el filtro conservan su lugar
          final shown = [for (final it in items) it.id];
          final id = shown.removeAt(o);
          shown.insert(n, id);
          var k = 0;
          final next = [for (final x in _all) shownIds.contains(x) ? shown[k++] : x];
          _all
            ..clear()
            ..addAll(next);
          _dirty = true; // orden propio: ya no se recalcula solo ni se guarda como el sugerido
          _lastPlan = null;
        }),
        children: [
          for (var i = 0; i < items.length; i++)
            KeyedSubtree(
              key: ValueKey(items[i].id),
              child: _tile(
                items[i],
                cs,
                handle: ReorderableDragStartListener(
                  index: i,
                  child: const MouseRegion(
                    cursor: SystemMouseCursors.grab,
                    child: Padding(padding: EdgeInsets.all(8), child: Icon(Icons.drag_handle_rounded)),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// Camión, almacén, zonas, vendedores y fecha.
  Widget _configPanel(ColorScheme cs) {
    return Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      OutlinedButton.icon(
                        onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const OficinaSimularCargaScreen())),
                        icon: const Icon(Icons.fact_check_outlined, size: 18),
                        label: const Text('Simular carga (peso y existencia, antes de facturar)'),
                      ),
                      const SizedBox(height: 14),
                      const Text('Camión', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                      const SizedBox(height: 6),
                      if (_trucks.isEmpty)
                        Text('No hay camiones. Créalos en Pedidos → Camiones.', style: TextStyle(color: cs.error))
                      else
                        DropdownButtonFormField<RoleTruck>(
                          key: ValueKey(_truck?.id),
                          initialValue: _truck,
                          isExpanded: true,
                          decoration: const InputDecoration(isDense: true, border: OutlineInputBorder()),
                          items: _trucks
                              .map((t) => DropdownMenuItem(
                                    value: t,
                                    child: Text('${t.label} · ${fmtKg(t.capacityKg)} · ${t.driverName ?? 'sin despachador'}', overflow: TextOverflow.ellipsis),
                                  ))
                              .toList(),
                          onChanged: (v) => setState(() => _truck = v),
                        ),
                      if (_truck != null && _truck!.driverAccountId == null)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text('Este camión no tiene despachador: asígnalo en Pedidos → Despachadores.', style: TextStyle(fontSize: 12, color: cs.error)),
                        ),
                      _capacityMeter(cs),
                      const SizedBox(height: 14),
                      Row(children: [
                        const Text('Almacén de salida', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                        const Spacer(),
                        TextButton.icon(
                          onPressed: () async {
                            await showWarehousesSheet(context);
                            await _load();
                          },
                          icon: const Icon(Icons.warehouse_outlined, size: 16),
                          label: const Text('Administrar almacenes'),
                        ),
                      ]),
                      const SizedBox(height: 6),
                      DropdownButtonFormField<int?>(
                        key: ValueKey(_warehouse?.id),
                        initialValue: _warehouse?.id,
                        isExpanded: true,
                        decoration: const InputDecoration(isDense: true, border: OutlineInputBorder()),
                        items: [
                          for (final w in _warehouses) DropdownMenuItem<int?>(value: w.id, child: Text(w.name)),
                          const DropdownMenuItem<int?>(value: null, child: Text('Sin orden automático (el orden en que las elijas)')),
                        ],
                        onChanged: (v) {
                          setState(() {
                            _warehouse = _warehouses.where((w) => w.id == v).firstOrNull;
                            _dirty = false;
                            _lastPlan = null;
                          });
                          if (_warehouse != null) _scheduleSuggest();
                        },
                      ),
                      const SizedBox(height: 4),
                      Text(
                        _warehouse == null
                            ? 'Las paradas quedan en el orden en que las elijas; arrástralas con ≡ para cambiarlo.'
                            : 'Se sugiere el orden por calles desde ${_warehouse!.name} (primero la más cercana, luego el recorrido más corto). Puedes arrastrar las paradas con ≡ para cambiarlo, y "Sugerir orden" lo restablece.',
                        style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                      ),
                      const SizedBox(height: 14),
                      const Text('Zonas', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                      const SizedBox(height: 6),
                      Wrap(spacing: 6, runSpacing: 0, children: [
                        ChoiceChip(
                          label: Text('Todas (${_pedidos.where((p) => p.invoiced).length})', style: const TextStyle(fontSize: 12)),
                          selected: _zoneIds.isEmpty,
                          visualDensity: VisualDensity.compact,
                          onSelected: (_) => _setZone(null),
                        ),
                        for (final z in _zoneOptions)
                          FilterChip(
                            label: Text('${z.name} (${z.count})', style: const TextStyle(fontSize: 12)),
                            selected: _zoneIds.contains(z.id),
                            visualDensity: VisualDensity.compact,
                            onSelected: (_) => _setZone(z.id),
                          ),
                      ]),
                      const SizedBox(height: 4),
                      Text('Puedes marcar varias zonas si el despachador las cubre. Sus pedidos suben al principio; puedes agregar pedidos de otras zonas si hace falta: solo se avisa.',
                          style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                      const SizedBox(height: 14),
                      const Text('Vendedores', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                      const SizedBox(height: 6),
                      Wrap(spacing: 6, runSpacing: 0, children: [
                        ChoiceChip(
                          label: const Text('Todos', style: TextStyle(fontSize: 12)),
                          selected: _sellerIds.isEmpty,
                          visualDensity: VisualDensity.compact,
                          onSelected: (_) => setState(_sellerIds.clear),
                        ),
                        for (final v in _sellerOptions)
                          FilterChip(
                            label: Text('${v.name} (${v.count})', style: const TextStyle(fontSize: 12)),
                            selected: _sellerIds.contains(v.id),
                            visualDensity: VisualDensity.compact,
                            onSelected: (_) => _toggleSeller(v.id),
                          ),
                      ]),
                      const SizedBox(height: 4),
                      Text('Elige uno o varios vendedores para ver solo sus pedidos. Lo que ya elegiste para la ruta se queda visible.',
                          style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                      if ((_sellerIds.isNotEmpty || _zoneIds.isNotEmpty) && _matchingNotSelected.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: OutlinedButton.icon(
                            onPressed: _addMatching,
                            icon: const Icon(Icons.playlist_add_check_rounded, size: 18),
                            label: Text('Agregar los ${_matchingNotSelected.length} pedidos de esta selección'),
                          ),
                        ),
                      if (_outsideSelected.isNotEmpty)
                        Container(
                          margin: const EdgeInsets.only(top: 8),
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(color: const Color(0xFFFEF3C7), borderRadius: BorderRadius.circular(10), border: Border.all(color: const Color(0xFFF59E0B))),
                          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            const Icon(Icons.info_outline_rounded, size: 18, color: Color(0xFFB45309)),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                '${_outsideSelected.length} pedido${_outsideSelected.length == 1 ? '' : 's'} elegido${_outsideSelected.length == 1 ? '' : 's'} ${_outsideSelected.length == 1 ? 'es' : 'son'} de otra zona '
                                '(${_outsideSelected.map((p) => p.zoneName ?? 'sin zona').toSet().join(', ')}). Puedes crear la ruta igual.',
                                style: const TextStyle(fontSize: 12.5, color: Color(0xFF92400E)),
                              ),
                            ),
                          ]),
                        ),
                      const SizedBox(height: 14),
                      const Text('Fecha', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                      const SizedBox(height: 6),
                      OutlinedButton.icon(
                        onPressed: _pickDate,
                        icon: const Icon(Icons.calendar_today_rounded, size: 16),
                        label: Text('${_fecha.day}/${_fecha.month}/${_fecha.year}'),
                      ),
                    ],
                  ),
                );
  }

  Widget _createButton() => Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
        child: SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            onPressed: _saving ? null : _createRuta,
            icon: _saving
                ? const SizedBox(height: 16, width: 16, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.route_outlined),
            label: const Text('Crear ruta'),
          ),
        ),
      );

  Widget _listTitle(ColorScheme cs) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(
            children: [
              Text(
                _search.trim().isEmpty ? 'Pedidos listos para despacho (${_shownIds.length})' : 'Pedidos que coinciden: ${_shownIds.length} de ${_pedidos.where((p) => p.invoiced).length}',
                style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
              ),
              const Spacer(),
              Text('${_sel.length} elegidas', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
            ],
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _searchCtrl,
            onChanged: (v) => setState(() => _search = v),
            decoration: InputDecoration(
              isDense: true,
              prefixIcon: const Icon(Icons.search_rounded, size: 20),
              hintText: 'Buscar cliente, pedido o zona',
              border: const OutlineInputBorder(),
              suffixIcon: _search.isEmpty
                  ? null
                  : IconButton(
                      icon: const Icon(Icons.clear_rounded, size: 18),
                      onPressed: () {
                        _searchCtrl.clear();
                        setState(() => _search = '');
                      },
                    ),
            ),
          ),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    // pantalla ancha: la configuración a la izquierda y la lista de pedidos ocupa toda la altura a la derecha;
    // pantalla angosta: la configuración va arriba y se desplaza junto con la lista
    final wide = MediaQuery.of(context).size.width >= 900;
    final empty = Center(child: Text('No hay pedidos facturados sin ruta.', style: TextStyle(color: cs.onSurfaceVariant)));
    final Widget body;
    if (_loading) {
      body = const Center(child: CircularProgressIndicator());
    } else if (wide) {
      body = Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(
          child: Column(children: [
            const SizedBox(height: 16),
            _listTitle(cs),
            Expanded(child: _pedidos.isEmpty ? empty : _manualList(cs)),
          ]),
        ),
        const VerticalDivider(width: 1),
        SizedBox(
          width: 520,
          child: Column(children: [
            Expanded(child: SingleChildScrollView(child: _configPanel(cs))),
            _createButton(),
          ]),
        ),
      ]);
    } else {
      body = Column(children: [
        Expanded(
          child: _pedidos.isEmpty
              ? SingleChildScrollView(child: Column(children: [_configPanel(cs), const SizedBox(height: 24), empty]))
              : _manualList(cs, top: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [_configPanel(cs), const SizedBox(height: 4), _listTitle(cs)])),
        ),
        _createButton(),
      ]);
    }
    final content = Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: wide ? 1500 : 800),
        child: body,
      ),
    );
    if (widget.embedded) return content;
    return Scaffold(appBar: AppBar(title: const Text('Planificar ruta')), body: content);
  }
}
