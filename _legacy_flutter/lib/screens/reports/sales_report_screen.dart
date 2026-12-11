import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:excel/excel.dart' hide Border;
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:provider/provider.dart';
import '../../models/client.dart';
import '../../models/cobranza.dart';
import '../../models/cuenta_por_cobrar.dart';
import '../../models/devolucion.dart';
import '../../models/product.dart';
import '../../models/seller.dart';
import '../../models/stock_movement_detail.dart';
import '../../providers/currency_provider.dart';
import '../../services/supabase_service.dart';
import '../../utils/file_download.dart';
import '../../utils/pdf_doc.dart';
import '../../widgets/skeleton_box.dart';

/// Una venta (nota de entrega): las líneas de salida que comparten compra/fecha/cliente.
class SaleDoc {
  final String key;
  final DateTime ts;
  final String client;
  final String seller;
  final String payment;
  final int? number;
  final bool credit;
  final List<StockMovementDetail> lines;
  SaleDoc(this.key, this.ts, this.client, this.seller, this.payment, this.number, this.credit, this.lines);

  double get total => lines.fold(0.0, (a, m) => a + (m.unitPrice ?? 0) * m.quantityChange.abs());
  double get cost => lines.fold(0.0, (a, m) => a + (m.costAtSale ?? 0) * m.quantityChange.abs());
  int get units => lines.fold(0, (a, m) => a + m.quantityChange.abs());
  double get profit => total - cost;
}

/// Agrupa los movimientos de salida en ventas (igual que el historial de Ventas).
/// [methodByPurchaseId]: método de pago de cada venta (la venta no lo guarda; se capturó al cobrarla en Cobranza).
List<SaleDoc> buildSaleDocs(List<StockMovementDetail> movements, Set<String> creditIds, [Map<String, String> methodByPurchaseId = const {}]) {
  final groups = <String, List<StockMovementDetail>>{};
  for (final m in movements) {
    if (m.type != 'Salida') continue;
    final key = (m.purchaseId != null && m.purchaseId!.isNotEmpty)
        ? 'sid_${m.purchaseId}'
        : 'ts_${DateFormat('yyyyMMddHHmm').format(m.timestamp)}_${m.clientName ?? ''}';
    groups.putIfAbsent(key, () => []).add(m);
  }
  return [
    for (final e in groups.entries)
      () {
        final credit = e.value.first.purchaseId != null && creditIds.contains(e.value.first.purchaseId);
        final k = e.value.first.purchaseId == null ? null : methodByPurchaseId[e.value.first.purchaseId];
        // El método de pago no se guarda en la venta: se resuelve por el cobro en Cobranza. Si no hay cobro en
        // efectivo/transferencia, "__nota_credito__" marca que se saldó con una devolución (no es dinero cobrado,
        // no es "sin especificar"); si tampoco hay eso, es simplemente crédito que aún no se ha cobrado, salvo
        // que sea contado, en cuyo caso sí es un caso real de "sin especificar" (raro).
        String payment;
        if (k != null && k.isNotEmpty) {
          payment = k == '__nota_credito__' ? 'Nota de crédito' : methodByKey(k).label;
        } else if ((e.value.first.paymentMethod ?? '').isNotEmpty) {
          payment = e.value.first.paymentMethod!;
        } else {
          payment = credit ? 'Pendiente de cobro' : 'Sin especificar';
        }
        return SaleDoc(e.key, e.value.first.timestamp, (e.value.first.clientName ?? '').isEmpty ? 'Sin cliente' : e.value.first.clientName!,
            (e.value.first.sellerName ?? '').isEmpty ? 'Sin vendedor' : e.value.first.sellerName!, payment, e.value.first.saleNumber, credit, e.value);
      }(),
  ]..sort((a, b) => b.ts.compareTo(a.ts));
}

/// Total vendido entre dos fechas (inclusive), para las tarjetas del panel.
double salesTotalBetween(List<StockMovementDetail> movements, DateTime from, DateTime to) {
  final end = DateTime(to.year, to.month, to.day).add(const Duration(days: 1));
  final start = DateTime(from.year, from.month, from.day);
  var t = 0.0;
  for (final m in movements) {
    if (m.type != 'Salida') continue;
    if (m.timestamp.isBefore(start) || !m.timestamp.isBefore(end)) continue;
    t += (m.unitPrice ?? 0) * m.quantityChange.abs();
  }
  return t;
}

enum _Preset { hoy, ayer, semana, d7, d30, mes, mesPasado, anio, rango }

const _presetLabel = {
  _Preset.hoy: 'Hoy',
  _Preset.ayer: 'Ayer',
  _Preset.semana: 'Esta semana',
  _Preset.d7: 'Últimos 7 días',
  _Preset.d30: 'Últimos 30 días',
  _Preset.mes: 'Este mes',
  _Preset.mesPasado: 'Mes pasado',
  _Preset.anio: 'Este año',
  _Preset.rango: 'Personalizado',
};

class SalesReportScreen extends StatefulWidget {
  /// 'hoy' | 'ayer': período con el que abre el reporte.
  final String initialPeriod;
  const SalesReportScreen({super.key, this.initialPeriod = 'hoy'});

  @override
  State<SalesReportScreen> createState() => _SalesReportScreenState();
}

class _SalesReportScreenState extends State<SalesReportScreen> {
  static const _palette = [
    Color(0xFFC4560A), Color(0xFF185FA5), Color(0xFF3B6D11), Color(0xFF854F0B), Color(0xFF993556), Color(0xFF534AB7),
    Color(0xFF0F766E), Color(0xFFB45309),
  ];

  _Preset _preset = _Preset.hoy;
  late DateTime _from;
  late DateTime _to;
  final _scrollCtrl = ScrollController();
  final _tabBarKey = GlobalKey();
  final _chartsKey = GlobalKey();
  final _search = TextEditingController();
  String? _seller, _payment;
  Set<String> _marca = {}, _category = {};
  bool? _credit; // null todos, true crédito, false contado
  Set<String> _creditIds = {};
  Map<String, String> _paymentMethods = {};
  /// Saldo pendiente REAL (ya con abonos y notas de crédito descontados) de cada venta a crédito, por N° de venta.
  /// Sin esto, "A crédito"/"Pendiente por cobrar" sumaría el total original de la factura aunque ya esté pagada.
  Map<int, double> _balanceBySale = {};
  /// Cada cobro real (método + monto) que se le aplicó a una venta, por purchase_id -- a diferencia de
  /// `_paymentMethods` (que solo guarda el PRIMER método, para no repetir esa resolución en otras partes
  /// de la pantalla), esto trae TODOS los cobros de la venta para que "Por método de pago" pueda repartir
  /// una venta pagada en parte por varios medios (o parte en "Pendiente de cobro") en vez de ponerle una
  /// sola etiqueta a toda la venta.
  Map<String, List<Map<String, dynamic>>> _paymentBreakdown = {};
  /// Cuenta por cobrar de cada venta a crédito (por N° de venta) -- para el KPI de días promedio de
  /// cobro (fecha de emisión vs. fecha del último abono, solo de las que ya están 100% pagadas).
  Map<int, CuentaPorCobrar> _cuentaBySale = {};
  /// "Mora sin comisión" de la regla general de Comisiones (Aplica a: Todos los aliados, la vigente
  /// más reciente) -- se reusa aquí como el plazo de referencia para ver cuánto abona un cliente a
  /// tiempo, de cara a fijar su límite de crédito. Null si no hay ninguna regla general configurada.
  int? _diasSinComision;
  /// Devoluciones (no viven en stock_movements: tienen su propia tabla), para el KPI de devoluciones.
  List<Devolucion> _devoluciones = [];
  /// Catálogo completo, para la pestaña "Sin ventas" (productos que no vendieron en el período/filtros).
  List<Product> _allProducts = [];
  /// Para la pestaña "Clientes sin ventas".
  List<Client> _allClients = [];
  Map<int, String> _sellerNameById = {};
  Map<int, Product> get _productById => {for (final p in _allProducts) if (p.id != null) p.id!: p};
  /// Cuántas cajas completas son `units` unidades de ese producto -- si no se vende por caja, queda igual (lo
  /// que ya vendía la pantalla de Nueva Venta y Productos sabe si es por unidad, por eso aquí no se rotula).
  int _cajas(int units, int unitsPerBox) => unitsPerBox > 1 ? units ~/ unitsPerBox : units;
  bool _loading = true;
  String _tab = 'ventas';
  int _limit = 25;
  String _sort = 'fecha';
  /// Columna por la que se ordenan las tablas (Productos/Clientes/Vendedores/Sin ventas/Clientes sin ventas)
  /// al tocar un encabezado; se reinicia al cambiar de pestaña porque cada una tiene columnas distintas.
  int? _sortCol;
  bool _sortAsc = true;

  void _onSort(int i) => setState(() {
        if (_sortCol == i) {
          _sortAsc = !_sortAsc;
        } else {
          _sortCol = i;
          _sortAsc = true;
        }
      });

  // Lista propia de esta pantalla (no la del InventoryProvider, que otras pantallas usan con el
  // historial completo): se trae acotada al rango que de verdad se está consultando (más el período
  // anterior, para la comparación), no todo el histórico -- con miles de movimientos acumulados, traer
  // siempre dos años completos (como se hacía antes) volvía lento cada filtro corto como "Hoy".
  // _movFrom/_movTo son el rango ya cargado; si el filtro pide algo que no está cubierto, se vuelve a
  // pedir; si ya está cubierto (ej. volver a "Este mes" luego de haber visto "Este año"), se reusa.
  List<StockMovementDetail> _movements = [];
  DateTime? _movFrom, _movTo;
  bool _loadingMovements = false;

  /// Comparar contra el mismo período del año anterior en vez de contra el período inmediatamente
  /// anterior (lo de siempre); se cargan aparte porque el rango de un año atrás no se puede derivar
  /// de lo ya cargado como con el período inmediato, y traerlo siempre sería mucho dato de más.
  bool _compareYoy = false;
  List<StockMovementDetail> _yoyMovements = [];
  DateTime? _yoyFrom, _yoyTo;
  bool _loadingYoy = false;

  @override
  void initState() {
    super.initState();
    _preset = widget.initialPeriod == 'ayer' ? _Preset.ayer : _Preset.hoy;
    _applyPreset(_preset, notify: false);
    _loadStatic();
    _loadMovements();
  }

