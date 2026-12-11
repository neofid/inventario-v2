import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../models/role_pedido.dart';
import '../models/role_ruta.dart';
import '../providers/currency_provider.dart';
import '../services/pedidos_export_service.dart';
import '../services/supabase_service.dart';
import '../utils/notification_helper.dart';
import '../utils/rif_search.dart' show textMatches;

/// Simulador de carga: se eligen pedidos (aunque no estén facturados) y un camión, y se ve si la carga es factible
/// por peso (contra la capacidad del camión) y por existencia (contra el inventario). No crea ni cambia nada.
class OficinaSimularCargaScreen extends StatefulWidget {
  const OficinaSimularCargaScreen({super.key});

  @override
  State<OficinaSimularCargaScreen> createState() => _OficinaSimularCargaScreenState();
}

class _OficinaSimularCargaScreenState extends State<OficinaSimularCargaScreen> {
  List<RolePedido> _pedidos = [];
  List<RoleTruck> _trucks = [];
  RoleTruck? _truck;
  final Set<int> _sel = {};
  final Set<String> _statuses = {}; // vacío = todos
  bool _stockOpen = false; // detalle de existencia dentro del panel fijo
  bool _filtersOpen = false;
  final Set<int> _zoneIds = {}; // vacío = todas; -1 = sin zona
  final Set<int> _sellerIds = {}; // vacío = todos; -1 = sin vendedor
  String _search = ''; // buscador de cliente, pedido o zona
  final _searchCtrl = TextEditingController();

  /// Buscador: el nombre del cliente (palabras en cualquier orden, sin importar acentos), el número de pedido o la zona.
  bool _searchOk(RolePedido p) {
    final q = _search.trim();
    if (q.isEmpty) return true;
    return textMatches(p.clientName, q) || '${p.id}'.contains(q.replaceAll('#', '')) || textMatches(p.zoneName, q);
  }

  bool _passes(RolePedido p) =>
      _searchOk(p) &&
      (_statuses.isEmpty || _statuses.contains(p.status)) &&
      (_zoneIds.isEmpty || _zoneIds.contains(p.zoneId ?? -1)) &&
      (_sellerIds.isEmpty || _sellerIds.contains(p.sellerId ?? -1));

  /// Opciones (id, nombre, cantidad) para los filtros de zona o vendedor.
  List<({int id, String name, int count})> _options(int? Function(RolePedido) idOf, String? Function(RolePedido) nameOf, String empty) {
    final m = <int, ({String name, int count})>{};
    for (final p in _pedidos) {
      final id = idOf(p) ?? -1;
      m[id] = (name: nameOf(p) ?? empty, count: (m[id]?.count ?? 0) + 1);
    }
    final l = [for (final e in m.entries) (id: e.key, name: e.value.name, count: e.value.count)];
    l.sort((a, b) => a.id == -1 ? 1 : (b.id == -1 ? -1 : a.name.compareTo(b.name)));
    return l;
  }

