import 'package:flutter/material.dart';
import 'fleet_expenses_screen.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../models/product.dart';
import '../providers/inventory_provider.dart';
import '../services/supabase_service.dart';
import '../widgets/approve_code_dialog.dart';

final _n2 = NumberFormat('#,##0.00', 'es');

const _reasons = <String, String>{
  'deterioro': 'Deterioro o producto dañado',
  'vencido': 'Producto vencido',
  'perdida': 'Pérdida o robo',
  'consumo': 'Consumo interno',
  'conteo': 'Diferencia de conteo',
  'error_factura': 'Error de facturación o de carga',
  'proveedor': 'Devolución al proveedor',
  'otro': 'Otro motivo',
};

final _trailingPresentation = RegExp(r'\s*\d*[xX]\s*\d+\s*$');

/// Existencia del Almacén Principal como se ve ahí: en cajas si el producto se vende por caja
/// (siempre debería ser un número entero de cajas), en unidades si no.
String _stockLabel(Product p) => p.unitsPerBox > 1 ? '${p.quantity ~/ p.unitsPerBox} cajas' : '${p.quantity} unidades';

/// Nombre a mostrar en el historial: si la línea se descargó o cargó en cajas o en unidades sueltas, la
/// presentación pegada al nombre del producto (ej. "...CAJA 1X12") se reemplaza por la de esa línea en
/// particular ("X12" o "X1"), igual que en facturas y devoluciones.
String _lineName(Map a) {
  final name = '${a['product_name'] ?? ''}';
  final mode = a['mode'] as String?;
  final box = (a['box_units'] as num?)?.toInt();
  if (mode == null || box == null || box <= 1) return name;
  final suffix = mode == 'caja' ? 'X$box' : 'X1';
  if (!_trailingPresentation.hasMatch(name)) return '$name $suffix';
  return '${name.replaceFirst(_trailingPresentation, '').trimRight()} $suffix';
}

/// Cantidad y existencia antes/después del historial, en cajas si la línea fue por caja, en unidades
/// sueltas si fue por unidad (líneas viejas, sin modo guardado, se quedan como siempre: en unidades).
({String change, String range}) _histAmounts(Map l) {
  final box = (l['box_units'] as num?)?.toInt();
  final mode = l['mode'] as String?;
  final change = (l['qty_change'] as num).toInt();
  final before = (l['qty_before'] as num).toInt();
  final after = (l['qty_after'] as num).toInt();
  if (mode == 'caja' && box != null && box > 1) {
    final c = change ~/ box;
    return (change: '${c > 0 ? '+' : ''}$c cajas', range: '${before ~/ box} → ${after ~/ box} cajas');
  }
  if (mode == 'unidad') {
    return (change: '${change > 0 ? '+' : ''}$change unidades', range: '$before → $after unidades');
  }
  return (change: '${change > 0 ? '+' : ''}$change', range: '$before → $after');
}

class _Line {
  Product? product;
  bool load = false; // false: descarga (sale del inventario) · true: carga (entra)
  String mode = 'caja'; // 'caja' | 'unidad' -- solo aplica si el producto se vende por caja
  final qty = TextEditingController();
  int get q => int.tryParse(qty.text.trim()) ?? 0;
  bool get sellsByBox => (product?.unitsPerBox ?? 1) > 1;

  /// Lo que de verdad se mueve: unidades que salen/entran del Almacén Principal, y unidades buenas
  /// que de paso entran (o salen) del Mostrario -- para que el Almacén Principal nunca quede con cajas
  /// incompletas ("huérfanas").
  ({int almacen, int mostrario}) effect() {
    final p = product;
    if (p == null || q <= 0) return (almacen: 0, mostrario: 0);
    final box = p.unitsPerBox;
    if (!sellsByBox || mode == 'caja') {
      final units = (sellsByBox ? q * box : q) * (load ? 1 : -1);
      return (almacen: units, mostrario: 0);
    }
    // mode == 'unidad' en un producto que se vende por caja: el Almacén Principal solo mueve cajas completas.
    if (load) return (almacen: 0, mostrario: q);
    final boxes = (q / box).ceil();
    return (almacen: -(boxes * box), mostrario: boxes * box - q);
  }
}

