import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/supabase_service.dart';
import '../widgets/price_list_picker.dart';
import 'price_list_print_screen.dart';
import '../services/role_session.dart';

double _n(dynamic v) => v is num ? v.toDouble() : (double.tryParse('$v') ?? 0);
double _r2(double v) => (v * 100).roundToDouble() / 100;
String _m(double v) => '\$${v.toStringAsFixed(2)}';

/// Ajuste de precios de venta: Mayor 1 (el precio del producto), Mayor 2, Gran mayor y PDV.
/// Se puede subir o bajar un % a todos los productos visibles o editar uno por uno; nada cambia hasta confirmar.
class PriceAdjustScreen extends StatefulWidget {
  /// Solo para pruebas: productos ya cargados.
  final List<Map<String, dynamic>>? debugProducts;
  const PriceAdjustScreen({super.key, this.debugProducts});

  @override
  State<PriceAdjustScreen> createState() => _PriceAdjustScreenState();
}

class _PriceAdjustScreenState extends State<PriceAdjustScreen> {
  List<Map<String, dynamic>> _all = [];
  final Map<int, TextEditingController> _m1 = {};
  final _search = TextEditingController();
  final _pct = TextEditingController();
  final _p2 = TextEditingController(text: '4.5');
  final _p3 = TextEditingController(text: '1.1');
  final _pdv = TextEditingController(text: '0.7');
  final _pdet = TextEditingController(text: '10');
  /// Qué precios se aplican al guardar: los que no estén marcados se dejan exactamente como están guardados.
  /// "Por deterioro" no va marcado por defecto: solo se toca cuando el administrador lo pide expresamente.
  final Set<String> _apply = {'mayor1', 'mayor2', 'gran', 'pdv'};
  /// No tocar el Mayor 2 de los productos que hoy no tienen descuento (su Mayor 2 es casi igual al Mayor 1, menos de 0,5 %).
  bool _skipFlat = true;
  bool _flatM2(Map<String, dynamic> r) {
    final p = _n(r['price']), m2 = r['price_mayor2'];
    return m2 != null && p > 0 && ((1 - _n(m2) / p) * 100).abs() < 0.5;
  }

