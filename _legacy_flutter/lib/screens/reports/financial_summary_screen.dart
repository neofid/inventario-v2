import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import '../../services/flujo_export_service.dart' show isSincerizacionConcept;
import '../../services/supabase_service.dart';
import '../../utils/thousands_formatter.dart';

final _f2 = NumberFormat('#,##0.00', 'es');
// Separador invisible para llevar, dentro del mismo String de detalle, la nota de un préstamo aparte del
// texto que siempre se muestra (nombre y fecha) -- así no hace falta cambiar el tipo de _categoria() ni
// todos sus demás "return" para agregarle un campo nuevo solo para este caso.
const String _notaSep = '\u0000';
String _err(Object e) => '$e'.replaceAll('PostgrestException(message: ', '').replaceAll(RegExp(r', code:.*'), '').replaceAll('Exception: ', '');
const _meses = ['ENERO', 'FEBRERO', 'MARZO', 'ABRIL', 'MAYO', 'JUNIO', 'JULIO', 'AGOSTO', 'SEPTIEMBRE', 'OCTUBRE', 'NOVIEMBRE', 'DICIEMBRE'];
double _d(Object? v) => (v as num?)?.toDouble() ?? 0;

/// El concepto que se guarda en cada movimiento trae el detalle de esa transacción (cliente, factura,
/// proveedor, hacia/desde qué cuenta, qué camión...) para la pantalla de Caja; para el resumen (modo
/// "Resumen") hace falta agruparlos bajo una sola categoría, igual que en el Excel ("Cobros del mes",
/// "Pago a Proveedores", etc.) -- pero sin perder ese detalle: se guarda aparte para mostrarlo como
/// sub-línea bajo el total de la categoría. [tipo] es 'ingreso' o 'egreso': "Costos de importación" solo
/// agrupa egresos (una devolución o un sobrepago que entra como ingreso con ese mismo texto no es un costo
/// de importación real, así que se deja sin agrupar, con su detalle de factura a la vista).
({String categoria, String? detalle}) _categoria(String concepto, String tipo) {
  if (concepto.startsWith('Cobranza')) {
    // 'Cobranza factura #123 · Juan Pérez' -> detalle: 'Juan Pérez' (factura y cliente de ese cobro). Las
    // cobranzas de Binance Pay usan "—" en vez de " · " como separador ('Cobranza factura #123 — Juan Pérez
    // (Binance Pay)') -- antes esto hacía que no se encontrara ningún separador y el cobro se viera sin
    // nombre, como un monto suelto. Si de verdad no hay ningún dato de a quién o qué factura corresponde, se
    // deja explícito "Sin venta asignada" en vez de dejarlo en blanco.
    final i = concepto.indexOf(' · ');
    final j = concepto.indexOf(' — ');
    final sep = i >= 0 ? i : j;
    final detalle = sep >= 0 ? concepto.substring(sep + 3) : 'Sin venta asignada';
    return (categoria: 'Cobros del mes', detalle: detalle);
  }
  if (concepto.startsWith('Pago a proveedor')) {
    // 'Pago a proveedor · Proveedor X · Factura 55' -> detalle: 'Proveedor X · Factura 55'
    final i = concepto.indexOf(' · ');
    return (categoria: 'Pago a Proveedores', detalle: i >= 0 ? concepto.substring(i + 3) : null);
  }
  if (tipo == 'egreso' && (concepto.contains('Importación N°') || concepto.contains('Importacion N'))) {
    // 'Importación N°12 · Factura 55 · Proveedor X' -> detalle: 'Factura 55 · Proveedor X' (qué importación, factura y proveedor)
    final i = concepto.indexOf(' · ');
    return (categoria: 'Costos de importación', detalle: i >= 0 ? concepto.substring(i + 3) : concepto);
  }
  if (concepto.startsWith('Ajuste de la entrega') || concepto.startsWith('Sobrante de la entrega')) {
    // 'Ajuste de la entrega · sobrante en dólares (+5.46) · tasa 182.5 · Juan Pérez' -> detalle: todo lo
    // que sigue después de "Ajuste de la entrega · " (motivo, monto, tasa y el vendedor de esa entrega).
    final i = concepto.indexOf(' · ');
    return (categoria: 'Ajustes de entrega', detalle: i >= 0 ? concepto.substring(i + 3) : null);
  }
  if (concepto.startsWith('Hacia caja mayor')) {
    final i = concepto.indexOf(' · ');
    return (categoria: 'Retiro hacia caja mayor', detalle: i >= 0 ? concepto.substring(i + 3) : null);
  }
  if (concepto.startsWith('Traspaso desde la Caja mayor') ||
      concepto.startsWith('Traspaso hacia la Caja mayor') ||
      concepto.startsWith('Traspaso desde la Caja principal') ||
      concepto.startsWith('Traspaso hacia la Caja principal')) {
    // Traspaso de Caja mayor <-> Caja principal registrado con un concepto libre (no el fijo "Hacia caja
    // mayor"): sin este caso, esa plata se veía como un ingreso/egreso suelto con el texto que haya escrito
    // quien lo registró, sin ninguna señal de que en realidad era un traspaso entre esas dos cajas. La
    // categoría nombra a la OTRA caja (la que no es esta cuenta): en la tarjeta de Caja mayor este mismo
    // prefijo dice "...la Caja principal", y viceversa -- antes siempre decía "Caja mayor" sin importar en
    // cuál tarjeta se estuviera viendo, lo que no dejaba claro hacia/desde dónde iba la plata.
    final i = concepto.indexOf(' · ');
    final prefijo = i >= 0 ? concepto.substring(0, i) : concepto;
    final categoria = prefijo.contains('Caja mayor') ? 'Traspasos con Caja mayor' : 'Traspasos con Caja principal';
    return (categoria: categoria, detalle: i >= 0 ? concepto.substring(i + 3) : null);
  }
  if (concepto.startsWith('Comisión del cambio N°') || concepto.startsWith('Comisión del cambio Nº') || concepto.startsWith('Comisión del traspaso N°')) {
    // 'Comisión del cambio N°25 · Zelle → Binance' -> detalle: 'Traspaso N°25 · Zelle → Binance' (cuál
    // traspaso es y hacia/desde qué cuenta, igual que en "Traspasos entre cuentas").
    final m = RegExp(r'N[°º]\s*(\d+)').firstMatch(concepto);
    final i = concepto.indexOf(' · ');
    final numero = m != null ? 'Traspaso N°${m.group(1)}' : null;
    final cuentas = i >= 0 ? concepto.substring(i + 3) : null;
    final detalle = numero == null ? concepto : (cuentas == null ? numero : '$numero · $cuentas');
    return (categoria: 'Comisiones de traspasos', detalle: detalle);
  }
  if (concepto.startsWith('Comisión del retiro de') && concepto.contains('a Parkim')) {
    // 'Comisión del retiro de $20.000 a Parkim (movimiento N°996)' -> detalle: 'Comisión Pago a Parkim por
    // $20.000' (se deja el monto que generó la comisión, se quita el N° de movimiento que no aporta nada
    // para el resumen). Se agrupa junto con las demás comisiones bancarias.
    final m = RegExp(r'de (\$[\d.,]+) a Parkim').firstMatch(concepto);
    final monto = m?.group(1);
    return (categoria: 'Comisiones bancarias', detalle: monto != null ? 'Comisión Pago a Parkim por $monto' : concepto);
  }
  if (concepto.startsWith('Préstamos socios y tipo de personal')) {
    // El concepto real ("Préstamos socios y tipo de personal") es el que usan Caja chica y Cuentas por
    // cobrar para identificar un préstamo -- no se toca ese texto (rompería esa detección), solo se cambia
    // cómo se muestra aquí en el Resumen: 'Préstamos socios y tipo de personal · Atilio Uztaris · 02/12/2026
    // · motivo...' -> 'Préstamo Socio Atilio Uztaris - 02/12/2026', con el motivo aparte (no siempre a la
    // vista: se guarda después del separador invisible, ver _notaSep) para que el socio pueda recordarlo en
    // la rendición de cuentas sin que el reporte se vea con notas sueltas todo el tiempo.
    final partes = concepto.split(' · ');
    final nombre = partes.length > 1 ? partes[1].trim() : '';
    final fecha = partes.length > 2 ? partes[2].trim() : '';
    final nota = partes.length > 3 ? partes.sublist(3).join(' · ').trim() : '';
    final principal = nombre.isNotEmpty
        ? 'Préstamo Socio $nombre${fecha.isNotEmpty ? ' - $fecha' : ''}'
        : (fecha.isNotEmpty ? 'Préstamo - $fecha' : 'Préstamo');
    return (categoria: 'Préstamos a socios y/o Equipo de trabajo', detalle: nota.isNotEmpty ? '$principal$_notaSep$nota' : principal);
  }
  if (concepto.startsWith('Comisión')) {
    // Cualquier variante de comisión de banco (de transferencia, impuesto, por una devolución, por un
    // traspaso a un tercero...) se agrupa bajo una sola categoría, con el texto propio de cada una como
    // detalle -- antes cada una quedaba como su propia línea suelta, o (la "Comisión bancaria" genérica)
    // agrupada pero sin decir el porqué de cada monto.
    return (categoria: 'Comisiones bancarias', detalle: concepto);
  }
  if (concepto.startsWith('Cambio N°') || concepto.startsWith('Cambio Nº') || concepto.startsWith('Traspaso N°') || concepto.startsWith('Traspaso Nº')) {
    // 'Cambio N°12 · Zelle → Binance Pay' -> el detalle es la parte de después del primer " · " (hacia/desde dónde).
    final i = concepto.indexOf(' · ');
    return (categoria: 'Traspasos entre cuentas', detalle: i >= 0 ? concepto.substring(i + 3) : null);
  }
  if (concepto.startsWith('Vuelto en dólares a ') || concepto.startsWith('Vuelto en pesos a ')) {
    return (categoria: 'Vueltos', detalle: concepto.replaceFirst(RegExp(r'^Vuelto en (dólares|pesos) a '), ''));
  }
  if (concepto.startsWith('Anulación del ingreso')) {
    return (categoria: 'Anulaciones', detalle: concepto.replaceFirst(RegExp(r'^Anulación del ingreso N°\s*\d+\s*'), ''));
  }
  if (concepto.startsWith('Gastos flota de carga pesada') || concepto.startsWith('Viáticos · ')) {
    // 'Gastos flota de carga pesada · Tritón · Otros' -> detalle: 'Tritón · Otros' (qué camión y de qué)
    final partes = concepto.split(' · ');
    return (categoria: 'Gastos operativos Flota de transporte', detalle: partes.length > 1 ? partes.sublist(1).join(' · ') : null);
  }
  if (tipo == 'ingreso' && concepto.toLowerCase().contains('flete') && !concepto.startsWith('Ingresos por flete')) {
    // un ingreso que en Cobranza no se registró con el concepto correcto ("Sin concepto", con la nota
    // "INGRESO FLETE...") pero que por el texto es claramente un cobro de flete.
    final i = concepto.indexOf(' · ');
    return (categoria: 'Ingresos por flete', detalle: i >= 0 ? concepto.substring(i + 3) : concepto);
  }
  // Cualquier otro concepto con detalle propio (p. ej. "Gastos operativos · Juan → María", o
  // "Importación N°12 · Factura 55 · Proveedor"): se agrupa por lo de antes del primer " · " y el resto
  // queda como sub-línea, en vez de perderse o aparecer repetido como una categoría distinta por cada
  // transacción con una persona o detalle distinto.
  final i = concepto.indexOf(' · ');
  if (i >= 0) return (categoria: concepto.substring(0, i), detalle: concepto.substring(i + 3));
  return (categoria: concepto, detalle: null);
}

