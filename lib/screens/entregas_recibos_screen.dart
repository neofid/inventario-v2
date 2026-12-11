import 'dart:async';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../providers/currency_provider.dart';
import '../services/supabase_service.dart';
import '../utils/entrega_receipt_pdf.dart';
import '../widgets/pager_bar.dart';
import 'ingresos_efectivo_screen.dart';
import 'mi_efectivo_screen.dart';
import '../widgets/app_bar_action.dart';
import '../services/role_session.dart';
import '../widgets/search_field_box.dart';

final _usd = NumberFormat('#,##0.00', 'es');
final _cop = NumberFormat('#,##0', 'es');
final _stamp = DateFormat('dd/MM/yyyy hh:mm a', 'es');
final _day = DateFormat('dd/MM/yy');

/// Recibos de las entregas de efectivo que los vendedores hacen a Cobranza: una línea por entrega, con búsqueda, filtros y paginación
/// (todo se pide al servidor por páginas, así sigue rápida aunque haya miles de recibos). Desde aquí se imprime o reimprime cada recibo.
class EntregasRecibosScreen extends StatefulWidget {
  const EntregasRecibosScreen({super.key});

  @override
  State<EntregasRecibosScreen> createState() => _EntregasRecibosScreenState();
}

class _EntregasRecibosScreenState extends State<EntregasRecibosScreen> {
  final _search = TextEditingController();
  Timer? _debounce;
  DateTimeRange? _range;
  int? _seller;
  String? _receiver;
  String _sort = 'desc';
  int _page = 0;
  int _pageSize = PagerBar.isNarrow ? 10 : 20;

  bool _loading = true;
  String? _error;
  int _total = 0;
  double _sumUsd = 0, _sumCop = 0;
  List<Map<String, dynamic>> _rows = [];
  List<({int id, String name})> _sellers = [];
  List<({String id, String name})> _receivers = [];
  int? _printing;
  int _req = 0; // la última consulta es la que manda (si se escribe rápido, las anteriores se descartan)

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  bool get _hasFilters => _range != null || _seller != null || _receiver != null || _search.text.trim().isNotEmpty;

  Future<void> _load() async {
    final my = ++_req;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final r = await SupabaseService.getEntregasPage(
        from: _range?.start,
        to: _range?.end,
        sellerId: _seller,
        receiverId: _receiver,
        q: _search.text.trim(),
        sortAsc: _sort == 'asc',
        limit: _pageSize,
        offset: _page * _pageSize,
      );
      if (!mounted || my != _req) return;
      setState(() {
        _total = (r['total'] as num?)?.toInt() ?? 0;
        _sumUsd = (r['usd'] as num?)?.toDouble() ?? 0;
        _sumCop = (r['cop'] as num?)?.toDouble() ?? 0;
        _rows = [for (final x in (r['rows'] as List? ?? const [])) Map<String, dynamic>.from(x as Map)];
        _sellers = [for (final x in (r['sellers'] as List? ?? const [])) (id: (x['id'] as num).toInt(), name: '${x['name']}')]..sort((a, b) => a.name.compareTo(b.name));
        _receivers = [for (final x in (r['receivers'] as List? ?? const [])) (id: '${x['id']}', name: '${x['name']}')]..sort((a, b) => a.name.compareTo(b.name));
        _loading = false;
      });
    } catch (e) {
      if (!mounted || my != _req) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  void _filtersChanged() {
    _page = 0;
    _load();
  }

  void _setPeriod(String k) {
    final n = DateTime.now();
    final t = DateTime(n.year, n.month, n.day);
    final r = switch (k) {
      'hoy' => DateTimeRange(start: t, end: t),
      'semana' => DateTimeRange(start: t.subtract(Duration(days: t.weekday - 1)), end: t),
      _ => DateTimeRange(start: DateTime(t.year, t.month, 1), end: t),
    };
    _range = (_periodKey == k) ? null : r;
    _filtersChanged();
  }

  String? get _periodKey {
    final r = _range;
    if (r == null) return null;
    final n = DateTime.now();
    final t = DateTime(n.year, n.month, n.day);
    bool same(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;
    if (same(r.start, t) && same(r.end, t)) return 'hoy';
    if (same(r.start, t.subtract(Duration(days: t.weekday - 1))) && same(r.end, t)) return 'semana';
    if (same(r.start, DateTime(t.year, t.month, 1)) && same(r.end, t)) return 'mes';
    return null;
  }

  Future<void> _pickRange() async {
    final now = DateTime.now();
    final r = await showDateRangePicker(context: context, firstDate: DateTime(now.year - 5), lastDate: DateTime(now.year + 1), initialDateRange: _range, locale: const Locale('es'));
    if (r != null) {
      _range = r;
      _filtersChanged();
    }
  }

  Future<void> _print(int id) async {
    setState(() => _printing = id);
    final cp = Provider.of<CurrencyProvider>(context, listen: false);
    try {
      await printEntregaReceipt(id, company: cp.companyName, rif: cp.companyRif, logoUrl: cp.companyLogoUrl);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('No se pudo generar el recibo: ${'$e'.replaceFirst(RegExp(r'^.*?message: '), '')}')));
    }
    if (mounted) setState(() => _printing = null);
  }

