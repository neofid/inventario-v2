import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/import_cost_analysis.dart';
import '../services/import_export_service.dart';
import '../services/supabase_service.dart';
import '../widgets/apply_prices_dialog.dart';

double _n(dynamic v) => v is num ? v.toDouble() : (double.tryParse('$v') ?? 0);

/// Cálculo de costos de una importación (USD o pesos colombianos): nuevo costo con gastos, PDV y precios mayor 1 / mayor 2 / gran mayor.
class ImportCostAnalysisScreen extends StatefulWidget {
  final int importId;
  /// Solo para pruebas: datos ya cargados (evita consultar al servidor).
  final Map<String, dynamic>? debugData;
  const ImportCostAnalysisScreen({super.key, required this.importId, this.debugData});

  @override
  State<ImportCostAnalysisScreen> createState() => _ImportCostAnalysisScreenState();
}

class _ImportCostAnalysisScreenState extends State<ImportCostAnalysisScreen> {
  Map<String, dynamic>? _d;
  AnalysisParams _p = const AnalysisParams();
  AnalysisParams _saved = const AnalysisParams();
  bool _perBox = true;
  bool _cop = false; // ver todo en pesos colombianos
  bool _busy = false;
  String? _error;
  final _pdv = TextEditingController();
  final _p2 = TextEditingController();
  final _p3 = TextEditingController();
  final _p1a = TextEditingController();
  final _rate = TextEditingController(); // tasa COP por 1 USD con la que se pagó la factura
  double? _savedRate;
  final Set<int> _open = {}; // productos con el análisis desplegado
  Map<int, double> _prevCosts = const {}; // costo con que llegó cada producto en la factura anterior

  /// Ancho de cada columna de la tabla: la tira de «Cómo se calcula» usa los mismos, así cada campo queda justo sobre su columna.
  static const _wBase = <double>[100, 320, 90, 120, 100, 100, 110, 120, 235, 150, 110, 150, 150, 120, 44];
  // anchos mínimos: los campos de PDV, mayor 2 y gran mayor miden 110, así que esas columnas no bajan de 120
  static const _wMin = <double>[78, 150, 64, 92, 74, 70, 84, 92, 176, 120, 78, 120, 120, 90, 36];
  List<double> _w = _wBase;
  double get _tableWidth => _w.fold(0.0, (s, x) => s + x);

  /// Reparte el ancho disponible entre las columnas para que la tabla quepa sin desplazarse hacia los lados:
  /// si sobra espacio se usan los anchos normales (y el producto toma lo que sobre); si falta, cada columna cede en proporción a lo que le sobra sobre su mínimo.
  List<double> _colWidths(double avail) {
    final base = _wBase.fold(0.0, (s, x) => s + x);
    final min = _wMin.fold(0.0, (s, x) => s + x);
    if (avail >= base) {
      final w = [..._wBase];
      w[1] += avail - base; // el producto se estira
      return w;
    }
    if (avail <= min) return [..._wMin]; // no cabe ni en el mínimo: queda el desplazamiento lateral
    final cut = base - avail;
    final surplus = base - min;
    return [for (var i = 0; i < _wBase.length; i++) _wBase[i] - cut * (_wBase[i] - _wMin[i]) / surplus];
  }

  @override
  void initState() {
    super.initState();
    if (widget.debugData != null) {
      _applyData(widget.debugData!);
    } else {
      _load();
    }
  }

  @override
  void dispose() {
    _pdv.dispose();
    _p2.dispose();
    _p3.dispose();
    _p1a.dispose();
    _rate.dispose();
    super.dispose();
  }

  String _num(double v) => v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toString();

  void _applyToFields() {
    _pdv.text = _num(_p.pdv);
    _p2.text = _num(_p.pct2);
    _p3.text = _num(_p.pct3);
    _p1a.text = _num(_p.p1Adj);
  }

  void _applyData(Map<String, dynamic> d) {
    final im = Map<String, dynamic>.from(d['import'] as Map);
    _d = d;
    _p = AnalysisParams.fromImport(im);
    _saved = _p;
    _applyToFields();
    _savedRate = im['cop_rate'] == null ? null : _n(im['cop_rate']);
    _rate.text = _savedRate == null ? '' : _num(_savedRate!);
  }

  Future<void> _load() async {
    try {
      final d = await SupabaseService.getImport(widget.importId);
      if (d == null) throw 'No se encontró la importación';
      if (!mounted) return;
      var prev = <int, double>{};
      try {
        prev = await SupabaseService.getImportPrevCosts(supplierId: ((d['import'] as Map)['supplier_id'] as num?)?.toInt(), before: widget.importId);
      } catch (_) {}
      if (!mounted) return;
      setState(() {
        _applyData(d);
        _prevCosts = prev;
      });
    } catch (e) {
      if (mounted) setState(() => _error = 'No se pudo cargar el cálculo');
    }
  }

  bool get _locked => _d != null && (_d!['import'] as Map)['status'] == 'recibida';

  void _fromFields() {
    double read(TextEditingController c, double fallback) => double.tryParse(c.text.replaceAll(',', '.')) ?? fallback;
    setState(() => _p = _p.copyWith(pdv: read(_pdv, _p.pdv), pct2: read(_p2, _p.pct2), pct3: read(_p3, _p.pct3), p1Adj: read(_p1a, _p.p1Adj)));
  }

