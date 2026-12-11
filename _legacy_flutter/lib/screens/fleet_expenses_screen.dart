import 'package:inventario/utils/pdf_doc.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import '../services/supabase_service.dart';

/// Tipos de gasto de la flota (los que se eligen al registrar un retiro o un consumo de inventario).
const kFleetExpenseTypes = ['Gasolina', 'Mecánica y reparaciones', 'Repuestos', 'Aceite y filtros', 'Peajes', 'Viáticos del chofer', 'Otros'];

/// Gastos por camión: lo que sale de caja chica con concepto de flota o viáticos, y el inventario que consume cada camión.
class FleetExpensesScreen extends StatefulWidget {
  const FleetExpensesScreen({super.key});

  @override
  State<FleetExpensesScreen> createState() => _FleetExpensesScreenState();
}

class _FleetExpensesScreenState extends State<FleetExpensesScreen> {
  static final _money = NumberFormat('#,##0.00', 'es');
  static final _date = DateFormat('dd/MM/yyyy');
  List<Map<String, dynamic>> _rows = [];
  List<Map<String, dynamic>> _trucks = [];
  bool _loading = true;
  String? _error;
  int? _truck;
  String? _type;
  String _origin = 'todos';
  DateTime? _from;
  DateTime? _to;

  @override
  void initState() {
    super.initState();
    _from = DateTime(DateTime.now().year, DateTime.now().month, 1);
    _load();
  }