/// Ajustes de inventario: sacar productos (deterioro, pérdida…), cargarlos o cambiar un producto por otro.
/// Solo un administrador lo realiza; los demás necesitan que un administrador lo autorice con su código. Siempre lleva su razón.
class InventoryAdjustmentsScreen extends StatefulWidget {
  final Product? initialProduct;
  const InventoryAdjustmentsScreen({super.key, this.initialProduct});

  @override
  State<InventoryAdjustmentsScreen> createState() => _InventoryAdjustmentsScreenState();
}

class _InventoryAdjustmentsScreenState extends State<InventoryAdjustmentsScreen> with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(length: 2, vsync: this);
  String _mode = '...'; // admin · codigo · ninguno
  String _kind = 'ajuste';
  String? _reason;
  int? _truck; // consumo interno de un camión
  String _expenseType = 'Aceite y filtros';
  List<Map<String, dynamic>> _trucks = [];
  final _note = TextEditingController();
  final List<_Line> _lines = [];
  final _out = _Line(); // cambio: el que sale
  final _inn = _Line(); // cambio: el que entra
  bool _saving = false;
  String? _error;
  List<Map<String, dynamic>> _history = [];
  bool _loadingHistory = true;
  final _search = TextEditingController();
  int _historyTick = 0;

  @override
  void initState() {
    super.initState();
    SupabaseService.getFleetTrucks().then((t) {
      if (mounted) setState(() => _trucks = t);
    }).catchError((_) {});
    final l = _Line()..product = widget.initialProduct;
    _lines.add(l);
    _out.product = widget.initialProduct;
    _inn.load = true;
    SupabaseService.getAdjustMode().then((m) {
      if (mounted) setState(() => _mode = m);
    });
    _loadHistory();
  }

  @override
  void dispose() {
    _tabs.dispose();
    _note.dispose();
    _search.dispose();
    super.dispose();
  }

  Future<void> _loadHistory() async {
    setState(() => _loadingHistory = true);
    try {
      final h = await SupabaseService.getInventoryAdjustments();
      if (mounted) setState(() => _history = h);
    } catch (_) {}
    if (mounted) setState(() => _loadingHistory = false);
  }

  Future<Product?> _pick(BuildContext context, {Product? current}) async {
    final products = context.read<InventoryProvider>().products.where((p) => p.active).toList();
    final q = TextEditingController();
    return showDialog<Product>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setD) {
        final t = q.text.trim().toLowerCase();
        final list = [
          for (final p in products)
            if (t.isEmpty || '${p.name} ${p.sku} ${p.marca}'.toLowerCase().contains(t)) p
        ];
        return AlertDialog(
          title: const Text('Elegir producto'),
          content: SizedBox(
            width: 460,
            height: 440,
            child: Column(children: [
              TextField(controller: q, autofocus: true, onChanged: (_) => setD(() {}), decoration: const InputDecoration(prefixIcon: Icon(Icons.search_rounded), hintText: 'Buscar por nombre o código', isDense: true, border: OutlineInputBorder())),
              const SizedBox(height: 8),
              Expanded(
                child: ListView.builder(
                  itemCount: list.length > 80 ? 80 : list.length,
                  itemBuilder: (_, i) => ListTile(
                    dense: true,
                    title: Text(list[i].name, maxLines: 2, overflow: TextOverflow.ellipsis),
                    subtitle: Text('${list[i].sku} · existencia ${_stockLabel(list[i])}'),
                    onTap: () => Navigator.pop(ctx, list[i]),
                  ),
                ),
              ),
            ]),
          ),
          actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar'))],
        );
      }),
    );
  }

  /// Líneas con cantidad con signo (descarga negativa, carga positiva). El "cambio" de producto siempre
  /// se mueve en unidades del Almacén Principal, tal como antes; un "ajuste" en un producto que se vende
  /// por caja también dice si la cantidad escrita es en cajas o en unidades sueltas.
  List<Map<String, dynamic>>? _buildLines() {
    final src = _kind == 'cambio' ? [_out, _inn] : _lines;
    final out = <Map<String, dynamic>>[];
    for (final l in src) {
      if (l.product == null || l.q <= 0) {
        setState(() => _error = _kind == 'cambio' ? 'Elige el producto que sale y el que entra, con su cantidad.' : 'Cada línea necesita un producto y una cantidad mayor que cero.');
        return null;
      }
      final almacenChange = _kind == 'cambio' ? (identical(l, _out) ? -l.q : l.q) : l.effect().almacen;
      if (almacenChange < 0 && -almacenChange > l.product!.quantity) {
        setState(() => _error = 'No hay existencia suficiente de ${l.product!.name} (hay ${_stockLabel(l.product!)}).');
        return null;
      }
      out.add({
        'product_id': l.product!.id,
        'qty': _kind == 'cambio' ? (identical(l, _out) ? -l.q : l.q) : (l.load ? l.q : -l.q),
        if (_kind == 'ajuste' && l.sellsByBox) 'mode': l.mode,
      });
    }
    if (_kind == 'cambio' && out[0]['product_id'] == out[1]['product_id']) {
      setState(() => _error = 'El producto que sale y el que entra deben ser distintos.');
      return null;
    }
    return out;
  }

  double get _impact {
    final src = _kind == 'cambio' ? [_out, _inn] : _lines;
    var v = 0.0;
    for (final l in src) {
      if (l.product == null) continue;
      if (_kind == 'cambio') {
        final signed = identical(l, _out) ? -l.q : l.q;
        v += signed * l.product!.averageCost;
      } else {
        final eff = l.effect();
        v += (eff.almacen + eff.mostrario) * l.product!.averageCost;
      }
    }
    return v;
  }

  Future<void> _submit() async {
    setState(() => _error = null);
    if (_reason == null) return setState(() => _error = 'Elige el motivo del ajuste.');
    if ((_reason == 'otro' || _reason == 'error_factura') && _note.text.trim().isEmpty) return setState(() => _error = 'Escribe la razón o causa del ajuste.');
    final lines = _buildLines();
    if (lines == null) return;
    setState(() => _saving = true);
    try {
      String? codeId;
      final ref = 'ajuste_${DateTime.now().microsecondsSinceEpoch}';
      if (_mode != 'admin') {
        final approvers = await SupabaseService.getAjusteApprovers();
        if (approvers.isEmpty) {
          setState(() {
            _saving = false;
            _error = 'No hay otro administrador disponible para autorizar este ajuste.';
          });
          return;
        }
        if (!mounted) return;
        final names = [for (final l in (_kind == 'cambio' ? [_out, _inn] : _lines)) '${l.product!.name} (${(_kind == 'cambio' ? identical(l, _out) : !l.load) ? '-' : '+'}${l.q})'];
        codeId = await showDialog<String>(
          context: context,
          barrierDismissible: false,
          builder: (_) => ApproveCodeDialog(
            isAjuste: true,
            approvers: approvers,
            payload: {'kind': 'ajuste', 'ref': ref},
            summary: {'what': _kind == 'cambio' ? 'Cambio de producto' : 'Ajuste de inventario', 'items': names.join(', '), 'reason': '${_reasons[_reason]}${_note.text.trim().isEmpty ? '' : ' · ${_note.text.trim()}'}'},
            headline: '${_kind == 'cambio' ? 'Cambio de producto' : 'Ajuste de inventario'}\n${names.join(', ')}\n${_reasons[_reason]}',
          ),
        );
        if (codeId == null) {
          setState(() => _saving = false);
          return;
        }
      }
      await SupabaseService.createInventoryAdjustment(kind: _kind, reasonCode: _reason!, reason: _note.text.trim(), lines: lines, codeId: codeId, ref: codeId == null ? null : ref, truckId: _reason == 'consumo' ? _truck : null, expenseType: (_reason == 'consumo' && _truck != null) ? _expenseType : null);
      if (!mounted) return;
      await context.read<InventoryProvider>().loadProducts();
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Ajuste registrado')));
      if (widget.initialProduct != null) {
        Navigator.pop(context, true);
        return;
      }
      setState(() {
        _saving = false;
        _reason = null;
        _truck = null;
        _note.clear();
        _lines
          ..clear()
          ..add(_Line());
        _out.product = null;
        _out.qty.clear();
        _inn.product = null;
        _inn.qty.clear();
        _historyTick++;
      });
      _loadHistory();
      _tabs.animateTo(1);
    } catch (e) {
      if (!mounted) return;
      final t = '$e';
      setState(() {
        _saving = false;
        _error = t.contains('message: ') ? t.split('message: ').last.split(', code').first : 'No se pudo registrar el ajuste.';
      });
    }
  }

  Widget _productBtn(_Line l, {String hint = 'Elegir producto'}) => OutlinedButton.icon(
        onPressed: () async {
          final p = await _pick(context, current: l.product);
          if (p != null) setState(() => l.product = p);
        },
        icon: const Icon(Icons.inventory_2_outlined, size: 18),
        label: Align(
          alignment: Alignment.centerLeft,
          child: Text(l.product == null ? hint : '${l.product!.name}  ·  existencia ${_stockLabel(l.product!)}', maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
        style: OutlinedButton.styleFrom(alignment: Alignment.centerLeft, minimumSize: const Size.fromHeight(44)),
      );

  Widget _qtyField(_Line l, String label) => SizedBox(
        width: 120,
        child: TextField(
          controller: l.qty,
          keyboardType: TextInputType.number,
          onChanged: (_) => setState(() => _error = null),
          decoration: InputDecoration(labelText: label, isDense: true, border: const OutlineInputBorder()),
        ),
      );

  Widget _afterText(_Line l, bool load) {
    if (l.product == null || l.q <= 0) return const SizedBox.shrink();
    final cs = Theme.of(context).colorScheme;
    if (_kind == 'cambio') {
      final after = l.product!.quantity + (load ? l.q : -l.q);
      return Padding(
        padding: const EdgeInsets.only(top: 2, left: 2),
        child: Text('Quedará en $after', style: TextStyle(fontSize: 12, color: after < 0 ? cs.error : cs.onSurfaceVariant)),
      );
    }
    final eff = l.effect();
    final after = l.product!.quantity + eff.almacen;
    final p = l.product!;
    final afterLabel = p.unitsPerBox > 1 ? '${after ~/ p.unitsPerBox} cajas' : '$after unidades';
    return Padding(
      padding: const EdgeInsets.only(top: 2, left: 2),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Quedará en $afterLabel', style: TextStyle(fontSize: 12, color: after < 0 ? cs.error : cs.onSurfaceVariant)),
        if (eff.mostrario != 0)
          Text(
            load ? 'Entran ${eff.mostrario} unidades sueltas directo al Mostrario (no abre caja en el Almacén)' : 'De la caja abierta, ${eff.mostrario} unidades buenas pasan al Mostrario',
            style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: cs.tertiary),
          ),
      ]),
    );
  }

  Widget _form(ColorScheme cs) {
    if (_mode == '...') return const Center(child: CircularProgressIndicator());
    if (_mode == 'ninguno') return const Center(child: Padding(padding: EdgeInsets.all(24), child: Text('Tu usuario no puede hacer ajustes de inventario.')));
    return ListView(padding: const EdgeInsets.all(16), children: [
      Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (_mode == 'codigo')
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                margin: const EdgeInsets.only(bottom: 12),
                decoration: BoxDecoration(color: cs.tertiaryContainer.withAlpha(140), borderRadius: BorderRadius.circular(10)),
                child: const Row(children: [
                  Icon(Icons.verified_user_outlined),
                  SizedBox(width: 10),
                  Expanded(child: Text('Un administrador debe autorizar este ajuste: al registrarlo le llegará un código por correo y te lo dará.', style: TextStyle(fontSize: 13))),
                ]),
              ),
            SegmentedButton<String>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: 'ajuste', label: Text('Descargar o cargar'), icon: Icon(Icons.tune_rounded, size: 18)),
                ButtonSegment(value: 'cambio', label: Text('Cambiar un producto por otro'), icon: Icon(Icons.swap_horiz_rounded, size: 18)),
              ],
              selected: {_kind},
              onSelectionChanged: (s) => setState(() {
                _kind = s.first;
                _error = null;
              }),
            ),
            const SizedBox(height: 14),
            if (_kind == 'cambio') ...[
              const Text('Sale del inventario (se descarga)', style: TextStyle(fontWeight: FontWeight.w800)),
              const SizedBox(height: 6),
              Row(children: [Expanded(child: _productBtn(_out, hint: 'Producto que sale')), const SizedBox(width: 10), _qtyField(_out, 'Cantidad')]),
              _afterText(_out, false),
              const SizedBox(height: 14),
              const Text('Entra al inventario (se carga)', style: TextStyle(fontWeight: FontWeight.w800)),
              const SizedBox(height: 6),
              Row(children: [Expanded(child: _productBtn(_inn, hint: 'Producto que entra')), const SizedBox(width: 10), _qtyField(_inn, 'Cantidad')]),
              _afterText(_inn, true),
              const SizedBox(height: 6),
              Text('Úsalo cuando se descargó o facturó un producto por error y debe quedar el otro (y al revés).', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
            ] else ...[
              for (var i = 0; i < _lines.length; i++)
                Container(
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(border: Border.all(color: cs.outlineVariant.withAlpha(150)), borderRadius: BorderRadius.circular(12)),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      Expanded(child: _productBtn(_lines[i])),
                      if (_lines.length > 1) IconButton(tooltip: 'Quitar', onPressed: () => setState(() => _lines.removeAt(i)), icon: const Icon(Icons.close_rounded)),
                    ]),
                    const SizedBox(height: 8),
                    Wrap(spacing: 10, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                      SegmentedButton<bool>(
                        showSelectedIcon: false,
                        segments: const [ButtonSegment(value: false, label: Text('Descargar')), ButtonSegment(value: true, label: Text('Cargar'))],
                        selected: {_lines[i].load},
                        onSelectionChanged: (s) => setState(() => _lines[i].load = s.first),
                      ),
                      if (_lines[i].sellsByBox)
                        SegmentedButton<String>(
                          showSelectedIcon: false,
                          segments: const [
                            ButtonSegment(value: 'caja', label: Text('Cajas')),
                            ButtonSegment(value: 'unidad', label: Text('Unidades sueltas')),
                          ],
                          selected: {_lines[i].mode},
                          onSelectionChanged: (s) => setState(() {
                            _lines[i].mode = s.first;
                            _error = null;
                          }),
                        ),
                      _qtyField(_lines[i], _lines[i].sellsByBox ? (_lines[i].mode == 'caja' ? 'Cajas' : 'Unidades sueltas') : 'Unidades'),
                    ]),
                    _afterText(_lines[i], _lines[i].load),
                  ]),
                ),
              TextButton.icon(onPressed: () => setState(() => _lines.add(_Line())), icon: const Icon(Icons.add_rounded), label: const Text('Agregar otro producto')),
            ],
            const SizedBox(height: 14),
            DropdownButtonFormField<String>(
              initialValue: _reason,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Motivo *', border: OutlineInputBorder(), isDense: true),
              items: [for (final e in _reasons.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
              onChanged: (v) => setState(() {
                _reason = v;
                _error = null;
              }),
            ),
            if (_reason == 'consumo' && _trucks.isNotEmpty) ...[
              const SizedBox(height: 10),
              Row(children: [
                Expanded(
                  child: DropdownButtonFormField<int?>(
                    initialValue: _truck,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Camión que lo consume', border: OutlineInputBorder(), isDense: true),
                    items: [const DropdownMenuItem<int?>(value: null, child: Text('Ninguno (consumo general)')), for (final t in _trucks) DropdownMenuItem<int?>(value: (t['id'] as num).toInt(), child: Text('${t['name']}'))],
                    onChanged: (v) => setState(() => _truck = v),
                  ),
                ),
                if (_truck != null) ...[
                  const SizedBox(width: 10),
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      initialValue: _expenseType,
                      isExpanded: true,
                      decoration: const InputDecoration(labelText: 'Tipo de gasto', border: OutlineInputBorder(), isDense: true),
                      items: [for (final t in kFleetExpenseTypes) DropdownMenuItem(value: t, child: Text(t))],
                      onChanged: (v) => setState(() => _expenseType = v ?? _expenseType),
                    ),
                  ),
                ],
              ]),
              const SizedBox(height: 4),
              Text('El costo va a la cuenta de gastos de flota y no a mermas.', style: TextStyle(fontSize: 11.5, color: Theme.of(context).colorScheme.onSurfaceVariant)),
            ],
            const SizedBox(height: 10),
            TextField(
              controller: _note,
              maxLines: 2,
              onChanged: (_) => setState(() => _error = null),
              decoration: InputDecoration(
                labelText: (_reason == 'otro' || _reason == 'error_factura') ? 'Razón o causa *' : 'Razón o causa (detalle)',
                helperText: 'Queda registrada en el historial junto con quién lo hizo y quién lo autorizó.',
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 10),
            Text('Efecto en el valor del inventario (a costo promedio): ${_impact >= 0 ? '+' : '−'}\$${_n2.format(_impact.abs())}', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: cs.onSurfaceVariant)),
            if (_error != null) Padding(padding: const EdgeInsets.only(top: 10), child: Text(_error!, style: TextStyle(color: cs.error, fontWeight: FontWeight.w600))),
            const SizedBox(height: 14),
            FilledButton.icon(
              onPressed: _saving ? null : _submit,
              icon: _saving ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.check_rounded),
              label: Text(_mode == 'admin' ? 'Registrar ajuste' : 'Registrar con autorización'),
            ),
          ]),
        ),
      ),
    ]);
  }

  Widget _historyTab(ColorScheme cs) {
    if (_loadingHistory) return const Center(child: CircularProgressIndicator());
    final q = _search.text.trim().toLowerCase();
    final list = [
      for (final a in _history)
        if (q.isEmpty ||
            '${a['reason_label']} ${a['reason_text'] ?? ''} ${a['created_by_name'] ?? ''} ${(a['inventory_adjustment_lines'] as List? ?? const []).map((l) => '${l['product_name']} ${l['product_sku']}').join(' ')}'.toLowerCase().contains(q))
          a
    ];
    return ListView(key: ValueKey(_historyTick), padding: const EdgeInsets.all(16), children: [
      Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 820),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            TextField(controller: _search, onChanged: (_) => setState(() {}), decoration: const InputDecoration(prefixIcon: Icon(Icons.search_rounded), hintText: 'Buscar por producto, motivo o persona', isDense: true, border: OutlineInputBorder())),
            const SizedBox(height: 10),
            if (list.isEmpty) Padding(padding: const EdgeInsets.all(24), child: Center(child: Text('Todavía no hay ajustes.', style: TextStyle(color: cs.onSurfaceVariant)))),
            for (final a in list)
              Card(
                margin: const EdgeInsets.only(bottom: 8),
                elevation: 0,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: BorderSide(color: cs.outlineVariant.withAlpha(150))),
                child: ExpansionTile(
                  shape: const Border(),
                  title: Text('Ajuste N° ${(a['adj_number'] as num).toInt().toString().padLeft(4, '0')} · ${a['reason_label']}', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
                  subtitle: Text(
                      '${DateFormat('dd/MM/yyyy hh:mm a', 'es').format(DateTime.parse('${a['created_at']}').toLocal())} · ${a['kind'] == 'cambio' ? 'Cambio de producto' : 'Ajuste'} · ${a['created_by_name'] ?? ''}${(a['approved_by_name'] ?? '').toString().isNotEmpty ? ' · autorizó ${a['approved_by_name']}' : ''}',
                      style: const TextStyle(fontSize: 12)),
                  childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  expandedCrossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if ((a['reason_text'] ?? '').toString().isNotEmpty) Padding(padding: const EdgeInsets.only(bottom: 6), child: Text('Razón: ${a['reason_text']}', style: const TextStyle(fontSize: 13))),
                    for (final l in (a['inventory_adjustment_lines'] as List? ?? const []))
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Builder(builder: (_) {
                            final amt = _histAmounts(l);
                            return Row(children: [
                              Expanded(child: Text('${l['product_sku'] ?? ''}  ${_lineName(l)}', style: const TextStyle(fontSize: 13))),
                              Text(amt.change, style: TextStyle(fontWeight: FontWeight.w800, color: (l['qty_change'] as num) > 0 ? Colors.green.shade700 : cs.error)),
                              const SizedBox(width: 10),
                              Text(amt.range, style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                            ]);
                          }),
                          if (((l['mostrario_units'] as num?) ?? 0) != 0)
                            Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Text(
                                (l['qty_change'] as num) < 0 ? 'De la caja abierta, ${l['mostrario_units']} unidades buenas pasaron al Mostrario' : '${l['mostrario_units']} unidades entraron directo al Mostrario',
                                style: TextStyle(fontSize: 11.5, color: cs.tertiary),
                              ),
                            ),
                        ]),
                      ),
                  ],
                ),
              ),
          ]),
        ),
      ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Ajustes de inventario'),
        bottom: TabBar(controller: _tabs, tabs: const [Tab(text: 'Nuevo ajuste'), Tab(text: 'Historial de ajustes')]),
      ),
      body: TabBarView(controller: _tabs, children: [_form(cs), _historyTab(cs)]),
    );
  }
}
