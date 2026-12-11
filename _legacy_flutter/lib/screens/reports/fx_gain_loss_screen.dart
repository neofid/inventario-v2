import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import '../../services/supabase_service.dart';
import '../../utils/pdf_doc.dart';

final _f2 = NumberFormat('#,##0.00', 'es');
String _err(Object e) => '$e'.replaceAll('PostgrestException(message: ', '').replaceAll(RegExp(r', code:.*'), '').replaceAll('Exception: ', '');
const _meses = ['ENERO', 'FEBRERO', 'MARZO', 'ABRIL', 'MAYO', 'JUNIO', 'JULIO', 'AGOSTO', 'SEPTIEMBRE', 'OCTUBRE', 'NOVIEMBRE', 'DICIEMBRE'];
const _nombreMoneda = {'VES': 'Bolívares (Bs)', 'COP': 'Pesos colombianos (COP)'};
double _d(Object? v) => (v as num?)?.toDouble() ?? 0;

/// Diferencial cambiario realizado: si, con todo lo que entró y salió en bolívares y en pesos, se ganó o se
/// perdió valor en dólares por el movimiento de la tasa. Cada bolívar/peso se trata como si fuera inventario
/// con su propio costo en dólares (a la tasa del día que entró) y, al salir, se consume primero el más antiguo
/// (FIFO): la diferencia entre lo que valía en dólares cuando entró y cuando salió es la ganancia o pérdida.
class FxGainLossScreen extends StatefulWidget {
  const FxGainLossScreen({super.key});
  @override
  State<FxGainLossScreen> createState() => _FxGainLossScreenState();
}