/// Suma los montos de [items] por categoría (ver [_categoria]) para el tipo dado ('ingreso'/'egreso'),
/// ordenado de mayor a menor. Cada grupo trae su lista de detalle (sub-líneas con quién/hacia dónde/qué
/// camión y el monto de esa transacción puntual), cuando la categoría lo provee.
List<Map<String, dynamic>> _agruparPorCategoria(List<Map<String, dynamic>> items, String tipo) {
  final sumas = <String, double>{};
  final detalles = <String, List<Map<String, dynamic>>>{};
  for (final i in items) {
    final monto = _d(i['monto']);
    final r = _categoria('${i['concepto']}', tipo);
    sumas[r.categoria] = (sumas[r.categoria] ?? 0) + monto;
    // se guarda siempre (aunque no haya texto propio): si la categoría agrupa más de una transacción, ese
    // detalle (aunque sea solo el monto de cada una) sigue siendo útil para ver qué la compone -- si es una
    // sola transacción sin texto propio, no hay nada nuevo que mostrar aparte del total y se omite.
    var texto = r.detalle;
    String? nota;
    if (texto != null && texto.contains(_notaSep)) {
      final partes = texto.split(_notaSep);
      texto = partes[0];
      nota = partes.length > 1 ? partes[1] : null;
    }
    (detalles[r.categoria] ??= []).add({'texto': texto, 'monto': monto, if (nota != null) 'nota': nota});
  }
  final list = [
    for (final e in sumas.entries)
      {
        'concepto': e.key,
        'monto': e.value,
        'detalle': (detalles[e.key]!.length > 1 || detalles[e.key]!.first['texto'] != null) ? detalles[e.key]! : const <Map<String, dynamic>>[],
      },
  ];
  list.sort((a, b) => (b['monto'] as double).compareTo(a['monto'] as double));
  return list;
}

