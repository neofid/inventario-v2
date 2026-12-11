import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:printing/printing.dart';
import 'package:provider/provider.dart';
import '../providers/currency_provider.dart';
import '../services/supabase_service.dart';
import '../utils/nomina_recibo_pdf.dart';
import '../utils/thousands_formatter.dart';

final _f2 = NumberFormat('#,##0.##', 'es');
String _err(Object e) => '$e'.replaceAll('PostgrestException(message: ', '').replaceAll(RegExp(r', code:.*'), '').replaceAll('Exception: ', '');
String _fecha(Object? v) {
  final d = DateTime.tryParse('$v');
  return d == null ? '' : DateFormat('dd/MM/yyyy').format(d);
}

/// Nómina → Horas extras: quien administra apunta día a día las horas de cada empleado. Quedan pendientes y el Pago las trae solas
/// a la próxima quincena; al guardar el pago pasan a «pagadas».
class NominaHorasExtrasTab extends StatefulWidget {
  const NominaHorasExtrasTab({super.key});
  @override
  State<NominaHorasExtrasTab> createState() => _NominaHorasExtrasTabState();
}

class _NominaHorasExtrasTabState extends State<NominaHorasExtrasTab> with AutomaticKeepAliveClientMixin {
  List<Map<String, dynamic>> _empleados = [];
  List<Map<String, dynamic>> _regs = [];
  bool _loading = true;
  String? _error;
  int? _emp;
  DateTime _fechaSel = DateTime.now();
  final _horas = TextEditingController();
  final _nota = TextEditingController();
  bool _saving = false;
  bool _verPagadas = false;
  bool _todoElHistorial = false;
  final _buscar = TextEditingController();

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _horas.dispose();
    _nota.dispose();
    _buscar.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final r = await Future.wait([SupabaseService.getNominaEmpleados(), SupabaseService.getNominaHorasExtras(todo: _todoElHistorial)]);
      if (!mounted) return;
      setState(() {
        _empleados = [for (final e in r[0]) if ('${e['estado']}' == 'activo') e];
        _regs = r[1];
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

  void _snack(String t) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t)));

  Future<void> _apuntar() async {
    final h = parseFormattedNumber(_horas.text);
    if (_emp == null) return _snack('Elige el empleado');
    if (h == null || h <= 0) return _snack('Escribe las horas');
    setState(() => _saving = true);
    try {
      await SupabaseService.addNominaHorasExtra(empleadoId: _emp!, fecha: _fechaSel, horas: h, nota: _nota.text.trim().isEmpty ? null : _nota.text.trim());
      _horas.clear();
      _nota.clear();
      await _load();
      if (mounted) _snack('Horas apuntadas: pasan solas al próximo pago');
    } catch (e) {
      _snack(_err(e));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// Imprime (o guarda en PDF) el detalle de horas extras ya pagadas de una quincena: fecha, horas y la nota
  /// de por qué se trabajó, por cada empleado, con el total de cada uno y el total general.
  Future<void> _imprimirPagadas(int pagoId, List<Map<String, dynamic>> regs) async {
    final cp = Provider.of<CurrencyProvider>(context, listen: false);
    try {
      final bytes = await buildHorasExtrasPdf(
        periodo: '${regs.first['periodo'] ?? ''}',
        pagoId: pagoId,
        registros: regs,
        company: cp.companyName,
        rif: cp.companyRif,
        logoUrl: cp.companyLogoUrl,
      );
      await Printing.layoutPdf(name: 'horas-extras-pago-$pagoId.pdf', onLayout: (_) async => bytes);
    } catch (e) {
      if (mounted) _snack(_err(e));
    }
  }

  Future<void> _borrar(Map<String, dynamic> r) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Quitar horas apuntadas'),
        content: Text('Se quitan ${_f2.format(r['horas'])} h de ${r['nombre']} del ${_fecha(r['fecha'])}. ¿Continuar?'),
        actions: [TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancelar')), FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Quitar'))],
      ),
    );
    if (ok != true) return;
    try {
      await SupabaseService.deleteNominaHorasExtra((r['id'] as num).toInt());
      await _load();
    } catch (e) {
      _snack(_err(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final cs = Theme.of(context).colorScheme;
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) return Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(_error!, style: TextStyle(color: cs.error))));
    final q = _buscar.text.trim().toLowerCase();
    bool coincide(Map<String, dynamic> r) =>
        q.isEmpty || '${r['nombre']}'.toLowerCase().contains(q) || '${r['periodo'] ?? ''}'.toLowerCase().contains(q);
    final pend = [for (final r in _regs) if (r['corrida_id'] == null && coincide(r)) r];
    final pagadas = [for (final r in _regs) if (r['corrida_id'] != null && coincide(r)) r];
    // pendientes agrupadas por empleado
    final porEmp = <String, List<Map<String, dynamic>>>{};
    for (final r in pend) {
      porEmp.putIfAbsent('${r['nombre']}', () => []).add(r);
    }
    final nombres = porEmp.keys.toList()..sort();
    // pagadas agrupadas por quincena (pago #)
    final porQuincena = <int, List<Map<String, dynamic>>>{};
    for (final r in pagadas) {
      porQuincena.putIfAbsent((r['corrida_id'] as num).toInt(), () => []).add(r);
    }
    final pagos = porQuincena.keys.toList()..sort((a, b) => b.compareTo(a));
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 40),
        children: [
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(color: cs.surfaceContainerLow, borderRadius: BorderRadius.circular(14), border: Border.all(color: cs.outlineVariant)),
            child: LayoutBuilder(builder: (context, box) {
              final wide = box.maxWidth > 640;
              final empleado = DropdownButtonFormField<int>(
                initialValue: _emp,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Empleado', isDense: true, border: OutlineInputBorder()),
                items: [for (final e in _empleados) DropdownMenuItem(value: (e['id'] as num).toInt(), child: Text('${e['nombre']}', overflow: TextOverflow.ellipsis))],
                onChanged: (v) => setState(() => _emp = v),
              );
              final fecha = OutlinedButton.icon(
                onPressed: () async {
                  final d = await showDatePicker(context: context, initialDate: _fechaSel, firstDate: DateTime.now().subtract(const Duration(days: 120)), lastDate: DateTime.now());
                  if (d != null) setState(() => _fechaSel = d);
                },
                icon: const Icon(Icons.calendar_today_rounded, size: 16),
                label: Text(DateFormat('dd/MM/yyyy').format(_fechaSel)),
              );
              final horas = TextField(
                controller: _horas,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')), ThousandsInputFormatter()],
                decoration: const InputDecoration(labelText: 'Horas', suffixText: 'h', isDense: true, border: OutlineInputBorder()),
                onSubmitted: (_) => _apuntar(),
              );
              final nota = TextField(controller: _nota, decoration: const InputDecoration(labelText: 'Nota (opcional)', isDense: true, border: OutlineInputBorder()));
              final boton = FilledButton.icon(
                onPressed: _saving ? null : _apuntar,
                icon: _saving ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.add_rounded),
                label: const Text('Apuntar horas'),
              );
              return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('Apuntar horas extras', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                const SizedBox(height: 4),
                Text('Lo que apuntes queda pendiente y se cruza solo con el próximo pago de nómina.', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
                const SizedBox(height: 12),
                if (wide)
                  Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Expanded(flex: 4, child: empleado),
                    const SizedBox(width: 10),
                    fecha,
                    const SizedBox(width: 10),
                    SizedBox(width: 110, child: horas),
                    const SizedBox(width: 10),
                    Expanded(flex: 3, child: nota),
                    const SizedBox(width: 10),
                    boton,
                  ])
                else ...[
                  empleado,
                  const SizedBox(height: 10),
                  Row(children: [fecha, const SizedBox(width: 10), Expanded(child: horas)]),
                  const SizedBox(height: 10),
                  nota,
                  const SizedBox(height: 10),
                  SizedBox(width: double.infinity, child: boton),
                ],
              ]);
            }),
          ),
          const SizedBox(height: 18),
          TextField(
            controller: _buscar,
            decoration: InputDecoration(
              labelText: 'Buscar por empleado o quincena',
              isDense: true,
              border: const OutlineInputBorder(),
              prefixIcon: const Icon(Icons.search_rounded, size: 20),
              suffixIcon: _buscar.text.isEmpty ? null : IconButton(icon: const Icon(Icons.close_rounded, size: 18), onPressed: () => setState(_buscar.clear)),
            ),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 14),
          Row(children: [
            const Text('Pendientes por pagar', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
            const Spacer(),
            Text('${_f2.format(pend.fold<double>(0, (s, r) => s + ((r['horas'] as num?) ?? 0).toDouble()))} h en total', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant, fontWeight: FontWeight.w700)),
          ]),
          const SizedBox(height: 8),
          if (pend.isEmpty)
            Padding(padding: const EdgeInsets.symmetric(vertical: 18), child: Text('No hay horas pendientes. Lo que apuntes aparecerá aquí.', style: TextStyle(color: cs.onSurfaceVariant))),
          for (final n in nombres)
            Container(
              margin: const EdgeInsets.only(bottom: 10),
              padding: const EdgeInsets.fromLTRB(14, 10, 8, 8),
              decoration: BoxDecoration(color: cs.surface, borderRadius: BorderRadius.circular(12), border: Border.all(color: cs.outlineVariant)),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Expanded(child: Text(n, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14))),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                    decoration: BoxDecoration(color: cs.primaryContainer, borderRadius: BorderRadius.circular(10)),
                    child: Text('${_f2.format(porEmp[n]!.fold<double>(0, (s, r) => s + ((r['horas'] as num?) ?? 0).toDouble()))} h', style: TextStyle(fontWeight: FontWeight.w800, color: cs.onPrimaryContainer)),
                  ),
                ]),
                for (final r in porEmp[n]!)
                  Row(children: [
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Text('${_fecha(r['fecha'])} · ${_f2.format(r['horas'])} h${(r['nota'] ?? '').toString().isEmpty ? '' : ' · ${r['nota']}'}${(r['creado_por'] ?? '').toString().isEmpty ? '' : ' · ${r['creado_por']}'}',
                            style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
                      ),
                    ),
                    IconButton(tooltip: 'Quitar', visualDensity: VisualDensity.compact, icon: Icon(Icons.delete_outline_rounded, size: 18, color: cs.error), onPressed: () => _borrar(r)),
                  ]),
              ]),
            ),
          const SizedBox(height: 4),
          Row(children: [
            InkWell(
              onTap: () => setState(() => _verPagadas = !_verPagadas),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(children: [
                  Icon(_verPagadas ? Icons.expand_less_rounded : Icons.expand_more_rounded, color: cs.primary),
                  const SizedBox(width: 6),
                  Text('Ya pagadas: ${pagadas.length}', style: TextStyle(fontWeight: FontWeight.w700, color: cs.primary)),
                ]),
              ),
            ),
            const Spacer(),
            TextButton.icon(
              onPressed: () {
                setState(() => _todoElHistorial = !_todoElHistorial);
                _load();
              },
              icon: Icon(_todoElHistorial ? Icons.history_toggle_off_rounded : Icons.history_rounded, size: 16),
              label: Text(_todoElHistorial ? 'Solo últimos 120 días' : 'Ver todo el historial'),
            ),
          ]),
          if (_verPagadas)
            if (pagadas.isEmpty)
              Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: Text('No hay nada que coincida.', style: TextStyle(color: cs.onSurfaceVariant)))
            else
              for (final pagoId in pagos)
                Container(
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.fromLTRB(14, 10, 8, 8),
                  decoration: BoxDecoration(color: cs.surfaceContainerLowest, borderRadius: BorderRadius.circular(12), border: Border.all(color: cs.outlineVariant)),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      Expanded(child: Text('${porQuincena[pagoId]!.first['periodo'] ?? 'Pago'} · pago #$pagoId', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13))),
                      IconButton(
                        tooltip: 'Imprimir estas horas extras',
                        visualDensity: VisualDensity.compact,
                        icon: Icon(Icons.print_outlined, size: 18, color: cs.primary),
                        onPressed: () => _imprimirPagadas(pagoId, porQuincena[pagoId]!),
                      ),
                    ]),
                    for (final r in porQuincena[pagoId]!)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 3),
                        child: Text(
                          '${_fecha(r['fecha'])} · ${r['nombre']} · ${_f2.format(r['horas'])} h${(r['nota'] ?? '').toString().isEmpty ? '' : ' · ${r['nota']}'}${(r['creado_por'] ?? '').toString().isEmpty ? '' : ' · ${r['creado_por']}'}',
                          style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
                        ),
                      ),
                  ]),
                ),
        ],
      ),
    );
  }
}