  String _m(num v) => '\$${_money.format(v)}';
  double _n(dynamic v) => (v as num?)?.toDouble() ?? 0;

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final r = await Future.wait<Object?>([
        SupabaseService.getFleetExpenses(from: _from, to: _to, truckId: _truck, type: _type),
        SupabaseService.getFleetTrucks().catchError((_) => <Map<String, dynamic>>[]),
      ]);
      if (!mounted) return;
      setState(() {
        _rows = r[0] as List<Map<String, dynamic>>;
        _trucks = r[1] as List<Map<String, dynamic>>;
        _error = null;
        _loading = false;
      });
    } catch (e) {
      if (mounted) setState(() { _error = '$e'; _loading = false; });
    }
  }

  List<Map<String, dynamic>> get _shown => _origin == 'todos' ? _rows : [for (final r in _rows) if (r['origen'] == _origin) r];

  Future<void> _pick(bool from) async {
    final d = await showDatePicker(context: context, initialDate: (from ? _from : _to) ?? DateTime.now(), firstDate: DateTime(2020), lastDate: DateTime.now().add(const Duration(days: 30)));
    if (d == null) return;
    setState(() => from ? _from = d : _to = d);
    _load();
  }

  Future<pw.Document> _pdf() async {
    final pdf = newPdfDoc();
    final byTruck = <String, List<Map<String, dynamic>>>{};
    for (final r in _shown) {
      byTruck.putIfAbsent('${r['camion'] ?? 'Sin camión'}', () => []).add(r);
    }
    final total = _shown.fold<double>(0, (s, r) => s + _n(r['monto_usd']));
    final filtro = [
      if (_from != null || _to != null) 'Del ${_from != null ? _date.format(_from!) : '…'} al ${_to != null ? _date.format(_to!) : '…'}',
      if (_truck != null) 'Camión: ${_trucks.firstWhere((t) => t['id'] == _truck, orElse: () => {'name': ''})['name']}',
      if (_type != null) 'Tipo: $_type',
      if (_origin != 'todos') 'Origen: $_origin',
    ].join(' · ');
    pdf.addPage(pw.MultiPage(
      pageFormat: PdfPageFormat.letter,
      margin: const pw.EdgeInsets.all(28),
      maxPages: 200,
      build: (ctx) => [
        pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, children: [
          pw.Text('Gastos por camión', style: pw.TextStyle(fontSize: 16, fontWeight: pw.FontWeight.bold)),
          pw.Text(DateFormat('dd/MM/yyyy hh:mm a', 'es').format(DateTime.now()), style: const pw.TextStyle(fontSize: 9)),
        ]),
        if (filtro.isNotEmpty) pw.Text(filtro, style: const pw.TextStyle(fontSize: 10, color: PdfColors.grey700)),
        pw.SizedBox(height: 8),
        for (final e in (byTruck.entries.toList()..sort((a, b) => a.key.compareTo(b.key)))) ...[
          pw.Text(e.key, style: pw.TextStyle(fontSize: 12, fontWeight: pw.FontWeight.bold)),
          pw.SizedBox(height: 3),
          pw.TableHelper.fromTextArray(
            headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 8.5),
            cellStyle: const pw.TextStyle(fontSize: 8.5),
            headerDecoration: const pw.BoxDecoration(color: PdfColors.grey200),
            cellPadding: const pw.EdgeInsets.symmetric(horizontal: 3, vertical: 3),
            columnWidths: {0: const pw.FixedColumnWidth(54), 1: const pw.FixedColumnWidth(58), 2: const pw.FixedColumnWidth(92), 3: const pw.FlexColumnWidth(1), 4: const pw.FixedColumnWidth(60)},
            cellAlignments: {0: pw.Alignment.centerLeft, 1: pw.Alignment.centerLeft, 2: pw.Alignment.centerLeft, 3: pw.Alignment.centerLeft, 4: pw.Alignment.centerRight},
            headers: ['Fecha', 'Origen', 'Tipo', 'Detalle', 'Monto USD'],
            data: [
              for (final r in e.value) [_date.format(DateTime.parse('${r['fecha']}')), r['origen'], r['tipo'], '${r['detalle']}', _m(_n(r['monto_usd']))],
              ['Total (${e.value.length})', '', '', '', _m(e.value.fold<double>(0, (s, r) => s + _n(r['monto_usd'])))],
            ],
          ),
          pw.SizedBox(height: 10),
        ],
        pw.Divider(thickness: 1.2),
        pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, children: [
          pw.Text('TOTAL GENERAL (${_shown.length} registros)', style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold)),
          pw.Text(_m(total), style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold)),
        ]),
      ],
    ));
    return pdf;
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final shown = _shown;
    final total = shown.fold<double>(0, (s, r) => s + _n(r['monto_usd']));
    final byType = <String, double>{};
    for (final r in shown) {
      byType['${r['tipo']}'] = (byType['${r['tipo']}'] ?? 0) + _n(r['monto_usd']);
    }
    return Scaffold(
      appBar: AppBar(
        title: const Text('Gastos por camión'),
        actions: [
          IconButton(
            tooltip: 'Imprimir',
            icon: const Icon(Icons.print_outlined),
            onPressed: shown.isEmpty ? null : () async => Printing.layoutPdf(onLayout: (_) async => (await _pdf()).save(), name: 'Gastos por camión'),
          ),
          IconButton(
            tooltip: 'Exportar PDF',
            icon: const Icon(Icons.picture_as_pdf_outlined),
            onPressed: shown.isEmpty ? null : () async => Printing.sharePdf(bytes: await (await _pdf()).save(), filename: 'gastos_por_camion.pdf'),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(child: Text(_error!))
              : ListView(padding: const EdgeInsets.all(16), children: [
                  Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                    OutlinedButton.icon(onPressed: () => _pick(true), icon: const Icon(Icons.calendar_today_rounded, size: 16), label: Text(_from == null ? 'Desde' : _date.format(_from!))),
                    OutlinedButton.icon(onPressed: () => _pick(false), icon: const Icon(Icons.calendar_today_rounded, size: 16), label: Text(_to == null ? 'Hasta' : _date.format(_to!))),
                    if (_from != null || _to != null) TextButton(onPressed: () { setState(() { _from = null; _to = null; }); _load(); }, child: const Text('Quitar fechas')),
                    DropdownButtonHideUnderline(
                      child: DropdownButton<int?>(
                        value: _truck,
                        hint: const Text('Todos los camiones'),
                        items: [const DropdownMenuItem<int?>(value: null, child: Text('Todos los camiones')), for (final t in _trucks) DropdownMenuItem<int?>(value: (t['id'] as num).toInt(), child: Text('${t['name']}'))],
                        onChanged: (v) { setState(() => _truck = v); _load(); },
                      ),
                    ),
                    DropdownButtonHideUnderline(
                      child: DropdownButton<String?>(
                        value: _type,
                        hint: const Text('Todos los tipos'),
                        items: [const DropdownMenuItem<String?>(value: null, child: Text('Todos los tipos')), for (final t in kFleetExpenseTypes) DropdownMenuItem<String?>(value: t, child: Text(t))],
                        onChanged: (v) { setState(() => _type = v); _load(); },
                      ),
                    ),
                    DropdownButtonHideUnderline(
                      child: DropdownButton<String>(
                        value: _origin,
                        items: const [
                          DropdownMenuItem(value: 'todos', child: Text('Caja e inventario')),
                          DropdownMenuItem(value: 'Caja chica', child: Text('Solo caja chica')),
                          DropdownMenuItem(value: 'Inventario', child: Text('Solo inventario')),
                        ],
                        onChanged: (v) => setState(() => _origin = v ?? 'todos'),
                      ),
                    ),
                  ]),
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(color: cs.primaryContainer.withAlpha(70), borderRadius: BorderRadius.circular(12)),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('Total del período: ${_m(total)}  ·  ${shown.length} registros', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
                      const SizedBox(height: 6),
                      Wrap(spacing: 14, runSpacing: 4, children: [for (final e in (byType.entries.toList()..sort((a, b) => b.value.compareTo(a.value)))) Text('${e.key}: ${_m(e.value)}', style: const TextStyle(fontSize: 12.5))]),
                    ]),
                  ),
                  const SizedBox(height: 12),
                  if (shown.isEmpty) const Padding(padding: EdgeInsets.all(24), child: Center(child: Text('No hay gastos con esos filtros'))),
                  for (final r in shown)
                    Card(
                      margin: const EdgeInsets.only(bottom: 8),
                      child: ListTile(
                        dense: true,
                        leading: Icon(r['origen'] == 'Inventario' ? Icons.inventory_2_outlined : Icons.payments_outlined),
                        title: Text('${r['camion'] ?? 'Sin camión'} · ${r['tipo']}', style: const TextStyle(fontWeight: FontWeight.w700)),
                        subtitle: Text('${_date.format(DateTime.parse('${r['fecha']}'))} · ${r['origen']}${(r['ref'] ?? '').toString().isEmpty ? '' : ' N° ${r['ref']}'} · ${r['detalle']}'),
                        trailing: Text(_m(_n(r['monto_usd'])), style: const TextStyle(fontWeight: FontWeight.w800)),
                      ),
                    ),
                ]),
    );
  }
}