  /// Tasa escrita (COP por 1 USD) o null si está vacía o no es válida.
  double? get _rateValue {
    final t = _rate.text.trim().replaceAll('.', '').replaceAll(',', '.');
    final v = double.tryParse(t);
    return (v == null || v <= 0) ? null : v;
  }

  /// Tasa con la que se muestran los montos: solo si se eligió la pestaña de pesos y hay tasa.
  double? get _activeRate => _cop ? _rateValue : null;

  String? get _invalid {
    if (_p.pdv < 0.05 || _p.pdv > 1.5) return 'El factor PDV debe estar entre 0,05 y 1,5';
    if (_p.pct2 < 0 || _p.pct2 > 60) return 'El descuento del precio mayor 2 va de 0 a 60 %';
    if (_p.pct3 < 1 || _p.pct3 > 60) return 'El divisor del precio gran mayor debe ser 1 o más';
    if (_p.p1Adj < -90 || _p.p1Adj > 500) return 'El ajuste del precio mayor 1 va de -90 a 500 %';
    return null;
  }

  Future<void> _save() async {
    final bad = _invalid;
    if (bad != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(bad)));
      return;
    }
    final note = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Guardar punto de restauración'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Queda guardada esta versión de los valores (PDV, descuentos, ajuste del precio mayor 1, precios manuales y reparto). Después puedes volver a ella desde «Historial».'),
          const SizedBox(height: 10),
          TextField(controller: note, decoration: const InputDecoration(labelText: 'Nota (opcional)', hintText: 'Ej.: tasa del 15 de octubre', border: OutlineInputBorder())),
        ]),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')), FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Guardar'))],
      ),
    );
    if (ok != true) return;
    await _run(() => SupabaseService.saveImportAnalysis(widget.importId, pdv: _p.pdv, pct2: _p.pct2, pct3: _p.pct3, reparto: _p.equal ? 'igual' : 'proporcional', p1Adj: _p.p1Adj, overrides: _p.overrides, note: note.text.trim().isEmpty ? null : note.text.trim()), 'Versión guardada');
  }

  Future<void> _saveRate() async {
    final v = _rateValue;
    if (_rate.text.trim().isNotEmpty && v == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Escribe la tasa como un número, por ejemplo 4150')));
      return;
    }
    await _run(() => SupabaseService.setImportCopRate(widget.importId, v), v == null ? 'Tasa borrada' : 'Tasa guardada');
  }

  /// Configura la tasa en pesos colombianos con la que se pagó la factura y muestra el diferencial contra la importación anterior.
  Future<void> _rateDialog() async {
    final d = _d;
    if (d == null) return;
    final cs = Theme.of(context).colorScheme;
    final invoiceUsd = analyzeImport(d, _p).invoiceTotal;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: const Text('Tasa de pago en pesos colombianos'),
          content: SizedBox(
            width: 460,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              TextField(
                controller: _rate,
                autofocus: true,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
                onChanged: (_) {
                  setD(() {});
                  setState(() {});
                },
                decoration: const InputDecoration(labelText: 'Pesos pagados por 1 USD', hintText: 'Ej.: 4150', border: OutlineInputBorder(), prefixText: 'COP '),
              ),
              const SizedBox(height: 14),
              _rateDiff(cs, d, invoiceUsd),
            ]),
          ),
          actions: [
            TextButton(
              onPressed: () {
                _rate.text = _savedRate == null ? '' : _num(_savedRate!);
                setState(() {});
                Navigator.pop(ctx);
              },
              child: const Text('Cancelar'),
            ),
            FilledButton(
              onPressed: _rateValue == _savedRate
                  ? null
                  : () async {
                      Navigator.pop(ctx);
                      await _saveRate();
                    },
              child: const Text('Guardar tasa'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _run(Future<void> Function() a, String done) async {
    setState(() => _busy = true);
    try {
      await a();
      await _load();
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(done)));
    } catch (e) {
      final m = '$e';
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m.contains('message:') ? m.split('message:').last.split(',').first.trim() : 'No se pudo completar la acción')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _applyPrices() async {
    final d = _d;
    if (d == null) return;
    final a = analyzeImport(d, _p);
    final current = <int, double>{
      for (final x in (d['items'] as List))
        if ((x as Map)['product_id'] != null && x['price'] != null) (x['product_id'] as num).toInt(): _n(x['price']),
    };
    final rows = await showApplyPricesDialog(context, analysis: a, currentPrices: current, params: _p);
    if (rows == null || rows.isEmpty) return;
    await _run(() => SupabaseService.applyProductPrices(rows, source: 'importacion', importId: widget.importId), 'Precios aplicados a ${rows.length} producto${rows.length == 1 ? '' : 's'}');
  }

  Future<void> _history() async {
    final vs = [for (final v in ((_d!['analysis_versions'] as List?) ?? const [])) Map<String, dynamic>.from(v as Map)];
    final pick = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Historial de versiones'),
        content: SizedBox(
          width: 460,
          child: vs.isEmpty
              ? const Text('Todavía no hay versiones guardadas.')
              : ListView(shrinkWrap: true, children: [
                  for (final v in vs)
                    Builder(builder: (_) {
                      final pr = Map<String, dynamic>.from((v['params'] ?? const {}) as Map);
                      final when = DateTime.tryParse('${v['created_at']}')?.toLocal();
                      final date = when == null ? '' : '${when.day.toString().padLeft(2, '0')}/${when.month.toString().padLeft(2, '0')}/${when.year} ${when.hour.toString().padLeft(2, '0')}:${when.minute.toString().padLeft(2, '0')}';
                      return ListTile(
                        dense: true,
                        title: Text('#${v['id']} · $date · ${v['by_name'] ?? ''}', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                        subtitle: Text('PDV ${pr['pdv_factor']} · precio mayor 2 −${pr['pct_mayor2']} % · precio gran mayor ÷ ${pr['pct_gran']} · ${pr['reparto'] == 'proporcional' ? 'proporcional' : 'igual por unidad'}${(v['note'] ?? '').toString().isEmpty ? '' : '\n${v['note']}'}'),
                        trailing: _locked ? null : TextButton(onPressed: () => Navigator.pop(ctx, _n(v['id']).toInt()), child: const Text('Restaurar')),
                      );
                    }),
                ]),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cerrar'))],
      ),
    );
    if (pick != null) await _run(() => SupabaseService.restoreImportAnalysis(widget.importId, pick), 'Versión restaurada');
  }

  @override
  Widget build(BuildContext context) {
    final d = _d;
    final narrow = MediaQuery.of(context).size.width < 760;
    final dirty = _p != _saved;
    return Scaffold(
      appBar: AppBar(title: const Text('Cálculo de costos'), actions: [
        if (d != null) IconButton(tooltip: 'Tasa en pesos colombianos (COP)', icon: const Icon(Icons.currency_exchange_rounded), onPressed: _busy ? null : _rateDialog),
        if (d != null)
          narrow
              ? IconButton(tooltip: 'Aplicar precios a los productos', icon: const Icon(Icons.attach_money_rounded), onPressed: _busy ? null : _applyPrices)
              : Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: OutlinedButton.icon(
                    onPressed: _busy ? null : _applyPrices,
                    icon: const Icon(Icons.attach_money_rounded, size: 18),
                    label: const Text('Aplicar precios'),
                  ),
                ),
        if (d != null) IconButton(tooltip: 'Historial', icon: const Icon(Icons.history_rounded), onPressed: _busy ? null : _history),
        if (d != null && !_locked)
          narrow
              ? IconButton(tooltip: 'Guardar versión', icon: const Icon(Icons.bookmark_add_outlined), onPressed: (_busy || !dirty) ? null : _save)
              : Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: FilledButton.icon(onPressed: (_busy || !dirty) ? null : _save, icon: const Icon(Icons.bookmark_add_outlined, size: 18), label: const Text('Guardar versión')),
                ),
        if (d != null)
          IconButton(
            tooltip: 'Imprimir / Exportar',
            icon: const Icon(Icons.print_rounded),
            onPressed: () {
              final a = analyzeImport(d, _p);
              ImportExportService.showSheet(
                context,
                title: 'Cálculo de costos · Importación N°${widget.importId}',
                filename: 'calculo-costos-${widget.importId}',
                pdf: () => analysisPdf(d, a, _p, perBox: _perBox, copRate: _activeRate),
                csv: () => analysisCsv(d, a, _p, perBox: _perBox, copRate: _activeRate),
              );
            },
          ),
        const SizedBox(width: 4),
      ]),
      body: _error != null
          ? Center(child: Text(_error!))
          : d == null
              ? const Center(child: CircularProgressIndicator())
              : _body(d, Theme.of(context).colorScheme),
    );
  }

  /// Encabezado en dos líneas para que la columna sea angosta: «Cantidad (cajas)» → «Cantidad / (cajas)», «Gastos de importación» → «Gastos de / importación».
  String _twoLines(String h) {
    final p = h.indexOf('(');
    if (p > 0) return '${h.substring(0, p).trim()}\n${h.substring(p)}';
    final words = h.split(' ');
    if (words.length < 2) return h;
    var best = 1, bestDiff = 1 << 30;
    for (var k = 1; k < words.length; k++) {
      final diff = (words.take(k).join(' ').length - words.skip(k).join(' ').length).abs();
      if (diff < bestDiff) {
        bestDiff = diff;
        best = k;
      }
    }
    return '${words.take(best).join(' ')}\n${words.skip(best).join(' ')}';
  }

  String _fmtDate(dynamic v, {bool time = false}) {
    final d = DateTime.tryParse('${v ?? ''}');
    if (d == null) return '—';
    final l = time ? d.toLocal() : d;
    String two(int n) => n.toString().padLeft(2, '0');
    final h12 = l.hour % 12 == 0 ? 12 : l.hour % 12;
    return '${two(l.day)}/${two(l.month)}/${l.year}${time ? ' ${two(h12)}:${two(l.minute)} ${l.hour < 12 ? 'a. m.' : 'p. m.'}' : ''}';
  }

  /// Tarjeta con borde y un título opcional, para ordenar la pantalla en bloques.
  Widget _card(ColorScheme cs, String? title, Widget child) => Container(
        width: double.infinity,
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(color: cs.surface, borderRadius: BorderRadius.circular(12), border: Border.all(color: cs.outlineVariant)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (title != null) ...[Text(title, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800)), const SizedBox(height: 12)],
          child,
        ]),
      );

  /// Dato con su título arriba (en negrita) y el valor debajo.
  Widget _info(ColorScheme cs, String title, String value, {bool strong = false}) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: cs.onSurfaceVariant)),
        const SizedBox(height: 2),
        Text(value, style: TextStyle(fontSize: 14, fontWeight: strong ? FontWeight.w800 : FontWeight.w400)),
      ]);

  /// Control con su título arriba.
  Widget _group(ColorScheme cs, String title, Widget control) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: cs.onSurfaceVariant)),
        const SizedBox(height: 4),
        control,
      ]);

  static const _tierName = {'pdv': 'PDV', 'p1': 'Precio mayor 1', 'p2': 'Precio mayor 2', 'p3': 'Precio gran mayor'};

  /// Cambia a mano un precio de un producto (se guarda por unidad en USD); «Quitar ajuste» vuelve al cálculo.
  Future<void> _editPrice(CostRow r, String tier) async {
    final rate = _activeRate;
    final k = _perBox ? r.box.toDouble() : 1.0;
    final cur = {'pdv': r.pdv, 'p1': r.price1, 'p2': r.price2, 'p3': r.price3}[tier]!;
    final shown = cur * k * (rate ?? 1);
    final ctrl = TextEditingController(text: rate == null ? shown.toStringAsFixed(2).replaceAll('.', ',') : shown.round().toString());
    final isManual = r.manual.contains(tier);
    final res = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('${_tierName[tier]} · ${r.sku}'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(r.name, style: const TextStyle(fontSize: 12.5)),
          const SizedBox(height: 10),
          TextField(
            controller: ctrl,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(labelText: 'Precio ${_perBox ? 'por caja' : 'por unidad'} (${rate == null ? 'USD' : 'COP'})', border: const OutlineInputBorder()),
            onSubmitted: (_) => Navigator.pop(ctx, 'save'),
          ),
          const SizedBox(height: 6),
          Text(isManual ? 'Este precio está puesto a mano.' : 'Hoy se calcula solo; al guardar queda fijo para este producto.', style: TextStyle(fontSize: 11.5, color: Theme.of(ctx).colorScheme.onSurfaceVariant)),
        ]),
        actions: [
          if (isManual) TextButton(onPressed: () => Navigator.pop(ctx, 'reset'), child: const Text('Quitar ajuste')),
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, 'save'), child: const Text('Aplicar')),
        ],
      ),
    );
    if (res == null) return;
    final next = {for (final e in _p.overrides.entries) e.key: Map<String, double>.from(e.value)};
    final m = next.putIfAbsent(r.sku, () => <String, double>{});
    if (res == 'reset') {
      m.remove(tier);
    } else {
      final t = ctrl.text.trim();
      final v = double.tryParse(t.contains(',') ? t.replaceAll('.', '').replaceAll(',', '.') : t);
      if (v == null || v < 0) return;
      m[tier] = v / (rate ?? 1) / k;
    }
    if (m.isEmpty) next.remove(r.sku);
    setState(() => _p = _p.copyWith(overrides: next));
  }

  /// Campo numérico compacto, centrado sobre su columna.
  Widget _calcField(TextEditingController c, {String? suffix, String? prefix, String? tip, bool signed = false}) => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.center, children: [
        Tooltip(
          message: tip ?? '',
          waitDuration: const Duration(milliseconds: 300),
          preferBelow: false,
          child: SizedBox(
          width: 110,
          child: TextField(
            controller: c,
            enabled: !_locked,
            textAlign: TextAlign.center,
            keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
            inputFormatters: [FilteringTextInputFormatter.allow(RegExp(signed ? r'[0-9.,-]' : r'[0-9.,]'))],
            onChanged: (_) => _fromFields(),
            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
            decoration: InputDecoration(suffixText: suffix, prefixText: prefix, isDense: true, contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8), border: const OutlineInputBorder()),
          ),
          ),
        ),
      ]);

  /// Celda de la tabla de gastos: los montos van a la derecha, pegados bajo su encabezado.
  Widget _gc(String t, {bool bold = false, bool right = false, bool dark = false}) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        child: Text(t, textAlign: right ? TextAlign.right : TextAlign.left, style: TextStyle(fontSize: 13, fontWeight: bold ? FontWeight.w800 : FontWeight.w400, color: dark ? Colors.black : null)),
      );

  /// Diferencial contra la tasa de la importación anterior que tenga tasa registrada.
  Widget _rateDiff(ColorScheme cs, Map<String, dynamic> d, double invoiceUsd) {
    final prev = d['prev_cop'] == null ? null : Map<String, dynamic>.from(d['prev_cop'] as Map);
    final cur = _rateValue;
    const grey = TextStyle(fontSize: 12.5);
    if (cur == null) return const Text('Escribe la tasa en que pagaste esta factura para verla en pesos y compararla con la importación anterior.', style: grey);
    if (prev == null) return const Text('Es la primera importación con tasa registrada: la próxima factura se comparará con esta.', style: grey);
    final pr = _n(prev['rate']);
    final diff = cur - pr;
    final pct = pr == 0 ? 0.0 : diff / pr * 100;
    final effect = invoiceUsd * diff;
    final up = diff > 0;
    final color = diff == 0 ? cs.onSurfaceVariant : (up ? const Color(0xFFB45309) : const Color(0xFF2E7D32));
    final sign = up ? '+' : '';
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('Tasa anterior: ${moneyCop(pr)} COP por USD (importación N°${prev['id']}${(prev['invoice_number'] ?? '').toString().isEmpty ? '' : ' · factura ${prev['invoice_number']}'})', style: grey),
      const SizedBox(height: 4),
      if (diff == 0)
        const Text('No hubo diferencial: pagaste a la misma tasa.', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800))
      else
        Text(
          'Diferencial: $sign${moneyCop(diff)} COP por USD ($sign${pct.toStringAsFixed(2)} %). '
          '${up ? 'Pagaste más pesos' : 'Pagaste menos pesos'}: $sign${moneyCop(effect)} COP sobre el monto de esta factura (US\$ ${money(invoiceUsd)}).',
          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: color),
        ),
    ]);
  }

  /// Datos importantes de la importación, en un vistazo.
  Widget _summary(ColorScheme cs, Map<String, dynamic> d, Map<String, dynamic> im, CostAnalysis a) {
    String m(double usd) => moneyIn(usd, _activeRate);
    final payments = [for (final p in ((d['payments'] as List?) ?? const [])) Map<String, dynamic>.from(p as Map)];
    final paidInvoice = payments.where((p) => p['expense_id'] == null && p['voided'] != true).fold<double>(0, (s, p) => s + _n(p['amount_usd']));
    final owed = a.invoiceTotal - paidInvoice;
    final boxes = a.boxes;
    const labels = {'prefactura': 'Prefactura', 'facturada': 'Facturada', 'en_transito': 'En tránsito', 'recibida': 'Recibida', 'cancelada': 'Cancelada'};
    final carrier = '${im['tracking_carrier'] ?? ''}'.trim();
    final track = '${im['tracking_number'] ?? ''}'.trim();
    return _card(cs, 'Resumen de la importación', Wrap(spacing: 36, runSpacing: 14, children: [
      _info(cs, 'Estado', labels[im['status']] ?? '${im['status']}', strong: true),
      _info(cs, 'Items', '${a.rows.length}'),
      _info(cs, 'Unidades', NumberFormat0.i(a.units)),
      _info(cs, 'Cajas', boxes.toStringAsFixed(boxes == boxes.roundToDouble() ? 0 : 1)),
      _info(cs, 'Monto de la factura', m(a.invoiceTotal), strong: true),
      _info(cs, 'Gastos de importación', m(a.expenses)),
      _info(cs, '% de gastos sobre la factura', '${a.pctExpenses.toStringAsFixed(2)} %'),
      _info(cs, 'Costo total puesto en bodega', m(a.totalNew), strong: true),
      _info(cs, 'Costo promedio por unidad', a.units > 0 ? m(a.totalNew / a.units) : '—'),
      _info(cs, 'Costo promedio por caja', boxes > 0 ? m(a.totalNew / boxes) : '—'),
      _info(cs, 'Abonado a la factura', m(paidInvoice)),
      _info(cs, 'Falta por pagar de la factura', m(owed < 0 ? 0 : owed), strong: owed > 0.004),
      _info(cs, 'Naviera y seguimiento', carrier.isEmpty && track.isEmpty ? '—' : [carrier, track].where((x) => x.isNotEmpty).join(' · ')),
      _info(cs, 'Llegada estimada', _fmtDate(im['expected_date'])),
      if (im['received_at'] != null) _info(cs, 'Recibida el', _fmtDate(im['received_at'], time: true)),
    ]));
  }

  Widget _expensesCard(ColorScheme cs, CostAnalysis a) {
    String m(double usd) => moneyIn(usd, _activeRate);
    final cur = _activeRate == null ? 'USD' : 'COP';
    return _card(cs, 'Cada gasto y su % sobre la factura', Table(
      columnWidths: const {0: FlexColumnWidth(), 1: FixedColumnWidth(120), 2: FixedColumnWidth(110)},
      defaultVerticalAlignment: TableCellVerticalAlignment.middle,
      children: [
        TableRow(
          decoration: BoxDecoration(border: Border(bottom: BorderSide(color: cs.outlineVariant))),
          children: [
            _gc('Gasto', bold: true),
            _gc(cur, bold: true, right: true),
            _gc('% sobre la factura', bold: true, right: true),
          ],
        ),
        for (final e in a.expenseLines)
          TableRow(children: [
            _gc('${e['type_name'] ?? ''}'),
            _gc(m(_n(e['usd_value'])), right: true),
            _gc('${(a.invoiceTotal <= 0 ? 0 : _n(e['usd_value']) / a.invoiceTotal * 100).toStringAsFixed(2)} %', right: true),
          ]),
        TableRow(decoration: const BoxDecoration(color: Color(0xFFFFF59D)), children: [
          _gc('% GASTOS TOTAL', bold: true, dark: true),
          _gc(m(a.expenses), bold: true, right: true, dark: true),
          _gc('${a.pctExpenses.toStringAsFixed(2)} %', bold: true, right: true, dark: true),
        ]),
      ],
    ));
  }

  /// «% gastos»: cuánto suman los gastos sobre el costo de la factura de ese producto.
  Widget _gastosChip(CostRow r) {
    final p = r.cost > 0 ? r.extra / r.cost * 100 : 0.0;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(color: const Color(0xFFFFF1E6), borderRadius: BorderRadius.circular(10)),
      child: Text('${p.toStringAsFixed(1).replaceAll('.', ',')}% gastos', style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: Color(0xFFB45309))),
    );
  }

  /// Análisis del producto (se despliega bajo su fila): cómo se arma el costo, el costo anterior y la escalera de precios, en barras.
  Widget _productDetail(ColorScheme cs, CostRow r) {
    final k = _perBox ? r.box.toDouble() : 1.0;
    String m(double usd) => moneyIn(usd * k, _activeRate);
    const green = Color(0xFF22A05B), red = Color(0xFFC0392B);
    Widget bar(String label, double v, Color color, double max, {String? trail, Color? trailColor}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(children: [
            SizedBox(width: 170, child: Text(label, style: const TextStyle(fontSize: 12.5))),
            Expanded(
              child: Align(
                alignment: Alignment.centerLeft,
                child: FractionallySizedBox(widthFactor: max <= 0 ? 0 : (v / max).clamp(0.0, 1.0), child: Container(height: 16, decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(3)))),
              ),
            ),
            SizedBox(
              width: 200,
              child: Padding(
                padding: const EdgeInsets.only(left: 12),
                child: Row(children: [
                  Text(m(v), style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800)),
                  if (trail != null) ...[const SizedBox(width: 8), Text(trail, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: trailColor))],
                ]),
              ),
            ),
          ]),
        );
    Widget sec(String t) => Padding(padding: const EdgeInsets.only(top: 12, bottom: 6), child: Text(t, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, letterSpacing: 0.4, color: cs.onSurfaceVariant)));

    final costMax = r.newCost * 1.1;
    final prices = <(String, double, Color)>[
      ('Precio mayor 1 ${r.price1Prev ? '(anterior)' : '(actual) *'}', r.price1, green),
      ('Precio mayor 2', r.price2, green),
      ('Precio gran mayor', r.price3, green),
      ('PDV (costo total ÷ ${_num(_p.pdv)})', r.pdv, const Color(0xFFC4500A)),
    ];
    final priceMax = prices.map((e) => e.$2).fold<double>(0, (s, v) => v > s ? v : s) * 1.05;
    final prev = r.productId == null ? null : _prevCosts[r.productId!];
    final diff = prev == null ? 0.0 : r.cost - prev;
    final presentation = presentationOf(r.name, sku: r.sku);

    return Container(
      width: _tableWidth,
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
      decoration: const BoxDecoration(color: Color(0xFFFFFAF6), border: Border(left: BorderSide(color: Color(0xFFF2600C), width: 4))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(r.name, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800)),
        const SizedBox(height: 2),
        Text(
          '${r.sku}${presentation.isEmpty ? '' : ' · $presentation'} · ${r.qty} unidades (${(r.qty / r.box).toStringAsFixed(r.qty % r.box == 0 ? 0 : 1)} cajas) · Total de compra ${moneyIn(r.total, _activeRate)} · valores ${_perBox ? 'por caja' : 'por unidad'}',
          style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
        ),
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              sec('CÓMO SE ARMA EL COSTO'),
              bar('Costo de la factura', r.cost, const Color(0xFF9AA6B8), costMax),
              bar('+ Gastos (${(r.cost > 0 ? r.extra / r.cost * 100 : 0).toStringAsFixed(1).replaceAll('.', ',')} %)', r.extra, const Color(0xFFE8710A), costMax),
              bar('= Costo total', r.newCost, const Color(0xFFC4500A), costMax),
              sec('COSTO ANTERIOR'),
              if (prev == null)
                Text('Sin factura anterior de este producto.', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant))
              else
                Row(children: [
                  SizedBox(width: 170, child: Text('Factura anterior', style: TextStyle(fontSize: 12.5, color: cs.onSurface))),
                  Text(m(prev), style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800)),
                  const SizedBox(width: 10),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(color: (diff.abs() < 0.00001 ? cs.onSurfaceVariant : (diff < 0 ? green : red)).withAlpha(28), borderRadius: BorderRadius.circular(10)),
                    child: Text(
                      diff.abs() < 0.00001 ? 'igual' : (diff < 0 ? '▼ bajó ${m(-diff)}' : '▲ subió ${m(diff)}'),
                      style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: diff.abs() < 0.00001 ? cs.onSurfaceVariant : (diff < 0 ? green : red)),
                    ),
                  ),
                ]),
            ]),
          ),
          const SizedBox(width: 32),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              sec('ESCALERA DE PRECIOS (lo que gana sobre el costo total)'),
              for (final p in prices)
                bar(
                  p.$1,
                  p.$2,
                  p.$3,
                  priceMax,
                  trail: r.newCost > 0 ? '${((p.$2 - r.newCost) / r.newCost * 100).toStringAsFixed(1).replaceAll('.', ',')} %' : null,
                  trailColor: p.$2 >= r.newCost ? green : red,
                ),
            ]),
          ),
        ]),
      ]),
    );
  }

  // el ancho de las columnas se calcula con el ancho disponible antes de armar la tabla
  Widget _body(Map<String, dynamic> d, ColorScheme cs) => LayoutBuilder(builder: (context, box) {
        _w = _colWidths(box.maxWidth - 34); // 16 de margen a cada lado y el borde de la tabla
        return _bodyContent(d, cs);
      });

  Widget _bodyContent(Map<String, dynamic> d, ColorScheme cs) {
    final im = Map<String, dynamic>.from(d['import'] as Map);
    final a = analyzeImport(d, _p);
    final head = analysisHead(_perBox);
    final rows = analysisTable(a, _perBox, copRate: _activeRate);
    final dirty = _p != _saved;
    final bad = _invalid;
    final wide = MediaQuery.of(context).size.width >= 1000;
    const hs = TextStyle(fontWeight: FontWeight.w800, fontSize: 12);
    final noRate = _cop && _rateValue == null;

    Widget cell(int i, Widget child, {Alignment? align}) => SizedBox(width: _w[i], child: Align(alignment: align ?? (i < 4 ? Alignment.centerLeft : Alignment.center), child: child));
    final money = (double v) => moneyIn(v, _activeRate);

    // tira «Cómo se calcula»: los campos quedan sobre su propia columna
    final strip = Container(
      width: _tableWidth,
      padding: const EdgeInsets.symmetric(vertical: 12),
      decoration: BoxDecoration(color: cs.surface, border: Border(bottom: BorderSide(color: cs.outlineVariant))),
      child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
        SizedBox(
          width: _w[0] + _w[1] + _w[2] + _w[3],
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Cómo se calcula', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800)),
              const SizedBox(height: 8),
              Wrap(spacing: 20, runSpacing: 10, children: [
                _group(cs, 'Ver valores por', SegmentedButton<bool>(
                  showSelectedIcon: false,
                  segments: const [ButtonSegment(value: false, label: Text('Unidad'), tooltip: 'Muestra costos y precios por cada unidad suelta.'), ButtonSegment(value: true, label: Text('Caja'), tooltip: 'Muestra costos y precios por caja (unidad × unidades por caja).')],
                  selected: {_perBox},
                  onSelectionChanged: (s) => setState(() => _perBox = s.first),
                )),
                _group(cs, 'Reparto de los gastos', SegmentedButton<bool>(
                  showSelectedIcon: false,
                  segments: const [ButtonSegment(value: true, label: Text('Igual por unidad'), tooltip: 'Los gastos se dividen entre todas las unidades: cada unidad recibe el mismo monto extra, cueste lo que cueste.\nEjemplo: \$100 de gastos ÷ 20 unidades = \$5,00 por unidad.'), ButtonSegment(value: false, label: Text('Proporcional al valor'), tooltip: 'Los gastos se reparten según lo que vale cada producto en la factura: el más caro absorbe más.\nExtra = costo × (gastos ÷ total de la factura).\nEjemplo: \$100 ÷ \$400 = 25 % sobre el costo de cada producto.')],
                  selected: {_p.equal},
                  onSelectionChanged: (_locked || a.received) ? null : (s) => setState(() => _p = _p.copyWith(equal: s.first)),
                )),
              ]),
            ]),
          ),
        ),
        SizedBox(width: _w[4] + _w[5] + _w[6] + _w[7] + _w[8]),
        SizedBox(width: _w[9], child: Align(alignment: Alignment.center, child: _calcField(_pdv, tip: 'Factor PDV. Precio de venta mínimo (PDV) = nuevo costo ÷ este factor.\nEjemplo: costo nuevo \$10,00 ÷ 0,70 = \$14,29.\nSe ajusta por tasas cambiarias.'))),
        SizedBox(width: _w[10], child: Align(alignment: Alignment.center, child: _calcField(_p1a, suffix: '%', signed: true, tip: 'Ajuste de todo el precio mayor 1.\nSuma (o resta, con signo menos) este % a todos los precios mayor 1.\nEjemplo: \$14,00 con 5 % = \$14,70. Los precios mayor 2 y gran mayor se calculan sobre el nuevo precio mayor 1.\nTocar un precio en la tabla lo cambia solo para ese producto.'))),
        SizedBox(width: _w[11], child: Align(alignment: Alignment.center, child: _calcField(_p2, suffix: '%', tip: 'Descuento del precio mayor 2.\nPrecio mayor 2 = precio mayor 1 − (precio mayor 1 × este %).\nEjemplo: \$14,00 − (\$14,00 × 4,5 %) = \$13,37.'))),
        SizedBox(width: _w[12], child: Align(alignment: Alignment.center, child: _calcField(_p3, prefix: '÷ ', tip: 'Divisor del precio gran mayor.\nPrecio gran mayor = precio mayor 1 ÷ este número.\nEjemplo: \$14,00 ÷ 1,1 = \$12,73.'))),
        SizedBox(width: _w[13] + _w[14]),
      ]),
    );

    final header = Container(
      width: _tableWidth,
      height: 56,
      color: cs.surfaceContainerHighest,
      child: Row(children: [for (var i = 0; i < head.length; i++) cell(i, Padding(padding: const EdgeInsets.symmetric(horizontal: 8), child: Text(_twoLines(head[i]), style: hs, maxLines: 2, textAlign: i < 4 ? TextAlign.left : TextAlign.center))), SizedBox(width: _w[14])]),
    );

    final body = Column(children: [
      for (var n = 0; n < rows.length; n++) ...[
        InkWell(
          onTap: () => setState(() => _open.contains(n) ? _open.remove(n) : _open.add(n)),
          child: Container(
            width: _tableWidth,
            constraints: const BoxConstraints(minHeight: 44),
            decoration: BoxDecoration(
              color: _open.contains(n) ? const Color(0xFFFFF0E5) : null,
              border: Border(bottom: BorderSide(color: cs.outlineVariant.withAlpha(120))),
            ),
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
              for (var i = 0; i < rows[n].length; i++)
                cell(
                  i,
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: i == 8
                        ? FittedBox(fit: BoxFit.scaleDown, child: Row(mainAxisSize: MainAxisSize.min, children: [
                            Text(rows[n][i], style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800)),
                            const SizedBox(width: 6),
                            _gastosChip(a.rows[n]),
                          ]))
                        : (i >= 9 && i <= 10 && !_locked)
                            ? InkWell(
                                borderRadius: BorderRadius.circular(6),
                                onTap: () => _editPrice(a.rows[n], const {9: 'pdv', 10: 'p1', 11: 'p2', 12: 'p3'}[i]!),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                                  decoration: BoxDecoration(
                                    color: a.rows[n].manual.contains(const {9: 'pdv', 10: 'p1', 11: 'p2', 12: 'p3'}[i]!) ? const Color(0xFFFFE9A8) : null,
                                    border: Border.all(color: cs.outlineVariant.withAlpha(110)),
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Text(rows[n][i], textAlign: TextAlign.center, style: TextStyle(fontSize: 12.5, fontWeight: i == 9 ? FontWeight.w800 : FontWeight.w400)),
                                ),
                              )
                            : Text(rows[n][i], textAlign: i < 4 ? TextAlign.left : TextAlign.center, style: TextStyle(fontSize: 12.5, fontWeight: i == 9 ? FontWeight.w800 : FontWeight.w400)),
                  ),
                ),
              SizedBox(width: _w[14], child: Icon(_open.contains(n) ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: 20, color: cs.primary)),
            ]),
          ),
        ),
        if (_open.contains(n)) _productDetail(cs, a.rows[n]),
      ],
      Container(
        width: _tableWidth,
        height: 44,
        color: cs.surfaceContainerHighest,
        child: Row(children: [
          for (var i = 0; i < head.length; i++)
            cell(i, Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Text(i == 0 ? 'MONTO TOTAL' : i == 4 ? a.boxes.toStringAsFixed(0) : i == 6 ? money(a.invoiceTotal) : i == 7 ? money(a.expenses) : i == 13 ? money(a.totalNew) : '', style: hs),
            )),
          SizedBox(width: _w[14]),
        ]),
      ),
    ]);

    final summary = _summary(cs, d, im, a);
    final expenses = _expensesCard(cs, a);


    return ListView(padding: const EdgeInsets.all(16), children: [
      // pestañas de moneda
      Align(
        alignment: Alignment.center,
        child: SegmentedButton<bool>(
          showSelectedIcon: false,
          segments: const [ButtonSegment(value: false, label: Text('Dólares (USD)'), tooltip: 'Ver todo en dólares.'), ButtonSegment(value: true, label: Text('Pesos colombianos (COP)'), tooltip: 'Ver todo en pesos colombianos con la tasa en que se pagó la factura (diferencial cambiario).')],
          selected: {_cop},
          onSelectionChanged: (s) => setState(() => _cop = s.first),
        ),
      ),
      if (noRate)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Center(child: Text('Para ver los montos en pesos escribe primero la tasa (botón de la esquina de arriba); mientras tanto se muestran en dólares.', textAlign: TextAlign.center, style: TextStyle(fontSize: 12.5, color: cs.error))),
        ),
      const SizedBox(height: 12),
      _card(cs, null, Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('FACTURA N°${im['invoice_number'] ?? '—'}', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
        Text(_activeRate == null ? 'Valores en dólares (USD)' : 'Valores en pesos colombianos (COP) a ${moneyCop(_activeRate!)} pesos por dólar', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
        const SizedBox(height: 12),
        Wrap(spacing: 40, runSpacing: 10, children: [
          _info(cs, 'Proveedor', '${im['supplier_name'] ?? '—'}'),
          _info(cs, 'Fecha de la factura de origen', _fmtDate(im['invoice_date'])),
          _info(cs, 'Fecha de carga en el sistema', _fmtDate(im['created_at'], time: true)),
        ]),
      ])),
      const SizedBox(height: 12),
      const SizedBox(height: 12),
      if (bad != null) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(bad, style: TextStyle(color: cs.error, fontSize: 12))),
      if (dirty && bad == null) const Padding(padding: EdgeInsets.only(bottom: 8), child: Text('Cambios sin guardar: se ven en pantalla, pero no quedan en el historial hasta que pulses «Guardar versión» (arriba, junto a Imprimir).', style: TextStyle(fontSize: 12))),
      if (a.received) const Padding(padding: EdgeInsets.only(bottom: 8), child: Text('Importación recibida: el nuevo costo es el real que quedó en el inventario.', style: TextStyle(fontSize: 12))),
      Container(
        decoration: BoxDecoration(border: Border.all(color: cs.outlineVariant), borderRadius: BorderRadius.circular(12)),
        clipBehavior: Clip.antiAlias,
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [strip, header, body]),
        ),
      ),
      Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Text(
          'Precio mayor 1 = el precio con que llegó la factura anterior de cada producto. * = no tiene factura anterior: se usa el precio actual. '
          'El precio mayor 2 y el gran mayor se calculan a partir de él.',
          style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
        ),
      ),
      const SizedBox(height: 16),
      if (wide)
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(child: summary),
          const SizedBox(width: 12),
          SizedBox(width: 520, child: expenses),
        ])
      else ...[
        summary,
        const SizedBox(height: 12),
        expenses,
      ],
    ]);
  }
}

/// Entero con separador de miles (para las unidades del resumen).
class NumberFormat0 {
  static String i(int v) => moneyCop(v.toDouble());
}
