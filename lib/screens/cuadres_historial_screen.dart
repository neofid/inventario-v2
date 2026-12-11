import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../services/supabase_service.dart';
import '../utils/cuadre_pdf.dart';

final _day = DateFormat('dd/MM/yyyy');

/// Historial de cuadres de caja guardados: uno por día, con lo que decía el sistema, lo contado, la diferencia y lo llevado a caja mayor.
/// Cada día se puede abrir para imprimirlo (con el detalle de ingresos), y todo el listado se puede imprimir con totales.
class CuadresHistorialScreen extends StatefulWidget {
  /// Dentro de otra pantalla (pestaña del cuadre): sin barra propia.
  final bool embedded;
  const CuadresHistorialScreen({super.key, this.embedded = false});

  @override
  State<CuadresHistorialScreen> createState() => _CuadresHistorialScreenState();
}

class _CuadresHistorialScreenState extends State<CuadresHistorialScreen> {
  List<Map<String, dynamic>> _rows = [];
  bool _loading = true;
  String? _error;
  bool _onlyDiff = false;
  DateTimeRange? _range;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final r = await SupabaseService.getCashReconciliations();
      if (!mounted) return;
      setState(() {
        _rows = r;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _error = 'No se pudo cargar el historial. Revisa tu conexión.';
        _loading = false;
      });
    }
  }

  double _n(Object? v) => ((v as num?) ?? 0).toDouble();
  String _money(String cur, double v) => '${v < 0 ? '-' : ''}${cur == 'COP' ? 'COP ' : '\$'}${NumberFormat('#,##0.00', 'es').format(v.abs())}';
  DateTime _dateOf(Map<String, dynamic> r) => DateTime.parse('${r['reconciliation_date']}');
  bool _hasDiff(Map<String, dynamic> r) => r['difference'] != null && _n(r['difference']).abs() > 0.004;

  /// Cuadres agrupados por día (más reciente primero), con los filtros aplicados.
  List<MapEntry<String, List<Map<String, dynamic>>>> get _days {
    final m = <String, List<Map<String, dynamic>>>{};
    for (final r in _rows) {
      final d = _dateOf(r);
      if (_range != null && (d.isBefore(_range!.start) || d.isAfter(_range!.end))) continue;
      m.putIfAbsent('${r['reconciliation_date']}', () => []).add(r);
    }
    var l = m.entries.toList();
    if (_onlyDiff) l = [for (final e in l) if (e.value.any(_hasDiff)) e];
    l.sort((a, b) => b.key.compareTo(a.key));
    return l;
  }

  Future<void> _pickRange() async {
    final picked = await showDateRangePicker(context: context, firstDate: DateTime(2024), lastDate: DateTime.now(), initialDateRange: _range);
    if (picked != null) setState(() => _range = picked);
  }

  void _printDay(List<Map<String, dynamic>> rs) {
    final first = rs.first;
    showCuadrePrintSheet(
      context,
      date: _dateOf(first),
      by: '${first['reconciled_by'] ?? ''}',
      notes: first['notes'] as String?,
      sections: [for (final r in rs) CuadreSection.fromSaved(r)],
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final days = _days;
    final all = [for (final e in days) ...e.value];
    // totales del listado que se ve
    double diffUsd = 0, diffCop = 0, safeUsd = 0, safeCop = 0;
    for (final r in all) {
      if (r['currency'] == 'USD') {
        diffUsd += _n(r['difference']);
        safeUsd += _n(r['amount_to_safe']);
      } else {
        diffCop += _n(r['difference']);
        safeCop += _n(r['amount_to_safe']);
      }
    }
    final withDiff = days.where((e) => e.value.any(_hasDiff)).length;
    final printBtn = IconButton(
      tooltip: 'Imprimir / exportar el historial',
      icon: const Icon(Icons.print_rounded),
      onPressed: _loading || days.isEmpty
          ? null
          : () => showCuadresHistorialPrintSheet(context, rows: all, rangeLabel: _range == null ? 'todos los cuadres' : '${_day.format(_range!.start)} al ${_day.format(_range!.end)}'),
    );
    final body = Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 900),
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : _error != null
                  ? Center(child: Text(_error!, style: TextStyle(color: cs.error)))
                  : ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 24), children: [
                      Wrap(spacing: 6, runSpacing: 6, children: [
                        FilterChip(label: const Text('Solo con diferencia'), selected: _onlyDiff, onSelected: (v) => setState(() => _onlyDiff = v)),
                        ActionChip(
                          avatar: const Icon(Icons.calendar_today_rounded, size: 16),
                          label: Text(_range == null ? 'Fechas' : '${_day.format(_range!.start)} al ${_day.format(_range!.end)}'),
                          onPressed: _pickRange,
                        ),
                        if (_range != null) ActionChip(label: const Text('Quitar fechas'), onPressed: () => setState(() => _range = null)),
                      ]),
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(color: cs.primaryContainer.withAlpha(90), borderRadius: BorderRadius.circular(14), border: Border.all(color: cs.primary.withAlpha(120))),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text('Totales · ${days.length} cuadre${days.length == 1 ? '' : 's'} · $withDiff con diferencia', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
                          const SizedBox(height: 6),
                          Wrap(spacing: 28, runSpacing: 4, children: [
                            _tot('Diferencia en dólares', diffUsd == 0 ? 'Sin diferencia' : _money('USD', diffUsd), diffUsd == 0 ? null : (diffUsd < 0 ? cs.error : Colors.orange.shade800)),
                            _tot('Diferencia en pesos', diffCop == 0 ? 'Sin diferencia' : _money('COP', diffCop), diffCop == 0 ? null : (diffCop < 0 ? cs.error : Colors.orange.shade800)),
                            _tot('Llevado a caja mayor (USD)', _money('USD', safeUsd), null),
                            _tot('Llevado a caja mayor (COP)', _money('COP', safeCop), null),
                          ]),
                        ]),
                      ),
                      const SizedBox(height: 12),
                      if (days.isEmpty)
                        Padding(padding: const EdgeInsets.all(30), child: Center(child: Text(_rows.isEmpty ? 'Todavía no hay cuadres guardados.' : 'No hay cuadres con esos filtros.', style: TextStyle(color: cs.onSurfaceVariant)))),
                      for (final e in days) _dayCard(e.key, e.value, cs),
                    ]),
        ),
      );
    if (widget.embedded) {
      return Column(children: [
        Padding(padding: const EdgeInsets.only(right: 8), child: Align(alignment: Alignment.centerRight, child: printBtn)),
        Expanded(child: body),
      ]);
    }
    return Scaffold(appBar: AppBar(title: const Text('Historial de cuadres'), actions: [printBtn]), body: body);
  }

  Widget _tot(String label, String value, Color? color) => Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        Text(label, style: const TextStyle(fontSize: 11.5)),
        Text(value, style: TextStyle(fontSize: 17, fontWeight: FontWeight.w900, color: color)),
      ]);

  Widget _dayCard(String key, List<Map<String, dynamic>> rs, ColorScheme cs) {
    final d = DateTime.parse(key);
    rs.sort((a, b) => '${a['currency']}'.compareTo('${b['currency']}') * -1); // dólares primero
    final anyDiff = rs.any(_hasDiff);
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
      decoration: BoxDecoration(borderRadius: BorderRadius.circular(14), border: Border.all(color: anyDiff ? Colors.orange.shade700 : cs.outlineVariant)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(anyDiff ? Icons.warning_amber_rounded : Icons.check_circle_rounded, size: 20, color: anyDiff ? Colors.orange.shade800 : Colors.green.shade700),
          const SizedBox(width: 8),
          Expanded(child: Text(_day.format(d), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15))),
          if ('${rs.first['reconciled_by'] ?? ''}'.isNotEmpty) Text('Cuadró: ${rs.first['reconciled_by']}', style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
          IconButton(tooltip: 'Imprimir este cuadre', icon: const Icon(Icons.print_rounded, size: 20), onPressed: () => _printDay(rs)),
        ]),
        for (final r in rs) _curRow(r, cs),
        if (((rs.first['notes'] as String?) ?? '').isNotEmpty)
          Padding(padding: const EdgeInsets.only(top: 4), child: Text('Notas: ${rs.first['notes']}', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant))),
      ]),
    );
  }

  Widget _curRow(Map<String, dynamic> r, ColorScheme cs) {
    final cur = '${r['currency']}';
    final exp = _n(r['closing_balance']);
    final counted = r['counted_amount'] == null ? null : _n(r['counted_amount']);
    final diff = counted == null ? null : counted - exp;
    final String status = diff == null ? 'sin conteo' : (diff.abs() <= 0.004 ? 'cuadra' : (diff > 0 ? 'sobran ${_money(cur, diff)}' : 'faltan ${_money(cur, diff.abs())}'));
    final color = diff == null ? cs.onSurfaceVariant : (diff.abs() <= 0.004 ? Colors.green.shade800 : Colors.orange.shade900);
    return Padding(
      padding: const EdgeInsets.only(top: 5),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SizedBox(width: 62, child: Text(cur == 'USD' ? 'Dólares' : 'Pesos', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5))),
        Expanded(
          child: Text(
            'Debía haber ${_money(cur, exp)}${counted == null ? '' : ' · Contado ${_money(cur, counted)}'} · ',
            style: const TextStyle(fontSize: 12.5),
          ),
        ),
        Text(status, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: color)),
        if (_n(r['amount_to_safe']) > 0) Text('  ·  A caja mayor ${_money(cur, _n(r['amount_to_safe']))}', style: const TextStyle(fontSize: 12.5)),
      ]),
    );
  }
}

/// El historial de cuadres para ir dentro de la pantalla del cuadre (pestaña).
class CuadresHistorialView extends CuadresHistorialScreen {
  const CuadresHistorialView({super.key}) : super(embedded: true);
}