  @override
  void dispose() {
    _search.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadStatic() async {
    setState(() => _loading = true);
    try {
      final results = await Future.wait([
        SupabaseService.getCxcPurchaseIds().catchError((_) => <String>{}),
        SupabaseService.getSalePaymentMethods().catchError((_) => <String, String>{}),
        SupabaseService.getCuentasPorCobrar().catchError((_) => <CuentaPorCobrar>[]),
        SupabaseService.getProducts().catchError((_) => <Product>[]),
        SupabaseService.getClients().catchError((_) => <Client>[]),
        SupabaseService.getSellers().catchError((_) => <Seller>[]),
        SupabaseService.getSalePaymentBreakdown().catchError((_) => <String, List<Map<String, dynamic>>>{}),
        SupabaseService.getDevoluciones().catchError((_) => <Devolucion>[]),
        SupabaseService.getComisionReglas().catchError((_) => <Map<String, dynamic>>[]),
      ]);
      _creditIds = results[0] as Set<String>;
      _paymentMethods = results[1] as Map<String, String>;
      final cuentas = results[2] as List<CuentaPorCobrar>;
      _balanceBySale = {for (final c in cuentas) if (c.saleNumber != null) c.saleNumber!: c.balance};
      _cuentaBySale = {for (final c in cuentas) if (c.saleNumber != null) c.saleNumber!: c};
      _allProducts = results[3] as List<Product>;
      _allClients = results[4] as List<Client>;
      _sellerNameById = {for (final s in results[5] as List<Seller>) if (s.id != null) s.id!: s.name};
      _paymentBreakdown = results[6] as Map<String, List<Map<String, dynamic>>>;
      _devoluciones = results[7] as List<Devolucion>;
      final reglas = results[8] as List<Map<String, dynamic>>;
      final hoy = DateTime.now();
      final generales = reglas.where((r) => r['seller_id'] == null && r['dias_sin_comision'] != null && !DateTime.parse(r['vigente_desde'] as String).isAfter(hoy)).toList()
        ..sort((a, b) => (a['vigente_desde'] as String).compareTo(b['vigente_desde'] as String));
      _diasSinComision = generales.isEmpty ? null : (generales.last['dias_sin_comision'] as num).toInt();
    } catch (_) {}
    if (mounted) setState(() => _loading = false);
  }

  /// Trae los movimientos para el rango actual (_from/_to) más el período anterior (para la comparación
  /// de la tarjeta "vs. período anterior"), solo si no está ya cubierto por lo que hay cargado.
  Future<void> _loadMovements({bool force = false}) async {
    final days = _to.difference(_from).inDays + 1;
    final desde = _from.subtract(Duration(days: days));
    // _to es solo la fecha (medianoche): hasta() cubre el día completo, si no, un "lte" exacto contra
    // esa medianoche cortaría las ventas del propio día de hoy en cuanto pasara la hora 00:00.
    final hasta = DateTime(_to.year, _to.month, _to.day).add(const Duration(days: 1));
    if (!force && _movFrom != null && _movTo != null && !desde.isBefore(_movFrom!) && !hasta.isAfter(_movTo!)) return;
    setState(() => _loadingMovements = true);
    try {
      _movements = await SupabaseService.getStockMovements(fromDate: desde, toDate: hasta);
      _movFrom = desde;
      _movTo = hasta;
    } catch (_) {}
    if (mounted) setState(() => _loadingMovements = false);
  }

  /// Movimientos del mismo rango de fechas pero un año atrás, para la comparación "Año anterior"
  /// (independiente de `_movements`, que solo mira el período inmediatamente anterior).
  Future<void> _loadYoy({bool force = false}) async {
    if (!_compareYoy) return;
    final yf = DateTime(_from.year - 1, _from.month, _from.day);
    final ytRaw = DateTime(_to.year - 1, _to.month, _to.day);
    final yt = DateTime(ytRaw.year, ytRaw.month, ytRaw.day).add(const Duration(days: 1));
    if (!force && _yoyFrom == yf && _yoyTo == yt) return;
    setState(() => _loadingYoy = true);
    try {
      _yoyMovements = await SupabaseService.getStockMovements(fromDate: yf, toDate: yt);
      _yoyFrom = yf;
      _yoyTo = yt;
    } catch (_) {}
    if (mounted) setState(() => _loadingYoy = false);
  }

  void _setCompareYoy(bool v) {
    setState(() => _compareYoy = v);
    if (v) _loadYoy();
  }

  Future<void> _load() async {
    await Future.wait([_loadStatic(), _loadMovements(force: true), _loadYoy(force: true)]);
  }

  void _applyPreset(_Preset p, {bool notify = true}) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    DateTime f = today, t = today;
    switch (p) {
      case _Preset.hoy:
        break;
      case _Preset.ayer:
        f = t = today.subtract(const Duration(days: 1));
        break;
      case _Preset.semana:
        f = today.subtract(Duration(days: today.weekday - 1));
        break;
      case _Preset.d7:
        f = today.subtract(const Duration(days: 6));
        break;
      case _Preset.d30:
        f = today.subtract(const Duration(days: 29));
        break;
      case _Preset.mes:
        f = DateTime(today.year, today.month, 1);
        break;
      case _Preset.mesPasado:
        f = DateTime(today.year, today.month - 1, 1);
        t = DateTime(today.year, today.month, 0);
        break;
      case _Preset.anio:
        f = DateTime(today.year, 1, 1);
        break;
      case _Preset.rango:
        return;
    }
    _preset = p;
    _from = f;
    _to = t;
    _limit = 25;
    if (notify) {
      setState(() {});
      _loadMovements();
      _loadYoy();
    }
  }

