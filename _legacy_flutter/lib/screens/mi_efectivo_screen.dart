import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:printing/printing.dart';
import 'package:provider/provider.dart';
import '../models/cobranza.dart';
import '../providers/currency_provider.dart';
import '../services/supabase_service.dart';
import '../utils/cobranza_list_export.dart';
import '../utils/file_download.dart';
import '../widgets/app_bar_action.dart';
import 'cobranza_register_screen.dart' show fmtMoney;

/// Efectivo recibido (vendedor): sus cobros en efectivo y en qué punto está cada uno: en su poder (en tránsito),
/// ya recibido por Cobranza, o rechazado. Pestañas de colores con sus totales, filtros en una hoja, e impresión o PDF.
class MiEfectivoScreen extends StatefulWidget {
  const MiEfectivoScreen({super.key});

  @override
  State<MiEfectivoScreen> createState() => _MiEfectivoScreenState();
}

class _MiEfectivoScreenState extends State<MiEfectivoScreen> {
  List<CobranzaPago> _all = [];
  bool _loading = true;
  String? _error;
  String _estado = 'todos'; // todos | transito | recibido | rechazado
  DateTimeRange? _range;
  String? _cur; // moneda: USD | COP
  String _sortBy = 'fecha'; // fecha | monto | cliente
  bool _asc = false;
  final _q = TextEditingController();
  static final _fmt = DateFormat('dd/MM/yy');
  static final _dt = DateFormat('dd/MM/yyyy HH:mm');
  StateSetter? _sheetSet;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final r = await SupabaseService.getRoleCobranzas();
      if (!mounted) return;
      setState(() {
        _all = r.where((p) => p.isCash).toList();
        _loading = false;
        _error = null;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = 'No se pudieron cargar tus cobros en efectivo.';
        });
      }
    }
  }

  void _up(VoidCallback f) {
    setState(f);
    _sheetSet?.call(() {});
  }

  /// En qué punto está el efectivo: contigo (en tránsito o por confirmar), ya en Cobranza (recibido o confirmado) o rechazado.
  String _grupo(CobranzaPago p) => switch (p.status) {
        'en_transito' || 'por_confirmar' => 'transito',
        'recibido' || 'confirmado' => 'recibido',
        _ => 'rechazado',
      };

  /// Filtros que no son el estado (el estado lo eligen las pestañas): así cada pestaña muestra su total con los demás filtros puestos.
  List<CobranzaPago> get _base {
    final q = _q.text.trim().toLowerCase();
    return _all.where((p) {
      if (_cur != null && p.currency != _cur) return false;
      if (_range != null) {
        final d = DateTime(p.createdAt.year, p.createdAt.month, p.createdAt.day);
        final a = DateTime(_range!.start.year, _range!.start.month, _range!.start.day);
        final b = DateTime(_range!.end.year, _range!.end.month, _range!.end.day);
        if (d.isBefore(a) || d.isAfter(b)) return false;
      }
      if (q.isNotEmpty && !p.clientName.toLowerCase().contains(q) && !'${p.saleNumber ?? p.cuentaId}'.contains(q)) return false;
      return true;
    }).toList();
  }

  List<CobranzaPago> get _filtered {
    final l = _base.where((p) => _estado == 'todos' || _grupo(p) == _estado).toList();
    l.sort((a, b) {
      final c = switch (_sortBy) {
        'monto' => a.amountUsd.compareTo(b.amountUsd),
        'cliente' => a.clientName.toLowerCase().compareTo(b.clientName.toLowerCase()),
        _ => a.createdAt.compareTo(b.createdAt),
      };
      return _asc ? c : -c;
    });
    return l;
  }

  bool get _hasFilters => _range != null || _cur != null || _sortBy != 'fecha' || _asc;

  DateTimeRange _rangeFor(String k) {
    final n = DateTime.now();
    final t = DateTime(n.year, n.month, n.day);
    return switch (k) {
      'hoy' => DateTimeRange(start: t, end: t),
      'semana' => DateTimeRange(start: t.subtract(Duration(days: t.weekday - 1)), end: t),
      _ => DateTimeRange(start: DateTime(t.year, t.month, 1), end: t),
    };
  }

  static bool _same(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;

  String? get _quickKey {
    final r = _range;
    if (r == null) return null;
    for (final k in const ['hoy', 'semana', 'mes']) {
      final x = _rangeFor(k);
      if (_same(r.start, x.start) && _same(r.end, x.end)) return k;
    }
    return null;
  }

  Future<void> _pickRange() async {
    final r = await showDateRangePicker(context: context, firstDate: DateTime(2024), lastDate: DateTime.now().add(const Duration(days: 1)), initialDateRange: _range);
    if (r != null) _up(() => _range = r);
  }

  String get _filtersText => [
        if (_estado != 'todos') {'transito': 'en tránsito', 'recibido': 'recibido por Cobranza', 'rechazado': 'rechazados'}[_estado]!,
        if (_range != null) 'del ${_fmt.format(_range!.start)} al ${_fmt.format(_range!.end)}',
        if (_cur != null) 'moneda $_cur',
        if (_q.text.trim().isNotEmpty) '"${_q.text.trim()}"',
      ].join(' · ');

  Future<void> _pdf({required bool print}) async {
    final list = _filtered;
    if (list.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No hay cobros con estos filtros.')));
      return;
    }
    final cp = Provider.of<CurrencyProvider>(context, listen: false);
    final bytes = await buildCobranzaListPdf(list: list, title: 'Efectivo recibido', company: cp.companyName, rif: cp.companyRif, logoUrl: cp.companyLogoUrl, filtersSummary: _filtersText);
    if (print) {
      await Printing.layoutPdf(name: 'efectivo_recibido.pdf', onLayout: (_) async => bytes);
    } else {
      await saveBytes(bytes, 'efectivo_recibido_${DateFormat('yyyyMMdd_HHmm').format(DateTime.now())}.pdf', 'application/pdf');
    }
  }

  String _sum(Iterable<CobranzaPago> l) {
    final by = <String, double>{};
    for (final p in l) {
      by[p.currency] = (by[p.currency] ?? 0) + p.amount;
    }
    if (by.isEmpty) return fmtMoney(0, 'USD');
    return by.entries.map((e) => fmtMoney(e.value, e.key)).join(' + ');
  }

  Color _color(String g) => switch (g) {
        'transito' => Colors.orange.shade800,
        'recibido' => Colors.green.shade700,
        'rechazado' => Colors.red.shade700,
        _ => Theme.of(context).colorScheme.primary,
      };

  /// Hoja de filtros (mismo estilo que en Mis cobros): período, moneda y orden.
  Future<void> _openFilters() {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setS) {
        _sheetSet = setS;
        final cs = Theme.of(ctx).colorScheme;
        final n = _filtered.length;
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * .85),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(18, 0, 18, 16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Filtros', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: cs.onSurfaceVariant)),
                const SizedBox(height: 10),
                Text('Período', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
                const SizedBox(height: 6),
                Wrap(spacing: 8, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
                  for (final k in const [('hoy', 'Hoy'), ('semana', 'Esta semana'), ('mes', 'Este mes')])
                    ChoiceChip(label: Text(k.$2), selected: _quickKey == k.$1, visualDensity: VisualDensity.compact, onSelected: (_) => _up(() => _range = _quickKey == k.$1 ? null : _rangeFor(k.$1))),
                  OutlinedButton.icon(
                    onPressed: _pickRange,
                    icon: const Icon(Icons.date_range_rounded, size: 18),
                    label: Text(_range == null ? 'Fechas' : (_same(_range!.start, _range!.end) ? _fmt.format(_range!.start) : '${_fmt.format(_range!.start)} – ${_fmt.format(_range!.end)}')),
                  ),
                ]),
                const SizedBox(height: 14),
                Text('Moneda', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
                const SizedBox(height: 6),
                Wrap(spacing: 8, children: [
                  for (final m in const [(null, 'Todas'), ('USD', 'Dólares'), ('COP', 'Pesos')])
                    ChoiceChip(label: Text(m.$2), selected: _cur == m.$1, visualDensity: VisualDensity.compact, onSelected: (_) => _up(() => _cur = m.$1)),
                ]),
                const SizedBox(height: 14),
                Text('Ordenar por', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
                const SizedBox(height: 6),
                Row(children: [
                  Expanded(
                    child: Wrap(spacing: 8, children: [
                      for (final o in const [('fecha', 'Fecha'), ('monto', 'Monto'), ('cliente', 'Cliente')])
                        ChoiceChip(label: Text(o.$2), selected: _sortBy == o.$1, visualDensity: VisualDensity.compact, onSelected: (_) => _up(() => _sortBy = o.$1)),
                    ]),
                  ),
                  IconButton.outlined(
                    tooltip: _asc ? 'Ascendente (toca para descendente)' : 'Descendente (toca para ascendente)',
                    visualDensity: VisualDensity.compact,
                    icon: Icon(_asc ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded, size: 18),
                    onPressed: () => _up(() => _asc = !_asc),
                  ),
                ]),
                const SizedBox(height: 14),
                Row(children: [
                  if (_hasFilters)
                    TextButton(
                      onPressed: () => _up(() {
                        _range = null;
                        _cur = null;
                        _sortBy = 'fecha';
                        _asc = false;
                      }),
                      child: const Text('Limpiar'),
                    ),
                  const Spacer(),
                  FilledButton(onPressed: () => Navigator.pop(ctx), child: Text('Ver $n ${n == 1 ? 'cobro' : 'cobros'}')),
                ]),
              ]),
            ),
          ),
        );
      }),
    ).whenComplete(() => _sheetSet = null);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final base = _base;
    final list = _filtered;
    final por = {for (final g in const ['transito', 'recibido', 'rechazado']) g: base.where((p) => _grupo(p) == g).toList()};
    // pestañas de colores: cada una con su total y la cantidad de cobros
    Widget tab(String key, String titulo, List<CobranzaPago> l) {
      final c = _color(key);
      final sel = _estado == key;
      return Padding(
        padding: const EdgeInsets.only(right: 8),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => setState(() => _estado = key),
          child: Container(
            width: 168,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: sel ? c : c.withAlpha(22),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: sel ? c : c.withAlpha(110), width: sel ? 1.6 : 1),
            ),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Text(titulo, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: sel ? Colors.white : c)),
              const SizedBox(height: 2),
              Text(key == 'todos' ? '${l.length} ${l.length == 1 ? 'cobro' : 'cobros'}' : _sum(l), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w900, color: sel ? Colors.white : c)),
              Text(key == 'todos' ? 'en efectivo' : '${l.length} ${l.length == 1 ? 'cobro' : 'cobros'}', style: TextStyle(fontSize: 11.5, color: sel ? Colors.white70 : cs.onSurfaceVariant)),
            ]),
          ),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Efectivo recibido'),
        actions: [
          appBarMenu<String>(
            context,
            icon: Icons.ios_share_outlined,
            label: 'Exportar',
            tooltip: 'Imprimir o descargar en PDF',
            onSelected: (v) => _pdf(print: v == 'print'),
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'print', child: ListTile(leading: Icon(Icons.print_rounded), title: Text('Imprimir'), dense: true, contentPadding: EdgeInsets.zero)),
              PopupMenuItem(value: 'pdf', child: ListTile(leading: Icon(Icons.picture_as_pdf_outlined), title: Text('Descargar PDF'), dense: true, contentPadding: EdgeInsets.zero)),
            ],
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(child: Column(mainAxisSize: MainAxisSize.min, children: [Text(_error!), const SizedBox(height: 8), OutlinedButton(onPressed: _load, child: const Text('Reintentar'))]))
              : Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 900),
                    child: Column(children: [
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.fromLTRB(12, 8, 4, 4),
                        child: Row(children: [
                          tab('todos', 'Todos', base),
                          tab('transito', 'En tránsito (contigo)', por['transito']!),
                          tab('recibido', 'Recibido por Cobranza', por['recibido']!),
                          tab('rechazado', 'Rechazado (no suma)', por['rechazado']!),
                        ]),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
                        child: SizedBox(
                          height: 44,
                          child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                            Expanded(
                              child: TextField(
                                controller: _q,
                                expands: true,
                                maxLines: null,
                                minLines: null,
                                textAlignVertical: TextAlignVertical.center,
                                style: const TextStyle(fontSize: 13),
                                onChanged: (_) => setState(() {}),
                                decoration: InputDecoration(
                                  isDense: true,
                                  border: const OutlineInputBorder(),
                                  contentPadding: const EdgeInsets.symmetric(horizontal: 10),
                                  hintText: 'Cliente o N° factura',
                                  hintStyle: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
                                  prefixIcon: const Icon(Icons.search_rounded, size: 18),
                                  prefixIconConstraints: const BoxConstraints(minWidth: 30),
                                  suffixIcon: _q.text.isEmpty ? null : GestureDetector(onTap: () => setState(_q.clear), child: const Icon(Icons.close_rounded, size: 16)),
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Badge(
                              isLabelVisible: _hasFilters,
                              smallSize: 9,
                              child: IconButton.outlined(tooltip: 'Filtros', onPressed: _openFilters, icon: const Icon(Icons.tune_rounded)),
                            ),
                          ]),
                        ),
                      ),
                      Expanded(
                        child: list.isEmpty
                            ? Center(child: Text('No hay cobros en efectivo con estos filtros.', style: TextStyle(color: cs.onSurfaceVariant)))
                            : ListView(padding: const EdgeInsets.fromLTRB(14, 10, 14, 28), children: [
                                for (final p in list)
                                  Container(
                                    margin: const EdgeInsets.only(bottom: 8),
                                    padding: const EdgeInsets.all(12),
                                    decoration: BoxDecoration(color: cs.surfaceContainerHighest.withAlpha(80), borderRadius: BorderRadius.circular(12), border: Border(left: BorderSide(color: _color(_grupo(p)), width: 4))),
                                    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                      Expanded(
                                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                          Text(p.clientName, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5)),
                                          Text('Pedido #${p.saleNumber ?? p.cuentaId}  ·  ${_dt.format(p.createdAt)}', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                                          const SizedBox(height: 4),
                                          Text(p.statusLabel, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: _color(_grupo(p)))),
                                        ]),
                                      ),
                                      Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                                        Text(fmtMoney(p.amount, p.currency), style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 14)),
                                        if (p.currency != 'USD') Text('≈ ${fmtMoney(p.amountUsd, 'USD')}', style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
                                      ]),
                                    ]),
                                  ),
                              ]),
                      ),
                    ]),
                  ),
                ),
    );
  }
}
