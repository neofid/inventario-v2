import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../services/supabase_service.dart';
import '../utils/cuadre_pdf.dart';

final _usd = NumberFormat('#,##0.00', 'es');
final _cop = NumberFormat('#,##0', 'es');
final _day = DateFormat('dd/MM/yyyy');

/// Todo el dinero recibido en efectivo bajo cualquier concepto (entregas de vendedores, cobros directos de clientes en la oficina,
/// fletes, préstamos cobrados, etc.), con totales por origen y por moneda: para cuadrar la caja.
class IngresosEfectivoScreen extends StatefulWidget {
  final DateTime? initialDate;
  const IngresosEfectivoScreen({super.key, this.initialDate});

  @override
  State<IngresosEfectivoScreen> createState() => _IngresosEfectivoScreenState();
}

class _IngresosEfectivoScreenState extends State<IngresosEfectivoScreen> {
  late DateTimeRange _range;
  String _preset = 'hoy';
  final Set<String> _origins = {}; // vacío = todos
  List<Map<String, dynamic>> _rows = [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    final d = widget.initialDate ?? DateTime.now();
    final day = DateTime(d.year, d.month, d.day);
    _range = DateTimeRange(start: day, end: day);
    final now = DateTime.now();
    _preset = (day.year == now.year && day.month == now.month && day.day == now.day) ? 'hoy' : 'fechas';
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final r = await SupabaseService.getIngresosEfectivo(from: _range.start, to: _range.end);
      if (!mounted) return;
      setState(() {
        _rows = r;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _error = 'No se pudo cargar. Revisa tu conexión e intenta de nuevo.';
        _loading = false;
      });
    }
  }

  void _setPreset(String p) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    setState(() {
      _preset = p;
      if (p == 'hoy') _range = DateTimeRange(start: today, end: today);
      if (p == 'semana') _range = DateTimeRange(start: today.subtract(Duration(days: today.weekday - 1)), end: today);
      if (p == 'mes') _range = DateTimeRange(start: DateTime(today.year, today.month, 1), end: today);
    });
    _load();
  }

  Future<void> _pickRange() async {
    final picked = await showDateRangePicker(context: context, firstDate: DateTime(2024), lastDate: DateTime.now(), initialDateRange: _range);
    if (picked == null) return;
    setState(() {
      _range = picked;
      _preset = 'fechas';
    });
    _load();
  }

  bool _isUsd(Map<String, dynamic> r) => r['currency'] == 'USD';
  double _amt(Map<String, dynamic> r) => ((r['amount'] as num?) ?? 0).toDouble();
  String _money(String cur, double v) => cur == 'USD' ? '\$${_usd.format(v)}' : 'COP ${_cop.format(v)}';

  List<Map<String, dynamic>> get _shown => [for (final r in _rows) if (_origins.isEmpty || _origins.contains(r['origen'])) r];

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final shown = _shown;
    final totalUsd = shown.where(_isUsd).fold<double>(0, (s, r) => s + _amt(r));
    final totalCop = shown.where((r) => !_isUsd(r)).fold<double>(0, (s, r) => s + _amt(r));
    // por origen: cantidad, dólares y pesos (sobre todo lo cargado, para que los chips muestren los totales completos)
    final byOrigin = <String, ({int n, double usd, double cop})>{};
    for (final r in _rows) {
      final o = r['origen'] as String? ?? 'Otros';
      final cur = byOrigin[o] ?? (n: 0, usd: 0.0, cop: 0.0);
      byOrigin[o] = (n: cur.n + 1, usd: cur.usd + (_isUsd(r) ? _amt(r) : 0), cop: cur.cop + (_isUsd(r) ? 0 : _amt(r)));
    }
    final origins = byOrigin.keys.toList()..sort((a, b) => byOrigin[b]!.usd.compareTo(byOrigin[a]!.usd));
    final label = _range.start == _range.end ? _day.format(_range.start) : '${_day.format(_range.start)} al ${_day.format(_range.end)}';

    return Scaffold(
      appBar: AppBar(
        title: const Text('Ingresos en efectivo'),
        actions: [
          IconButton(
            tooltip: 'Imprimir / exportar (con totales y detalle)',
            icon: const Icon(Icons.print_rounded),
            onPressed: _loading || shown.isEmpty ? null : () => showIngresosPrintSheet(context, rangeLabel: label, rows: shown),
          ),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 900),
          child: ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 24), children: [
            Wrap(spacing: 6, runSpacing: 6, children: [
              ChoiceChip(label: const Text('Hoy'), selected: _preset == 'hoy', onSelected: (_) => _setPreset('hoy')),
              ChoiceChip(label: const Text('Esta semana'), selected: _preset == 'semana', onSelected: (_) => _setPreset('semana')),
              ChoiceChip(label: const Text('Este mes'), selected: _preset == 'mes', onSelected: (_) => _setPreset('mes')),
              ActionChip(
                avatar: const Icon(Icons.calendar_today_rounded, size: 16),
                label: Text(_preset == 'fechas' ? label : 'Fechas'),
                onPressed: _pickRange,
              ),
            ]),
            const SizedBox(height: 12),
            if (_loading)
              const Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator()))
            else if (_error != null)
              Padding(padding: const EdgeInsets.all(24), child: Center(child: Text(_error!, style: TextStyle(color: cs.error))))
            else ...[
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(color: cs.primaryContainer.withAlpha(90), borderRadius: BorderRadius.circular(14), border: Border.all(color: cs.primary.withAlpha(120))),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(_origins.isEmpty ? 'Total recibido · $label' : 'Total de lo seleccionado · $label', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
                  const SizedBox(height: 4),
                  Wrap(spacing: 24, runSpacing: 4, children: [
                    Text('\$${_usd.format(totalUsd)}', style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w900)),
                    if (totalCop > 0) Text('COP ${_cop.format(totalCop)}', style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w900)),
                  ]),
                  Text('${shown.length} ingreso${shown.length == 1 ? '' : 's'}', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                ]),
              ),
              const SizedBox(height: 14),
              if (_rows.isEmpty)
                const Padding(padding: EdgeInsets.all(24), child: Center(child: Text('No hay ingresos en efectivo en este período.')))
              else ...[
                Text('Por origen (toca para filtrar)', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: cs.onSurface)),
                const SizedBox(height: 6),
                for (final o in origins)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () => setState(() => _origins.contains(o) ? _origins.remove(o) : _origins.add(o)),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                        decoration: BoxDecoration(
                          color: _origins.contains(o) ? cs.primaryContainer.withAlpha(110) : null,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: _origins.contains(o) ? cs.primary : cs.outlineVariant),
                        ),
                        child: Row(children: [
                          Expanded(
                            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Text(o, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5)),
                              Text('${byOrigin[o]!.n} ingreso${byOrigin[o]!.n == 1 ? '' : 's'}', style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
                            ]),
                          ),
                          Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                            if (byOrigin[o]!.usd != 0) Text('\$${_usd.format(byOrigin[o]!.usd)}', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
                            if (byOrigin[o]!.cop != 0) Text('COP ${_cop.format(byOrigin[o]!.cop)}', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
                          ]),
                        ]),
                      ),
                    ),
                  ),
                const SizedBox(height: 10),
                Text('Detalle', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: cs.onSurface)),
                const SizedBox(height: 6),
                for (final r in shown)
                  Container(
                    margin: const EdgeInsets.only(bottom: 6),
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                    decoration: BoxDecoration(borderRadius: BorderRadius.circular(12), border: Border.all(color: cs.outlineVariant)),
                    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(r['concept'] as String? ?? '', style: const TextStyle(fontSize: 12.5), maxLines: 3, overflow: TextOverflow.ellipsis),
                          const SizedBox(height: 2),
                          Text(
                            '${r['origen']}${(r['seller'] as String? ?? '').isEmpty ? '' : ' · ${r['seller']}'}${r['entrega_id'] == null ? '' : ' · entrega N° ${r['entrega_id'].toString().padLeft(4, '0')}'}'
                            ' · ${(r['fecha'] as String? ?? '').split('-').reversed.join('/')}',
                            style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
                          ),
                        ]),
                      ),
                      const SizedBox(width: 10),
                      Text(_money(r['currency'] as String, _amt(r)), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
                    ]),
                  ),
              ],
            ],
          ]),
        ),
      ),
    );
  }
}