  Widget _filterBar() {
    final cs = Theme.of(context).colorScheme;
    final rangeLabel = _range == null
        ? 'Fechas'
        : (_range!.start == _range!.end ? _day.format(_range!.start) : '${_day.format(_range!.start)} – ${_day.format(_range!.end)}');
    final perVal = _range == null ? 'todo' : (_periodKey ?? 'rango');
    final extra = <Widget>[
      if (_sellers.length > 1)
        SizedBox(
          width: 190,
          child: DropdownButtonFormField<int?>(
            key: ValueKey('s$_seller'),
            initialValue: _seller,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Vendedor', isDense: true, border: OutlineInputBorder()),
            items: [const DropdownMenuItem<int?>(value: null, child: Text('Todos')), for (final s in _sellers) DropdownMenuItem<int?>(value: s.id, child: Text(s.name, overflow: TextOverflow.ellipsis))],
            onChanged: (v) {
              _seller = v;
              _filtersChanged();
            },
          ),
        ),
      if (_receivers.length > 1)
        SizedBox(
          width: 200,
          child: DropdownButtonFormField<String?>(
            key: ValueKey('r$_receiver'),
            initialValue: _receiver,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Recibió (Cobranza)', isDense: true, border: OutlineInputBorder()),
            items: [const DropdownMenuItem<String?>(value: null, child: Text('Todos')), for (final r in _receivers) DropdownMenuItem<String?>(value: r.id, child: Text(r.name, overflow: TextOverflow.ellipsis))],
            onChanged: (v) {
              _receiver = v;
              _filtersChanged();
            },
          ),
        ),
      if (_hasFilters)
        TextButton.icon(
          onPressed: () {
            _search.clear();
            _range = null;
            _seller = null;
            _receiver = null;
            _filtersChanged();
          },
          icon: Icon(Icons.filter_alt_off_rounded, size: 18, color: cs.error),
          label: Text('Quitar filtros', style: TextStyle(color: cs.error)),
        ),
    ];
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        // una sola línea: buscador, período (lista) y orden
        Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
          Expanded(
            child: SearchFieldBox(
              controller: _search,
              hintText: 'Buscar entrega o vendedor…',
              onChanged: (_) {
                _debounce?.cancel();
                _debounce = Timer(const Duration(milliseconds: 350), _filtersChanged);
                setState(() {});
              },
            ),
          ),
          const SizedBox(width: 8),
          SizedBox(
            width: 128,
            child: DropdownButtonFormField<String>(
              key: ValueKey('per$perVal${_range?.start}'),
              initialValue: perVal,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Período', isDense: true, border: OutlineInputBorder(), contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 9)),
              style: TextStyle(fontSize: 13, color: cs.onSurface),
              items: [
                const DropdownMenuItem(value: 'todo', child: Text('Todo')),
                const DropdownMenuItem(value: 'hoy', child: Text('Hoy')),
                const DropdownMenuItem(value: 'semana', child: Text('Esta semana')),
                const DropdownMenuItem(value: 'mes', child: Text('Este mes')),
                DropdownMenuItem(value: 'rango', child: Text(_periodKey == null && _range != null ? rangeLabel : 'Fechas…', overflow: TextOverflow.ellipsis)),
              ],
              onChanged: (v) {
                if (v == 'rango') {
                  _pickRange();
                } else if (v == 'todo') {
                  _range = null;
                  _filtersChanged();
                } else if (v != null) {
                  _range = null;
                  _setPeriod(v);
                }
              },
            ),
          ),
          PopupMenuButton<String>(
            tooltip: 'Ordenar',
            icon: Icon(_sort == 'asc' ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded),
            onSelected: (v) {
              _sort = v;
              _filtersChanged();
            },
            itemBuilder: (_) => [
              CheckedPopupMenuItem(value: 'desc', checked: _sort == 'desc', child: const Text('Más recientes primero')),
              CheckedPopupMenuItem(value: 'asc', checked: _sort == 'asc', child: const Text('Más antiguas primero')),
            ],
          ),
        ]),
        if (extra.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: extra)),
      ]),
    );
  }

  Widget _summary() {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
      child: Wrap(spacing: 14, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
        Text('$_total entrega${_total == 1 ? '' : 's'}', style: TextStyle(fontWeight: FontWeight.w800, color: cs.onSurface)),
        if (_total > 0) Text('Total: \$${_usd.format(_sumUsd)}${_sumCop > 0 ? '  +  COP ${_cop.format(_sumCop)}' : ''}', style: TextStyle(color: cs.onSurfaceVariant, fontWeight: FontWeight.w600)),
      ]),
    );
  }

  static const _cols = [
    (flex: 8, label: 'N°'),
    (flex: 19, label: 'Fecha'),
    (flex: 20, label: 'Vendedor (entrega)'),
    (flex: 8, label: 'Cobros'),
    (flex: 14, label: 'Dólares'),
    (flex: 15, label: 'Pesos (COP)'),
    (flex: 12, label: 'Vuelto'),
    (flex: 20, label: 'Recibió (Cobranza)'),
  ];

  Widget _header() {
    final cs = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(color: cs.primaryContainer.withAlpha(110), borderRadius: BorderRadius.circular(10)),
      child: Row(children: [
        for (final c in _cols) Expanded(flex: c.flex, child: Text(c.label, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: cs.onSurfaceVariant), maxLines: 1, overflow: TextOverflow.ellipsis)),
        const SizedBox(width: 44),
      ]),
    );
  }

  Widget _wideRow(Map<String, dynamic> e) {
    final cs = Theme.of(context).colorScheme;
    final id = (e['entrega_id'] as num).toInt();
    final counted = Map<String, dynamic>.from(e['counted'] as Map? ?? const {});
    final u = (counted['USD'] as num?)?.toDouble() ?? 0;
    final c = (counted['COP'] as num?)?.toDouble() ?? 0;
    final vc = (e['change_cop'] as num?)?.toDouble() ?? 0;
    final vu = (e['change_usd'] as num?)?.toDouble() ?? 0;
    final when = DateTime.tryParse('${e['created_at']}')?.toLocal();
    final n = (e['cobros'] as num).toInt();
    Text t(String s, {bool bold = false}) => Text(s, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, fontWeight: bold ? FontWeight.w800 : FontWeight.w500));
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 6, 16, 0),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      decoration: BoxDecoration(color: cs.surface, borderRadius: BorderRadius.circular(10), border: Border.all(color: cs.outlineVariant.withAlpha(110))),
      child: Row(children: [
        Expanded(flex: _cols[0].flex, child: t('${'$id'.padLeft(4, '0')}', bold: true)),
        Expanded(flex: _cols[1].flex, child: t(when == null ? '—' : _stamp.format(when))),
        Expanded(flex: _cols[2].flex, child: t('${e['seller']}')),
        Expanded(flex: _cols[3].flex, child: t('$n')),
        Expanded(flex: _cols[4].flex, child: t(u > 0 ? '\$${_usd.format(u)}' : '—', bold: u > 0)),
        Expanded(flex: _cols[5].flex, child: t(c > 0 ? 'COP ${_cop.format(c)}' : '—', bold: c > 0)),
        Expanded(flex: _cols[6].flex, child: t([if (vu > 0) '\$${_usd.format(vu)}', if (vc > 0) 'COP ${_cop.format(vc)}'].join(' + ').isEmpty ? '—' : [if (vu > 0) '\$${_usd.format(vu)}', if (vc > 0) 'COP ${_cop.format(vc)}'].join(' + '))),
        Expanded(flex: _cols[7].flex, child: t('${e['received_by']}')),
        SizedBox(
          width: 44,
          child: _printing == id
              ? const Padding(padding: EdgeInsets.all(12), child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)))
              : IconButton(tooltip: 'Imprimir recibo', icon: const Icon(Icons.print_rounded), onPressed: () => _print(id)),
        ),
      ]),
    );
  }

  Widget _narrowRow(Map<String, dynamic> e) {
    final cs = Theme.of(context).colorScheme;
    final id = (e['entrega_id'] as num).toInt();
    final counted = Map<String, dynamic>.from(e['counted'] as Map? ?? const {});
    final u = (counted['USD'] as num?)?.toDouble() ?? 0;
    final c = (counted['COP'] as num?)?.toDouble() ?? 0;
    final when = DateTime.tryParse('${e['created_at']}')?.toLocal();
    final n = (e['cobros'] as num).toInt();
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 6, 8, 0),
      padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
      decoration: BoxDecoration(color: cs.surface, borderRadius: BorderRadius.circular(12), border: Border.all(color: cs.outlineVariant.withAlpha(110))),
      child: Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('N° ${'$id'.padLeft(4, '0')} · ${e['seller']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5)),
            Text('${when == null ? '' : _stamp.format(when)} · $n cobro${n == 1 ? '' : 's'}', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
            Text('${[if (u > 0) '\$${_usd.format(u)}', if (c > 0) 'COP ${_cop.format(c)}'].join('  +  ')} · recibió ${e['received_by']}', maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
          ]),
        ),
        _printing == id
            ? const Padding(padding: EdgeInsets.all(12), child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)))
            : IconButton(tooltip: 'Imprimir recibo', icon: const Icon(Icons.print_rounded), onPressed: () => _print(id)),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final wide = MediaQuery.of(context).size.width >= 900;
    final narrow = MediaQuery.of(context).size.width < 640;
    void abrirIngresos() => Navigator.of(context).push(MaterialPageRoute(builder: (_) => RoleSession.role == 'vendedor' ? const MiEfectivoScreen() : const IngresosEfectivoScreen()));
    return Scaffold(
      appBar: AppBar(
        // el título se ve completo (en dos líneas si hace falta) y el acceso a «Efectivo recibido» va en la misma línea, como texto
        title: Text('Recibos de entregas de efectivo', maxLines: 2, style: narrow ? const TextStyle(height: 1.1) : null),
        toolbarHeight: narrow ? 64 : null,
        actions: [
          appBarAction(context, icon: Icons.payments_outlined, label: 'Efectivo recibido', onPressed: abrirIngresos),
          const SizedBox(width: 6),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1400),
          child: Column(children: [
            _filterBar(),
            _summary(),
            if (wide && _rows.isNotEmpty) _header(),
            Expanded(
              child: _error != null
                  ? Center(child: Column(mainAxisSize: MainAxisSize.min, children: [Text('No se pudieron cargar los recibos.\n$_error', textAlign: TextAlign.center), const SizedBox(height: 8), OutlinedButton(onPressed: _load, child: const Text('Reintentar'))]))
                  : Stack(children: [
                      if (_rows.isEmpty && !_loading)
                        Center(child: Text(_hasFilters ? 'Ninguna entrega coincide con los filtros.' : 'Aún no hay entregas recibidas.', style: TextStyle(color: cs.onSurfaceVariant)))
                      else
                        RefreshIndicator(
                          onRefresh: _load,
                          child: ListView(padding: const EdgeInsets.only(bottom: 16), children: [for (final e in _rows) wide ? _wideRow(e) : _narrowRow(e)]),
                        ),
                      if (_loading) const Positioned(left: 0, right: 0, top: 0, child: LinearProgressIndicator(minHeight: 2)),
                    ]),
            ),
            PagerBar(
              total: _total,
              pageSize: _pageSize,
              page: PagerBar.clampPage(_page, _total, _pageSize),
              itemsLabel: 'Entregas',
              sizes: const [10, 20, 50, 100],
              onPageSizeChanged: (v) {
                _pageSize = v;
                _filtersChanged();
              },
              onPageChanged: (p) {
                _page = p;
                _load();
              },
            ),
          ]),
        ),
      ),
    );
  }
}
