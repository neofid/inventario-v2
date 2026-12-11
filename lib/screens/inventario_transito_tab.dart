import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../providers/inventory_provider.dart';
import '../services/supabase_service.dart';

final _n0 = NumberFormat('#,##0', 'es');
final _n2 = NumberFormat('#,##0.00', 'es');
String _usd(double v) => '\$${_n2.format(v)}';
String _err(Object e) => '$e'.replaceAll('PostgrestException(message: ', '').replaceAll(RegExp(r', code:.*'), '').replaceAll('Exception: ', '');

const _statusLabel = {'prefactura': 'Pre-factura', 'facturada': 'Facturada', 'en_transito': 'En tránsito'};

/// Un producto con lo que viene en camino, separado en pre-factura y confirmadas, y las facturas (importaciones) de donde viene.
class _Prod {
  _Prod(this.key, this.sku, this.name, this.box);
  final String key;
  final String sku;
  final String name;
  final int box;
  int preQty = 0;
  double preUsd = 0;
  int confQty = 0;
  double confUsd = 0;
  final List<Map<String, dynamic>> lines = [];
  int get totalQty => preQty + confQty;
  double get totalUsd => preUsd + confUsd;
}

/// Inventario → En tránsito: lo que viene en importaciones que todavía no llegan. «En pre-factura» (importaciones en prefactura) y
/// «Confirmadas» (facturadas y en tránsito). Un producto puede venir en varias facturas: al abrir su fila se ve cada una.
class InventarioTransitoTab extends StatefulWidget {
  const InventarioTransitoTab({super.key});
  @override
  State<InventarioTransitoTab> createState() => _InventarioTransitoTabState();
}

