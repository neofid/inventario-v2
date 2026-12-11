import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:printing/printing.dart';
import 'package:provider/provider.dart';
import '../providers/currency_provider.dart';
import '../services/supabase_service.dart';
import '../utils/nomina_recibo_pdf.dart';

final _f2 = NumberFormat('#,##0.##', 'es');
final _usd = NumberFormat('#,##0.00', 'es');
String _err(Object e) => '$e'.replaceAll('PostgrestException(message: ', '').replaceAll(RegExp(r', code:.*'), '').replaceAll('Exception: ', '');
String _fecha(Object? v) {
  final d = DateTime.tryParse('$v');
  return d == null ? '' : DateFormat('dd/MM/yyyy').format(d);
}

/// Nómina → Utilidades: cálculo anual del bono de fin de año (Art. 132 L.O.T.T.T.), prorrateado por los días que
/// cada empleado trabajó en el año. Se calcula, se revisa/ajusta antes de pagar, y al marcar como pagada queda
/// congelada -- igual que una corrida de nómina normal.
class NominaUtilidadesTab extends StatefulWidget {
  const NominaUtilidadesTab({super.key});
  @override
  State<NominaUtilidadesTab> createState() => _NominaUtilidadesTabState();
}

class _NominaUtilidadesTabState extends State<NominaUtilidadesTab> with AutomaticKeepAliveClientMixin {
  bool _loading = true;
  String? _error;
  List<Map<String, dynamic>> _corridas = [];
  int _anio = DateTime.now().year;
  List<Map<String, dynamic>>? _detalle; // cálculo actual en pantalla (sin guardar o ya guardado)
  Map<String, dynamic>? _corridaActual; // si el año ya tiene una corrida guardada
  bool _calculando = false;
  bool _guardando = false;
  final _nota = TextEditingController();

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _nota.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final r = await SupabaseService.getNominaUtilidadesCorridas();
      if (!mounted) return;
      setState(() {
        _corridas = r;
        _loading = false;
        _error = null;
        final existente = r.where((c) => (c['anio'] as num).toInt() == _anio).toList();
        if (existente.isNotEmpty) {
          _corridaActual = existente.first;
          _detalle = [for (final e in (existente.first['detalle'] as List? ?? const [])) Map<String, dynamic>.from(e as Map)];
          _nota.text = '${existente.first['nota'] ?? ''}';
        } else {
          _corridaActual = null;
          _detalle = null;
          _nota.clear();
        }
      });
    } catch (e) {
      if (mounted) setState(() { _error = _err(e); _loading = false; });
    }
  }

  void _snack(String t) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t)));

  bool get _pagado => _corridaActual?['pagado'] == true;

  Future<void> _calcular() async {
    setState(() => _calculando = true);
    try {
      final r = await SupabaseService.calcularNominaUtilidades(_anio);
      if (!mounted) return;
      setState(() {
        _detalle = r;
        _corridaActual = null;
      });
      if (r.isEmpty) _snack('Ningún empleado trabajó en $_anio');
    } catch (e) {
      _snack(_err(e));
    } finally {
      if (mounted) setState(() => _calculando = false);
    }
  }

  Future<void> _guardar() async {
    if (_detalle == null || _detalle!.isEmpty) return;
    setState(() => _guardando = true);
    try {
      await SupabaseService.saveNominaUtilidades(anio: _anio, fechaPago: DateTime.now(), detalle: _detalle!, nota: _nota.text.trim().isEmpty ? null : _nota.text.trim());
      await _load();
      if (mounted) _snack('Cálculo de utilidades $_anio guardado');
    } catch (e) {
      _snack(_err(e));
    } finally {
      if (mounted) setState(() => _guardando = false);
    }
  }

  Future<void> _marcarPagada() async {
    final id = _corridaActual?['id'];
    if (id == null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Marcar como pagada'),
        content: Text('Las utilidades de $_anio (total ${_usd.format(_detalle!.fold<double>(0, (s, e) => s + ((e['monto_usd'] as num?) ?? 0).toDouble()))}) quedarán congeladas y no se podrán editar. ¿Continuar?'),
        actions: [TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancelar')), FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Marcar pagada'))],
      ),
    );
    if (ok != true) return;
    try {
      await SupabaseService.markNominaUtilidadesPagada((id as num).toInt());
      await _load();
      if (mounted) _snack('Utilidades $_anio marcadas como pagadas');
    } catch (e) {
      _snack(_err(e));
    }
  }

  Future<void> _imprimir(List<Map<String, dynamic>> detalle, int anio, {required bool recibos}) async {
    final cp = Provider.of<CurrencyProvider>(context, listen: false);
    final fechaPago = DateTime.tryParse('${_corridaActual?['fecha_pago'] ?? ''}') ?? DateTime.now();
    try {
      final bytes = recibos
          ? await buildUtilidadesRecibosPdf(anio: anio, fechaPago: fechaPago, filas: detalle, company: cp.companyName, rif: cp.companyRif, logoUrl: cp.companyLogoUrl)
          : await buildUtilidadesResumenPdf(anio: anio, fechaPago: fechaPago, filas: detalle, company: cp.companyName, rif: cp.companyRif, logoUrl: cp.companyLogoUrl);
      await Printing.layoutPdf(name: '${recibos ? 'recibos' : 'resumen'}-utilidades-$anio.pdf', onLayout: (_) async => bytes);
    } catch (e) {
      if (mounted) _snack(_err(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final cs = Theme.of(context).colorScheme;
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) return Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(_error!, style: TextStyle(color: cs.error))));
    final total = (_detalle ?? const []).fold<double>(0, (s, e) => s + ((e['monto_usd'] as num?) ?? 0).toDouble());
    final historial = _corridas.where((c) => (c['anio'] as num).toInt() != _anio).toList();

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 40),
        children: [
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(color: cs.surfaceContainerLow, borderRadius: BorderRadius.circular(14), border: Border.all(color: cs.outlineVariant)),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Utilidades (bono de fin de año)', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
              const SizedBox(height: 4),
              Text('Calcula el bono del año para todos los empleados que trabajaron algo en él, prorrateado por sus días activos. Revísalo antes de guardar.',
                  style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
              const SizedBox(height: 12),
              Row(children: [
                SizedBox(
                  width: 110,
                  child: DropdownButtonFormField<int>(
                    initialValue: _anio,
                    decoration: const InputDecoration(labelText: 'Año', isDense: true, border: OutlineInputBorder()),
                    items: [for (var y = DateTime.now().year; y >= DateTime.now().year - 5; y--) DropdownMenuItem(value: y, child: Text('$y'))],
                    onChanged: _calculando ? null : (v) { if (v != null) { setState(() => _anio = v); _load(); } },
                  ),
                ),
                const SizedBox(width: 10),
                FilledButton.icon(
                  onPressed: (_calculando || _pagado) ? null : _calcular,
                  icon: _calculando ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.calculate_outlined),
                  label: Text(_detalle == null ? 'Calcular' : 'Recalcular'),
                ),
                if (_pagado) ...[
                  const SizedBox(width: 10),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    decoration: BoxDecoration(color: cs.primaryContainer, borderRadius: BorderRadius.circular(10)),
                    child: Text('Pagada el ${_fecha(_corridaActual?['pagado_at'])}', style: TextStyle(fontWeight: FontWeight.w700, color: cs.onPrimaryContainer, fontSize: 12)),
                  ),
                ],
              ]),
            ]),
          ),
          const SizedBox(height: 16),
          if (_detalle != null) ...[
            Row(children: [
              Text('Detalle $_anio', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
              const Spacer(),
              Text('${_detalle!.length} ${_detalle!.length == 1 ? 'empleado' : 'empleados'} · Total ${_usd.format(total)}', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant, fontWeight: FontWeight.w700)),
            ]),
            const SizedBox(height: 8),
            Container(
              decoration: BoxDecoration(border: Border.all(color: cs.outlineVariant), borderRadius: BorderRadius.circular(12)),
              child: Column(children: [
                for (final e in _detalle!)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(border: Border(bottom: BorderSide(color: cs.outlineVariant))),
                    child: Row(children: [
                      Expanded(
                        flex: 3,
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text('${e['nombre']}', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                          Text('${e['dias_trabajados']} días trabajados · ${_f2.format((e['dias_utilidades'] as num?) ?? 0)} días de utilidades', style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
                        ]),
                      ),
                      Text('\$${_usd.format((e['monto_usd'] as num?) ?? 0)}', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
                    ]),
                  ),
              ]),
            ),
            const SizedBox(height: 12),
            TextField(controller: _nota, enabled: !_pagado, decoration: const InputDecoration(labelText: 'Nota (opcional)', isDense: true, border: OutlineInputBorder())),
            const SizedBox(height: 12),
            Wrap(spacing: 8, runSpacing: 8, children: [
              if (!_pagado)
                FilledButton.icon(
                  onPressed: _guardando ? null : _guardar,
                  icon: _guardando ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.save_outlined),
                  label: Text(_corridaActual == null ? 'Guardar cálculo' : 'Actualizar cálculo'),
                ),
              if (_corridaActual != null && !_pagado)
                OutlinedButton.icon(onPressed: _marcarPagada, icon: const Icon(Icons.check_circle_outline_rounded), label: const Text('Marcar como pagada')),
              OutlinedButton.icon(onPressed: () => _imprimir(_detalle!, _anio, recibos: true), icon: const Icon(Icons.print_outlined), label: const Text('Imprimir recibos')),
              OutlinedButton.icon(onPressed: () => _imprimir(_detalle!, _anio, recibos: false), icon: const Icon(Icons.summarize_outlined), label: const Text('Imprimir resumen')),
            ]),
          ] else
            Padding(padding: const EdgeInsets.symmetric(vertical: 18), child: Text('Elige el año y presiona Calcular para ver el bono de cada empleado.', style: TextStyle(color: cs.onSurfaceVariant))),
          const SizedBox(height: 24),
          if (historial.isNotEmpty) ...[
            const Text('Años anteriores', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
            const SizedBox(height: 8),
            for (final c in historial)
              Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(color: cs.surfaceContainerLowest, borderRadius: BorderRadius.circular(12), border: Border.all(color: cs.outlineVariant)),
                child: Row(children: [
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('Utilidades ${c['anio']}', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                      Text('${c['pagado'] == true ? 'Pagada el ${_fecha(c['pagado_at'])}' : 'Sin pagar'} · Total \$${_usd.format((c['total_usd'] as num?) ?? 0)}', style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
                    ]),
                  ),
                  IconButton(
                    tooltip: 'Imprimir recibos',
                    visualDensity: VisualDensity.compact,
                    icon: Icon(Icons.print_outlined, size: 18, color: cs.primary),
                    onPressed: () => _imprimir([for (final e in (c['detalle'] as List? ?? const [])) Map<String, dynamic>.from(e as Map)], (c['anio'] as num).toInt(), recibos: true),
                  ),
                ]),
              ),
          ],
        ],
      ),
    );
  }
}