class _FxGainLossScreenState extends State<FxGainLossScreen> {
  bool _todoElHistorial = true;
  DateTime _mes = DateTime(DateTime.now().year, DateTime.now().month);
  bool _loading = true;
  String? _error;
  Map<String, dynamic>? _data;
  final Set<String> _expandidas = {};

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
      final r = await SupabaseService.getDiferencialCambiario(anio: _todoElHistorial ? null : _mes.year, mes: _todoElHistorial ? null : _mes.month);
      if (!mounted) return;
      setState(() {
        _data = r;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = _err(e);
        _loading = false;
      });
    }
  }

  void _cambiarMes(int delta) {
    setState(() => _mes = DateTime(_mes.year, _mes.month + delta));
    _load();
  }

  /// Lo que ganó (suma de los positivos), lo que perdió (suma de los negativos, en valor absoluto) y la
  /// diferencia neta entre ambos, de las cuatro fuentes (Bs, COP, comisiones de traspasos y facturas en pesos).
  ({double ganado, double perdido, double neto}) get _resumen {
    final d = _data;
    if (d == null) return (ganado: 0, perdido: 0, neto: 0);
    final valores = <double>[
      for (final m in (d['monedas'] as List? ?? const [])) _d((m as Map)['ganancia_perdida_usd']),
      if (d['comisiones_traspasos_usd'] != null) _d((d['comisiones_traspasos_usd'] as Map)['total_usd']),
      if (d['facturas_en_pesos'] != null) _d((d['facturas_en_pesos'] as Map)['total_usd']),
    ];
    final ganado = valores.where((v) => v > 0).fold(0.0, (s, v) => s + v);
    final perdido = valores.where((v) => v < 0).fold(0.0, (s, v) => s - v);
    return (ganado: ganado, perdido: perdido, neto: ganado - perdido);
  }

  Future<void> _imprimir() async {
    final bytes = await _buildPdf();
    await Printing.layoutPdf(onLayout: (_) async => bytes, name: 'diferencial-cambiario.pdf');
  }

  Future<Uint8List> _buildPdf() async {
    final d = _data!;
    final monedas = [for (final m in (d['monedas'] as List? ?? const [])) Map<String, dynamic>.from(m as Map)];
    final comisiones = d['comisiones_traspasos_usd'] as Map?;
    final facturas = d['facturas_en_pesos'] as Map?;
    final doc = newPdfDoc(title: 'Diferencial cambiario');
    pw.Widget fila(String a, double v, {bool bold = false}) => pw.Padding(
          padding: const pw.EdgeInsets.symmetric(vertical: 2),
          child: pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, children: [
            pw.Text(a, style: pw.TextStyle(fontSize: bold ? 11 : 10, fontWeight: bold ? pw.FontWeight.bold : null)),
            pw.Text('${v >= 0 ? '+' : ''}\$${_f2.format(v)}', style: pw.TextStyle(fontSize: bold ? 11 : 10, fontWeight: bold ? pw.FontWeight.bold : null, color: v >= 0 ? PdfColors.green800 : PdfColors.red800)),
          ]),
        );
    doc.addPage(pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(28),
      header: (_) => pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
        pw.Text('DIFERENCIAL CAMBIARIO', style: pw.TextStyle(fontSize: 16, fontWeight: pw.FontWeight.bold)),
        pw.Text(_todoElHistorial ? 'Todo el historial' : '${_meses[_mes.month - 1]} ${_mes.year}', style: const pw.TextStyle(fontSize: 11)),
        pw.SizedBox(height: 10),
      ]),
      build: (_) => [
        for (final m in monedas) ...[
          fila(_nombreMoneda[m['moneda']] ?? '${m['moneda']}', _d(m['ganancia_perdida_usd'])),
        ],
        if (comisiones != null) fila('Comisiones de traspasos en dólares', _d(comisiones['total_usd'])),
        if (facturas != null) fila('Facturas de importación en pesos', _d(facturas['total_usd'])),
        pw.Divider(),
        fila('Ganado', _resumen.ganado),
        fila('Perdido', -_resumen.perdido),
        pw.SizedBox(height: 4),
        fila(_resumen.neto >= 0 ? 'Diferencia neta a favor' : 'Diferencia neta en contra', _resumen.neto, bold: true),
      ],
      footer: (ctx) => pw.Align(alignment: pw.Alignment.centerRight, child: pw.Text('Página ${ctx.pageNumber} de ${ctx.pagesCount}', style: const pw.TextStyle(fontSize: 8))),
    ));
    return doc.save();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Diferencial cambiario'),
        actions: [if (_data != null) IconButton(tooltip: 'Imprimir / PDF', icon: const Icon(Icons.print_outlined), onPressed: _imprimir)],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 820),
          child: Column(children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: Row(children: [
                Expanded(
                  child: SegmentedButton<bool>(
                    showSelectedIcon: false,
                    style: const ButtonStyle(visualDensity: VisualDensity.compact),
                    segments: const [
                      ButtonSegment(value: true, label: Text('Todo el historial')),
                      ButtonSegment(value: false, label: Text('Por mes')),
                    ],
                    selected: {_todoElHistorial},
                    onSelectionChanged: (v) {
                      setState(() => _todoElHistorial = v.first);
                      _load();
                    },
                  ),
                ),
              ]),
            ),
            if (!_todoElHistorial)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
                child: Row(children: [
                  IconButton(icon: const Icon(Icons.chevron_left_rounded), onPressed: () => _cambiarMes(-1)),
                  Expanded(child: Center(child: Text('${_meses[_mes.month - 1]} ${_mes.year}', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)))),
                  IconButton(icon: const Icon(Icons.chevron_right_rounded), onPressed: () => _cambiarMes(1)),
                ]),
              ),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : _error != null
                      ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(_error!, style: TextStyle(color: cs.error))))
                      : _body(cs),
            ),
          ]),
        ),
      ),
    );
  }

  Widget _body(ColorScheme cs) {
    final monedas = [for (final m in (_data!['monedas'] as List? ?? const [])) Map<String, dynamic>.from(m as Map)];
    final comisiones = _data!['comisiones_traspasos_usd'] as Map?;
    final facturas = _data!['facturas_en_pesos'] as Map?;
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 32), children: [
        _resumenCard(cs),
        const SizedBox(height: 12),
        for (final m in monedas) _monedaCard(m, cs),
        if (comisiones != null) _comisionesCard(Map<String, dynamic>.from(comisiones), cs),
        if (facturas != null) _facturasPesosCard(Map<String, dynamic>.from(facturas), cs),
        const SizedBox(height: 8),
        Text(
          'Se calcula tratando cada bolívar y cada peso como si fuera inventario: entra a la tasa del día y, al salir, se consume primero el más antiguo (FIFO). Un traspaso entre dos cuentas de la misma moneda no cuenta (no hay conversión real).',
          style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
        ),
      ]),
    );
  }

  /// Lo ganado contra lo perdido en las cuatro fuentes, y la diferencia neta entre ambos.
  Widget _resumenCard(ColorScheme cs) {
    final r = _resumen;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Resumen general', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
          const SizedBox(height: 10),
          Row(children: [
            Expanded(child: Text('Ganado', style: TextStyle(color: cs.onSurfaceVariant))),
            Text('+\$${_f2.format(r.ganado)}', style: TextStyle(fontWeight: FontWeight.w800, color: Colors.green.shade700)),
          ]),
          const SizedBox(height: 4),
          Row(children: [
            Expanded(child: Text('Perdido', style: TextStyle(color: cs.onSurfaceVariant))),
            Text('-\$${_f2.format(r.perdido)}', style: TextStyle(fontWeight: FontWeight.w800, color: Colors.red.shade700)),
          ]),
          const Divider(height: 18),
          Row(children: [
            Expanded(child: Text(r.neto >= 0 ? 'Diferencia neta a favor' : 'Diferencia neta en contra', style: const TextStyle(fontWeight: FontWeight.w800))),
            Text('${r.neto >= 0 ? '+' : ''}\$${_f2.format(r.neto)}', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 18, color: r.neto >= 0 ? Colors.green.shade700 : Colors.red.shade700)),
          ]),
        ]),
      ),
    );
  }

  Widget _monedaCard(Map<String, dynamic> m, ColorScheme cs) {
    final moneda = '${m['moneda']}';
    final ganancia = _d(m['ganancia_perdida_usd']);
    final sinOrigen = _d(m['sin_origen_conocido']);
    final eventos = [for (final e in (m['eventos'] as List? ?? const [])) Map<String, dynamic>.from(e as Map)];
    final color = ganancia >= 0 ? Colors.green.shade700 : Colors.red.shade700;
    final abierto = _expandidas.contains(moneda);
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(_nombreMoneda[moneda] ?? moneda, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
          const Divider(height: 18),
          Row(children: [
            Expanded(child: Text(ganancia >= 0 ? 'Ganancia realizada' : 'Pérdida realizada', style: TextStyle(fontWeight: FontWeight.w700, color: color))),
            Text('${ganancia >= 0 ? '+' : ''}\$${_f2.format(ganancia)}', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 18, color: color)),
          ]),
          if (sinOrigen > 0.01) ...[
            const SizedBox(height: 8),
            Text('Nota: \$${_f2.format(sinOrigen)} (en ${moneda == 'COP' ? 'pesos' : 'bolívares'}) salieron sin que el sistema supiera a qué tasa habían entrado — esa parte no se contó ni como ganancia ni como pérdida.',
                style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
          ],
          if (eventos.isNotEmpty) ...[
            const SizedBox(height: 8),
            InkWell(
              onTap: () => setState(() => abierto ? _expandidas.remove(moneda) : _expandidas.add(moneda)),
              child: Row(children: [
                Icon(abierto ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: 20, color: cs.primary),
                const SizedBox(width: 4),
                Text('Ver el detalle (${eventos.length})', style: TextStyle(color: cs.primary, fontWeight: FontWeight.w700)),
              ]),
            ),
            if (abierto)
              for (final e in eventos)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Row(children: [
                    Expanded(
                      child: Text(
                        '${DateFormat('dd/MM/yyyy').format(DateTime.parse('${e['fecha']}'))} · ${e['origen']} · ${_f2.format(_d(e['monto']))} $moneda · entró a ${_f2.format(_d(e['tasa_entrada']))}, salió a ${_f2.format(_d(e['tasa_salida']))}'
                        '${e['aproximado'] == true ? ' (tasa aproximada)' : ''}',
                        style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    Text(
                      '${_d(e['ganancia_usd']) >= 0 ? '+' : ''}\$${_f2.format(_d(e['ganancia_usd']))}',
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: _d(e['ganancia_usd']) >= 0 ? Colors.green.shade700 : Colors.red.shade700),
                    ),
                  ]),
                ),
          ],
        ]),
      ),
    );
  }

  /// Traspasos entre dos cuentas en dólares (p. ej. Zelle → Binance): no hay tasa (misma moneda a ambos
  /// lados), pero la comisión que se cobra por mover el dinero es una pérdida real, así que se cuenta aparte.
  Widget _comisionesCard(Map<String, dynamic> c, ColorScheme cs) {
    final total = _d(c['total_usd']);
    final eventos = [for (final e in (c['eventos'] as List? ?? const [])) Map<String, dynamic>.from(e as Map)];
    final abierto = _expandidas.contains('_comisiones_usd');
    if (eventos.isEmpty) return const SizedBox.shrink();
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Comisiones de traspasos en dólares', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
          Text('Por ejemplo, Zelle → Binance: no cambia la moneda, pero la comisión sí cuesta.', style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
          const Divider(height: 18),
          Row(children: [
            const Expanded(child: Text('Pérdida por comisiones', style: TextStyle(fontWeight: FontWeight.w700, color: Colors.red))),
            Text('\$${_f2.format(total)}', style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 18, color: Colors.red)),
          ]),
          const SizedBox(height: 8),
          InkWell(
            onTap: () => setState(() => abierto ? _expandidas.remove('_comisiones_usd') : _expandidas.add('_comisiones_usd')),
            child: Row(children: [
              Icon(abierto ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: 20, color: cs.primary),
              const SizedBox(width: 4),
              Text('Ver el detalle (${eventos.length})', style: TextStyle(color: cs.primary, fontWeight: FontWeight.w700)),
            ]),
          ),
          if (abierto)
            for (final e in eventos)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(children: [
                  Expanded(
                    child: Text('${DateFormat('dd/MM/yyyy').format(DateTime.parse('${e['fecha']}'))} · ${e['origen'] ?? ''}', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant), overflow: TextOverflow.ellipsis),
                  ),
                  Text('\$${_f2.format(_d(e['ganancia_usd']))}', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Colors.red)),
                ]),
              ),
        ]),
      ),
    );
  }

  /// Facturas de importación en pesos pagadas directamente en dólares (p. ej. Grupo Paters): la factura se
  /// carga a una sola tasa fija, pero cada abono se anotó a la tasa real de ese día. Si esa tasa fue más
  /// favorable, se necesitaron menos dólares de los presupuestados para cubrir los mismos pesos.
  Widget _facturasPesosCard(Map<String, dynamic> f, ColorScheme cs) {
    final total = _d(f['total_usd']);
    final eventos = [for (final e in (f['eventos'] as List? ?? const [])) Map<String, dynamic>.from(e as Map)];
    if (eventos.isEmpty) return const SizedBox.shrink();
    final color = total >= 0 ? Colors.green.shade700 : Colors.red.shade700;
    final abierto = _expandidas.contains('_facturas_pesos');
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Facturas de importación en pesos', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
          Text('Factura en pesos, pagada en dólares: si la tasa real del pago fue mejor que la de carga, se ganó.', style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
          const Divider(height: 18),
          Row(children: [
            Expanded(child: Text(total >= 0 ? 'Ganancia realizada' : 'Pérdida realizada', style: TextStyle(fontWeight: FontWeight.w700, color: color))),
            Text('${total >= 0 ? '+' : ''}\$${_f2.format(total)}', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 18, color: color)),
          ]),
          const SizedBox(height: 8),
          InkWell(
            onTap: () => setState(() => abierto ? _expandidas.remove('_facturas_pesos') : _expandidas.add('_facturas_pesos')),
            child: Row(children: [
              Icon(abierto ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: 20, color: cs.primary),
              const SizedBox(width: 4),
              Text('Ver el detalle (${eventos.length})', style: TextStyle(color: cs.primary, fontWeight: FontWeight.w700)),
            ]),
          ),
          if (abierto)
            for (final e in eventos) ...[
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(children: [
                  Expanded(
                    child: Text(
                      '${e['factura']} · ${e['proveedor'] ?? ''} · ${_f2.format(_d(e['pesos_cubiertos']))} COP a ${_f2.format(_d(e['tasa_factura']))}',
                      style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  Text(
                    '${_d(e['ganancia_usd']) >= 0 ? '+' : ''}\$${_f2.format(_d(e['ganancia_usd']))}',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: _d(e['ganancia_usd']) >= 0 ? Colors.green.shade700 : Colors.red.shade700),
                  ),
                ]),
              ),
              if (_d(e['sin_tasa_anotada']) > 0.01)
                Padding(
                  padding: const EdgeInsets.only(left: 4, bottom: 4),
                  child: Text('  · \$${_f2.format(_d(e['sin_tasa_anotada']))} de esta factura no tiene anotado su equivalente en pesos (no se contó).', style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
                ),
            ],
        ]),
      ),
    );
  }
}