class _InventarioTransitoTabState extends State<InventarioTransitoTab> with AutomaticKeepAliveClientMixin {
  List<Map<String, dynamic>> _rows = [];
  Map<int, int> _mos = {};
  bool _loading = true;
  String? _error;
  final _search = TextEditingController();
  String _filtro = 'todas'; // todas | pre | conf
  final Set<String> _abiertos = {};
  bool _verFacturas = false;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final r = await SupabaseService.getInventarioEnTransito();
      Map<int, int> mos = {};
      try {
        final m = await SupabaseService.getMostrario();
        mos = {for (final x in m) (x['product_id'] as num).toInt(): (x['mostrario'] as num?)?.toInt() ?? 0};
      } catch (_) {}
      if (!mounted) return;
      setState(() {
        _rows = r;
        _mos = mos;
        _loading = false;
        _error = null;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = _err(e);
          _loading = false;
        });
      }
    }
  }

  bool _esPre(Map<String, dynamic> r) => r['status'] == 'prefactura';

  List<_Prod> get _productos {
    final map = <String, _Prod>{};
    for (final r in _rows) {
      final id = (r['product_id'] as num?)?.toInt();
      final sku = '${r['sku'] ?? ''}';
      final key = id != null ? 'p$id' : 's$sku';
      final p = map.putIfAbsent(key, () => _Prod(key, sku, '${r['product_name'] ?? ''}', ((r['units_per_box'] as num?) ?? 1).toInt()));
      final q = ((r['quantity'] as num?) ?? 0).toInt();
      // monto con costo + gastos de importación (si ya los tiene cargados); si no, es el costo de factura
      final usd = q * ((r['landed_unit_cost'] as num?) ?? (r['unit_cost'] as num?) ?? 0).toDouble();
      if (_esPre(r)) {
        p.preQty += q;
        p.preUsd += usd;
      } else {
        p.confQty += q;
        p.confUsd += usd;
      }
      p.lines.add(r);
    }
    final q = _search.text.trim().toLowerCase();
    final l = map.values.where((p) {
      if (_filtro == 'pre' && p.preQty == 0) return false;
      if (_filtro == 'conf' && p.confQty == 0) return false;
      if (q.isNotEmpty && !p.sku.toLowerCase().contains(q) && !p.name.toLowerCase().contains(q)) return false;
      return true;
    }).toList()
      ..sort((a, b) => a.sku.toLowerCase().compareTo(b.sku.toLowerCase()));
    return l;
  }

  /// Unidades → cajas si el producto viene en cajas.
  String _cant(int qty, int box) => box > 1 ? _n0.format(qty / box) : _n0.format(qty);

  /// «120 cajas» si el producto viene en cajas; «40 unidades» si se maneja por unidad.
  String _cantTxt(int qty, int box) => '${_cant(qty, box)} ${box > 1 ? 'caja${(qty / box) == 1 ? '' : 's'}' : 'unidad${qty == 1 ? '' : 'es'}'}';

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final cs = Theme.of(context).colorScheme;
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) return Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(_error!, style: TextStyle(color: cs.error))));
    final prods = _productos;
    final inv = Provider.of<InventoryProvider>(context);
    // totales de todo lo que viene en camino (sin los filtros de la lista)
    var preQty = 0, confQty = 0;
    var preUsd = 0.0, confUsd = 0.0;
    final porFactura = <int, Map<String, dynamic>>{};
    for (final r in _rows) {
      final q = ((r['quantity'] as num?) ?? 0).toInt();
      // monto con costo + gastos de importación (si ya los tiene cargados); si no, es el costo de factura
      final usd = q * ((r['landed_unit_cost'] as num?) ?? (r['unit_cost'] as num?) ?? 0).toDouble();
      if (_esPre(r)) {
        preQty += q;
        preUsd += usd;
      } else {
        confQty += q;
        confUsd += usd;
      }
      final id = (r['import_id'] as num).toInt();
      final f = porFactura.putIfAbsent(id, () => {'r': r, 'qty': 0, 'usd': 0.0, 'items': 0});
      f['qty'] = (f['qty'] as int) + q;
      f['usd'] = (f['usd'] as double) + usd;
      f['items'] = (f['items'] as int) + 1;
    }
    var exQty = 0;
    var exUsd = 0.0;
    for (final p in inv.products) {
      final u = p.quantity + (_mos[p.id] ?? 0);
      exQty += u;
      exUsd += u * p.averageCost;
    }
    final transitoUsd = preUsd + confUsd;
    return LayoutBuilder(builder: (context, box) {
      final wide = box.maxWidth >= 760;
      return Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Wrap(spacing: 10, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
            SizedBox(
              width: wide ? 320 : box.maxWidth - 32,
              child: TextField(
                controller: _search,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  isDense: true,
                  prefixIcon: const Icon(Icons.search_rounded, size: 20),
                  hintText: 'Buscar por código o nombre…',
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                  suffixIcon: _search.text.isEmpty ? null : IconButton(icon: const Icon(Icons.close_rounded, size: 18), onPressed: () => setState(() => _search.clear())),
                ),
              ),
            ),
            for (final (k, label) in const [('todas', 'Todas'), ('pre', 'En pre-factura'), ('conf', 'Confirmadas')])
              ChoiceChip(label: Text(label), selected: _filtro == k, onSelected: (_) => setState(() => _filtro = k)),
            IconButton(tooltip: 'Actualizar', onPressed: () {
              setState(() => _loading = true);
              _load();
            }, icon: const Icon(Icons.refresh_rounded)),
          ]),
        ),
        if (wide)
          Container(
            margin: const EdgeInsets.fromLTRB(16, 4, 16, 0),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(color: cs.surfaceContainerHighest.withAlpha(120), borderRadius: BorderRadius.circular(10)),
            child: const Row(children: [
              SizedBox(width: 90, child: Text('SKU', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13))),
              Expanded(flex: 5, child: Text('Producto', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13))),
              Expanded(flex: 2, child: Text('En pre-factura', textAlign: TextAlign.right, style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13))),
              Expanded(flex: 2, child: Text('Confirmadas', textAlign: TextAlign.right, style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13))),
              Expanded(flex: 2, child: Text('Total', textAlign: TextAlign.right, style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13))),
              SizedBox(width: 36),
            ]),
          ),
        Expanded(
          child: RefreshIndicator(
            onRefresh: _load,
            child: prods.isEmpty
                ? ListView(children: [
                    const SizedBox(height: 80),
                    Center(child: Text(_rows.isEmpty ? 'No hay mercancía en camino: ninguna importación está en pre-factura, facturada o en tránsito.' : 'Ningún producto coincide con el filtro.', style: TextStyle(color: cs.onSurfaceVariant))),
                  ])
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                    itemCount: prods.length,
                    itemBuilder: (_, i) => _fila(prods[i], wide, cs),
                  ),
          ),
        ),
        _resumen(cs, preQty, preUsd, confQty, confUsd, transitoUsd, exQty, exUsd, porFactura),
      ]);
    });
  }

  // cerrada: solo el número (sin «cajas»/«unidades» ni el monto; eso se ve al desplegar).
  Widget _celda(int qty, double usd, int boxN, ColorScheme cs, {bool bold = false}) {
    if (qty == 0) return Text('—', textAlign: TextAlign.right, style: TextStyle(color: cs.outline));
    return Tooltip(message: _cantTxt(qty, boxN), child: Text(_cant(qty, boxN), textAlign: TextAlign.right, style: TextStyle(fontWeight: bold ? FontWeight.w900 : FontWeight.w800, fontSize: 13.5)));
  }

  Widget _fila(_Prod p, bool wide, ColorScheme cs) {
    final abierto = _abiertos.contains(p.key);
    final varias = p.lines.length > 1;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: Theme.of(context).cardColor,
        borderRadius: BorderRadius.circular(10),
        border: Border(left: BorderSide(color: const Color(0xFFEF6C00), width: 4), top: BorderSide(color: cs.outlineVariant.withAlpha(90)), right: BorderSide(color: cs.outlineVariant.withAlpha(90)), bottom: BorderSide(color: cs.outlineVariant.withAlpha(90))),
      ),
      child: Column(children: [
        InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: () => setState(() => abierto ? _abiertos.remove(p.key) : _abiertos.add(p.key)),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: wide
                ? Row(children: [
                    SizedBox(width: 90, child: Text(p.sku, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5))),
                    Expanded(
                      flex: 5,
                      child: Row(children: [
                        Flexible(child: Text(p.name, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600), maxLines: 2, overflow: TextOverflow.ellipsis)),
                        if (varias)
                          Container(
                            margin: const EdgeInsets.only(left: 8),
                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(color: cs.secondaryContainer, borderRadius: BorderRadius.circular(8)),
                            child: Text('${p.lines.length} facturas', style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: cs.onSecondaryContainer)),
                          ),
                      ]),
                    ),
                    Expanded(flex: 2, child: Align(alignment: Alignment.centerRight, child: _celda(p.preQty, p.preUsd, p.box, cs))),
                    Expanded(flex: 2, child: Align(alignment: Alignment.centerRight, child: _celda(p.confQty, p.confUsd, p.box, cs))),
                    // Total: siempre la suma (pre-factura + confirmadas), aunque coincida con una de las dos columnas
                    Expanded(flex: 2, child: Align(alignment: Alignment.centerRight, child: _celda(p.totalQty, p.totalUsd, p.box, cs, bold: true))),
                    SizedBox(width: 36, child: Icon(abierto ? Icons.expand_less_rounded : Icons.expand_more_rounded, color: cs.onSurfaceVariant)),
                  ])
                : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      Expanded(child: Text('${p.sku} · ${p.name}', style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700))),
                      Icon(abierto ? Icons.expand_less_rounded : Icons.expand_more_rounded, color: cs.onSurfaceVariant),
                    ]),
                    const SizedBox(height: 4),
                    Wrap(spacing: 16, runSpacing: 4, children: [
                      Text('Pre-factura: ${p.preQty == 0 ? '—' : '${_cantTxt(p.preQty, p.box)} · ${_usd(p.preUsd)}'}', style: const TextStyle(fontSize: 12)),
                      Text('Confirmadas: ${p.confQty == 0 ? '—' : '${_cantTxt(p.confQty, p.box)} · ${_usd(p.confUsd)}'}', style: const TextStyle(fontSize: 12)),
                      if (varias) Text('${p.lines.length} facturas', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: cs.primary)),
                    ]),
                  ]),
          ),
        ),
        if (abierto)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.fromLTRB(14, 4, 14, 10),
            decoration: BoxDecoration(color: cs.surfaceContainerLow, borderRadius: const BorderRadius.vertical(bottom: Radius.circular(10))),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              for (final r in p.lines)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    // mismas columnas que el encabezado (SKU · Producto · En pre-factura · Confirmadas · Total), para que la cantidad
                    // quede bajo la columna de su estado y el monto bajo "Total"
                    SizedBox(
                      width: 90,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                        decoration: BoxDecoration(color: (_esPre(r) ? Colors.blueGrey : const Color(0xFFEF6C00)).withAlpha(30), borderRadius: BorderRadius.circular(8)),
                        child: Text(_statusLabel['${r['status']}'] ?? '${r['status']}', style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: _esPre(r) ? Colors.blueGrey.shade700 : const Color(0xFFEF6C00))),
                      ),
                    ),
                    Expanded(
                      flex: 5,
                      child: Padding(
                        padding: const EdgeInsets.only(left: 8),
                        child: Text(
                          'Importación #${r['import_id']} · Factura ${r['invoice_number'] ?? 's/n'} · ${r['supplier_name'] ?? ''}'
                          '${r['expected_date'] == null ? '' : ' · llegada estimada ${DateFormat('dd/MM/yyyy').format(DateTime.parse('${r['expected_date']}'))}'}',
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                    ),
                    Expanded(
                      flex: 2,
                      child: Text(_esPre(r) ? _cant(((r['quantity'] as num?) ?? 0).toInt(), p.box) : '—',
                          textAlign: TextAlign.right, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                    ),
                    Expanded(
                      flex: 2,
                      child: Text(_esPre(r) ? '—' : _cant(((r['quantity'] as num?) ?? 0).toInt(), p.box),
                          textAlign: TextAlign.right, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                    ),
                    Expanded(
                      flex: 2,
                      child: Text(_usd(((r['quantity'] as num?) ?? 0).toDouble() * ((r['landed_unit_cost'] as num?) ?? (r['unit_cost'] as num?) ?? 0).toDouble()),
                          textAlign: TextAlign.right, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800)),
                    ),
                    const SizedBox(width: 36),
                  ]),
                ),
              // el total (con monto) solo se ve aquí, al desplegar
              const Divider(height: 14),
              Row(children: [
                const SizedBox(width: 90),
                Expanded(flex: 5, child: Padding(padding: const EdgeInsets.only(left: 8), child: Text('Total', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: cs.onSurfaceVariant)))),
                Expanded(flex: 2, child: Text(p.preQty > 0 ? _cant(p.preQty, p.box) : '—', textAlign: TextAlign.right, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w900))),
                Expanded(flex: 2, child: Text(p.confQty > 0 ? _cant(p.confQty, p.box) : '—', textAlign: TextAlign.right, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w900))),
                Expanded(flex: 2, child: Text(_usd(p.totalUsd), textAlign: TextAlign.right, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w900))),
                const SizedBox(width: 36),
              ]),
            ]),
          ),
      ]),
    );
  }

  Widget _tile(String titulo, String valor, String sub, Color color, ColorScheme cs, {bool destacado = false}) {
    return Container(
      constraints: const BoxConstraints(minWidth: 150),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(color: color.withAlpha(destacado ? 38 : 22), borderRadius: BorderRadius.circular(10), border: Border.all(color: color.withAlpha(destacado ? 150 : 70))),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(titulo, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: color)),
        Text(valor, style: TextStyle(fontSize: destacado ? 17 : 15, fontWeight: FontWeight.w900, color: cs.onSurface)),
        if (sub.isNotEmpty) Text(sub, style: TextStyle(fontSize: 10.5, color: cs.onSurfaceVariant)),
      ]),
    );
  }

  Widget _resumen(ColorScheme cs, int preQty, double preUsd, int confQty, double confUsd, double transitoUsd, int exQty, double exUsd, Map<int, Map<String, dynamic>> porFactura) {
    final facturas = porFactura.values.toList()..sort((a, b) => ((a['r'] as Map)['import_id'] as num).compareTo(((b['r'] as Map)['import_id'] as num)));
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
      decoration: BoxDecoration(color: cs.surface, border: Border(top: BorderSide(color: cs.outlineVariant))),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (facturas.isNotEmpty)
          InkWell(
            onTap: () => setState(() => _verFacturas = !_verFacturas),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(children: [
                Icon(_verFacturas ? Icons.expand_more_rounded : Icons.chevron_right_rounded, size: 20, color: cs.primary),
                Text('Totales por factura (${facturas.length})', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5, color: cs.primary)),
              ]),
            ),
          ),
        if (_verFacturas)
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 150),
            child: SingleChildScrollView(
              child: Column(children: [
                for (final f in facturas)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 3),
                    child: Row(children: [
                      Container(
                        margin: const EdgeInsets.only(right: 8),
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                        decoration: BoxDecoration(color: ((f['r'] as Map)['status'] == 'prefactura' ? Colors.blueGrey : const Color(0xFFEF6C00)).withAlpha(30), borderRadius: BorderRadius.circular(8)),
                        child: Text(_statusLabel['${(f['r'] as Map)['status']}'] ?? '', style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800)),
                      ),
                      Expanded(child: Text('#${(f['r'] as Map)['import_id']} · ${(f['r'] as Map)['invoice_number'] ?? 's/n'} · ${(f['r'] as Map)['supplier_name'] ?? ''}', style: const TextStyle(fontSize: 12), overflow: TextOverflow.ellipsis)),
                      Text('${_n0.format(f['qty'])} u · ${_usd(f['usd'] as double)}', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800)),
                    ]),
                  ),
              ]),
            ),
          ),
        const SizedBox(height: 6),
        Wrap(spacing: 10, runSpacing: 8, alignment: WrapAlignment.center, children: [
          _tile('EN PRE-FACTURA', _usd(preUsd), '', Colors.blueGrey, cs),
          _tile('CONFIRMADAS', _usd(confUsd), '', const Color(0xFFEF6C00), cs),
          _tile('TOTAL EN TRÁNSITO', _usd(transitoUsd), '', Colors.deepPurple, cs),
          _tile('INVENTARIO EN EXISTENCIA', _usd(exUsd), 'a costo', Colors.green.shade700, cs),
          _tile('EXISTENCIA + TRÁNSITO', _usd(exUsd + transitoUsd), '', Colors.indigo, cs, destacado: true),
        ]),
      ]),
    );
  }
}