  void _addVisible(List<RolePedido> shown) {
    setState(() => _sel.addAll(shown.map((p) => p.id)));
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), _refreshStock);
  }

  Widget _filterChips(String title, Set<int> set, List<({int id, String name, int count})> opts, String allLabel) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5)),
        const SizedBox(height: 4),
        Wrap(spacing: 6, children: [
          ChoiceChip(
            label: Text(allLabel, style: const TextStyle(fontSize: 12)),
            selected: set.isEmpty,
            visualDensity: VisualDensity.compact,
            onSelected: (_) => setState(set.clear),
          ),
          for (final o in opts)
            FilterChip(
              label: Text('${o.name} (${o.count})', style: const TextStyle(fontSize: 12)),
              selected: set.contains(o.id),
              visualDensity: VisualDensity.compact,
              onSelected: (_) => setState(() => set.contains(o.id) ? set.remove(o.id) : set.add(o.id)),
            ),
        ]),
      ]),
    );
  }
  List<Map<String, dynamic>> _stock = [];
  bool _loading = true;
  Timer? _debounce;

  static const _labels = {
    'nuevo': 'Nuevo',
    'aprobado': 'Aprobado',
    'preparando': 'Preparando',
    'preparado': 'Preparado',
    'listo_despacho': 'Facturado',
  };

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final (pedidos, trucks) = await (SupabaseService.getRolePedidosParaSimular(), SupabaseService.getRoleTrucks()).wait;
    if (!mounted) return;
    setState(() {
      _pedidos = pedidos;
      _trucks = trucks;
      _truck = trucks.where((t) => t.driverAccountId != null).firstOrNull ?? trucks.firstOrNull;
      _loading = false;
    });
  }

  List<RolePedido> get _chosen => [for (final p in _pedidos) if (_sel.contains(p.id)) p];
  double get _weight => _chosen.fold<double>(0, (s, p) => s + p.weightKg);

  void _toggle(int id) {
    setState(() => _sel.contains(id) ? _sel.remove(id) : _sel.add(id));
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), _refreshStock);
  }

  Future<void> _refreshStock() async {
    try {
      final s = await SupabaseService.simularCargaStock(_sel.toList());
      if (mounted) setState(() => _stock = s);
    } catch (_) {}
  }

  String _kg(num v) => '${v.toStringAsFixed(v >= 100 ? 0 : 1)} kg';

  Future<void> _print() async {
    if (_chosen.isEmpty) {
      NotificationHelper.showError(context, message: 'Elige al menos un pedido para imprimir.');
      return;
    }
    final company = context.read<CurrencyProvider>().companyName;
    await PedidosExportService.printSimulado(
      company: company,
      truckLabel: _truck == null ? 'Sin elegir' : _truck!.label,
      truckCapacityKg: _truck?.capacityKg,
      pedidos: _chosen,
    );
  }

  /// Primer pedido (en el orden elegido) que hace pasar la capacidad del camión.
  int? get _firstOver {
    final cap = _truck?.capacityKg;
    if (cap == null) return null;
    var acc = 0.0;
    for (final p in _chosen) {
      acc += p.weightKg;
      if (acc > cap + 0.0001) return p.id;
    }
    return null;
  }

  double _need(Map<String, dynamic> s) => ((s['needed'] as num?) ?? 0).toDouble();
  double _have(Map<String, dynamic> s) => ((s['stock'] as num?) ?? 0).toDouble();
  List<Map<String, dynamic>> get _short => [for (final s in _stock) if (_need(s) > _have(s)) s];

  /// Productos de la carga: primero los que están en cero, luego los que no alcanzan, luego los que sí.
  List<Map<String, dynamic>> get _sortedStock {
    int rank(Map<String, dynamic> s) => _have(s) <= 0 ? 0 : (_need(s) > _have(s) ? 1 : 2);
    return [..._stock]..sort((a, b) => rank(a).compareTo(rank(b)));
  }

  Widget _stockRow(Map<String, dynamic> s, ColorScheme cs) {
    final have = _have(s), need = _need(s);
    final zero = have <= 0;
    final low = !zero && need > have;
    final color = zero ? cs.error : (low ? Colors.orange.shade800 : const Color(0xFF16A34A));
    final tag = zero ? 'EN CERO' : (low ? 'NO ALCANZA' : 'Hay');
    return Padding(
      padding: const EdgeInsets.only(top: 5),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          decoration: BoxDecoration(color: color.withAlpha(30), borderRadius: BorderRadius.circular(6)),
          child: Text(tag, style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: color)),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            '${s['sku'] ?? ''} · ${s['name']}\nExistencia ${_n(have)} · piden ${_n(need)}${need > have ? ' · faltan ${_n(need - have)}' : ''} · pedidos ${(s['pedidos'] as List).map((e) => '#$e').join(', ')}',
            style: TextStyle(fontSize: 12, color: cs.onSurface),
          ),
        ),
      ]),
    );
  }

  Widget _summary(ColorScheme cs) {
    final t = _truck;
    final cap = t?.capacityKg ?? 0;
    final used = _weight;
    final pct = cap <= 0 ? 0.0 : used / cap;
    final overW = cap > 0 && used > cap + 0.0001;
    final short = _short;
    final missing = _chosen.where((p) => p.missingWeight > 0).length;
    final ok = _sel.isNotEmpty && !overW; // la existencia no bloquea: es una simulación, solo se señala
    final color = _sel.isEmpty ? cs.onSurfaceVariant : (ok ? const Color(0xFF16A34A) : cs.error);
    final wcolor = overW ? cs.error : (pct >= 0.85 ? Colors.orange.shade800 : const Color(0xFF16A34A));
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: color.withAlpha(18), borderRadius: BorderRadius.circular(14), border: Border.all(color: color.withAlpha(120))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(_sel.isEmpty ? Icons.touch_app_outlined : (ok ? Icons.check_circle_rounded : Icons.cancel_rounded), color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _sel.isEmpty ? 'Elige pedidos para simular la carga' : (ok ? 'La carga cabe en el camión' : 'La carga NO cabe en el camión'),
              style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15, color: color),
            ),
          ),
          Text('${_sel.length} pedido${_sel.length == 1 ? '' : 's'}', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
        ]),
        if (_sel.isNotEmpty) ...[
          const SizedBox(height: 10),
          Row(children: [
            Icon(Icons.scale_outlined, size: 16, color: wcolor),
            const SizedBox(width: 6),
            Expanded(
              child: Text(t == null ? 'Peso: ${_kg(used)}' : 'Peso: ${_kg(used)} de ${_kg(cap)} (${(pct * 100).toStringAsFixed(0)}%)',
                  style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13, color: wcolor)),
            ),
            if (t != null)
              Text(overW ? 'Sobran ${_kg(used - cap)}' : 'Libre ${_kg(cap - used)}', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: wcolor)),
          ]),
          if (t != null) ...[
            const SizedBox(height: 5),
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: LinearProgressIndicator(value: pct.clamp(0.0, 1.0), minHeight: 10, color: wcolor, backgroundColor: wcolor.withAlpha(35)),
            ),
          ],
          if (overW && _firstOver != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text('El pedido #$_firstOver es el que hace pasar la capacidad (en el orden en que los elegiste).', style: TextStyle(fontSize: 12, color: cs.error)),
            ),
          if (missing > 0)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text('$missing pedido${missing == 1 ? '' : 's'} con productos sin peso registrado: ese peso no cuenta, así que la carga real puede ser mayor.',
                  style: const TextStyle(fontSize: 12, color: Color(0xFFB45309))),
            ),
          const SizedBox(height: 10),
          InkWell(
            onTap: () => setState(() => _stockOpen = !_stockOpen),
            child: Row(children: [
            Icon(short.isEmpty ? Icons.inventory_2_outlined : Icons.warning_amber_rounded, size: 16, color: short.isEmpty ? const Color(0xFF16A34A) : const Color(0xFFB45309)),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                  short.isEmpty
                      ? 'Existencia: alcanza para todos los productos'
                      : 'Existencia: ${short.where((x) => _have(x) <= 0).length} en cero · ${short.where((x) => _have(x) > 0).length} no alcanzan (se puede simular igual)',
                  style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13, color: short.isEmpty ? const Color(0xFF16A34A) : const Color(0xFFB45309))),
            ),
            Icon(_stockOpen ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: 20, color: cs.onSurfaceVariant),
          ]),
          ),
          if (_stockOpen)
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.3),
              child: SingleChildScrollView(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          for (final s in _sortedStock.where((x) => _need(x) > _have(x))) _stockRow(s, cs),
          if (_stock.length > short.length)
            Theme(
              data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
              child: ExpansionTile(
                tilePadding: EdgeInsets.zero,
                dense: true,
                title: Text('Ver los ${_stock.length - short.length} productos con existencia suficiente', style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                children: [for (final s in _sortedStock.where((x) => _need(x) <= _have(x))) _stockRow(s, cs)],
              ),
            ),
          if (_chosen.any((p) => p.status == 'listo_despacho'))
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text('Los pedidos facturados ya descontaron su existencia, por eso no se cuentan en esta revisión.', style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
            ),
              ])),
            ),
        ],
      ]),
    );
  }

  String _n(Object? v) {
    final d = (v as num?)?.toDouble() ?? 0;
    return d == d.roundToDouble() ? d.toStringAsFixed(0) : d.toStringAsFixed(2);
  }

  Widget _tile(RolePedido p, ColorScheme cs) {
    final selected = _sel.contains(p.id);
    final over = _firstOver == p.id;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: selected ? cs.primaryContainer.withAlpha(80) : cs.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: over ? cs.error : (selected ? cs.primary : cs.outlineVariant)),
      ),
      child: ListTile(
        onTap: () => _toggle(p.id),
        leading: CircleAvatar(
          backgroundColor: selected ? cs.primary : cs.surfaceContainerHighest,
          foregroundColor: selected ? Colors.white : cs.onSurfaceVariant,
          child: FittedBox(fit: BoxFit.scaleDown, child: Padding(padding: const EdgeInsets.symmetric(horizontal: 2), child: Text('#${p.id}', maxLines: 1, style: const TextStyle(fontSize: 11)))),
        ),
        title: Text(p.clientName ?? 'Sin cliente'),
        subtitle: Text('${_labels[p.status] ?? p.status} · ${p.zoneName ?? 'Sin zona'} · ${p.itemCount} artículos · \$${p.total.toStringAsFixed(2)} · ${p.weightKg > 0 ? _kg(p.weightKg) : 'sin peso'}'),
        trailing: Icon(selected ? Icons.check_circle_rounded : Icons.radio_button_unchecked, color: selected ? cs.primary : cs.outlineVariant),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final shown = [for (final p in _pedidos) if (_passes(p)) p];
    final notYet = [for (final p in shown) if (!_sel.contains(p.id)) p];
    return Scaffold(
      appBar: AppBar(title: const Text('Simular carga'), actions: [
        IconButton(tooltip: 'Imprimir los pedidos seleccionados', icon: const Icon(Icons.print_rounded), onPressed: _print),
      ]),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 800),
                child: Column(children: [
                  // fijo arriba: camión y estado de la carga, para no subir y bajar al revisar si está lleno
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                    child: DropdownButtonFormField<RoleTruck>(
                      key: ValueKey(_truck?.id),
                      initialValue: _truck,
                      isExpanded: true,
                      decoration: const InputDecoration(labelText: 'Camión', isDense: true, border: OutlineInputBorder()),
                      items: [for (final t in _trucks) DropdownMenuItem(value: t, child: Text('${t.label} · ${_kg(t.capacityKg)}', overflow: TextOverflow.ellipsis))],
                      onChanged: (v) => setState(() => _truck = v),
                    ),
                  ),
                  _summary(cs),
                  const SizedBox(height: 4),
                  Expanded(child: ListView(padding: const EdgeInsets.only(bottom: 24), children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                    child: TextField(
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
                  ),
                  Theme(
                    data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
                    child: ExpansionTile(
                      key: ValueKey('filtros$_filtersOpen${_zoneIds.length}${_sellerIds.length}${_statuses.length}'),
                      initiallyExpanded: _filtersOpen,
                      onExpansionChanged: (v) => _filtersOpen = v,
                      tilePadding: const EdgeInsets.symmetric(horizontal: 16),
                      leading: const Icon(Icons.filter_list_rounded),
                      title: Text(
                        'Filtros${_zoneIds.length + _sellerIds.length + _statuses.length == 0 ? '' : ' (${_zoneIds.length + _sellerIds.length + _statuses.length} activos)'} · ${shown.length} pedidos',
                        style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
                      ),
                      children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                    child: Wrap(spacing: 6, children: [
                      ChoiceChip(
                        label: Text('Todos (${_pedidos.length})', style: const TextStyle(fontSize: 12)),
                        selected: _statuses.isEmpty,
                        visualDensity: VisualDensity.compact,
                        onSelected: (_) => setState(_statuses.clear),
                      ),
                      for (final e in _labels.entries)
                        if (_pedidos.any((p) => p.status == e.key))
                          FilterChip(
                            label: Text('${e.value} (${_pedidos.where((p) => p.status == e.key).length})', style: const TextStyle(fontSize: 12)),
                            selected: _statuses.contains(e.key),
                            visualDensity: VisualDensity.compact,
                            onSelected: (_) => setState(() => _statuses.contains(e.key) ? _statuses.remove(e.key) : _statuses.add(e.key)),
                          ),
                    ]),
                  ),
                  _filterChips('Zona', _zoneIds, _options((p) => p.zoneId, (p) => p.zoneName, 'Sin zona'), 'Todas'),
                  _filterChips('Vendedor', _sellerIds, _options((p) => p.sellerId, (p) => p.sellerName, 'Sin vendedor'), 'Todos'),
                  const SizedBox(height: 6),
                      ],
                    ),
                  ),
                  if (notYet.isNotEmpty && (_zoneIds.isNotEmpty || _sellerIds.isNotEmpty || _statuses.isNotEmpty))
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: OutlinedButton.icon(
                          onPressed: () => _addVisible(notYet),
                          icon: const Icon(Icons.playlist_add_check_rounded, size: 18),
                          label: Text('Agregar los ${notYet.length} pedidos de esta selección'),
                        ),
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                    child: Row(children: [
                      Expanded(child: Text('Toca los pedidos para sumarlos a la carga. Es solo una simulación: no cambia nada.', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant))),
                      if (_sel.isNotEmpty)
                        TextButton(
                          onPressed: () => setState(() {
                            _sel.clear();
                            _stock = [];
                          }),
                          child: const Text('Limpiar'),
                        ),
                    ]),
                  ),
                  if (shown.isEmpty)
                    Padding(padding: const EdgeInsets.all(24), child: Center(child: Text('No hay pedidos sin ruta.', style: TextStyle(color: cs.onSurfaceVariant))))
                  else
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: Column(children: [for (final p in shown) _tile(p, cs)]),
                    ),
                  ])),
                ]),
              ),
            ),
    );
  }
}