  bool _m2Applies(Map<String, dynamic> r) => _apply.contains('mayor2') && !(_skipFlat && _flatM2(r));
  String? _marca;
  String? _categoria;
  String _invoiceList = 'mayor1'; // lista con la que se factura por defecto
  bool _loading = true;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    for (final c in _m1.values) {
      c.dispose();
    }
    _search.dispose();
    _pct.dispose();
    _p2.dispose();
    _p3.dispose();
    _pdv.dispose();
    _pdet.dispose();
    super.dispose();
  }

  Future<void> _setInvoiceList(String key) async {
    if (key == _invoiceList) return;
    if (!await authorizePriceListChange(context, 'Lista de precios predeterminada', key)) return;
    try {
      await SupabaseService.setDefaultPriceList(key);
      if (!mounted) return;
      setState(() => _invoiceList = key);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Ahora se factura con ${kPriceLists[key]} por defecto.')));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No se pudo guardar la lista predeterminada.')));
    }
  }

  Future<void> _load() async {
    try {
      if (widget.debugProducts == null) _invoiceList = await SupabaseService.getDefaultPriceList();
      final rows = widget.debugProducts ?? await SupabaseService.getProductPrices();
      for (final c in _m1.values) {
        c.dispose();
      }
      _m1.clear();
      for (final r in rows) {
        _m1[(r['id'] as num).toInt()] = TextEditingController(text: _n(r['price']).toStringAsFixed(2));
      }
      if (!mounted) return;
      setState(() {
        _all = rows;
        _loading = false;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$e';
      });
    }
  }

  double _num(TextEditingController c, double dflt) => double.tryParse(c.text.replaceAll(',', '.')) ?? dflt;
  double get _pct2 => _num(_p2, 4.5);
  double get _pct3 => _num(_p3, 1.1);
  double get _factor => _num(_pdv, 0.7);
  double get _pctDet => _num(_pdet, 10);

  int _id(Map<String, dynamic> r) => (r['id'] as num).toInt();
  double _mayor1(Map<String, dynamic> r) => double.tryParse(_m1[_id(r)]!.text.replaceAll(',', '.')) ?? 0;
  double _mayor2(Map<String, dynamic> r) => _r2(_mayor1(r) * (1 - _pct2 / 100));
  double _gran(Map<String, dynamic> r) => _pct3 <= 0 ? 0 : _r2(_mayor1(r) / _pct3);
  double _deterioro(Map<String, dynamic> r) => _r2(_mayor1(r) * (1 - _pctDet / 100));
  double _box(Map<String, dynamic> r) => _n(r['units_per_box']) > 1 ? _n(r['units_per_box']) : 1;
  double? _pdvOf(Map<String, dynamic> r) {
    final cost = _n(r['average_cost']);
    return (cost <= 0 || _factor <= 0) ? null : _r2(cost * _box(r) / _factor);
  }

  bool _same(dynamic stored, double? v) => stored == null ? v == null : (v != null && (_n(stored) - v).abs() < 0.005);

  /// Un producto cambia si alguno de sus precios nuevos difiere del guardado.
  bool _changed(Map<String, dynamic> r) {
    if (_mayor1(r) <= 0) return false;
    return (_apply.contains('mayor1') && (_n(r['price']) - _mayor1(r)).abs() >= 0.005) ||
        (_m2Applies(r) && !_same(r['price_mayor2'], _mayor2(r))) ||
        (_apply.contains('gran') && !_same(r['price_gran_mayor'], _gran(r))) ||
        (_apply.contains('pdv') && !_same(r['price_pdv'], _pdvOf(r))) ||
        (_apply.contains('deterioro') && !_same(r['price_deterioro'], _deterioro(r)));
  }

  List<String> get _categorias => ({for (final r in _all) '${r['category'] ?? ''}'.trim()}..remove('')).toList()..sort();

  List<String> get _marcas => ({for (final r in _all) '${r['marca'] ?? ''}'.trim()}..remove('')).toList()..sort();

  List<Map<String, dynamic>> get _visible {
    final q = _search.text.trim().toLowerCase();
    final words = q.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    return [
      for (final r in _all)
        if (r['active'] != false &&
            (_marca == null || '${r['marca'] ?? ''}'.trim() == _marca) &&
            (_categoria == null || '${r['category'] ?? ''}'.trim() == _categoria) &&
            words.every((w) => '${r['sku'] ?? ''} ${r['name'] ?? ''} ${r['marca'] ?? ''}'.toLowerCase().contains(w)))
          r,
    ];
  }

  void _applyPct() {
    final pct = double.tryParse(_pct.text.replaceAll(',', '.'));
    if (pct == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Escribe el porcentaje (por ejemplo 5 para subir 5 % o -3 para bajar 3 %)')));
      return;
    }
    setState(() {
      for (final r in _visible) {
        _m1[_id(r)]!.text = _r2(_n(r['price']) * (1 + pct / 100)).toStringAsFixed(2);
      }
    });
  }

  void _useCurrent() => setState(() {
        for (final r in _visible) {
          _m1[_id(r)]!.text = _n(r['price']).toStringAsFixed(2);
        }
      });

  /// Solo el administrador (o el dueño sin sesión de rol) aplica cambios de precios; el servidor también lo exige.
  bool get _isAdmin => !RoleSession.active || RoleSession.role == 'admin';

  /// Hay un filtro puesto (búsqueda o marca): «Aplicar» solo guarda los productos que se ven, no toda la lista.
  bool get _isFiltered => _search.text.trim().isNotEmpty || _marca != null || _categoria != null;
  List<Map<String, dynamic>> get _scope => _isFiltered ? _visible : _all;

  Future<void> _save() async {
    if (!_isAdmin) return;
    final rows = [for (final r in _scope) if (_changed(r)) r];
    if (rows.isEmpty) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Confirmar precios'),
        content: Text('Se actualizarán los precios de ${rows.length} producto${rows.length == 1 ? '' : 's'}${_isFiltered ? ' (solo los que ves con el filtro actual)' : ''}, solo: ${[if (_apply.contains('mayor1')) 'Mayor 1', if (_apply.contains('mayor2')) 'Mayor 2', if (_apply.contains('gran')) 'Gran mayor', if (_apply.contains('pdv')) 'PDV', if (_apply.contains('deterioro')) 'Por deterioro'].join(', ')}. ${_apply.contains('mayor2') && _skipFlat ? 'Los productos con Mayor 2 igual al Mayor 1 no se tocan. ' : ''}Los demás precios no se tocan. El cambio queda en el historial con el valor anterior.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Aplicar')),
        ],
      ),
    );
    if (ok != true) return;
    setState(() => _busy = true);
    try {
      await SupabaseService.applyProductPrices([
        for (final r in rows)
          {
            'product_id': _id(r),
            // lo que no está marcado se manda tal como está guardado (no cambia)
            'price': _apply.contains('mayor1') ? _mayor1(r) : _n(r['price']),
            'mayor2': _m2Applies(r) ? _mayor2(r) : r['price_mayor2'],
            'gran': _apply.contains('gran') ? _gran(r) : r['price_gran_mayor'],
            'pdv': _apply.contains('pdv') ? _pdvOf(r) : r['price_pdv'],
            'deterioro': _apply.contains('deterioro') ? _deterioro(r) : r['price_deterioro'],
          },
      ], source: 'ajuste');
      await _load();
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Precios actualizados en ${rows.length} producto${rows.length == 1 ? '' : 's'}')));
    } catch (e) {
      final t = '$e';
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t.contains('message:') ? t.split('message:').last.split(',').first.trim() : 'No se pudieron guardar los precios')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _tip(String tip, Widget child) => Tooltip(message: tip, waitDuration: const Duration(milliseconds: 300), child: child);

  Widget _small(TextEditingController c, String label, String suffix, String tip) => _tip(
        tip,
        SizedBox(
          width: 150,
          child: TextField(
            controller: c,
            keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
            inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,\-]'))],
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(labelText: label, suffixText: suffix, isDense: true, border: const OutlineInputBorder()),
          ),
        ),
      );

  static const double _wNum = 112;
  static const double _wIn = 128;
  static const double _wVar = 70;
  static const double _minW = 960;

  /// Encabezado de una lista de precios: al pulsarlo se elige para facturar.
  Widget _pick(String key, String t, double w, {bool center = false}) => Tooltip(
        message: 'Pulsa para facturar con ${kPriceLists[key]}',
        child: InkWell(
          onTap: () => _setInvoiceList(key),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            if (_invoiceList == key) Icon(Icons.check_circle_rounded, size: 14, color: Theme.of(context).colorScheme.primary),
            _hdr(t, w - (_invoiceList == key ? 14 : 0), align: center ? TextAlign.center : TextAlign.right),
          ]),
        ),
      );

  Widget _hdr(String t, double w, {TextAlign align = TextAlign.right}) => SizedBox(
        width: w,
        child: Padding(padding: EdgeInsets.only(right: align == TextAlign.center ? 0 : 10), child: Text(t, textAlign: align, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: Theme.of(context).colorScheme.onSurfaceVariant))),
      );

  Widget _cell(String t, {bool bold = false, Color? color}) => SizedBox(
        width: _wNum,
        child: Padding(padding: const EdgeInsets.only(right: 10), child: Text(t, textAlign: TextAlign.right, style: TextStyle(fontSize: 13.5, fontWeight: bold ? FontWeight.w800 : FontWeight.w500, color: color))),
      );

  /// Sombrea la columna de la lista con la que se factura por defecto.
  Widget _shade(String key, ColorScheme cs, Widget child, {double vpad = 12}) => Container(
        color: _invoiceList == key ? cs.tertiaryContainer.withAlpha(150) : null,
        padding: EdgeInsets.symmetric(vertical: vpad),
        alignment: Alignment.center,
        child: child,
      );

  Widget _header(ColorScheme cs) => Container(
        color: cs.surfaceContainerHighest.withAlpha(140),
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: IntrinsicHeight(child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Expanded(child: Align(alignment: Alignment.centerLeft, child: Text('PRODUCTO', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700)))),
          Container(alignment: Alignment.center, child: _hdr('Costo (caja)', _wNum)),
          _shade('pdv', cs, _pick('pdv', 'PDV', _wNum), vpad: 10),
          _shade('mayor1', cs, Row(children: [_pick('mayor1', 'Mayor 1', _wIn, center: true), const SizedBox(width: 16)]), vpad: 10),
          _shade('mayor2', cs, _pick('mayor2', 'Mayor 2', _wNum), vpad: 10),
          _shade('gran', cs, _pick('gran', 'Gran mayor', _wNum), vpad: 10),
          _shade('deterioro', cs, _pick('deterioro', 'Por deterioro', _wNum), vpad: 10),
          Container(alignment: Alignment.center, child: _hdr('Cambio', _wVar)),
        ])),
      );

  Widget _row(Map<String, dynamic> r, ColorScheme cs) {
    final changed = _changed(r);
    final cur = _n(r['price']);
    final m1 = _mayor1(r);
    final diff = cur > 0 && m1 > 0 ? (m1 / cur - 1) * 100 : 0.0;
    final pdv = _pdvOf(r);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      decoration: BoxDecoration(
        color: changed ? cs.primaryContainer.withAlpha(60) : null,
        border: Border(bottom: BorderSide(color: cs.outlineVariant.withAlpha(120))),
      ),
      child: IntrinsicHeight(child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(0, 12, 12, 12),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text.rich(
                TextSpan(children: [
                  TextSpan(text: '${r['sku'] ?? ''}  ', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5)),
                  TextSpan(text: '${r['name'] ?? ''}', style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant)),
                ]),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
        ),
        _shade('costo', cs, _cell(_n(r['average_cost']) > 0 ? _m(_n(r['average_cost']) * _box(r)) : '—')),
        _shade('pdv', cs, _cell(pdv == null ? '—' : _m(pdv), bold: true)),
        _shade('mayor1', cs, Row(children: [
        _tip(
          changed ? 'Guardado: ${_m(cur)}. Precio mayor 1 por caja; Mayor 2, Gran mayor y PDV se recalculan solos.' : 'Precio mayor 1 por caja. Escribe el precio que quieras; Mayor 2, Gran mayor y PDV se recalculan solos.',
          SizedBox(
            width: _wIn,
            child: TextField(
              controller: _m1[_id(r)],
              textAlign: TextAlign.right,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
              onChanged: (_) => setState(() {}),
              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14),
              decoration: const InputDecoration(prefixText: '\$', isDense: true, border: OutlineInputBorder()),
            ),
          ),
        ),
        const SizedBox(width: 16),
        ])),
        _shade('mayor2', cs, _cell(_m(_mayor2(r)), bold: true)),
        _shade('gran', cs, _cell(_m(_gran(r)), bold: true)),
        _shade('deterioro', cs, _cell(_m(_deterioro(r)), bold: true)),
        Container(
          alignment: Alignment.center,
          width: _wVar,
          child: changed && diff.abs() >= 0.05
              ? Text('${diff > 0 ? '+' : ''}${diff.toStringAsFixed(1)} %', textAlign: TextAlign.right, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: diff > 0 ? Colors.green.shade700 : Colors.red.shade700))
              : const SizedBox(),
        ),
      ])),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final visible = _loading ? const <Map<String, dynamic>>[] : _visible;
    final pending = _scope.where(_changed).length;
    return Scaffold(
      appBar: AppBar(title: const Text('Ajuste de precios'), actions: [
        IconButton(
          tooltip: 'Imprimir lista de precios',
          icon: const Icon(Icons.print_rounded),
          onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PriceListPrintScreen())),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: FilledButton.icon(
            onPressed: (_busy || pending == 0 || !_isAdmin) ? null : _save,
            icon: const Icon(Icons.check_rounded, size: 18),
            label: Text(pending == 0 ? 'Aplicar cambios' : 'Aplicar $pending cambio${pending == 1 ? '' : 's'}${_isFiltered ? ' (solo los visibles)' : ''}'),
          ),
        ),
      ]),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(_error!)))
              : Column(children: [
                  if (!_isAdmin)
                    Container(
                      width: double.infinity,
                      margin: const EdgeInsets.fromLTRB(12, 10, 12, 0),
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                      decoration: BoxDecoration(color: const Color(0xFFFEF3C7), borderRadius: BorderRadius.circular(10), border: Border.all(color: const Color(0xFFF59E0B))),
                      child: const Row(children: [
                        Icon(Icons.lock_outline_rounded, size: 18, color: Color(0xFFB45309)),
                        SizedBox(width: 8),
                        Expanded(child: Text('Solo un administrador puede aplicar cambios de precios. Aquí puedes consultarlos y simular.', style: TextStyle(fontSize: 12.5, color: Color(0xFF92400E), fontWeight: FontWeight.w600))),
                      ]),
                    ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
                    child: SingleChildScrollView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.only(top: 12, bottom: 2), child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
                      SizedBox(
                        width: 240,
                        child: TextField(
                          controller: _search,
                          onChanged: (_) => setState(() {}),
                          decoration: const InputDecoration(prefixIcon: Icon(Icons.search_rounded), hintText: 'Buscar producto', isDense: true, border: OutlineInputBorder()),
                        ),
                      ),
                      SizedBox(
                        width: 190,
                        child: DropdownButtonFormField<String?>(
                          initialValue: _marca,
                          isExpanded: true,
                          decoration: const InputDecoration(labelText: 'Marca', isDense: true, border: OutlineInputBorder()),
                          items: [const DropdownMenuItem<String?>(value: null, child: Text('Todas')), for (final m in _marcas) DropdownMenuItem<String?>(value: m, child: Text(m))],
                          onChanged: (v) => setState(() => _marca = v),
                        ),
                      ),
                      SizedBox(
                        width: 190,
                        child: DropdownButtonFormField<String?>(
                          initialValue: _categoria,
                          isExpanded: true,
                          decoration: const InputDecoration(labelText: 'Categoría', isDense: true, border: OutlineInputBorder()),
                          items: [const DropdownMenuItem<String?>(value: null, child: Text('Todas')), for (final c in _categorias) DropdownMenuItem<String?>(value: c, child: Text(c))],
                          onChanged: (v) => setState(() => _categoria = v),
                        ),
                      ),
                      _small(_pct, 'Subir / bajar', '%', 'Porcentaje a sumar (5) o restar (-3) al Mayor 1 de los productos que ves en la lista. Se calcula sobre el precio actual guardado.'),
                      FilledButton.tonal(onPressed: _applyPct, child: Text('Aplicar a ${visible.length} visibles')),
                      TextButton(onPressed: _useCurrent, child: const Text('Deshacer cambios')),
                      Container(width: 1, height: 28, margin: const EdgeInsets.symmetric(horizontal: 6), color: cs.outlineVariant),
                      _small(_pdv, 'PDV: costo ÷', '', 'PDV = costo promedio del producto (por caja) ÷ este factor.\nEjemplo: \$10,00 ÷ 0,70 = \$14,29.'),
                      _small(_p2, 'Mayor 2: −', '%', 'Precio mayor 2 = Mayor 1 − (Mayor 1 × este %).\nEjemplo: \$14,00 − (\$14,00 × 4,5 %) = \$13,37.'),
                      _small(_p3, 'Gran mayor: ÷', '', 'Precio gran mayor = Mayor 1 ÷ este número.\nEjemplo: \$14,00 ÷ 1,1 = \$12,73.'),
                      _small(_pdet, 'Por deterioro: −', '%', 'Precio por deterioro = Mayor 1 − (Mayor 1 × este %).\nEjemplo con 10 %: \$14,00 − (\$14,00 × 10 %) = \$12,60.\nPara productos con el envase dañado o defecto de fábrica; se elige línea por línea (o para toda la factura) al vender, no cambia el precio normal.'),
                    ].expand((w) => [w, const SizedBox(width: 10)]).toList())),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Wrap(spacing: 6, runSpacing: 0, crossAxisAlignment: WrapCrossAlignment.center, children: [
                        Text('Al aplicar, guardar solo:', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: cs.onSurface)),
                        for (final e in const {'mayor1': 'Mayor 1', 'mayor2': 'Mayor 2', 'gran': 'Gran mayor', 'pdv': 'PDV', 'deterioro': 'Por deterioro'}.entries)
                          FilterChip(
                            label: Text(e.value, style: const TextStyle(fontSize: 12)),
                            selected: _apply.contains(e.key),
                            visualDensity: VisualDensity.compact,
                            onSelected: (v) => setState(() => v ? _apply.add(e.key) : (_apply.length > 1 ? _apply.remove(e.key) : null)),
                          ),
                        const SizedBox(width: 6),
                        Tooltip(
                          message: 'Los productos cuyo Mayor 2 hoy es casi igual al Mayor 1 (sin descuento, p. ej. sprays y filtros) se dejan como están.',
                          child: FilterChip(
                            label: const Text('Mayor 2: no tocar los que no tienen descuento', style: TextStyle(fontSize: 12)),
                            selected: _skipFlat,
                            visualDensity: VisualDensity.compact,
                            onSelected: (v) => setState(() => _skipFlat = v),
                          ),
                        ),
                      ]),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text('Precios por caja. Nada cambia hasta que pulses «Aplicar cambios» y confirmes. Las filas con cambios pendientes se resaltan.', style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
                    ),
                  ),
                  const Divider(height: 1),
                  Expanded(
                    child: visible.isEmpty
                        ? const Center(child: Text('No hay productos con ese filtro'))
                        : LayoutBuilder(builder: (context, box) {
                            final w = box.maxWidth < _minW ? _minW : box.maxWidth;
                            return SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: SizedBox(
                                width: w,
                                child: Column(children: [
                                  _header(cs),
                                  Expanded(child: ListView.builder(itemCount: visible.length, itemBuilder: (_, i) => _row(visible[i], cs))),
                                ]),
                              ),
                            );
                          }),
                  ),
                ]),
    );
  }
}