/// Resumen financiero del mes: Caja (efectivo), Caja mayor y cada cuenta de Bancos, con su saldo al inicio del
/// mes, los ingresos y egresos agrupados por concepto y el saldo al cierre — armado con los movimientos reales
/// que ya están en el sistema. Reemplaza al resumen anterior (ganancia/margen/inventario).
class FinancialSummaryScreen extends StatefulWidget {
  const FinancialSummaryScreen({super.key});
  @override
  State<FinancialSummaryScreen> createState() => _FinancialSummaryScreenState();
}

class _FinancialSummaryScreenState extends State<FinancialSummaryScreen> {
  DateTime _mes = DateTime(DateTime.now().year, DateTime.now().month);
  bool _loading = true;
  String? _error;
  Map<String, dynamic>? _data;
  double _diferencialNeto = 0;
  bool _detallado = true;
  final Set<String> _expandidas = {}; // cuentas abiertas a mano en modo resumen
  final Set<String> _gruposAbiertos = {}; // categorías (cuenta|tipo|concepto) con el detalle desplegado
  final Set<String> _notasAbiertas = {}; // sub-líneas (p. ej. un préstamo puntual) con su nota a la vista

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
      final results = await Future.wait([
        SupabaseService.getResumenFinanciero(_mes.year, _mes.month),
        SupabaseService.getDiferencialCambiario(anio: _mes.year, mes: _mes.month).catchError((_) => <String, dynamic>{}),
      ]);
      if (!mounted) return;
      setState(() {
        _data = results[0];
        _diferencialNeto = _netoDiferencial(results[1]);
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

  /// Ganado menos perdido de las fuentes del Diferencial cambiario (Bs, COP, comisiones de traspasos y
  /// facturas en pesos) — mismo cálculo que esa pantalla, para que el renglón coincida con lo que allí se ve.
  double _netoDiferencial(Map<String, dynamic> d) {
    var t = 0.0;
    for (final m in (d['monedas'] as List? ?? const [])) t += _d((m as Map)['ganancia_perdida_usd']);
    final com = d['comisiones_traspasos_usd'] as Map?;
    if (com != null) t += _d(com['total_usd']);
    final fac = d['facturas_en_pesos'] as Map?;
    if (fac != null) t += _d(fac['total_usd']);
    return t;
  }

  void _cambiarMes(int delta) {
    setState(() => _mes = DateTime(_mes.year, _mes.month + delta));
    _load();
  }

  /// Fija a mano el saldo con el que arranca el mes (por ejemplo, el cierre de octubre como saldo del 1 de
  /// noviembre), para cuando el sistema todavía no tiene historial suficiente para calcularlo solo.
  Future<void> _editarSaldoInicial(String cuenta, String moneda, double actual) async {
    final ctrl = TextEditingController(text: actual == 0 ? '' : formatNumberForInput(actual));
    final nuevo = await showDialog<double>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Saldo al inicio de ${_meses[_mes.month - 1].toLowerCase()}'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('$cuenta · $moneda', style: const TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 10),
          TextField(
            controller: ctrl,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
            decoration: const InputDecoration(labelText: 'Saldo al 1° del mes', border: OutlineInputBorder()),
          ),
          const SizedBox(height: 8),
          Text('Útil, por ejemplo, para poner el saldo con el que cerró el mes anterior cuando el sistema no tiene suficiente historial propio.', style: TextStyle(fontSize: 11.5, color: Theme.of(ctx).colorScheme.onSurfaceVariant)),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, parseFormattedNumber(ctrl.text) ?? 0),
            child: const Text('Guardar'),
          ),
        ],
      ),
    );
    if (nuevo == null) return;
    try {
      await SupabaseService.setResumenFinancieroSaldoInicial(cuenta: cuenta, moneda: moneda, fecha: DateTime(_mes.year, _mes.month, 1), saldo: nuevo);
      await _load();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_err(e))));
    }
  }

  Future<void> _imprimir() async {
    final d = _data;
    if (d == null) return;
    // en modo Resumen, antes de imprimir se pregunta si los grupos (Vueltos, Traspasos, Gastos de flota...)
    // van desplegados con su detalle o solo con el total -- independiente de cómo se vean en pantalla.
    bool desplegado = true;
    if (!_detallado) {
      final r = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Imprimir resumen'),
          content: const Text('¿El detalle de cada grupo (Vueltos, Traspasos, Gastos de flota...) va desplegado o solo el total?'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Solo el total')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Desplegado')),
          ],
        ),
      );
      if (r == null) return;
      desplegado = r;
    }
    // el motivo de un préstamo a socios/personal es útil para la rendición de cuentas a fin de año, pero no
    // se ve profesional en un reporte que se comparte -- por eso se pregunta aparte, y solo si de verdad va
    // a haber detalle para mostrar.
    var incluirNotas = false;
    if (desplegado && mounted) {
      final rn = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Imprimir resumen'),
          content: const Text('¿Incluir el motivo de los préstamos a socios y personal en el PDF?'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('No incluir')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Incluir')),
          ],
        ),
      );
      if (rn == null) return;
      incluirNotas = rn;
    }
    final bytes = await _buildPdf(d, desplegado, incluirNotas);
    await Printing.layoutPdf(onLayout: (_) async => bytes, name: 'resumen-financiero-${_mes.year}-${_mes.month.toString().padLeft(2, '0')}.pdf');
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Resumen financiero'),
        actions: [if (_data != null) IconButton(tooltip: 'Imprimir / PDF', icon: const Icon(Icons.print_outlined), onPressed: _imprimir)],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1200),
          child: Column(children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: Row(children: [
                IconButton(icon: const Icon(Icons.chevron_left_rounded), onPressed: () => _cambiarMes(-1)),
                Expanded(
                  child: Center(child: Text('${_meses[_mes.month - 1]} ${_mes.year}', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16))),
                ),
                IconButton(icon: const Icon(Icons.chevron_right_rounded), onPressed: () => _cambiarMes(1)),
              ]),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Align(
                alignment: Alignment.centerRight,
                child: SegmentedButton<bool>(
                  showSelectedIcon: false,
                  style: const ButtonStyle(visualDensity: VisualDensity.compact),
                  segments: const [
                    ButtonSegment(value: true, label: Text('Detallado'), icon: Icon(Icons.list_alt_rounded, size: 16)),
                    ButtonSegment(value: false, label: Text('Resumen'), icon: Icon(Icons.summarize_outlined, size: 16)),
                  ],
                  selected: {_detallado},
                  onSelectionChanged: (v) => setState(() {
                    _detallado = v.first;
                    _expandidas.clear();
                  }),
                ),
              ),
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
    final d = _data!;
    final ventas = _d(d['ventas_netas']);
    final cuentas = [for (final c in (d['cuentas'] as List? ?? const [])) Map<String, dynamic>.from(c as Map)];
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 32), children: [
        Card(
          margin: const EdgeInsets.only(bottom: 12),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(child: Text('Ventas netas del mes', style: TextStyle(fontWeight: FontWeight.w700, color: cs.onSurfaceVariant))),
                Text('\$${_f2.format(ventas)}', style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 18)),
              ]),
              const Divider(height: 18),
              Row(children: [
                Expanded(child: Text('Diferencial cambiario del mes', style: TextStyle(fontWeight: FontWeight.w700, color: cs.onSurfaceVariant))),
                Text(
                  '${_diferencialNeto >= 0 ? '+' : ''}\$${_f2.format(_diferencialNeto)}',
                  style: TextStyle(fontWeight: FontWeight.w900, fontSize: 18, color: _diferencialNeto >= 0 ? Colors.green.shade700 : Colors.red.shade700),
                ),
              ]),
            ]),
          ),
        ),
        if (cuentas.isEmpty) Padding(padding: const EdgeInsets.symmetric(vertical: 24), child: Text('No hay cuentas con movimientos todavía.', style: TextStyle(color: cs.onSurfaceVariant))),
        for (final c in cuentas) _cuentaCard(c, cs),
        const SizedBox(height: 8),
        Text(
          'El saldo inicial se calcula con el historial que tiene el sistema. Si una cuenta tuvo movimientos antes de empezar a registrarlos aquí, ese saldo de antes no se refleja.',
          style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
        ),
      ]),
    );
  }

  Widget _cuentaCard(Map<String, dynamic> c, ColorScheme cs) {
    // Las "Sinceración de saldo real de ..." son una corrección interna (un bug del sistema), no actividad
    // real de la cuenta: cuentan para el saldo (saldo_inicial/saldo_final, calculados en el servidor con el
    // historial completo) pero no deben verse ni sumarse aquí, igual que en el reporte de Bancos.
    final ingresos = [for (final i in (c['ingresos'] as List? ?? const [])) Map<String, dynamic>.from(i as Map)]
        .where((i) => !isSincerizacionConcept('${i['concepto']}'))
        .toList();
    final egresos = [for (final e in (c['egresos'] as List? ?? const [])) Map<String, dynamic>.from(e as Map)]
        .where((e) => !isSincerizacionConcept('${e['concepto']}'))
        .toList();
    final totalIng = ingresos.fold<double>(0, (s, i) => s + _d(i['monto']));
    final totalEgr = egresos.fold<double>(0, (s, e) => s + _d(e['monto']));
    final moneda = '${c['moneda'] ?? 'USD'}';
    String f(num? v) => moneda == 'COP' ? NumberFormat('#,##0', 'es').format(v ?? 0) : _f2.format(v ?? 0);
    final pref = switch (moneda) { 'COP' => 'COP ', 'VES' => 'Bs ', _ => '\$' };
    final cuentaKey = '${c['cuenta']}|$moneda';
    final mostrarDetalle = _detallado || _expandidas.contains(cuentaKey);
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          InkWell(
            onTap: _detallado || (ingresos.isEmpty && egresos.isEmpty)
                ? null
                : () => setState(() => mostrarDetalle ? _expandidas.remove(cuentaKey) : _expandidas.add(cuentaKey)),
            child: Row(children: [
              Expanded(child: Text('${c['cuenta']}', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15))),
              if (!_detallado && (ingresos.isNotEmpty || egresos.isNotEmpty))
                Icon(mostrarDetalle ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: 20, color: cs.onSurfaceVariant),
            ]),
          ),
          const Divider(height: 18),
          Row(children: [
            Expanded(child: Text('Saldo al inicio del mes', style: TextStyle(color: cs.onSurfaceVariant))),
            Text('$pref${f(_d(c['saldo_inicial']))}', style: const TextStyle(fontWeight: FontWeight.w700)),
            IconButton(
              tooltip: 'Corregir el saldo al inicio del mes',
              visualDensity: VisualDensity.compact,
              icon: Icon(Icons.edit_outlined, size: 16, color: cs.primary),
              onPressed: () => _editarSaldoInicial('${c['cuenta']}', moneda, _d(c['saldo_inicial'])),
            ),
          ]),
          const SizedBox(height: 10),
          if (ingresos.isEmpty && egresos.isEmpty)
            Padding(padding: const EdgeInsets.symmetric(vertical: 6), child: Text('Sin movimientos este mes.', style: TextStyle(color: cs.onSurfaceVariant)))
          else if (!mostrarDetalle)
            // en Resumen, los movimientos van agrupados por categoría (igual que en el Excel: "Cobros del
            // mes", "Pago a Proveedores"...) en vez de uno por transacción.
            _tablaIngresosEgresos(_agruparPorCategoria(ingresos, 'ingreso'), _agruparPorCategoria(egresos, 'egreso'), totalIng, totalEgr, f, pref, cs, cuentaKey)
          else
            _tablaIngresosEgresos(ingresos, egresos, totalIng, totalEgr, f, pref, cs, cuentaKey),
          const Divider(height: 18),
          Row(children: [
            Expanded(child: Text('Saldo al cierre del mes', style: TextStyle(fontWeight: FontWeight.w800))),
            Text('$pref${f(_d(c['saldo_final']))}', style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 16)),
          ]),
        ]),
      ),
    );
  }

  /// Una sola tabla con tres columnas (Concepto · Ingresos · Egresos), igual que en el Excel: cada movimiento
  /// va en su fila, con el monto bajo la columna que le corresponde (la otra queda vacía), y al final el total
  /// de cada columna — en vez de dos listas aparte (una de ingresos, otra de egresos).
  Widget _tablaIngresosEgresos(List<Map<String, dynamic>> ingresos, List<Map<String, dynamic>> egresos, double totalIng, double totalEgr, String Function(num?) f, String pref, ColorScheme cs, String cuentaKey) {
    const gap = 10.0;
    Widget encabezado(String t, {Color? color}) => Text(t, style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12, color: color ?? cs.onSurfaceVariant));
    // FittedBox en vez de dejar que el Text se parta en dos líneas: si un monto no cabe (p. ej. en pesos
    // colombianos, con muchas cifras), se encoge un poco pero se queda en una sola línea.
    Widget monto(String txt, Color color, bool bold) => FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerRight,
          child: Text(txt, textAlign: TextAlign.right, maxLines: 1, style: TextStyle(fontSize: 13.5, fontWeight: bold ? FontWeight.w800 : FontWeight.w600, color: color)),
        );
    // Ingresos y Egresos van con Expanded (en vez de un ancho fijo) para repartirse el espacio real del
    // contenedor, con un espacio fijo entre columnas para que nunca queden pegadas una con otra. El
    // concepto tiene más ancho que antes (flex 4 de 8) y el contenedor del reporte es más ancho, para que
    // el texto más largo quepa en una sola línea en vez de partirse en dos o tres.
    List<Map<String, dynamic>> detalleDe(Map<String, dynamic> r) => (r['detalle'] as List?)?.cast<Map<String, dynamic>>() ?? const [];
    // cada grupo (categoría) se puede desplegar o no -- empieza colapsado (solo el total) y una flechita a
    // la derecha lo abre para ver el detalle de cada transacción que lo compone.
    Widget fila(String concepto, double? montoIng, double? montoEgr, {bool bold = false, List<Map<String, dynamic>> detalle = const [], String? grupoKey}) {
      final tieneDetalle = detalle.isNotEmpty && grupoKey != null;
      final abierto = tieneDetalle && _gruposAbiertos.contains(grupoKey);
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          InkWell(
            onTap: tieneDetalle ? () => setState(() => abierto ? _gruposAbiertos.remove(grupoKey) : _gruposAbiertos.add(grupoKey)) : null,
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(
                flex: 4,
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Expanded(child: Text(concepto, style: TextStyle(fontSize: 13.5, fontWeight: bold ? FontWeight.w800 : FontWeight.w700, color: cs.onSurface))),
                  if (tieneDetalle) Icon(abierto ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: 18, color: cs.onSurfaceVariant),
                ]),
              ),
              const SizedBox(width: gap),
              Expanded(flex: 2, child: montoIng == null ? const SizedBox.shrink() : monto('$pref${f(montoIng)}', Colors.green.shade700, bold)),
              const SizedBox(width: gap),
              Expanded(flex: 2, child: montoEgr == null ? const SizedBox.shrink() : monto('$pref${f(montoEgr)}', Colors.red.shade700, bold)),
            ]),
          ),
          // sub-líneas con el detalle de cada transacción agrupada bajo esta categoría (a quién, hacia/desde
          // qué cuenta, qué camión, qué factura...), para no perderlo al agrupar -- solo si está desplegado.
          // Un préstamo a socios/personal puede traer además una nota (el motivo): esa nota no se ve de una
          // vez -- un icono aparte la marca, y solo se despliega si se toca, para que el reporte no se vea
          // con notas sueltas en pantalla todo el tiempo.
          if (abierto)
            for (var ix = 0; ix < detalle.length; ix++)
              Builder(builder: (context) {
                final d = detalle[ix];
                final nota = d['nota'] as String?;
                final notaKey = '$grupoKey|$ix';
                final notaAbierta = nota != null && _notasAbiertas.contains(notaKey);
                return Padding(
                  padding: const EdgeInsets.only(left: 10, top: 1),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    InkWell(
                      onTap: nota == null ? null : () => setState(() => notaAbierta ? _notasAbiertas.remove(notaKey) : _notasAbiertas.add(notaKey)),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        Flexible(
                          child: Text(
                            d['texto'] == null ? '• $pref${f(_d(d['monto']))}' : '• ${d['texto']} · $pref${f(_d(d['monto']))}',
                            style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
                          ),
                        ),
                        if (nota != null) ...[
                          const SizedBox(width: 4),
                          Icon(Icons.sticky_note_2_outlined, size: 13, color: cs.primary),
                        ],
                      ]),
                    ),
                    if (notaAbierta)
                      Padding(
                        padding: const EdgeInsets.only(left: 14, top: 1),
                        child: Text(nota, style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant.withAlpha(180))),
                      ),
                  ]),
                );
              }),
        ]),
      );
    }

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Expanded(flex: 4, child: encabezado('Concepto')),
        const SizedBox(width: gap),
        Expanded(flex: 2, child: Align(alignment: Alignment.centerRight, child: encabezado('Ingresos', color: Colors.green.shade700))),
        const SizedBox(width: gap),
        Expanded(flex: 2, child: Align(alignment: Alignment.centerRight, child: encabezado('Egresos', color: Colors.red.shade700))),
      ]),
      const Divider(height: 12),
      for (final r in ingresos) fila('${r['concepto']}', _d(r['monto']), null, detalle: detalleDe(r), grupoKey: '$cuentaKey|ingreso|${r['concepto']}'),
      for (final r in egresos) fila('${r['concepto']}', null, _d(r['monto']), detalle: detalleDe(r), grupoKey: '$cuentaKey|egreso|${r['concepto']}'),
      const Divider(height: 12),
      fila('Total', totalIng, totalEgr, bold: true),
    ]);
  }

  Future<Uint8List> _buildPdf(Map<String, dynamic> d, bool desplegado, bool incluirNotas) async {
    final ventas = _d(d['ventas_netas']);
    final cuentas = [for (final c in (d['cuentas'] as List? ?? const [])) Map<String, dynamic>.from(c as Map)];
    final doc = pw.Document();
    pw.Widget fila(String a, String b, {bool bold = false}) => pw.Padding(
          padding: const pw.EdgeInsets.symmetric(vertical: 1.5),
          child: pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, children: [
            pw.Text(a, style: pw.TextStyle(fontSize: 9, fontWeight: bold ? pw.FontWeight.bold : null)),
            pw.Text(b, style: pw.TextStyle(fontSize: 9, fontWeight: bold ? pw.FontWeight.bold : null)),
          ]),
        );
    // una sola tabla (Concepto · Ingresos · Egresos), igual que el Excel: cada movimiento en su fila, con el
    // monto bajo la columna que corresponde.
    pw.Widget filaTabla(String concepto, String? ing, String? egr, {bool bold = false}) => pw.Padding(
          padding: const pw.EdgeInsets.symmetric(vertical: 1.5),
          child: pw.Row(children: [
            // la fuente del PDF no tiene los glifos de "→"/"—" (se ven bien en pantalla, en el PDF salen
            // como un cuadrito): se cambian por "->"/"-" solo para imprimir.
            pw.Expanded(child: pw.Text(_pdfTexto(concepto), style: pw.TextStyle(fontSize: 9, fontWeight: bold ? pw.FontWeight.bold : null))),
            pw.SizedBox(width: 85, child: pw.Text(ing ?? '', textAlign: pw.TextAlign.right, style: pw.TextStyle(fontSize: 9, fontWeight: bold ? pw.FontWeight.bold : null, color: PdfColors.green800))),
            pw.SizedBox(width: 85, child: pw.Text(egr ?? '', textAlign: pw.TextAlign.right, style: pw.TextStyle(fontSize: 9, fontWeight: bold ? pw.FontWeight.bold : null, color: PdfColors.red800))),
          ]),
        );
    // el detalle de un grupo, desplegado: una fila chica por cada transacción (en vez de meterlas todas en
    // un solo párrafo largo separado por comas) -- un grupo con muchas transacciones (p. ej. "Cobros del
    // mes", con una por cada cobro del mes) podía armar una sola fila más alta que una página completa, y
    // eso hacía que la librería de PDF fallara al paginar: no imprimía nada y no avisaba el error.
    // Si esa transacción trae una nota (p. ej. el motivo de un préstamo) y se pidió incluirla al imprimir, se
    // agrega debajo, más chica y gris (discreta, no como parte del texto principal).
    pw.Widget filaDetallePdf(String texto, String? nota) => pw.Padding(
          padding: const pw.EdgeInsets.only(left: 12, top: 0.5, bottom: 0.5),
          child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
            pw.Text('- ${_pdfTexto(texto)}', style: const pw.TextStyle(fontSize: 7.8, color: PdfColors.grey700)),
            if (nota != null) pw.Text(_pdfTexto(nota), style: const pw.TextStyle(fontSize: 6.8, color: PdfColors.grey500)),
          ]),
        );
    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(28),
        header: (_) => pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
          pw.Text('RESUMEN FINANCIERO', style: pw.TextStyle(fontSize: 16, fontWeight: pw.FontWeight.bold)),
          pw.Text('${_meses[_mes.month - 1]} ${_mes.year}', style: const pw.TextStyle(fontSize: 11)),
          pw.SizedBox(height: 10),
        ]),
        build: (_) => [
          fila('Ventas netas del mes', '\$${_f2.format(ventas)}', bold: true),
          fila('Diferencial cambiario del mes', '${_diferencialNeto >= 0 ? '+' : ''}\$${_f2.format(_diferencialNeto)}', bold: true),
          pw.SizedBox(height: 12),
          for (final c in cuentas) ...[
            // el salto de página entre cuentas/bancos solo aplica en Detallado -- en Resumen van seguidos,
            // uno detrás de otro, para no gastar una hoja por banco.
            if (_detallado && c != cuentas.first) pw.NewPage(),
            pw.Container(
              margin: const pw.EdgeInsets.only(top: 6, bottom: 4),
              padding: const pw.EdgeInsets.all(4),
              color: PdfColors.grey300,
              child: pw.Text('${c['cuenta']}', style: pw.TextStyle(fontSize: 10.5, fontWeight: pw.FontWeight.bold)),
            ),
            fila('Saldo al inicio del mes', _montoPdf(c['moneda'], c['saldo_inicial'])),
            pw.SizedBox(height: 3),
            filaTabla('Concepto', 'Ingresos', 'Egresos', bold: true),
            pw.Divider(height: 4),
            if (_detallado) ...[
              for (final i in (c['ingresos'] as List? ?? const [])) filaTabla('${(i as Map)['concepto']}', _montoPdf(c['moneda'], i['monto']), null),
              for (final e in (c['egresos'] as List? ?? const [])) filaTabla('${(e as Map)['concepto']}', null, _montoPdf(c['moneda'], e['monto'])),
            ] else ...[
              for (final i in _agruparPorCategoria([for (final i in (c['ingresos'] as List? ?? const [])) Map<String, dynamic>.from(i as Map)], 'ingreso')) ...[
                filaTabla('${i['concepto']}', _montoPdf(c['moneda'], i['monto']), null),
                if (desplegado) for (final det in _detalleLista(i, c['moneda'], incluirNotas)) filaDetallePdf(det.texto, det.nota),
              ],
              for (final e in _agruparPorCategoria([for (final e in (c['egresos'] as List? ?? const [])) Map<String, dynamic>.from(e as Map)], 'egreso')) ...[
                filaTabla('${e['concepto']}', null, _montoPdf(c['moneda'], e['monto'])),
                if (desplegado) for (final det in _detalleLista(e, c['moneda'], incluirNotas)) filaDetallePdf(det.texto, det.nota),
              ],
            ],
            pw.Divider(height: 8),
            fila('Saldo al cierre del mes', _montoPdf(c['moneda'], c['saldo_final']), bold: true),
          ],
        ],
        footer: (ctx) => pw.Align(alignment: pw.Alignment.centerRight, child: pw.Text('Página ${ctx.pageNumber} de ${ctx.pagesCount}', style: const pw.TextStyle(fontSize: 8))),
      ),
    );
    return doc.save();
  }

  /// Los textos del detalle de una categoría agrupada, cada uno en su propia fila al imprimir (con su monto,
  /// para que se note qué transacción es cuál incluso cuando no tiene un texto propio). [incluirNotas]
  /// controla si la nota de un préstamo (el motivo) se imprime también, o se deja afuera del PDF.
  List<({String texto, String? nota})> _detalleLista(Map<String, dynamic> r, Object? moneda, bool incluirNotas) {
    final det = (r['detalle'] as List?)?.cast<Map<String, dynamic>>() ?? const [];
    return [
      for (final d in det)
        (
          texto: d['texto'] == null ? _montoPdf(moneda, d['monto']) : '${d['texto']} · ${_montoPdf(moneda, d['monto'])}',
          nota: incluirNotas ? d['nota'] as String? : null,
        ),
    ];
  }

  /// Glifos que se ven bien en pantalla pero que la fuente del PDF no tiene (sale un cuadrito en su lugar):
  /// se cambian por su equivalente en texto plano solo para imprimir.
  // La fuente del PDF tampoco tiene los glifos de ciertas letras turcas (aparecen en nombres de proveedores
  // como "PARKİM ... SAN.VE TİC. A.Ş."), que en pantalla se ven bien pero en el PDF salen como un cuadrito.
  String _pdfTexto(String t) => t
      .replaceAll('→', '->')
      .replaceAll('—', '-')
      .replaceAll('–', '-')
      .replaceAll('İ', 'I')
      .replaceAll('ı', 'i')
      .replaceAll('Ğ', 'G')
      .replaceAll('ğ', 'g')
      .replaceAll('Ş', 'S')
      .replaceAll('ş', 's');

  String _montoPdf(Object? moneda, Object? v) => switch (moneda) {
        'COP' => 'COP ${NumberFormat('#,##0', 'es').format(_d(v))}',
        'VES' => 'Bs ${_f2.format(_d(v))}',
        _ => '\$${_f2.format(_d(v))}',
      };
}