  Future<void> _pickRange() async {
    final r = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: DateTime.now(),
      initialDateRange: DateTimeRange(start: _from, end: _to),
    );
    if (r != null) {
      setState(() {
        _preset = _Preset.rango;
        _from = r.start;
        _to = r.end;
        _limit = 25;
      });
      await Future.wait([_loadMovements(), _loadYoy()]);
    }
  }

  bool _inRange(DateTime ts, DateTime f, DateTime t) {
    final s = DateTime(f.year, f.month, f.day);
    final e = DateTime(t.year, t.month, t.day).add(const Duration(days: 1));
    return !ts.isBefore(s) && ts.isBefore(e);
  }

  /// Aplica los filtros (menos el rango) a una venta.
  bool _passes(SaleDoc d) {
    if (_seller != null && d.seller != _seller) return false;
    if (_payment != null && d.payment != _payment) return false;
    if (_credit != null && d.credit != _credit) return false;
    if (_marca.isNotEmpty && !d.lines.any((m) => _marca.contains(m.marca ?? ''))) return false;
    if (_category.isNotEmpty && !d.lines.any((m) => _category.contains(m.category ?? ''))) return false;
    final q = _search.text.trim().toLowerCase();
    if (q.isNotEmpty) {
      // el campo promete "cliente, producto, nº": si alguna palabra no aparece en el producto, también se
      // acepta la venta cuando coincide completa con el cliente, el vendedor o el número de venta.
      final words = q.split(RegExp(r'\s+'));
      final matchesProduct = d.lines.any((m) {
        final hay = '${m.productName} ${m.productSku ?? ''}'.toLowerCase();
        return words.every(hay.contains);
      });
      final hayDoc = '${d.client} ${d.seller} ${d.number ?? ''}'.toLowerCase();
      final matchesDoc = words.every(hayDoc.contains);
      if (!matchesProduct && !matchesDoc) return false;
    }
    return true;
  }

  /// Si se filtra por marca, categoría o se busca un producto puntual, una venta se incluye con solo haberla
  /// tocado en algún renglón (`_passes`), pero sumar/mostrar TODOS sus renglones metía ahí productos que no
  /// son los del filtro (ej. filtrar "SPRAY" traía también el aceite de la misma factura). Aquí se recortan
  /// los renglones de cada venta a solo los que de verdad coinciden, para que todo lo que se calcule a partir
  /// de `d.lines` (total, costo, unidades, la tabla de productos, por vendedor/cliente…) sea exacto al filtro.
  SaleDoc _narrow(SaleDoc d) {
    final words = _search.text.trim().toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    bool matchesProduct(StockMovementDetail m) {
      final hay = '${m.productName} ${m.productSku ?? ''}'.toLowerCase();
      return words.every(hay.contains);
    }

    // si la búsqueda coincidió por cliente/vendedor/n° (no por producto), no se recortan los renglones --
    // la venta entera es la que coincidió, no solo algunos productos.
    final hayDoc = '${d.client} ${d.seller} ${d.number ?? ''}'.toLowerCase();
    final matchedByDoc = words.isNotEmpty && words.every(hayDoc.contains);
    final searchLinesMatch = words.isNotEmpty && !matchedByDoc;
    if (_marca.isEmpty && _category.isEmpty && !searchLinesMatch) return d;
    final lines = d.lines.where((m) {
      if (_marca.isNotEmpty && !_marca.contains(m.marca ?? '')) return false;
      if (_category.isNotEmpty && !_category.contains(m.category ?? '')) return false;
      if (searchLinesMatch && !matchesProduct(m)) return false;
      return true;
    }).toList();
    return SaleDoc(d.key, d.ts, d.client, d.seller, d.payment, d.number, d.credit, lines);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final cp = Provider.of<CurrencyProvider>(context);
    final all = buildSaleDocs(_movements, _creditIds, _paymentMethods);
    final base = all.where(_passes).map(_narrow).toList();
    final docs = base.where((d) => _inRange(d.ts, _from, _to)).toList();
    final days = _to.difference(_from).inDays + 1;
    // "Año anterior" compara contra el mismo rango de fechas un año atrás (sus propios movimientos,
    // cargados aparte); si no, contra el período inmediatamente anterior de igual duración (de siempre).
    final DateTime prevFrom = _compareYoy ? DateTime(_from.year - 1, _from.month, _from.day) : _from.subtract(const Duration(days: 1)).subtract(Duration(days: days - 1));
    final DateTime prevTo = _compareYoy ? DateTime(_to.year - 1, _to.month, _to.day) : _from.subtract(const Duration(days: 1));
    final prevBase = _compareYoy ? buildSaleDocs(_yoyMovements, _creditIds, _paymentMethods).where(_passes).map(_narrow).toList() : base;
    final prev = prevBase.where((d) => _inRange(d.ts, prevFrom, prevTo)).toList();

    String money(double v) => cp.formatFixed(v, decimals: 2);
    double sum(List<SaleDoc> l, double Function(SaleDoc) f) => l.fold(0.0, (a, d) => a + f(d));
    final total = sum(docs, (d) => d.total), cost = sum(docs, (d) => d.cost), profit = total - cost;
    // Cajas totales: no es la suma cruda de unidades dividida entre un tamaño de caja (eso mezclaría
    // productos con distinto tamaño de caja) -- se agrupa por producto primero, se convierte cada uno
    // a cajas con SU PROPIO tamaño, y luego se suman esos conteos de cajas.
    final unitsByProduct = <int, int>{};
    for (final d in docs) {
      for (final m in d.lines) {
        unitsByProduct[m.productId] = (unitsByProduct[m.productId] ?? 0) + m.quantityChange.abs();
      }
    }
    final totalCajas = unitsByProduct.entries.fold(0, (a, e) => a + _cajas(e.value, _productById[e.key]?.unitsPerBox ?? 1));
    final pTotal = sum(prev, (d) => d.total), pProfit = sum(prev, (d) => d.profit);
    final ticket = docs.isEmpty ? 0.0 : total / docs.length;
    final pTicket = prev.isEmpty ? 0.0 : pTotal / prev.length;
    final margin = total > 0 ? profit / total * 100 : 0.0;
    // Lo que de verdad falta por cobrar de esas ventas a crédito -- no el total original de la factura, que
    // sumaría igual aunque ya esté pagada o tenga una nota de crédito aplicada.
    final creditTotal = sum(docs.where((d) => d.credit).toList(), (d) => d.number == null ? d.total : (_balanceBySale[d.number!] ?? d.total));
    // % de lo vendido en este período que fue a crédito (no cuántas ventas, sino cuántos dólares).
    final creditPct = total > 0 ? sum(docs.where((d) => d.credit).toList(), (d) => d.total) / total * 100 : 0.0;
    final dsoDays = _avgDiasPago(docs);
    // Devoluciones: tabla propia (no están en stock_movements), filtradas al mismo rango y vendedor.
    final devolList = _devoluciones.where((d) => _inRange(d.createdAt, _from, _to) && (_seller == null || d.sellerName == _seller)).toList();
    final devolTotal = devolList.fold(0.0, (s, d) => s + d.totalAmount);
    final devolPct = total > 0 ? devolTotal / total * 100 : 0.0;

    final sellers = {for (final d in all) d.seller}.toList()..sort();
    final payments = {for (final d in all) d.payment}.toList()..sort();
    final marcas = {for (final d in all) for (final m in d.lines) if ((m.marca ?? '').isNotEmpty) m.marca!}.toList()..sort();
    final cats = {for (final d in all) for (final m in d.lines) if ((m.category ?? '').isNotEmpty) m.category!}.toList()..sort();
    // `docs` solo es de fiar una vez cargado lo que de verdad pide el filtro/período actual -- mientras
    // tanto (primera carga, o al cambiar de filtro) sigue mostrando lo del período anterior o nada, así
    // que se muestra el esqueleto en vez de números/gráficas reales (que se verían en 0 o vacíos).
    final contentLoading = _loading || _loadingMovements;

    return Scaffold(
      appBar: AppBar(title: const Text('Reporte de ventas'), actions: [
        PopupMenuButton<String>(
          tooltip: 'Imprimir / Exportar',
          enabled: docs.isNotEmpty,
          icon: const Icon(Icons.print_outlined),
          onSelected: (v) => v == 'csv' ? _exportCsv(docs, money) : _printTab(docs, money),
          itemBuilder: (_) => const [
            PopupMenuItem(value: 'imprimir', child: ListTile(leading: Icon(Icons.print_outlined), title: Text('Imprimir'))),
            PopupMenuItem(value: 'csv', child: ListTile(leading: Icon(Icons.grid_on_outlined), title: Text('Exportar a Excel (.xlsx)'))),
          ],
        ),
        IconButton(tooltip: 'Actualizar', onPressed: (_loading || _loadingMovements) ? null : _load, icon: const Icon(Icons.refresh_rounded)),
      ]),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1400),
          child: ListView(controller: _scrollCtrl, padding: const EdgeInsets.all(16), children: [
            _periodBar(cs),
            const SizedBox(height: 10),
            Center(child: _filters(cs, sellers, payments, marcas, cats)),
            const SizedBox(height: 14),
            Wrap(spacing: 10, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
              Text(
                '${DateFormat('dd/MM/yyyy').format(_from)}${days > 1 ? ' – ${DateFormat('dd/MM/yyyy').format(_to)}' : ''} · compara con ${DateFormat('dd/MM/yyyy').format(prevFrom)}${days > 1 ? ' – ${DateFormat('dd/MM/yyyy').format(prevTo)}' : ''}',
                style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
              ),
              SizedBox(
                height: 28,
                child: SegmentedButton<bool>(
                  showSelectedIcon: false,
                  style: const ButtonStyle(visualDensity: VisualDensity(horizontal: -3, vertical: -3), textStyle: WidgetStatePropertyAll(TextStyle(fontSize: 11))),
                  segments: const [
                    ButtonSegment(value: false, label: Text('Período anterior')),
                    ButtonSegment(value: true, label: Text('Año anterior')),
                  ],
                  selected: {_compareYoy},
                  onSelectionChanged: (s) => _setCompareYoy(s.first),
                ),
              ),
              if (_loadingYoy) const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
            ]),
            const SizedBox(height: 8),
            // Mientras carga (primera vez, o al cambiar de filtro/período), `docs` todavía refleja el
            // período anterior o viene vacío -- mostrar ceros o "No hay ventas" ahí sería engañoso. En su
            // lugar se muestra el mismo armazón (números, luego gráficas, luego el resto) con un brillo,
            // para que no parezca que no hay datos y la pantalla no salte cuando lleguen los reales.
            contentLoading
                ? _kpiSkeleton(cs)
                : Wrap(spacing: 10, runSpacing: 10, children: [
                    _kpi(cs, 'Total vendido', money(total), _delta(total, pTotal), Icons.attach_money_rounded, color: cs.primary),
                    _kpi(cs, 'Ventas', '${docs.length}', _delta(docs.length.toDouble(), prev.length.toDouble()), Icons.receipt_long_outlined),
                    _kpi(cs, 'Cajas', NumberFormat('#,##0', 'es').format(totalCajas), null, Icons.inventory_2_outlined),
                    _kpi(cs, 'Ticket promedio', money(ticket), _delta(ticket, pTicket), Icons.calculate_outlined),
                    _kpi(cs, 'Costo', money(cost), null, Icons.price_change_outlined),
                    _kpi(cs, 'Ganancia', money(profit), _delta(profit, pProfit), Icons.trending_up_rounded, color: const Color(0xFF3B6D11)),
                    _kpi(cs, 'Margen', '${margin.toStringAsFixed(1)} %', null, Icons.percent_rounded),
                    _kpi(cs, 'Pendiente por cobrar', money(creditTotal), null, Icons.schedule_rounded),
                    _kpi(cs, '% a crédito', '${creditPct.toStringAsFixed(0)} %', null, Icons.credit_card_outlined),
                    _kpi(cs, 'Días promedio de pago', dsoDays == null ? '—' : '${dsoDays.toStringAsFixed(0)} días', null, Icons.timer_outlined),
                    _kpi(cs, 'Devoluciones', devolTotal <= 0 ? money(0) : '${money(devolTotal)} · ${devolPct.toStringAsFixed(1)} %', null, Icons.assignment_return_outlined, color: devolTotal > 0 ? Colors.red.shade700 : null),
                  ]),
            const SizedBox(height: 16),
            if (contentLoading) ...[
              Text('Gráficas', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: cs.onSurfaceVariant)),
              const SizedBox(height: 12),
              _chartsSkeleton(cs),
              const SizedBox(height: 16),
              _detailSkeleton(cs),
            ] else if (docs.isEmpty)
              Padding(padding: const EdgeInsets.symmetric(vertical: 40), child: Center(child: Text('No hay ventas en este período con esos filtros', style: TextStyle(color: cs.onSurfaceVariant))))
            else ...[
              Row(children: [
                Text('Gráficas', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: cs.onSurfaceVariant)),
                const Spacer(),
                IconButton(tooltip: 'Imprimir gráficas', onPressed: () => _printCharts(_filtrosTexto), icon: const Icon(Icons.print_outlined, size: 20)),
              ]),
              RepaintBoundary(key: _chartsKey, child: _chartsSection(cs, docs, money, days)),
              const SizedBox(height: 16),
              _detailSection(cs, docs, money),
            ],
          ]),
        ),
      ),
    );
  }

  // ───────── barra de período ─────────

  Widget _periodBar(ColorScheme cs) => SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(children: [
          for (final p in _Preset.values)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(
                label: Text(p == _Preset.rango && _preset == _Preset.rango ? '${DateFormat('dd/MM').format(_from)} – ${DateFormat('dd/MM').format(_to)}' : _presetLabel[p]!),
                avatar: p == _Preset.rango ? const Icon(Icons.date_range_rounded, size: 16) : null,
                selected: _preset == p,
                onSelected: (_) => p == _Preset.rango ? _pickRange() : _applyPreset(p),
              ),
            ),
        ]),
      );

  // ───────── filtros ─────────

  Widget _dd(String label, String? value, List<String> items, ValueChanged<String?> onChanged, {double w = 170}) => SizedBox(
        width: w,
        child: DropdownButtonFormField<String?>(
          key: ValueKey('$label$value'),
          initialValue: value,
          isExpanded: true,
          decoration: InputDecoration(labelText: label, isDense: true, border: const OutlineInputBorder()),
          items: [const DropdownMenuItem<String?>(value: null, child: Text('Todos')), for (final i in items) DropdownMenuItem<String?>(value: i, child: Text(i, overflow: TextOverflow.ellipsis))],
          onChanged: (v) => setState(() {
            onChanged(v);
            _limit = 25;
          }),
        ),
      );

  static const _kDesktopBreakpoint = 1000.0;

  /// Panel de selección (buscador/casillas): en escritorio se ve como un diálogo centrado y ancho, para
  /// que los nombres largos no se corten ni partan en dos líneas; en pantallas angostas (celular) se ve
  /// como la hoja inferior de siempre. `content` recibe el contexto y el setState propio del panel.
  Future<void> _showPickerPanel(String title, Widget Function(BuildContext ctx, StateSetter setSheet) content) {
    final desktop = MediaQuery.of(context).size.width >= _kDesktopBreakpoint;
    final closeRow = (BuildContext ctx) => Row(children: [
          Expanded(child: Text(title, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800))),
          IconButton(tooltip: 'Cerrar', visualDensity: VisualDensity.compact, icon: const Icon(Icons.close_rounded), onPressed: () => Navigator.pop(ctx)),
        ]);
    if (desktop) {
      return showDialog<void>(
        context: context,
        builder: (ctx) => Dialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: 640, maxHeight: MediaQuery.of(context).size.height * 0.8),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 12, 16),
              child: StatefulBuilder(builder: (ctx, setSheet) => Column(mainAxisSize: MainAxisSize.min, children: [closeRow(ctx), const SizedBox(height: 6), Flexible(child: content(ctx, setSheet))])),
            ),
          ),
        ),
      );
    }
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.8),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: StatefulBuilder(builder: (ctx, setSheet) => Column(mainAxisSize: MainAxisSize.min, children: [Text(title, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800)), const SizedBox(height: 10), Flexible(child: content(ctx, setSheet))])),
        ),
      ),
    );
  }

  /// Lista desplegable de selección múltiple: muestra "Todas" o cuántas hay elegidas, y al tocarla abre una
  /// hoja con casillas (se puede marcar más de una) y un botón para limpiar.
  Widget _multiDd(String label, Set<String> selected, List<String> items, {double w = 170}) => SizedBox(
        width: w,
        child: InkWell(
          onTap: () async {
            final chosen = Set<String>.from(selected);
            await _showPickerPanel(label, (ctx, setSheet) {
              return Column(mainAxisSize: MainAxisSize.min, children: [
                if (chosen.isNotEmpty) Align(alignment: Alignment.centerRight, child: TextButton(onPressed: () => setSheet(() => chosen.clear()), child: const Text('Limpiar'))),
                Flexible(
                  child: SingleChildScrollView(
                    child: Column(children: [
                      for (final i in items)
                        CheckboxListTile(
                          value: chosen.contains(i),
                          title: Text(i, softWrap: true),
                          dense: true,
                          controlAffinity: ListTileControlAffinity.leading,
                          onChanged: (v) => setSheet(() => (v ?? false) ? chosen.add(i) : chosen.remove(i)),
                        ),
                    ]),
                  ),
                ),
                const SizedBox(height: 8),
                SizedBox(width: double.infinity, child: FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('Listo'))),
              ]);
            });
            setState(() {
              selected
                ..clear()
                ..addAll(chosen);
              _limit = 25;
            });
          },
          child: InputDecorator(
            decoration: InputDecoration(labelText: label, isDense: true, border: const OutlineInputBorder()),
            child: Text(
              selected.isEmpty ? 'Todas' : (selected.length == 1 ? selected.first : '${selected.length} elegidas'),
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: selected.isEmpty ? null : Theme.of(context).colorScheme.primary, fontWeight: selected.isEmpty ? null : FontWeight.w700),
            ),
          ),
        ),
      );

  Widget _filters(ColorScheme cs, List<String> sellers, List<String> payments, List<String> marcas, List<String> cats) {
    final any = _seller != null || _payment != null || _marca.isNotEmpty || _category.isNotEmpty || _credit != null || _search.text.isNotEmpty;
    return Wrap(spacing: 10, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.center, children: [
      SizedBox(
        width: 260,
        child: TextField(
          controller: _search,
          onChanged: (_) => setState(() => _limit = 25),
          decoration: const InputDecoration(prefixIcon: Icon(Icons.search_rounded), hintText: 'Buscar cliente, producto, nº…', isDense: true, border: OutlineInputBorder()),
        ),
      ),
      _dd('Vendedor', _seller, sellers, (v) => _seller = v),
      _dd('Método de pago', _payment, payments, (v) => _payment = v),
      _multiDd('Marca', _marca, marcas, w: 150),
      _multiDd('Categoría', _category, cats, w: 160),
      SegmentedButton<bool?>(
        showSelectedIcon: false,
        segments: const [
          ButtonSegment(value: null, label: Text('Todas')),
          ButtonSegment(value: false, label: Text('Contado')),
          ButtonSegment(value: true, label: Text('Crédito')),
        ],
        selected: {_credit},
        onSelectionChanged: (s) => setState(() => _credit = s.first),
      ),
      if (any)
        TextButton.icon(
          onPressed: () => setState(() {
            _seller = _payment = null;
            _marca = {};
            _category = {};
            _credit = null;
            _search.clear();
          }),
          icon: const Icon(Icons.filter_alt_off_outlined, size: 18),
          label: const Text('Quitar filtros'),
        ),
    ]);
  }

  // ───────── KPIs ─────────

  /// Variación % contra el período anterior; null si no hay con qué comparar.
  double? _delta(double now, double before) => before <= 0 ? null : (now / before - 1) * 100;

  /// Días promedio de PAGO (cuánto tarda el CLIENTE en pagar desde que se emite la factura hasta que la
  /// salda) de un grupo de ventas a crédito ya pagadas del todo -- no es "días de cobro": el vendedor
  /// puede cobrar cualquier día, lo que mide esto es el cliente. Las que aún deben algo no entran (no
  /// hay "cuánto tardó" todavía), así que puede no decir nada de las ventas más recientes.
  double? _avgDiasPago(List<SaleDoc> group) {
    final days = <int>[];
    for (final d in group) {
      if (!d.credit || d.number == null) continue;
      final c = _cuentaBySale[d.number!];
      if (c == null || !c.isPaid) continue;
      final paid = c.lastPaymentDate;
      if (paid == null) continue;
      days.add(paid.difference(c.issueDate).inDays);
    }
    if (days.isEmpty) return null;
    return days.reduce((a, b) => a + b) / days.length;
  }

  /// Promedio de lo que el cliente ha abonado (parcial o total, sin contar devoluciones) dentro de los
  /// primeros N días desde la entrega de cada venta -- N es "Mora sin comisión" de Comisiones. Sirve de
  /// referencia de cuánto paga ese cliente a tiempo, para fijar su límite de crédito acorde a eso. Las
  /// ventas de contado sin cuenta por cobrar propia se cuentan como pagadas de una vez (día 0).
  double? _avgAbonadoEnPlazo(List<SaleDoc> group) {
    final dias = _diasSinComision;
    if (dias == null) return null;
    final amounts = <double>[];
    for (final d in group) {
      final c = d.number == null ? null : _cuentaBySale[d.number!];
      if (c == null) {
        amounts.add(d.total);
        continue;
      }
      final limite = d.ts.add(Duration(days: dias));
      final abonado = c.abonos.where((a) => !a.isNotCollected && !a.paymentDate.isAfter(limite)).fold<double>(0, (s, a) => s + a.amount);
      amounts.add(abonado > c.totalAmount ? c.totalAmount : abonado);
    }
    if (amounts.isEmpty) return null;
    return amounts.reduce((a, b) => a + b) / amounts.length;
  }

  Widget _kpi(ColorScheme cs, String label, String value, double? delta, IconData icon, {Color? color}) => Container(
        width: 190,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: cs.surfaceContainerHighest.withAlpha(120), borderRadius: BorderRadius.circular(14)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(icon, size: 16, color: cs.onSurfaceVariant),
            const SizedBox(width: 6),
            Expanded(child: Text(label, style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant))),
          ]),
          const SizedBox(height: 6),
          FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text(value, style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: color))),
          const SizedBox(height: 2),
          if (delta != null)
            Text('${delta >= 0 ? '▲' : '▼'} ${delta.abs().toStringAsFixed(1)} % vs anterior', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: delta >= 0 ? Colors.green.shade700 : Colors.red.shade700))
          else
            const SizedBox(height: 14),
        ]),
      );

  /// Misma forma y cantidad que las tarjetas reales de `_kpi` (para que no "salte" la pantalla cuando
  /// lleguen los números), con el valor como un rectángulo que brilla en vez del número todavía.
  Widget _kpiSkeleton(ColorScheme cs) => Wrap(spacing: 10, runSpacing: 10, children: [
        for (var i = 0; i < 11; i++)
          Container(
            width: 190,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: cs.surfaceContainerHighest.withAlpha(120), borderRadius: BorderRadius.circular(14)),
            child: const Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [SkeletonBox(width: 16, height: 16, borderRadius: BorderRadius.all(Radius.circular(4))), SizedBox(width: 6), SkeletonBox(width: 80, height: 11)]),
              SizedBox(height: 8),
              SkeletonBox(width: 100, height: 20),
              SizedBox(height: 4),
              SkeletonBox(width: 60, height: 10),
            ]),
          ),
      ]);

  // ───────── gráficos ─────────

  Widget _card(ColorScheme cs, String title, Widget child, {double w = 580}) => Container(
        width: w,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(border: Border.all(color: cs.outlineVariant.withAlpha(140)), borderRadius: BorderRadius.circular(14)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
          const SizedBox(height: 12),
          child,
        ]),
      );

  static const _chartTitles = ['Ventas por día', 'Por método de pago', 'Por vendedor', 'Contado vs. crédito', 'Productos más vendidos', 'Mejores clientes', 'Por marca', 'Por categoría'];

  /// Mismas tarjetas (título real, ya se sabe de antemano) que `_chartsSection`, con el gráfico todavía
  /// sin cargar en vez de un cuadro gris que no dice nada.
  Widget _chartsSkeleton(ColorScheme cs) {
    return LayoutBuilder(builder: (context, box) {
      final w = box.maxWidth >= 1000 ? (box.maxWidth - 12) / 2 : box.maxWidth;
      return Wrap(spacing: 12, runSpacing: 12, children: [
        for (var i = 0; i < _chartTitles.length; i++)
          _card(cs, _chartTitles[i], SkeletonBox(width: double.infinity, height: i == 0 ? 220 : 190, borderRadius: BorderRadius.circular(10)), w: w),
      ]);
    });
  }

  Widget _chartsSection(ColorScheme cs, List<SaleDoc> docs, String Function(double) money, int days) {
    return LayoutBuilder(builder: (context, box) {
      final w = box.maxWidth >= 1000 ? (box.maxWidth - 12) / 2 : box.maxWidth;
      return Wrap(spacing: 12, runSpacing: 12, children: [
        _card(cs, days <= 1 ? 'Ventas por hora' : 'Ventas por día', _timeChart(cs, docs, days, money), w: w),
        _card(cs, 'Por método de pago', _pie(cs, _paymentMethodChart(docs), money), w: w),
        _card(cs, 'Por vendedor', _bars(cs, _group(docs, (d) => d.seller, (d) => d.total), money, 8), w: w),
        _card(cs, 'Contado vs. crédito', _pie(cs, _group(docs, (d) => d.credit ? 'Crédito' : 'Contado', (d) => d.total), money), w: w),
        _card(cs, 'Productos más vendidos', _bars(cs, _groupLines(docs, (m) => '${m.productSku ?? ''} ${m.productName}'.trim(), (m) => (m.unitPrice ?? 0) * m.quantityChange.abs()), money, 8), w: w),
        _card(cs, 'Mejores clientes', _bars(cs, _group(docs, (d) => d.client, (d) => d.total), money, 8), w: w),
        _card(cs, 'Por marca', _bars(cs, _groupLines(docs, (m) => (m.marca ?? '').isEmpty ? 'Sin marca' : m.marca!, (m) => (m.unitPrice ?? 0) * m.quantityChange.abs()), money, 8), w: w),
        _card(cs, 'Por categoría', _bars(cs, _groupLines(docs, (m) => (m.category ?? '').isEmpty ? 'Sin categoría' : m.category!, (m) => (m.unitPrice ?? 0) * m.quantityChange.abs()), money, 8), w: w),
      ]);
    });
  }

  /// "Por método de pago" del gráfico: a diferencia de `d.payment` (una sola etiqueta por venta, la del
  /// primer cobro -- útil para filtrar o listar), aquí cada venta se reparte entre TODOS sus cobros reales
  /// por su propio método, y lo que de verdad sigue sin cobrar (así haya tenido algún cobro parcial por
  /// otro medio, como un cobro mínimo de saldo a favor) cae en "Pendiente de cobro" en vez de desaparecer
  /// bajo la etiqueta del primer cobro, por chico que haya sido.
  List<MapEntry<String, double>> _paymentMethodChart(List<SaleDoc> docs) {
    final m = <String, double>{};
    void add(String label, double amount) {
      if (amount <= 0.004) return;
      m[label] = (m[label] ?? 0) + amount;
    }

    for (final d in docs) {
      final purchaseId = d.lines.isEmpty ? null : d.lines.first.purchaseId;
      final breakdown = purchaseId == null ? null : _paymentBreakdown[purchaseId];
      if (breakdown == null || breakdown.isEmpty) {
        // Sin cobro registrado en Cobranza: usa lo mismo que ya resuelve `buildSaleDocs` (un método
        // anotado directo en la venta, "Pendiente de cobro" si es a crédito, o "Sin especificar" si es de
        // contado sin ningún dato) -- aquí no hay nada que repartir.
        add(d.payment, d.total);
        continue;
      }
      var collected = 0.0;
      for (final p in breakdown) {
        final method = p['method'] as String;
        final amount = (p['amount'] as num).toDouble();
        collected += amount;
        add(method == '__nota_credito__' ? 'Nota de crédito' : methodByKey(method).label, amount);
      }
      add('Pendiente de cobro', d.total - collected);
    }
    return m.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
  }

  List<MapEntry<String, double>> _group(List<SaleDoc> docs, String Function(SaleDoc) key, double Function(SaleDoc) val) {
    final m = <String, double>{};
    for (final d in docs) {
      m[key(d)] = (m[key(d)] ?? 0) + val(d);
    }
    return m.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
  }

  List<MapEntry<String, double>> _groupLines(List<SaleDoc> docs, String Function(StockMovementDetail) key, double Function(StockMovementDetail) val) {
    final m = <String, double>{};
    for (final d in docs) {
      for (final l in d.lines) {
        m[key(l)] = (m[key(l)] ?? 0) + val(l);
      }
    }
    return m.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
  }

  /// Ranking con barras horizontales: nombre, barra proporcional, monto y %.
  Widget _bars(ColorScheme cs, List<MapEntry<String, double>> data, String Function(double) money, int top) {
    if (data.isEmpty) return const Text('—');
    final total = data.fold(0.0, (a, e) => a + e.value);
    final maxV = data.first.value <= 0 ? 1.0 : data.first.value;
    return Column(children: [
      for (var i = 0; i < data.length && i < top; i++)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
            SizedBox(
              width: 210,
              child: Tooltip(message: data[i].key, child: Text(data[i].key, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12.5))),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Stack(children: [
                Container(height: 14, decoration: BoxDecoration(color: cs.surfaceContainerHighest, borderRadius: BorderRadius.circular(7))),
                FractionallySizedBox(
                  widthFactor: (data[i].value / maxV).clamp(0.0, 1.0),
                  child: Container(height: 14, decoration: BoxDecoration(color: _palette[i % _palette.length], borderRadius: BorderRadius.circular(7))),
                ),
              ]),
            ),
            const SizedBox(width: 8),
            SizedBox(width: 118, child: Text('${money(data[i].value)} · ${total > 0 ? (data[i].value / total * 100).toStringAsFixed(0) : 0}%', textAlign: TextAlign.right, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700))),
          ]),
        ),
      if (data.length > top) Padding(padding: const EdgeInsets.only(top: 4), child: Text('+ ${data.length - top} más en las tablas', style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant))),
    ]);
  }

  Widget _pie(ColorScheme cs, List<MapEntry<String, double>> data, String Function(double) money) {
    final total = data.fold(0.0, (a, e) => a + e.value);
    if (total <= 0) return const Text('—');
    return Row(children: [
      SizedBox(
        height: 150,
        width: 150,
        child: PieChart(PieChartData(
          sectionsSpace: 2,
          centerSpaceRadius: 32,
          sections: [
            for (var i = 0; i < data.length; i++)
              PieChartSectionData(value: data[i].value, color: _palette[i % _palette.length], radius: 34, showTitle: false),
          ],
        )),
      ),
      const SizedBox(width: 14),
      Expanded(
        child: Column(children: [
          for (var i = 0; i < data.length && i < 8; i++)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(children: [
                Container(width: 10, height: 10, decoration: BoxDecoration(color: _palette[i % _palette.length], shape: BoxShape.circle)),
                const SizedBox(width: 6),
                Expanded(child: Text(data[i].key, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12.5))),
                Text('${money(data[i].value)} · ${(data[i].value / total * 100).toStringAsFixed(0)}%', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
              ]),
            ),
        ]),
      ),
    ]);
  }

  Widget _timeChart(ColorScheme cs, List<SaleDoc> docs, int days, String Function(double) money) {
    final byHour = days <= 1;
    final byMonth = days > 92;
    final totals = <int, double>{};
    final profits = <int, double>{};
    int slot(DateTime t) => byHour ? t.hour : byMonth ? t.year * 12 + t.month : DateTime(t.year, t.month, t.day).difference(DateTime(_from.year, _from.month, _from.day)).inDays;
    for (final d in docs) {
      final s = slot(d.ts);
      totals[s] = (totals[s] ?? 0) + d.total;
      profits[s] = (profits[s] ?? 0) + d.profit;
    }
    final slots = byHour
        ? List.generate(24, (i) => i)
        : byMonth
            ? (totals.keys.toList()..sort())
            : List.generate(days, (i) => i);
    String label(int s) {
      if (byHour) return '$s h';
      if (byMonth) return DateFormat('MM/yy').format(DateTime((s - 1) ~/ 12, (s - 1) % 12 + 1));
      return DateFormat('dd/MM').format(_from.add(Duration(days: s)));
    }
    final maxY = totals.values.fold(0.0, (a, b) => a > b ? a : b);
    if (maxY <= 0) return const Text('—');
    final step = (slots.length / 8).ceil().clamp(1, 1000);
    return SizedBox(
      height: 220,
      child: BarChart(BarChartData(
        maxY: maxY * 1.15,
        gridData: FlGridData(show: true, drawVerticalLine: false, horizontalInterval: maxY / 4),
        borderData: FlBorderData(show: false),
        titlesData: FlTitlesData(
          topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
          rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
          leftTitles: AxisTitles(sideTitles: SideTitles(showTitles: true, reservedSize: 52, getTitlesWidget: (v, m) => Text(NumberFormat.compact(locale: 'es').format(v), style: const TextStyle(fontSize: 10)))),
          bottomTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              reservedSize: 24,
              getTitlesWidget: (v, m) {
                final i = v.toInt();
                if (i < 0 || i >= slots.length || i % step != 0) return const SizedBox.shrink();
                return Padding(padding: const EdgeInsets.only(top: 4), child: Text(label(slots[i]), style: const TextStyle(fontSize: 10)));
              },
            ),
          ),
        ),
        barTouchData: BarTouchData(
          touchTooltipData: BarTouchTooltipData(
            getTooltipItem: (g, gi, r, ri) => BarTooltipItem('${label(slots[g.x])}\n${money(totals[slots[g.x]] ?? 0)}\nGanancia ${money(profits[slots[g.x]] ?? 0)}', const TextStyle(color: Colors.white, fontSize: 12)),
          ),
        ),
        barGroups: [
          for (var i = 0; i < slots.length; i++)
            BarChartGroupData(x: i, barRods: [BarChartRodData(toY: totals[slots[i]] ?? 0, color: cs.primary, width: slots.length > 40 ? 5 : 14, borderRadius: const BorderRadius.vertical(top: Radius.circular(3)))]),
        ],
      )),
    );
  }

  // ───────── detalle (tablas) ─────────

  Widget _tabBarWidget() => Center(
        key: _tabBarKey,
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SegmentedButton<String>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: 'ventas', label: Text('Ventas'), icon: Icon(Icons.receipt_long_outlined, size: 16)),
              ButtonSegment(value: 'productos', label: Text('Productos'), icon: Icon(Icons.inventory_2_outlined, size: 16)),
              ButtonSegment(value: 'sin_ventas', label: Text('Sin ventas'), icon: Icon(Icons.remove_shopping_cart_outlined, size: 16)),
              ButtonSegment(value: 'clientes', label: Text('Clientes'), icon: Icon(Icons.groups_2_outlined, size: 16)),
              ButtonSegment(value: 'clientes_sin_ventas', label: Text('Clientes sin ventas'), icon: Icon(Icons.person_off_outlined, size: 16)),
              ButtonSegment(value: 'vendedores', label: Text('Vendedores'), icon: Icon(Icons.badge_outlined, size: 16)),
            ],
            selected: {_tab},
            onSelectionChanged: (s) {
              setState(() {
                _tab = s.first;
                _limit = 25;
                _sortCol = null;
                _sortAsc = true;
              });
              // al cambiar de pestaña, que la barra de pestañas quede visible arriba -- si no, con muchos
              // ítems en la pestaña anterior, la nueva pestaña (con menos) podía quedar a mitad de camino o
              // directo al final. Se espera al siguiente frame (ya con la tabla nueva armada) y se usa
              // keepVisibleAtStart, que solo mueve el scroll lo necesario si la barra quedó fuera de la
              // vista -- con alignment/explicit (lo anterior) siempre la clavaba arriba del todo, tapando
              // las gráficas de arriba aunque la barra ya estuviera a la vista.
              WidgetsBinding.instance.addPostFrameCallback((_) {
                final ctx = _tabBarKey.currentContext;
                if (ctx != null) {
                  Scrollable.ensureVisible(
                    ctx,
                    alignment: 0,
                    alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtStart,
                    duration: const Duration(milliseconds: 200),
                  );
                }
              });
            },
          ),
        ),
      );

  Widget _detailSection(ColorScheme cs, List<SaleDoc> docs, String Function(double) money) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      _tabBarWidget(),
      const SizedBox(height: 10),
      switch (_tab) {
        'productos' => _productsTable(cs, docs, money),
        'sin_ventas' => _noSalesTable(cs, docs),
        'clientes' => _groupTable(cs, 'Cliente', docs, (d) => d.client, money),
        'clientes_sin_ventas' => _noSalesClientsTable(cs, docs),
        'vendedores' => _groupTable(cs, 'Vendedor', docs, (d) => d.seller, money),
        _ => _salesList(cs, docs, money),
      },
    ]);
  }

  /// Mismo armazón que `_detailSection` (barra de pestañas real + filas), pero con el contenido todavía
  /// sin cargar -- para que la pantalla no "salte" cuando lleguen los datos reales.
  Widget _detailSkeleton(ColorScheme cs) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _tabBarWidget(),
        const SizedBox(height: 10),
        const SkeletonBox(width: 120, height: 11),
        const SizedBox(height: 8),
        for (var i = 0; i < 6; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(border: Border.all(color: cs.outlineVariant.withAlpha(140)), borderRadius: BorderRadius.circular(12)),
              child: const Row(children: [
                Expanded(child: SkeletonBox(width: double.infinity, height: 14)),
                SizedBox(width: 14),
                SkeletonBox(width: 70, height: 14),
              ]),
            ),
          ),
      ]);

  /// Clientes activos (según el filtro de vendedor y la búsqueda) que no aparecen en ninguna venta de `docs`
  /// -- es decir, que no compraron en el período y los filtros elegidos.
  List<Client> _noSalesClientsList(List<SaleDoc> docs) {
    final sold = <String>{for (final d in docs) d.client};
    final q = _search.text.trim().toLowerCase();
    final words = q.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    return _allClients
        .where((c) => c.active)
        .where((c) => _seller == null || _sellerNameById[c.sellerId] == _seller)
        .where((c) => !sold.contains(c.name))
        .where((c) => words.isEmpty || words.every(c.name.toLowerCase().contains))
        .toList()
      ..sort((a, b) => a.name.compareTo(b.name));
  }

  Widget _noSalesClientsTable(ColorScheme cs, List<SaleDoc> docs) {
    final list = [..._noSalesClientsList(docs)];
    if (_sortCol != null) {
      int c(Client a, Client b) => switch (_sortCol) {
            1 => (_sellerNameById[a.sellerId] ?? '').compareTo(_sellerNameById[b.sellerId] ?? ''),
            2 => (a.phone ?? '').compareTo(b.phone ?? ''),
            _ => a.name.compareTo(b.name),
          };
      list.sort((a, b) => _sortAsc ? c(a, b) : c(b, a));
    }
    final shown = list.take(_limit).toList();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('${list.length} clientes sin ventas en este período', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
      const SizedBox(height: 8),
      if (list.isEmpty)
        const Padding(padding: EdgeInsets.symmetric(vertical: 24), child: Text('Todos los clientes (con estos filtros) tuvieron ventas en este período.'))
      else
        _tableShell(cs, ['CLIENTE', 'VENDEDOR', 'TELÉFONO'], [
          for (final c in shown) [c.name, _sellerNameById[c.sellerId] ?? '', c.phone ?? ''],
        ], widths: const [360, 200, 160], onSort: _onSort),
      _more(shown.length, list.length),
    ]);
  }

  /// Productos del catálogo (activos, según los filtros de marca/categoría/búsqueda) que no aparecen en
  /// ninguna línea de `docs` -- es decir, que no se vendieron con el período y los filtros elegidos.
  List<Product> _noSalesList(List<SaleDoc> docs) {
    final sold = <String>{for (final d in docs) for (final m in d.lines) if ((m.productSku ?? '').isNotEmpty) m.productSku!};
    final q = _search.text.trim().toLowerCase();
    final words = q.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    return _allProducts
        .where((p) => p.active)
        .where((p) => _marca.isEmpty || _marca.contains(p.marca))
        .where((p) => _category.isEmpty || _category.contains(p.category))
        .where((p) => !sold.contains(p.sku))
        .where((p) => words.isEmpty || words.every('${p.sku} ${p.name}'.toLowerCase().contains))
        .toList()
      ..sort((a, b) => a.name.compareTo(b.name));
  }

  Widget _noSalesTable(ColorScheme cs, List<SaleDoc> docs) {
    final list = [..._noSalesList(docs)];
    if (_sortCol != null) {
      int c(Product a, Product b) => switch (_sortCol) {
            1 => a.marca.compareTo(b.marca),
            2 => a.category.compareTo(b.category),
            3 => a.quantity.compareTo(b.quantity),
            _ => '${a.sku}  ${a.name}'.compareTo('${b.sku}  ${b.name}'),
          };
      list.sort((a, b) => _sortAsc ? c(a, b) : c(b, a));
    }
    final shown = list.take(_limit).toList();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('${list.length} productos sin ventas en este período', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
      const SizedBox(height: 8),
      if (list.isEmpty)
        const Padding(padding: EdgeInsets.symmetric(vertical: 24), child: Text('Todos los productos (con estos filtros) tuvieron ventas en este período.'))
      else
        _tableShell(cs, ['PRODUCTO', 'MARCA', 'CATEGORÍA', 'EXISTENCIA'], [
          for (final p in shown) ['${p.sku}  ${p.name}', p.marca, p.category, '${_cajas(p.quantity, p.unitsPerBox)}'],
        ], widths: const [340, 140, 140, 140], onSort: _onSort),
      _more(shown.length, list.length),
    ]);
  }

  Widget _more(int shown, int total) => total > shown
      ? Padding(padding: const EdgeInsets.only(top: 8), child: Center(child: TextButton(onPressed: () => setState(() => _limit += 25), child: Text('Ver más ($shown de $total)'))))
      : const SizedBox.shrink();

  Widget _salesList(ColorScheme cs, List<SaleDoc> docs, String Function(double) money) {
    final list = [...docs];
    if (_sort == 'monto') list.sort((a, b) => b.total.compareTo(a.total));
    if (_sort == 'ganancia') list.sort((a, b) => b.profit.compareTo(a.profit));
    final shown = list.take(_limit).toList();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Text('${docs.length} ventas', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
        const Spacer(),
        const Text('Ordenar: ', style: TextStyle(fontSize: 12)),
        DropdownButton<String>(
          value: _sort,
          underline: const SizedBox.shrink(),
          items: const [
            DropdownMenuItem(value: 'fecha', child: Text('Fecha')),
            DropdownMenuItem(value: 'monto', child: Text('Monto')),
            DropdownMenuItem(value: 'ganancia', child: Text('Ganancia')),
          ],
          onChanged: (v) => setState(() => _sort = v ?? 'fecha'),
        ),
      ]),
      for (final d in shown)
        Card(
          margin: const EdgeInsets.only(bottom: 8),
          elevation: 0,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: BorderSide(color: cs.outlineVariant.withAlpha(140))),
          child: ExpansionTile(
            tilePadding: const EdgeInsets.symmetric(horizontal: 14),
            shape: const Border(),
            title: Row(children: [
              Expanded(child: Text(d.client, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14))),
              Text(money(d.total), style: TextStyle(fontWeight: FontWeight.w800, color: cs.primary)),
            ]),
            subtitle: Wrap(spacing: 10, children: [
              Text('${d.number != null ? 'Nota #${d.number} · ' : ''}${DateFormat('dd/MM/yyyy HH:mm').format(d.ts)}', style: const TextStyle(fontSize: 12)),
              Text(d.seller, style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
              Text(d.credit ? 'Crédito' : d.payment, style: TextStyle(fontSize: 12, color: d.credit ? Colors.orange.shade800 : cs.onSurfaceVariant, fontWeight: FontWeight.w700)),
              Text('Ganancia ${money(d.profit)}', style: TextStyle(fontSize: 12, color: Colors.green.shade700)),
            ]),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
                child: Column(children: [
                  for (final m in d.lines)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 3),
                      child: Row(children: [
                        Expanded(child: Text('${m.productSku ?? ''}  ${m.productName}', maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12.5))),
                        SizedBox(width: 60, child: Text('×${_cajas(m.quantityChange.abs(), _productById[m.productId]?.unitsPerBox ?? 1)}', textAlign: TextAlign.right, style: const TextStyle(fontSize: 12.5))),
                        SizedBox(width: 90, child: Text(money(m.unitPrice ?? 0), textAlign: TextAlign.right, style: const TextStyle(fontSize: 12.5))),
                        SizedBox(width: 100, child: Text(money((m.unitPrice ?? 0) * m.quantityChange.abs()), textAlign: TextAlign.right, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700))),
                      ]),
                    ),
                ]),
              ),
            ],
          ),
        ),
      _more(shown.length, list.length),
    ]);
  }

  /// `onSort`: si se pasa, cada encabezado se puede tocar para ordenar la tabla por esa columna (con flecha
  /// que indica cuál y en qué sentido); quien llama a `_tableShell` es quien de verdad ordena las filas.
  Widget _tableShell(ColorScheme cs, List<String> heads, List<List<String>> rows, {List<double>? widths, void Function(int)? onSort}) {
    final baseW = widths ?? [for (var i = 0; i < heads.length; i++) i == 0 ? 280.0 : 130.0];

    Widget cell(String t, int i, double width, {bool head = false}) {
      final text = Text(t, maxLines: 2, overflow: TextOverflow.ellipsis, textAlign: i == 0 ? TextAlign.left : TextAlign.right, style: TextStyle(fontSize: head ? 11.5 : 12.5, fontWeight: head || i == 1 ? FontWeight.w700 : FontWeight.w500, color: head ? cs.onSurfaceVariant : null));
      final content = head && onSort != null
          ? Row(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: i == 0 ? MainAxisAlignment.start : MainAxisAlignment.end, children: [
              if (i != 0) ...[
                Icon(_sortCol == i ? (_sortAsc ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded) : Icons.unfold_more_rounded, size: 13, color: cs.onSurfaceVariant),
                const SizedBox(width: 2),
              ],
              Flexible(child: text),
              if (i == 0) ...[
                const SizedBox(width: 2),
                Icon(_sortCol == i ? (_sortAsc ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded) : Icons.unfold_more_rounded, size: 13, color: cs.onSurfaceVariant),
              ],
            ])
          : text;
      final boxed = SizedBox(width: width, child: Padding(padding: const EdgeInsets.symmetric(horizontal: 8), child: content));
      return head && onSort != null ? InkWell(onTap: () => onSort(i), child: boxed) : boxed;
    }

    // La columna 0 (nombre) se ensancha para llenar todo el contenedor disponible (como los paneles de
    // arriba); si el contenedor es angosto (celular), se queda en su ancho mínimo y aparece scroll horizontal.
    return LayoutBuilder(builder: (context, box) {
      final restSum = baseW.skip(1).fold<double>(0, (a, b) => a + b);
      final col0 = baseW[0] > box.maxWidth - restSum ? baseW[0] : box.maxWidth - restSum;
      final w = [col0, ...baseW.skip(1)];
      return SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Column(children: [
          Container(color: cs.surfaceContainerHighest.withAlpha(140), padding: const EdgeInsets.symmetric(vertical: 10), child: Row(children: [for (var i = 0; i < heads.length; i++) cell(heads[i], i, w[i], head: true)])),
          for (final r in rows)
            Container(
              padding: const EdgeInsets.symmetric(vertical: 9),
              decoration: BoxDecoration(border: Border(bottom: BorderSide(color: cs.outlineVariant.withAlpha(120)))),
              child: Row(children: [for (var i = 0; i < r.length; i++) cell(r[i], i, w[i])]),
            ),
        ]),
      );
    });
  }

  Widget _productsTable(ColorScheme cs, List<SaleDoc> docs, String Function(double) money) {
    final m = <String, ({int units, int unitsPerBox, double total, double cost})>{};
    for (final d in docs) {
      for (final l in d.lines) {
        final k = '${l.productSku ?? ''}  ${l.productName}'.trim();
        final p = m[k] ?? (units: 0, unitsPerBox: _productById[l.productId]?.unitsPerBox ?? 1, total: 0.0, cost: 0.0);
        m[k] = (units: p.units + l.quantityChange.abs(), unitsPerBox: p.unitsPerBox, total: p.total + (l.unitPrice ?? 0) * l.quantityChange.abs(), cost: p.cost + (l.costAtSale ?? 0) * l.quantityChange.abs());
      }
    }
    final e = m.entries.toList();
    int margin(({int units, int unitsPerBox, double total, double cost}) v) => v.total > 0 ? (((v.total - v.cost) / v.total) * 1000000).round() : 0;
    e.sort((a, b) {
      if (_sortCol == null) return b.value.total.compareTo(a.value.total);
      final c = switch (_sortCol) {
        0 => a.key.compareTo(b.key),
        2 => a.value.units.compareTo(b.value.units),
        3 => a.value.cost.compareTo(b.value.cost),
        4 => (a.value.total - a.value.cost).compareTo(b.value.total - b.value.cost),
        5 => margin(a.value).compareTo(margin(b.value)),
        _ => a.value.total.compareTo(b.value.total),
      };
      return _sortAsc ? c : -c;
    });
    final shown = e.take(_limit).toList();
    return Column(children: [
      _tableShell(cs, ['PRODUCTO', 'VENDIDO', 'CAJAS', 'COSTO', 'GANANCIA', 'MARGEN'], [
        for (final x in shown)
          [x.key, money(x.value.total), '${_cajas(x.value.units, x.value.unitsPerBox)}', money(x.value.cost), money(x.value.total - x.value.cost), '${x.value.total > 0 ? ((x.value.total - x.value.cost) / x.value.total * 100).toStringAsFixed(1) : '0'} %'],
      ], onSort: _onSort),
      _more(shown.length, e.length),
    ]);
  }

  Widget _groupTable(ColorScheme cs, String head, List<SaleDoc> docs, String Function(SaleDoc) key, String Function(double) money) {
    // Días promedio de pago (cuánto tarda en pagar) solo tiene sentido por CLIENTE, no por vendedor.
    final showDso = head == 'Cliente';
    final m = <String, List<SaleDoc>>{};
    for (final d in docs) {
      m.putIfAbsent(key(d), () => []).add(d);
    }
    final e = m.entries.toList();
    double total(List<SaleDoc> v) => v.fold(0.0, (s, d) => s + d.total);
    double profitOf(List<SaleDoc> v) => v.fold(0.0, (s, d) => s + d.profit);
    DateTime lastOf(List<SaleDoc> v) => v.map((d) => d.ts).reduce((a, b) => a.isAfter(b) ? a : b);
    e.sort((a, b) {
      if (_sortCol == null) return total(b.value).compareTo(total(a.value));
      final c = switch (_sortCol) {
        0 => a.key.compareTo(b.key),
        2 => a.value.length.compareTo(b.value.length),
        3 => (total(a.value) / a.value.length).compareTo(total(b.value) / b.value.length),
        4 => showDso ? lastOf(a.value).compareTo(lastOf(b.value)) : profitOf(a.value).compareTo(profitOf(b.value)),
        5 => showDso ? (_avgDiasPago(a.value) ?? -1).compareTo(_avgDiasPago(b.value) ?? -1) : lastOf(a.value).compareTo(lastOf(b.value)),
        6 => (_avgAbonadoEnPlazo(a.value) ?? -1).compareTo(_avgAbonadoEnPlazo(b.value) ?? -1),
        _ => total(a.value).compareTo(total(b.value)),
      };
      return _sortAsc ? c : -c;
    });
    final shown = e.take(_limit).toList();
    // Por cliente, al final (junto a "Días prom. pago", la otra columna sobre cómo paga) se muestra
    // cuánto abona en promedio dentro del plazo "Mora sin comisión" de Comisiones -- en vez de la
    // ganancia, que ahí no sirve de referencia para fijar el límite de crédito de cada cliente.
    final col4Label = showDso ? 'PROM. ABONADO ${_diasSinComision == null ? '' : '(${_diasSinComision}D)'}' : 'GANANCIA';
    return Column(children: [
      _tableShell(
        cs,
        showDso
            ? [head.toUpperCase(), 'VENDIDO', 'VENTAS', 'TICKET', 'ÚLTIMA VENTA', 'DÍAS PROM. PAGO', col4Label]
            : [head.toUpperCase(), 'VENDIDO', 'VENTAS', 'TICKET', col4Label, 'ÚLTIMA VENTA'],
        [
          for (final x in shown)
            () {
              final t = total(x.value);
              final last = lastOf(x.value);
              if (showDso) {
                final dso = _avgDiasPago(x.value);
                final ab = _avgAbonadoEnPlazo(x.value);
                return [x.key, money(t), '${x.value.length}', money(t / x.value.length), DateFormat('dd/MM/yy').format(last), dso == null ? '—' : dso.toStringAsFixed(0), ab == null ? '—' : money(ab)];
              }
              return [x.key, money(t), '${x.value.length}', money(t / x.value.length), money(profitOf(x.value)), DateFormat('dd/MM/yy').format(last)];
            }(),
        ],
        // "DÍAS PROM. PAGO" y la nueva columna de abono necesitan más ancho que el resto (130) para no
        // partirse en dos líneas y dejar la flechita de orden despegada del texto.
        widths: showDso ? const [280, 130, 130, 130, 130, 150, 150] : null,
        onSort: _onSort,
      ),
      _more(shown.length, e.length),
    ]);
  }

  // ───────── imprimir (el contenido de la pestaña activa, con los filtros ya aplicados) ─────────

  String get _filtrosTexto {
    final days = _to.difference(_from).inDays + 1;
    // Siempre se nombra el período elegido (no solo las fechas, que por sí solas no dicen si fue
    // "Hoy", "Este mes" o un rango a mano) y el vendedor (explícito como "Todos" si no se filtró),
    // para que el PDF impreso/exportado no deje dudas de qué se está viendo.
    final period = '${_presetLabel[_preset]}: ${DateFormat('dd/MM/yyyy').format(_from)}${days > 1 ? ' – ${DateFormat('dd/MM/yyyy').format(_to)}' : ''}';
    final parts = [
      period,
      'Vendedor: ${_seller ?? 'Todos'}',
      if (_payment != null) 'Método de pago: $_payment',
      if (_marca.isNotEmpty) 'Marca: ${_marca.join(', ')}',
      if (_category.isNotEmpty) 'Categoría: ${_category.join(', ')}',
      if (_credit != null) (_credit! ? 'Solo crédito' : 'Solo contado'),
      if (_search.text.trim().isNotEmpty) 'Búsqueda: "${_search.text.trim()}"',
    ];
    return parts.join(' · ');
  }

  (String, List<String>, List<List<String>>, int, Map<int, pw.TableColumnWidth>?, List<String>) _printData(List<SaleDoc> docs, String Function(double) money) {
    switch (_tab) {
      case 'sin_ventas':
        final list = _noSalesList(docs);
        return (
          'Sin ventas',
          const ['PRODUCTO', 'MARCA', 'CATEGORÍA', 'EXISTENCIA'],
          [for (final p in list) ['${p.sku}  ${p.name}', p.marca, p.category, '${_cajas(p.quantity, p.unitsPerBox)}']],
          1,
          null,
          ['${list.length} productos', '', '', ''],
        );
      case 'clientes_sin_ventas':
        final list = _noSalesClientsList(docs);
        return (
          'Clientes sin ventas',
          const ['CLIENTE', 'VENDEDOR', 'TELÉFONO'],
          [for (final c in list) [c.name, _sellerNameById[c.sellerId] ?? '', c.phone ?? '']],
          1,
          null,
          ['${list.length} clientes', '', ''],
        );
      case 'productos':
        final m = <String, ({int units, int unitsPerBox, double total, double cost})>{};
        for (final d in docs) {
          for (final l in d.lines) {
            final k = '${l.productSku ?? ''}  ${l.productName}'.trim();
            final p = m[k] ?? (units: 0, unitsPerBox: _productById[l.productId]?.unitsPerBox ?? 1, total: 0.0, cost: 0.0);
            m[k] = (units: p.units + l.quantityChange.abs(), unitsPerBox: p.unitsPerBox, total: p.total + (l.unitPrice ?? 0) * l.quantityChange.abs(), cost: p.cost + (l.costAtSale ?? 0) * l.quantityChange.abs());
          }
        }
        final e = m.entries.toList()..sort((a, b) => b.value.total.compareTo(a.value.total));
        final sVendido = e.fold(0.0, (s, x) => s + x.value.total);
        final sCajas = e.fold(0, (s, x) => s + _cajas(x.value.units, x.value.unitsPerBox));
        final sCosto = e.fold(0.0, (s, x) => s + x.value.cost);
        final sGanancia = sVendido - sCosto;
        return (
          'Productos',
          const ['PRODUCTO', 'VENDIDO', 'CAJAS', 'COSTO', 'GANANCIA', 'MARGEN'],
          [for (final x in e) [x.key, money(x.value.total), '${_cajas(x.value.units, x.value.unitsPerBox)}', money(x.value.cost), money(x.value.total - x.value.cost), '${x.value.total > 0 ? ((x.value.total - x.value.cost) / x.value.total * 100).toStringAsFixed(1) : '0'} %']],
          1,
          null,
          ['TOTAL', money(sVendido), '$sCajas', money(sCosto), money(sGanancia), '${sVendido > 0 ? (sGanancia / sVendido * 100).toStringAsFixed(1) : '0'} %'],
        );
      case 'clientes':
      case 'vendedores':
        final head = _tab == 'clientes' ? 'Cliente' : 'Vendedor';
        final showDso = _tab == 'clientes';
        final key = _tab == 'clientes' ? (SaleDoc d) => d.client : (SaleDoc d) => d.seller;
        final m = <String, List<SaleDoc>>{};
        for (final d in docs) {
          m.putIfAbsent(key(d), () => []).add(d);
        }
        final e = m.entries.toList()..sort((a, b) => b.value.fold(0.0, (s, d) => s + d.total).compareTo(a.value.fold(0.0, (s, d) => s + d.total)));
        final sVendido = docs.fold(0.0, (s, d) => s + d.total);
        final sVentas = docs.length;
        final sGanancia = docs.fold(0.0, (s, d) => s + d.profit);
        final col4Label = showDso ? 'PROM. ABONADO ${_diasSinComision == null ? '' : '(${_diasSinComision}D)'}' : 'GANANCIA';
        final sCol4 = showDso ? _avgAbonadoEnPlazo(docs) : sGanancia;
        return (
          head,
          showDso
              ? [head.toUpperCase(), 'VENDIDO', 'VENTAS', 'TICKET', 'ÚLTIMA VENTA', 'DÍAS PROM. PAGO', col4Label]
              : [head.toUpperCase(), 'VENDIDO', 'VENTAS', 'TICKET', col4Label, 'ÚLTIMA VENTA'],
          [
            for (final x in e)
              () {
                final t = x.value.fold(0.0, (s, d) => s + d.total);
                final last = x.value.map((d) => d.ts).reduce((a, b) => a.isAfter(b) ? a : b);
                if (showDso) {
                  final dso = _avgDiasPago(x.value);
                  final ab = _avgAbonadoEnPlazo(x.value);
                  return [x.key, money(t), '${x.value.length}', money(t / x.value.length), DateFormat('dd/MM/yy').format(last), dso == null ? '—' : dso.toStringAsFixed(0), ab == null ? '—' : money(ab)];
                }
                return [x.key, money(t), '${x.value.length}', money(t / x.value.length), money(x.value.fold(0.0, (s, d) => s + d.profit)), DateFormat('dd/MM/yy').format(last)];
              }(),
          ],
          1,
          null,
          showDso
              ? ['TOTAL', money(sVendido), '$sVentas', money(sVentas > 0 ? sVendido / sVentas : 0), '', '', sCol4 == null ? '—' : money(sCol4)]
              : ['TOTAL', money(sVendido), '$sVentas', money(sVentas > 0 ? sVendido / sVentas : 0), sCol4 == null ? '—' : money(sCol4), ''],
        );
      default:
        final list = [...docs];
        if (_sort == 'monto') list.sort((a, b) => b.total.compareTo(a.total));
        if (_sort == 'ganancia') list.sort((a, b) => b.profit.compareTo(a.profit));
        final sMonto = list.fold(0.0, (s, d) => s + d.total);
        final sGanancia = list.fold(0.0, (s, d) => s + d.profit);
        return (
          'Ventas',
          const ['FECHA', 'N° PEDIDO', 'CLIENTE', 'VENDEDOR', 'PAGO', 'MONTO', 'GANANCIA'],
          [
            for (final d in list)
              [
                DateFormat('dd/MM/yyyy HH:mm').format(d.ts),
                d.number != null ? '#${d.number}' : '',
                d.client,
                d.seller,
                d.credit ? 'Crédito' : d.payment,
                money(d.total),
                money(d.profit),
              ],
          ],
          5,
          const {
            0: pw.FixedColumnWidth(78), // Fecha
            1: pw.FixedColumnWidth(58), // N° Pedido
            2: pw.FlexColumnWidth(3), // Cliente
            3: pw.FlexColumnWidth(1.6), // Vendedor
            4: pw.FlexColumnWidth(1.3), // Pago
            5: pw.FixedColumnWidth(62), // Monto
            6: pw.FixedColumnWidth(62), // Ganancia
          },
          ['', '', 'TOTAL', '', '', money(sMonto), money(sGanancia)],
        );
    }
  }

  /// Exporta a Excel (.xlsx real, no CSV) exactamente la misma tabla que arma `_printData` para la
  /// pestaña activa (con los filtros ya aplicados), con su fila de TOTAL al final. Un .xlsx no depende
  /// de qué separador de columnas espere Excel según el idioma/configuración regional de cada equipo
  /// (eso rompía el CSV: a varios del personal les abría todo amontonado en una sola columna).
  Future<void> _exportCsv(List<SaleDoc> docs, String Function(double) money) async {
    // Solo encabezados/filas/total importan aquí -- rightFrom y colWidths son detalle visual del PDF.
    final (title, headers, rows, _, _, totals) = _printData(docs, money);
    final excel = Excel.createExcel();
    final sheet = excel[title];
    excel.delete('Sheet1');
    final head = CellStyle(bold: true, backgroundColorHex: ExcelColor.fromHexString('#FCEBDD'));
    sheet.appendRow([for (final h in headers) TextCellValue(h)]);
    for (var c = 0; c < headers.length; c++) {
      sheet.cell(CellIndex.indexByColumnRow(columnIndex: c, rowIndex: 0)).cellStyle = head;
    }
    for (final r in rows) {
      sheet.appendRow([for (final v in r) TextCellValue(v)]);
    }
    final totalStyle = CellStyle(bold: true);
    sheet.appendRow([for (final v in totals) TextCellValue(v)]);
    for (var c = 0; c < totals.length; c++) {
      sheet.cell(CellIndex.indexByColumnRow(columnIndex: c, rowIndex: sheet.maxRows - 1)).cellStyle = totalStyle;
    }
    for (var i = 0; i < headers.length; i++) {
      sheet.setColumnWidth(i, i == 0 ? 32.0 : 16.0);
    }
    final bytes = excel.encode();
    if (bytes == null) return;
    final fecha = '${DateFormat('dd/MM/yyyy').format(_from)}${_to.isAfter(_from) ? ' - ${DateFormat('dd/MM/yyyy').format(_to)}' : ''}';
    await saveBytes(Uint8List.fromList(bytes), 'reporte_ventas_${title.toLowerCase().replaceAll(' ', '_')}_$fecha.xlsx'.replaceAll('/', '-'),
        'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet');
  }

  /// Captura las gráficas tal cual se ven en pantalla (son de fl_chart, no se pueden redibujar con
  /// pw.* directamente) y las mete como imagen en un PDF, igual que se hace para compartir el resumen
  /// de cuenta de un cliente.
  Future<void> _printCharts(String filtros) async {
    final cp = Provider.of<CurrencyProvider>(context, listen: false);
    final boundary = _chartsKey.currentContext?.findRenderObject() as RenderRepaintBoundary?;
    if (boundary == null) return;
    final image = await boundary.toImage(pixelRatio: 2.5);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    if (bytes == null) return;
    final title = '${DateFormat('dd/MM/yyyy').format(_from)}${_to.isAfter(_from) ? ' – ${DateFormat('dd/MM/yyyy').format(_to)}' : ''}';
    final doc = newPdfDoc();
    final img = pw.MemoryImage(bytes.buffer.asUint8List());
    doc.addPage(pw.Page(
      pageFormat: PdfPageFormat.a4.landscape,
      margin: const pw.EdgeInsets.all(28),
      build: (_) => pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
        pw.Text(cp.companyName.isEmpty ? 'Diservenca' : cp.companyName, style: pw.TextStyle(fontSize: 15, fontWeight: pw.FontWeight.bold)),
        pw.Text('Reporte de ventas · Gráficas · $title', style: pw.TextStyle(fontSize: 12, fontWeight: pw.FontWeight.bold)),
        if (filtros.isNotEmpty) pw.Text('Filtros: $filtros', style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey700)),
        pw.Divider(),
        pw.SizedBox(height: 6),
        pw.Expanded(child: pw.Center(child: pw.Image(img, fit: pw.BoxFit.contain))),
      ]),
    ));
    await Printing.layoutPdf(onLayout: (_) async => doc.save(), name: 'Reporte de ventas - gráficas - $title');
  }

  Future<void> _printTab(List<SaleDoc> docs, String Function(double) money) async {
    final cp = Provider.of<CurrencyProvider>(context, listen: false);
    final (title, headers, rows, rightFrom, colWidths, totals) = _printData(docs, money);
    final dataWithTotal = [...rows, totals];
    final totalRowNum = dataWithTotal.length; // 1-based, con el header contando como la fila 0 interna
    final doc = newPdfDoc();
    doc.addPage(pw.MultiPage(
      pageFormat: PdfPageFormat.letter.landscape,
      margin: const pw.EdgeInsets.all(28),
      header: (_) => pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
        pw.Text(cp.companyName.isEmpty ? 'Diservenca' : cp.companyName, style: pw.TextStyle(fontSize: 15, fontWeight: pw.FontWeight.bold)),
        pw.Text('Reporte de ventas · $title', style: pw.TextStyle(fontSize: 12, fontWeight: pw.FontWeight.bold)),
        pw.Text('Filtros: $_filtrosTexto', style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey700)),
        pw.Divider(),
      ]),
      footer: (ctx) => pw.Align(
        alignment: pw.Alignment.centerRight,
        child: pw.Text('Página ${ctx.pageNumber} de ${ctx.pagesCount}', style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700)),
      ),
      build: (_) => [
        pw.TableHelper.fromTextArray(
          headers: headers,
          data: dataWithTotal,
          headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9, color: PdfColors.white),
          headerDecoration: const pw.BoxDecoration(color: PdfColors.blueGrey800),
          cellStyle: const pw.TextStyle(fontSize: 8.5),
          cellAlignments: {for (var i = rightFrom; i < headers.length; i++) i: pw.Alignment.centerRight},
          columnWidths: colWidths,
          textStyleBuilder: (col, cell, rowNum) => rowNum == totalRowNum ? pw.TextStyle(fontSize: 8.5, fontWeight: pw.FontWeight.bold) : const pw.TextStyle(fontSize: 8.5),
          cellDecoration: (col, cell, rowNum) => rowNum == totalRowNum ? const pw.BoxDecoration(border: pw.Border(top: pw.BorderSide(color: PdfColors.blueGrey800, width: 1))) : const pw.BoxDecoration(),
        ),
      ],
    ));
    await Printing.layoutPdf(onLayout: (_) async => doc.save(), name: 'Reporte de ventas - $title');
  }
}
