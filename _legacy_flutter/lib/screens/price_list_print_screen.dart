import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../providers/currency_provider.dart';
import '../services/import_export_service.dart';
import '../services/supabase_service.dart';
import '../utils/price_list_pdf.dart';

final _money = NumberFormat('#,##0.00', 'es');

/// Imprimir la lista de precios: se elige qué precios (Mayor 1, Mayor 2, Gran mayor, PDV) y qué productos, marcas y categorías van.
class PriceListPrintScreen extends StatefulWidget {
  const PriceListPrintScreen({super.key});

  @override
  State<PriceListPrintScreen> createState() => _PriceListPrintScreenState();
}

class _PriceListPrintScreenState extends State<PriceListPrintScreen> {
  List<Map<String, dynamic>> _all = [];
  bool _loading = true;
  String? _error;

  final Set<String> _lists = {'mayor1', 'mayor2', 'gran', 'pdv'}; // precios a imprimir
  final Set<String> _cats = {}; // vacío = todas
  final Set<String> _brands = {}; // vacío = todas
  final Set<int> _excluded = {}; // productos desmarcados a mano
  final _search = TextEditingController();
  final _title = TextEditingController(text: 'Lista de precios');
  final _note = TextEditingController();
  bool _onlyStock = false;
  bool _group = false; // lista corrida (con columna Categoría)
  bool _showCat = true;
  bool _asc = true;
  bool _showSku = true;
  bool _showMarca = true;
  bool _showPres = true;
  String _order = 'sku'; // name | marca | sku | cat
  bool _optionsOpen = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    _title.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final r = await SupabaseService.getPriceListRows();
      if (!mounted) return;
      setState(() {
        _all = r;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _error = 'No se pudo cargar la lista de productos. Revisa tu conexión.';
        _loading = false;
      });
    }
  }

  String _catOf(Map<String, dynamic> r) {
    final c = '${r['category'] ?? ''}'.trim();
    return c.isEmpty ? 'Sin categoría' : c;
  }

  String _brandOf(Map<String, dynamic> r) => '${r['marca'] ?? ''}'.trim();
  int _id(Map<String, dynamic> r) => (r['id'] as num).toInt();

  List<String> get _catOptions => ({for (final r in _all) _catOf(r)}.toList()..sort());
  List<String> get _brandOptions => ({for (final r in _all) _brandOf(r)}..remove(''))
      .toList()
    ..sort();

  /// Productos que cumplen los filtros (antes de las exclusiones a mano).
  List<Map<String, dynamic>> get _filtered {
    final words = _search.text.trim().toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    final l = [
      for (final r in _all)
        if (r['active'] != false &&
            (_cats.isEmpty || _cats.contains(_catOf(r))) &&
            (_brands.isEmpty || _brands.contains(_brandOf(r))) &&
            (!_onlyStock || ((r['quantity'] as num?) ?? 0) > 0) &&
            words.every((w) => '${r['sku'] ?? ''} ${r['name'] ?? ''} ${r['marca'] ?? ''}'.toLowerCase().contains(w)))
          r,
    ];
    int cmp(Map<String, dynamic> a, Map<String, dynamic> b) {
      final byName = '${a['name']}'.toLowerCase().compareTo('${b['name']}'.toLowerCase());
      final bySku = '${a['sku']}'.toLowerCase().compareTo('${b['sku']}'.toLowerCase());
      int c;
      if (_order == 'sku') {
        c = bySku;
      } else if (_order == 'marca') {
        final m = _brandOf(a).toLowerCase().compareTo(_brandOf(b).toLowerCase());
        c = m != 0 ? m : byName;
      } else if (_order == 'cat') {
        final m = _catOf(a).toLowerCase().compareTo(_catOf(b).toLowerCase());
        c = m != 0 ? m : bySku;
      } else {
        c = byName;
      }
      return _asc ? c : -c;
    }

    l.sort(cmp);
    return l;
  }

  List<Map<String, dynamic>> get _selected => [for (final r in _filtered) if (!_excluded.contains(_id(r))) r];

  PriceListOptions _options(CurrencyProvider cp) => PriceListOptions(
        title: _title.text.trim().isEmpty ? 'Lista de precios' : _title.text.trim(),
        note: _note.text,
        lists: [for (final k in kPrintLists.keys) if (_lists.contains(k)) k],
        groupByCategory: _group,
        showSku: _showSku,
        showMarca: _showMarca,
        showPresentation: _showPres,
        showCategory: _showCat,
        companyName: cp.companyName,
        companyRif: cp.companyRif,
      );

  void _print() {
    final cp = context.read<CurrencyProvider>();
    final rows = _selected;
    if (_lists.isEmpty) return _msg('Elige al menos una lista de precios');
    if (rows.isEmpty) return _msg('No hay productos seleccionados');
    // con el agrupado por categoría, el orden dentro de cada categoría es el elegido; las categorías van A-Z
    final o = _options(cp);
    final sorted = _group ? ([...rows]..sort((a, b) => _catOf(a).compareTo(_catOf(b)))) : rows; // agrupado: categorías A-Z, y dentro el orden elegido
    ImportExportService.showSheet(
      context,
      title: o.title,
      filename: 'lista-de-precios',
      pdf: () => buildPriceListPdf(sorted, o),
      csv: () => buildPriceListCsv(sorted, o),
    );
  }

  void _msg(String t) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t)));

  Widget _multi(String title, List<String> options, Set<String> sel, {String allLabel = 'Todas'}) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(title, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
      const SizedBox(height: 6),
      Wrap(spacing: 6, runSpacing: 0, children: [
        ChoiceChip(label: Text(allLabel, style: const TextStyle(fontSize: 12)), selected: sel.isEmpty, visualDensity: VisualDensity.compact, onSelected: (_) => setState(sel.clear)),
        for (final o in options)
          FilterChip(
            label: Text(o, style: const TextStyle(fontSize: 12)),
            selected: sel.contains(o),
            visualDensity: VisualDensity.compact,
            onSelected: (_) => setState(() => sel.contains(o) ? sel.remove(o) : sel.add(o)),
          ),
      ]),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final filtered = _loading ? <Map<String, dynamic>>[] : _filtered;
    final selected = _loading ? <Map<String, dynamic>>[] : _selected;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Lista de precios'),
        actions: [
          IconButton(tooltip: 'Imprimir / exportar', icon: const Icon(Icons.print_rounded), onPressed: _loading ? null : _print),
        ],
      ),
      bottomNavigationBar: _loading
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
                child: Row(children: [
                  Expanded(
                    child: Text('${selected.length} producto${selected.length == 1 ? '' : 's'} · ${_lists.isEmpty ? 'sin precios elegidos' : [for (final k in kPrintLists.keys) if (_lists.contains(k)) kPrintLists[k]].join(', ')}',
                        style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
                  ),
                  FilledButton.icon(onPressed: _print, icon: const Icon(Icons.print_rounded, size: 18), label: const Text('Imprimir / exportar')),
                ]),
              ),
            ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(child: Text(_error!, style: TextStyle(color: cs.error)))
              : Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 900),
                    child: ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 24), children: [
                      const Text('1. Precios a imprimir', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
                      const SizedBox(height: 6),
                      Wrap(spacing: 6, children: [
                        for (final e in kPrintLists.entries)
                          FilterChip(
                            label: Text(e.value),
                            selected: _lists.contains(e.key),
                            onSelected: (_) => setState(() => _lists.contains(e.key) ? _lists.remove(e.key) : _lists.add(e.key)),
                          ),
                      ]),
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text('Son precios por caja (o por unidad si el producto no viene en cajas). Puedes marcar varias listas: cada una sale en su columna.', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                      ),
                      const SizedBox(height: 16),
                      const Text('2. Qué productos van', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
                      const SizedBox(height: 8),
                      _multi('Categorías', _catOptions, _cats),
                      const SizedBox(height: 10),
                      _multi('Marcas', _brandOptions, _brands, allLabel: 'Todas'),
                      const SizedBox(height: 6),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        value: _onlyStock,
                        onChanged: (v) => setState(() => _onlyStock = v),
                        title: const Text('Solo productos con existencia', style: TextStyle(fontSize: 13.5)),
                      ),
                      const SizedBox(height: 4),
                      Card(
                        elevation: 0,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: BorderSide(color: cs.outlineVariant)),
                        child: ExpansionTile(
                          initiallyExpanded: _optionsOpen,
                          onExpansionChanged: (v) => _optionsOpen = v,
                          shape: const Border(),
                          collapsedShape: const Border(),
                          title: const Text('3. Diseño de la hoja', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
                          subtitle: Text('${_group ? 'Por categoría' : 'Lista corrida'} · orden ${{'name': 'por nombre', 'marca': 'por marca', 'sku': 'por SKU', 'cat': 'por categoría'}[_order]} ${_asc ? 'A-Z' : 'Z-A'}', style: const TextStyle(fontSize: 12)),
                          childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
                          children: [
                            TextField(controller: _title, decoration: const InputDecoration(labelText: 'Título', isDense: true)),
                            const SizedBox(height: 8),
                            TextField(controller: _note, decoration: const InputDecoration(labelText: 'Nota debajo del título (opcional)', hintText: 'Ej: Precios válidos hasta el 30/11', isDense: true)),
                            const SizedBox(height: 8),
                            SwitchListTile(contentPadding: EdgeInsets.zero, dense: true, value: _group, onChanged: (v) => setState(() => _group = v), title: const Text('Separar por categoría', style: TextStyle(fontSize: 13.5))),
                            Row(children: [
                              const Text('Ordenar por ', style: TextStyle(fontSize: 13.5)),
                              const SizedBox(width: 8),
                              DropdownButton<String>(
                                value: _order,
                                isDense: true,
                                items: const [
                                  DropdownMenuItem(value: 'sku', child: Text('SKU')),
                                  DropdownMenuItem(value: 'name', child: Text('Nombre del producto')),
                                  DropdownMenuItem(value: 'marca', child: Text('Marca')),
                                  DropdownMenuItem(value: 'cat', child: Text('Categoría')),
                                ],
                                onChanged: (v) => setState(() => _order = v ?? 'sku'),
                              ),
                              const SizedBox(width: 8),
                              ChoiceChip(label: const Text('A-Z'), selected: _asc, visualDensity: VisualDensity.compact, onSelected: (_) => setState(() => _asc = true)),
                              const SizedBox(width: 6),
                              ChoiceChip(label: const Text('Z-A'), selected: !_asc, visualDensity: VisualDensity.compact, onSelected: (_) => setState(() => _asc = false)),
                            ]),
                            Wrap(spacing: 6, children: [
                              FilterChip(label: const Text('SKU'), selected: _showSku, onSelected: (v) => setState(() => _showSku = v)),
                              FilterChip(label: const Text('Categoría'), selected: _showCat, onSelected: (v) => setState(() => _showCat = v)),
                              FilterChip(label: const Text('Marca'), selected: _showMarca, onSelected: (v) => setState(() => _showMarca = v)),
                              FilterChip(label: const Text('Presentación'), selected: _showPres, onSelected: (v) => setState(() => _showPres = v)),
                            ]),
                          ],
                        ),
                      ),
                      const SizedBox(height: 16),
                      Row(children: [
                        Expanded(child: Text('Productos (${selected.length} de ${filtered.length})', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14))),
                        TextButton(onPressed: () => setState(() => _excluded.removeAll([for (final r in filtered) _id(r)])), child: const Text('Marcar todos')),
                        TextButton(onPressed: () => setState(() => _excluded.addAll([for (final r in filtered) _id(r)])), child: const Text('Desmarcar todos')),
                      ]),
                      TextField(
                        controller: _search,
                        decoration: const InputDecoration(prefixIcon: Icon(Icons.search_rounded), hintText: 'Buscar por nombre, SKU o marca', isDense: true, border: OutlineInputBorder()),
                        onChanged: (_) => setState(() {}),
                      ),
                      const SizedBox(height: 6),
                      if (filtered.isEmpty)
                        Padding(padding: const EdgeInsets.all(24), child: Center(child: Text('No hay productos con esos filtros.', style: TextStyle(color: cs.onSurfaceVariant))))
                      else
                        for (final r in filtered)
                          CheckboxListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            value: !_excluded.contains(_id(r)),
                            onChanged: (v) => setState(() => v == true ? _excluded.remove(_id(r)) : _excluded.add(_id(r))),
                            title: Text('${r['name']}', style: const TextStyle(fontSize: 13.5)),
                            subtitle: Text(
                              '${r['sku'] ?? ''}${_brandOf(r).isEmpty ? '' : ' · ${_brandOf(r)}'} · ${_catOf(r)} · ${[for (final k in kPrintLists.keys) if (_lists.contains(k)) '${kPrintLists[k]} ${priceOf(r, k) == null ? '—' : '\$${_money.format(priceOf(r, k))}'}'].join(' · ')}',
                              style: const TextStyle(fontSize: 11.5),
                            ),
                          ),
                    ]),
                  ),
                ),
    );
  }
}
