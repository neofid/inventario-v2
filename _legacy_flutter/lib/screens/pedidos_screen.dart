import 'dart:async';
import '../utils/sku_label.dart';
import '../models/pedido_status_colors.dart';
import '../widgets/client_favor.dart';
import '../widgets/delivery_detail_dialog.dart';
import 'package:flutter/material.dart';
import '../models/role_ruta.dart' show fmtKg;
import '../widgets/pedido_pay_claim.dart';
import 'package:intl/intl.dart';
import 'package:printing/printing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show RealtimeChannel;

import '../models/pedido.dart';
import '../models/pedido_item.dart';
import '../models/product.dart';
import '../models/seller.dart';
import '../models/stock_movement_detail.dart';
import '../providers/currency_provider.dart';
import '../providers/inventory_provider.dart';
import '../services/role_session.dart';
import '../services/supabase_service.dart';
import '../services/pedidos_export_service.dart';
import 'sales_screen.dart' show SalesScreen, PreloadedSaleItem;
import 'devoluciones_screen.dart' show showReturnDialog;
import 'pedido_invoice_screen.dart';
import '../models/role_pedido.dart';
import 'almacen_pedido_detail_screen.dart';
import 'oficina_edit_pedido_screen.dart';
import 'oficina_plan_ruta_screen.dart';
import 'submenu_screens.dart' show RutasScreen;
import 'dashboard_screen.dart' show navigateToModule;
import '../widgets/approve_code_dialog.dart';
import '../widgets/collapsible_header.dart';
import '../widgets/esc_dialog.dart';
import '../widgets/pager_bar.dart';
import '../widgets/search_field_box.dart';
import '../widgets/pedido_tracking_share.dart';
import '../widgets/price_text.dart';
import '../widgets/app_bar_action.dart';

/// En esta lista (Oficina/Administración/Vendedor) el total se ve siempre, sin importar el estado
/// del pedido: Pedido.hideAmounts oculta el monto mientras está en Almacén solo pensando en el
/// comprobante impreso (que puede terminar en manos de quien prepara o despacha). Aquí solo se
/// oculta si quien mira esta pantalla es, de verdad, Almacén o Despachador.
bool get _hideAmounts => RoleSession.active && const {'almacen', 'despachador'}.contains(RoleSession.role);

class PedidosScreen extends StatefulWidget {
  /// Si viene de un enlace directo a un pedido puntual (ej: desde "Últimos
  /// pedidos" del panel principal), se muestran todos los estados para que
  /// sea visible sin importar su estado, y la tarjeta se resalta y se
  /// desplaza a la vista automáticamente.
  final int? initialPedidoId;
  const PedidosScreen({super.key, this.initialPedidoId});
  @override
  State<PedidosScreen> createState() => _PedidosScreenState();
}

class _PedidosScreenState extends State<PedidosScreen> {
  List<Pedido> _pedidos = [];
  List<Seller> _sellers = [];
  bool _loading = true;
  String _filter = 'nuevo';
  int _pageSize = 10; // por defecto 10; la última cantidad que se elige se recuerda
  int _page = 0;
  int? _sellerFilter; // null: todos los vendedores
  bool _newestFirst = true; // orden por fecha: más recientes primero (o más antiguos)
  static const _kPageSize = 'pedidos_page_size';

  Future<void> _restorePageSize() async {
    try {
      final v = (await SharedPreferences.getInstance()).getInt(_kPageSize);
      if (v != null && const [5, 10, 20, 50].contains(v) && mounted) setState(() => _pageSize = v);
    } catch (_) {}
  }

  Future<void> _savePageSize(int v) async {
    try {
      await (await SharedPreferences.getInstance()).setInt(_kPageSize, v);
    } catch (_) {}
  }
  int? _highlightedId;
  final Map<int, GlobalKey> _cardKeys = {};
  RealtimeChannel? _liveChannel;
  bool? _scanRequired; // null: quien está no es administrador (no ve el ajuste)
  Timer? _searchLookupDebounce;
  final Set<int> _triedServerLookup = {}; // números ya buscados en el servidor en esta sesión (no repetir)

  /// Solo el administrador: activar o desactivar el escaneo de productos en Almacén y en la entrega.
  Future<void> _configScan() async {
    var on = _scanRequired ?? true;
    final res = await showEscDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: const Text('Escaneo de productos'),
          content: SizedBox(
            width: 420,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Escanear los productos', style: TextStyle(fontWeight: FontWeight.w700)),
                subtitle: Text(on ? 'Activado: Almacén y el despachador escanean cada artículo (QR o código de barras).' : 'Desactivado: se escribe a mano la cantidad de cada artículo.', style: const TextStyle(fontSize: 12)),
                value: on,
                onChanged: (v) => setD(() => on = v),
              ),
              const SizedBox(height: 6),
              Text(
                'Desactívalo cuando haya productos sin código impreso, se dañe la impresora o se acaben las etiquetas. '
                'Sin escaneo, Almacén escribe la cantidad que prepara de cada artículo (y no se imprimen etiquetas) y el despachador confirma la cantidad que entrega, viendo los bultos con productos empacados.',
                style: TextStyle(fontSize: 12, color: Theme.of(ctx).colorScheme.onSurfaceVariant),
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Guardar')),
          ],
        ),
      ),
    );
    if (res != true) return;
    try {
      await SupabaseService.adminSetPedidoScanRequired(on);
      if (mounted) {
        setState(() => _scanRequired = on);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(on ? 'Escaneo activado' : 'Escaneo desactivado: se escriben las cantidades a mano')));
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('No se pudo guardar: $e')));
    }
  }

  // Estados del flujo Vendedor -> Oficina -> Almacén -> Despacho.
  static const _statusLabels = {
    'nuevo':          'Nuevo',
    'aprobado':       'Aprobado',
    'preparando':     'Preparando',
    'preparado':      'Preparado',
    'cancelado':      'Cancelado',
    'listo_despacho': 'Facturado',
    'en_ruta':        'En ruta',
    'entregado':      'Entregado',
  };

  static const _statusColors = kPedidoStatusColors;

  @override
  void initState() {
    super.initState();
    if (widget.initialPedidoId != null) {
      _filter = 'all';
      _highlightedId = widget.initialPedidoId;
    }
    _restorePageSize();
    _load();
    _loadSellers();
    // En vivo: al llegar o cambiar un pedido, la lista se recarga sola.
    _liveChannel = SupabaseService.subscribeToPedidos(() {
      if (mounted) _refreshQuietly();
    });
    SupabaseService.adminGetPedidoScanRequired().then((v) {
      if (mounted) setState(() => _scanRequired = v);
    });
  }

  @override
  void dispose() {
    _liveChannel?.unsubscribe();
    _searchLookupDebounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  /// Si lo escrito parece un número de pedido y no hay ninguno cargado que coincida, lo busca
  /// directo en el servidor (con una pequeña espera, para no disparar una consulta por cada tecla):
  /// así no hace falta elegir fecha para encontrar un pedido puntual fuera de la ventana ya traída.
  void _scheduleServerLookup(String q) {
    _searchLookupDebounce?.cancel();
    final compact = q.trim().replaceAll('#', '').replaceAll(RegExp(r'^0+(?=\d)'), '');
    if (compact.isEmpty || !RegExp(r'^\d{1,6}$').hasMatch(compact)) return;
    final id = int.tryParse(compact);
    if (id == null || _triedServerLookup.contains(id) || _pedidos.any((p) => p.id == id)) return;
    _searchLookupDebounce = Timer(const Duration(milliseconds: 500), () async {
      if (!mounted || _search.text.trim().replaceAll('#', '').replaceAll(RegExp(r'^0+(?=\d)'), '') != compact) return;
      _triedServerLookup.add(id);
      try {
        final found = await SupabaseService.getPedidoById(id);
        if (found != null && mounted && !_pedidos.any((p) => p.id == id)) {
          setState(() => _pedidos = [..._pedidos, found]);
        }
      } catch (_) {}
    });
  }

  Future<void> _refreshQuietly() async {
    try {
      // misma ventana que _load(): si no, cada cambio en vivo vuelve a traer
      // años de pedidos cerrados en vez de solo los últimos 45 días.
      final list = await SupabaseService.getPedidos(closedSince: _fetchedClosedSince);
      if (mounted) setState(() => _pedidos = list);
    } catch (_) {}
    _loadClaims();
  }

  Map<int, Map<String, dynamic>> _claims = const {};
  Future<void> _loadClaims() async {
    try {
      final c = await SupabaseService.getPedidoPayClaims();
      if (mounted) setState(() => _claims = c);
    } catch (_) {}
  }

  Future<void> _loadSellers() async {
    try {
      final sellers = await SupabaseService.getSellers(onlyActive: true);
      if (mounted) setState(() => _sellers = sellers);
    } catch (_) {}
  }

  // Ventana de "cerrados" ya pedida al servidor (ver getPedidos): null si se pidieron todos.
  // 10 días alcanza para un vistazo rápido de lo reciente sin pedir fecha; lo que no esté acá se
  // trae solo, bien eligiendo un rango de fechas más viejo, o buscando un pedido puntual por número.
  DateTime? _fetchedClosedSince = DateTime.now().subtract(const Duration(days: 10));

  Future<void> _load() async {
    // Con la lista ya a la vista no se muestra el spinner: así las tarjetas
    // no se destruyen a mitad de un flujo (editar → aprobar → Almacén).
    if (_pedidos.isEmpty) setState(() => _loading = true);
    try {
      final list = await SupabaseService.getPedidos(closedSince: _fetchedClosedSince);
      if (mounted) {
        setState(() {
          _pedidos = list;
          _loading = false;
        });
        if (_highlightedId != null) _scrollToHighlighted();
      }
    } catch (e) {
      if (mounted) setState(() => _loading = false);
    }
    _loadClaims();
  }

  void _scrollToHighlighted() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final key = _cardKeys[_highlightedId];
      final ctx = key?.currentContext;
      if (ctx == null) return;
      Scrollable.ensureVisible(ctx,
          duration: const Duration(milliseconds: 400),
          curve: Curves.easeOutCubic,
          alignment: 0.1);
      // El resalte se apaga solo después de unos segundos para no quedar
      // pegado ahí para siempre.
      Future.delayed(const Duration(seconds: 3), () {
        if (mounted) setState(() => _highlightedId = null);
      });
    });
  }

  /// Pedidos de la página actual. Si se llegó desde una notificación, abre la página del pedido.
  List<Pedido> get _paged {
    final all = _filtered;
    if (_highlightedId != null) {
      final idx = all.indexWhere((p) => p.id == _highlightedId);
      if (idx >= 0) _page = idx ~/ _pageSize;
    }
    final p = PagerBar.clampPage(_page, all.length, _pageSize);
    return all.skip(p * _pageSize).take(_pageSize).toList();
  }

  DateTimeRange? _range; // filtro por fecha de creación del pedido (null: todas)
  final _search = TextEditingController(); // busca por nombre, RIF o número de pedido (en todos los estados)

  /// Texto de búsqueda normalizado: sin acentos, en minúsculas.
  static String _norm(String v) => v
      .toLowerCase()
      .replaceAll(RegExp('[áàä]'), 'a')
      .replaceAll(RegExp('[éèë]'), 'e')
      .replaceAll(RegExp('[íìï]'), 'i')
      .replaceAll(RegExp('[óòö]'), 'o')
      .replaceAll(RegExp('[úùü]'), 'u');

  /// ¿El pedido coincide con lo escrito? Nombre del cliente, RIF, teléfono, número de pedido (#0024, 0024 o 24) o código de un producto.
  bool _matchesSearch(Pedido p, String q) {
    final t = _norm(q.trim().replaceAll('#', ''));
    if (t.isEmpty) return true;
    final compactQ = t.replaceAll(RegExp(r'[^a-z0-9]'), '');
    final id = p.id;
    if (id != null && compactQ.isNotEmpty && RegExp(r'^\d+$').hasMatch(compactQ)) {
      if ('$id'.padLeft(4, '0').contains(compactQ) || '$id'.contains(compactQ)) return true;
    }
    if (_norm(p.clientName ?? '').contains(t)) return true;
    final rif = _norm(p.clientRif ?? '').replaceAll(RegExp(r'[^a-z0-9]'), '');
    if (compactQ.length >= 3 && rif.contains(compactQ)) return true;
    final phone = (p.clientPhone ?? '').replaceAll(RegExp(r'[^0-9]'), '');
    if (compactQ.length >= 5 && phone.contains(compactQ)) return true;
    return p.items.any((i) => _norm(i.productSku).contains(t) || _norm(i.productName).contains(t));
  }

  List<Pedido> get _filtered {
    final searching = _search.text.trim().isNotEmpty;
    // buscando, se mira en todos los estados (el pedido puede estar en cualquiera)
    // "En ruta" también incluye los ya planificados en una ruta que todavía no salieron (facturados
    // con ruta asignada), no solo los que el despachador ya marcó como que salió a repartir.
    final byStatus = (_filter == 'all' || searching)
        ? _pedidos
        : _filter == 'en_ruta'
            ? _pedidos.where((p) => p.status == 'en_ruta' || (p.status == 'listo_despacho' && p.rutaId != null)).toList()
            : _pedidos.where((p) => p.status == _filter).toList();
    final r = _range;
    var out = byStatus;
    if (searching) out = out.where((p) => _matchesSearch(p, _search.text)).toList();
    if (_sellerFilter != null) out = out.where((p) => p.sellerId == _sellerFilter).toList();
    if (r != null) {
      final from = DateTime(r.start.year, r.start.month, r.start.day);
      final to = DateTime(r.end.year, r.end.month, r.end.day).add(const Duration(days: 1));
      // en "Entregado" la fecha filtra por cuándo se entregó, no por cuándo se creó el pedido (casi nunca
      // es el mismo día): si no hay fecha de entrega todavía, se usa la de creación como respaldo.
      out = out.where((p) {
        final d = (_filter == 'entregado' ? (p.deliveredAt ?? p.createdAt) : p.createdAt).toLocal();
        return !d.isBefore(from) && d.isBefore(to);
      }).toList();
    }
    out = [...out]..sort((a, b) {
        final c = a.createdAt.compareTo(b.createdAt);
        return _newestFirst ? -c : c;
      });
    return out;
  }

  String get _filtersText {
    final seller = _sellerFilter == null ? null : _sellers.where((s) => s.id == _sellerFilter).map((s) => s.name).firstOrNull;
    return [
      _filter == 'all' ? 'Todos los estados' : 'Estado: ${_statusLabels[_filter] ?? _filter}',
      if (_range != null) 'Fechas: ${_rangeLabel(_range!)}',
      if (seller != null) 'Vendedor: $seller',
      _newestFirst ? 'Más recientes primero' : 'Más antiguos primero',
    ].join(' · ');
  }

  String _statusName(String s) => _statusLabels[s] ?? s;

  Future<void> _export(String how) async {
    final rows = _filtered;
    final company = context.read<CurrencyProvider>().companyName;
    final sellerName = _sellerFilter == null ? null : _sellers.where((s) => s.id == _sellerFilter).map((s) => s.name).firstOrNull;
    try {
      switch (how) {
        case 'print':
          await PedidosExportService.printPdf(company: company, filters: _filtersText, rows: rows, statusLabel: _statusName, sellerFilterName: sellerName);
        case 'pdf':
          await PedidosExportService.downloadPdf(company: company, filters: _filtersText, rows: rows, statusLabel: _statusName, sellerFilterName: sellerName);
        case 'xlsx':
          await PedidosExportService.exportXlsx(filters: _filtersText, rows: rows, statusLabel: _statusName);
        case 'csv':
          await PedidosExportService.exportCsv(rows: rows, statusLabel: _statusName);
      }
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No se pudo generar el archivo. Intenta de nuevo.')));
    }
  }

  /// Comprobante de cada pedido (el mismo que se ve al entrar a un pedido), varios en un solo PDF
  /// para que Oficina se lo entregue a Almacén sin tener que abrir pedido por pedido.
  Future<void> _printBatch() async {
    final all = _filtered;
    if (all.isEmpty) return;
    final selected = await showDialog<List<Pedido>>(context: context, builder: (_) => _BatchPrintDialog(pedidos: all));
    if (selected == null || selected.isEmpty || !mounted) return;
    final cp = context.read<CurrencyProvider>();
    try {
      final doc = await PedidoInvoiceScreen.buildBatchPdf(selected, cp);
      final bytes = await doc.save();
      await Printing.layoutPdf(onLayout: (_) => bytes, name: 'Pedidos.pdf');
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No se pudo generar el PDF. Intenta de nuevo.')));
    }
  }

  String _rangeLabel(DateTimeRange r) {
    final f = DateFormat('dd/MM/yyyy');
    return r.start == r.end || (r.start.year == r.end.year && r.start.month == r.end.month && r.start.day == r.end.day)
        ? f.format(r.start)
        : '${f.format(r.start)} – ${f.format(r.end)}';
  }

  Future<void> _pickRange(String how) async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    DateTimeRange? r;
    switch (how) {
      case 'hoy':
        r = DateTimeRange(start: today, end: today);
      case 'ayer':
        final y = today.subtract(const Duration(days: 1));
        r = DateTimeRange(start: y, end: y);
      case '7':
        r = DateTimeRange(start: today.subtract(const Duration(days: 6)), end: today);
      case 'mes':
        r = DateTimeRange(start: DateTime(today.year, today.month, 1), end: today);
      default:
        r = await showDateRangePicker(context: context, firstDate: DateTime(2020), lastDate: today.add(const Duration(days: 1)), initialDateRange: _range);
    }
    if (r != null && mounted) {
      setState(() {
        _range = r;
        _page = 0;
      });
      // si pidió una fecha más vieja que lo que el servidor ya trajo (pedidos cerrados), hace falta
      // volver a pedir con esa fecha para no dejar afuera pedidos cerrados de antes.
      if (_fetchedClosedSince != null && r.start.isBefore(_fetchedClosedSince!)) {
        _fetchedClosedSince = r.start;
        await _load();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final cp = context.watch<CurrencyProvider>();

    return Scaffold(
      appBar: AppBar(
        title: const Text('Pedidos'),
        actions: [
          if (_scanRequired != null) appBarAction(context, icon: Icons.qr_code_scanner_rounded, label: _scanRequired! ? 'Escaneo: Sí' : 'Escaneo: No', iconOnNarrow: false, onPressed: _configScan),
          appBarAction(context, icon: Icons.route_outlined, label: 'Rutas', iconOnNarrow: false, onPressed: () => navigateToModule(context, const RutasScreen(), 'rutas')),
          appBarAction(
            context,
            icon: Icons.add_road_rounded,
            label: 'Planificar ruta',
            iconOnNarrow: false,
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const OficinaPlanRutaScreen())).then((_) => _load()),
          ),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1200),
          child: Column(
            children: [
              // Filtro de estado
              CollapsibleHeader(
                summary: '${_filter == 'all' ? 'Todos' : (_statusLabels[_filter] ?? _filter)} · ${_filtered.length} pedido${_filtered.length == 1 ? '' : 's'}',
                child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                // una sola línea: si no cabe (celular), se desliza hacia los lados en vez de saltar de renglón
                child: Align(
                  alignment: Alignment.center,
                  child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _FilterChip(label: 'Todos', value: 'all', current: _filter,
                          onTap: (v) => setState(() {
                                _filter = v;
                                _page = 0;
                              })),
                      ..._statusLabels.entries.map((e) => _FilterChip(
                            label: e.value, value: e.key, current: _filter,
                            color: _statusColors[e.key],
                            onTap: (v) => setState(() {
                              _filter = v;
                              _page = 0;
                            }),
                          )),
                    ],
                  ),
                  ),
                ),
              )),
              Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: Align(
                    alignment: Alignment.center,
                    child: Wrap(spacing: 8, runSpacing: 6, alignment: WrapAlignment.center, crossAxisAlignment: WrapCrossAlignment.center, children: [
                      SizedBox(
                        width: 380,
                        child: SearchFieldBox(
                          controller: _search,
                          hintText: 'Buscar por nombre, RIF o número de pedido…',
                          onChanged: (v) {
                            setState(() => _page = 0);
                            _scheduleServerLookup(v);
                          },
                        ),
                      ),
                      PopupMenuButton<String>(
                        tooltip: 'Filtrar por fecha',
                        onSelected: _pickRange,
                        itemBuilder: (_) => const [
                          PopupMenuItem(value: 'hoy', child: Text('Hoy')),
                          PopupMenuItem(value: 'ayer', child: Text('Ayer')),
                          PopupMenuItem(value: '7', child: Text('Últimos 7 días')),
                          PopupMenuItem(value: 'mes', child: Text('Este mes')),
                          PopupMenuItem(value: 'rango', child: Text('Elegir fechas…')),
                        ],
                        child: Chip(
                          visualDensity: VisualDensity.compact,
                          avatar: Icon(Icons.calendar_month_outlined, size: 17, color: _range == null ? null : cs.primary),
                          label: Text(_range == null ? 'Fechas' : _rangeLabel(_range!), style: TextStyle(fontSize: 13, fontWeight: _range == null ? null : FontWeight.w700)),
                          backgroundColor: _range == null ? null : cs.primaryContainer,
                        ),
                      ),
                      if (_range != null)
                        InputChip(
                          visualDensity: VisualDensity.compact,
                          label: const Text('Quitar fecha', style: TextStyle(fontSize: 12)),
                          onPressed: () => setState(() {
                            _range = null;
                            _page = 0;
                          }),
                        ),
                      PopupMenuButton<int>(
                        tooltip: 'Filtrar por vendedor',
                        // PopupMenuButton no distingue "se cerró sin elegir" de "se eligió el ítem con value null"
                        // (ambos llegan como null y no disparan onSelected), así que "Todos" usa un valor centinela.
                        onSelected: (v) => setState(() {
                          _sellerFilter = v == -1 ? null : v;
                          _page = 0;
                        }),
                        itemBuilder: (_) => [
                          const PopupMenuItem<int>(value: -1, child: Text('Todos los vendedores')),
                          for (final s in _sellers) if (s.id != null) PopupMenuItem<int>(value: s.id!, child: Text(s.name)),
                        ],
                        child: Chip(
                          visualDensity: VisualDensity.compact,
                          avatar: Icon(Icons.badge_outlined, size: 17, color: _sellerFilter == null ? null : cs.primary),
                          label: Text(
                            _sellerFilter == null ? 'Vendedor' : (_sellers.where((s) => s.id == _sellerFilter).map((s) => s.name).firstOrNull ?? 'Vendedor'),
                            style: TextStyle(fontSize: 13, fontWeight: _sellerFilter == null ? null : FontWeight.w700),
                          ),
                          backgroundColor: _sellerFilter == null ? null : cs.primaryContainer,
                        ),
                      ),
                      ActionChip(
                        visualDensity: VisualDensity.compact,
                        tooltip: 'Cambiar el orden por fecha',
                        avatar: Icon(_newestFirst ? Icons.arrow_downward_rounded : Icons.arrow_upward_rounded, size: 16),
                        label: Text(_newestFirst ? 'Más recientes' : 'Más antiguos', style: const TextStyle(fontSize: 13)),
                        onPressed: () => setState(() {
                          _newestFirst = !_newestFirst;
                          _page = 0;
                        }),
                      ),
                      PopupMenuButton<String>(
                        tooltip: 'Imprimir o exportar',
                        onSelected: (v) => v == 'batch' ? _printBatch() : _export(v),
                        itemBuilder: (_) => const [
                          PopupMenuItem(value: 'print', child: Text('Imprimir (lista resumen)')),
                          PopupMenuItem(value: 'batch', child: Text('Imprimir comprobantes (varios pedidos)')),
                          PopupMenuItem(value: 'pdf', child: Text('Descargar PDF')),
                          PopupMenuItem(value: 'xlsx', child: Text('Exportar a Excel')),
                          PopupMenuItem(value: 'csv', child: Text('Exportar a CSV')),
                        ],
                        child: const Chip(
                          visualDensity: VisualDensity.compact,
                          avatar: Icon(Icons.print_outlined, size: 17),
                          label: Text('Imprimir / Exportar', style: TextStyle(fontSize: 13)),
                        ),
                      ),
                    ]),
                  ),
                ),
              const Divider(height: 1),

              if (_loading)
                const Expanded(child: Center(child: CircularProgressIndicator()))
              else if (_filtered.isEmpty)
                Expanded(
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.inbox_outlined, size: 64, color: cs.onSurfaceVariant.withOpacity(0.3)),
                        const SizedBox(height: 12),
                        Text('No hay pedidos', style: TextStyle(color: cs.onSurfaceVariant)),
                      ],
                    ),
                  ),
                )
              else
                Expanded(
                  child: Column(children: [
                    Expanded(child: RefreshIndicator(
                    onRefresh: _load,
                    child: ListView.separated(
                      padding: const EdgeInsets.all(12),
                      itemCount: _paged.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 8),
                      itemBuilder: (ctx, i) {
                        final pedido = _paged[i];
                        final key = pedido.id != null
                            ? (_cardKeys[pedido.id!] ??= GlobalKey())
                            : null;
                        return _PedidoCard(
                          key: key,
                          pedido: pedido,
                          cp: cp,
                          statusLabels: _statusLabels,
                          statusColors: _statusColors,
                          onRefresh: _load,
                          highlighted: pedido.id != null && pedido.id == _highlightedId,
                          sellers: _sellers,
                          claim: pedido.id == null ? null : _claims[pedido.id!],
                        );
                      },
                    ),
                  )),
                    PagerBar(
                      total: _filtered.length,
                      pageSize: _pageSize,
                      page: PagerBar.clampPage(_page, _filtered.length, _pageSize),
                      itemsLabel: 'Pedidos',
                      sizes: const [5, 10, 20, 50],
                      onPageSizeChanged: (v) {
                        setState(() {
                          _pageSize = v;
                          _page = 0;
                        });
                        _savePageSize(v);
                      },
                      onPageChanged: (p) => setState(() => _page = p),
                    ),
                  ]),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FilterChip extends StatelessWidget {
  final String label, value, current;
  final Color? color;
  final ValueChanged<String> onTap;
  const _FilterChip({required this.label, required this.value, required this.current,
      this.color, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final selected = value == current;
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: FilterChip(
        visualDensity: VisualDensity.compact,
        label: Text(label),
        selected: selected,
        onSelected: (_) => onTap(value),
        selectedColor: (color ?? cs.primary).withOpacity(0.2),
        checkmarkColor: color ?? cs.primary,
        labelStyle: TextStyle(color: selected ? (color ?? cs.primary) : null,
            fontWeight: selected ? FontWeight.bold : null),
      ),
    );
  }
}

class _PedidoCard extends StatelessWidget {
  final Pedido pedido;
  final CurrencyProvider cp;
  final Map<String, String> statusLabels;
  final Map<String, Color> statusColors;
  final VoidCallback onRefresh;
  final bool highlighted;
  final List<Seller> sellers;
  final Map<String, dynamic>? claim; // comprobante de pago que adjuntó el vendedor (pedidos de contado sin facturar)

  const _PedidoCard({super.key, required this.pedido, required this.cp,
      required this.statusLabels, required this.statusColors, required this.onRefresh,
      this.highlighted = false, this.sellers = const [], this.claim});

  Future<void> _assignSeller(BuildContext context) async {
    final chosen = await showModalBottomSheet<Seller>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 4, 20, 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text('Asignar vendedor',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
              ),
            ),
            if (sellers.isEmpty)
              const Padding(
                padding: EdgeInsets.all(20),
                child: Text('No hay vendedores registrados aún.'),
              ),
            ...sellers.map((s) => ListTile(
                  leading: const Icon(Icons.badge_outlined),
                  title: Text(s.name),
                  onTap: () => Navigator.pop(ctx, s),
                )),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (chosen?.id != null && pedido.id != null) {
      await SupabaseService.updatePedidoSeller(pedido.id!, chosen!.id!);
      onRefresh();
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final statusColor = statusColors[pedido.status] ?? cs.primary;
    final numStr = pedido.id.toString().padLeft(4, '0');

    return Card(
      // Llegando desde "Últimos pedidos" del panel principal: se resalta
      // este pedido puntual con un borde de acento durante unos segundos.
      shape: highlighted
          ? RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(color: cs.primary, width: 2),
            )
          : null,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        // Un clic en el pedido lo abre: "nuevo" para editarlo o aprobarlo
        // (enviarlo a Almacén); el resto, para verlo.
        onTap: () => _ActionMenu(pedido: pedido, cp: cp, statusLabels: statusLabels, onRefresh: onRefresh).open(context),
        child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Header
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: statusColor.withOpacity(0.15),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: statusColor.withOpacity(0.4)),
                  ),
                  child: Text(statusLabels[pedido.status] ?? pedido.status,
                      style: TextStyle(color: statusColor, fontWeight: FontWeight.bold, fontSize: 12)),
                ),
                if (const ['listo_despacho', 'en_ruta', 'entregado'].contains(pedido.status) && pedido.invoicedAt == null && pedido.saleNumber == null) ...[
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(color: const Color(0xFFDC2626).withAlpha(24), borderRadius: BorderRadius.circular(20)),
                    child: const Text('Sin facturar', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: Color(0xFFB91C1C))),
                  ),
                ],
                const SizedBox(width: 8),
                Text('Pedido #$numStr',
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
                const SizedBox(width: 8),
                Material(
                  color: Colors.transparent,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(20),
                    onTap: () => _assignSeller(context),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: pedido.sellerName != null
                            ? cs.secondaryContainer.withOpacity(0.5)
                            : cs.surfaceContainerHighest.withOpacity(0.6),
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                              pedido.sellerName != null
                                  ? Icons.badge_outlined
                                  : Icons.person_add_alt_1_outlined,
                              size: 13,
                              color: pedido.sellerName != null
                                  ? cs.onSecondaryContainer
                                  : cs.onSurfaceVariant),
                          const SizedBox(width: 4),
                          Text(pedido.sellerName ?? 'Asignar vendedor',
                              style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: pedido.sellerName != null
                                      ? cs.onSecondaryContainer
                                      : cs.onSurfaceVariant)),
                        ],
                      ),
                    ),
                  ),
                ),
                const Spacer(),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('Enviado: ${DateFormat('dd/MM/yyyy hh:mm a', 'es').format(pedido.createdAt.toLocal())}',
                        style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                    if (pedido.invoicedAt != null)
                      Text('Facturado: ${DateFormat('dd/MM/yyyy hh:mm a', 'es').format(pedido.invoicedAt!.toLocal())}',
                          style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                    if (pedido.deliveredAt != null)
                      Text('Entregado: ${DateFormat('dd/MM/yyyy hh:mm a', 'es').format(pedido.deliveredAt!.toLocal())}',
                          style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 10),

            // Cliente
            if (pedido.clientName != null)
              Row(children: [
                Icon(Icons.person_outline_rounded, size: 16, color: cs.onSurfaceVariant),
                const SizedBox(width: 6),
                Text(pedido.clientName!),
                if (pedido.clientRif != null) ...[
                  const SizedBox(width: 8),
                  Text('RIF: ${pedido.clientRif}',
                      style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                ],
              ]),

            if (pedido.clientPhone != null)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Row(children: [
                  Icon(Icons.phone_outlined, size: 16, color: cs.onSurfaceVariant),
                  const SizedBox(width: 6),
                  Text(pedido.clientPhone!, style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant)),
                ]),
              ),

            if (pedido.clientEmail != null)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Row(children: [
                  Icon(Icons.email_outlined, size: 16, color: cs.onSurfaceVariant),
                  const SizedBox(width: 6),
                  Text(pedido.clientEmail!, style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant)),
                ]),
              ),

            if (pedido.preparedText != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Row(children: [
                  Icon(Icons.inventory_2_outlined, size: 15, color: cs.onSurfaceVariant),
                  const SizedBox(width: 6),
                  Expanded(child: Text(pedido.preparedText!, style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant, fontWeight: FontWeight.w600))),
                ]),
              ),
            const SizedBox(height: 8),
            const Divider(height: 1),
            const SizedBox(height: 8),

            // Productos
            ...pedido.items.map((item) => Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Row(
                children: [
                  Expanded(
                    child: pedido.showDispatched
                        // desde que Almacén lo prepara: se ve lo pedido y lo que finalmente se despachó
                        ? Text.rich(
                            TextSpan(style: const TextStyle(fontSize: 13), children: [
                              TextSpan(text: '${skuName(item.productSku, item.productName)}  pedidas ${item.quantity} · despachadas '),
                              TextSpan(
                                text: '${pedido.dispatched(item)}',
                                style: TextStyle(
                                    fontWeight: FontWeight.w800,
                                    color: pedido.dispatched(item) < item.quantity ? const Color(0xFFB45309) : const Color(0xFF047857)),
                              ),
                            ]),
                          )
                        : Text('${skuName(item.productSku, item.productName)}  ×${item.quantity}', style: const TextStyle(fontSize: 13)),
                  ),
                  if (!_hideAmounts)
                    PriceText(formatted: cp.format(item.subtotal),
                        style: TextStyle(fontSize: 13, color: cs.primary, fontWeight: FontWeight.w600)),
                ],
              ),
            )),

            // cantidad de productos, unidades y peso del pedido
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                '${pedido.productCount} producto${pedido.productCount == 1 ? '' : 's'} · ${pedido.unitCount} unidad${pedido.unitCount == 1 ? '' : 'es'} · ${pedido.totalWeightKg > 0 ? '${fmtKg(pedido.totalWeightKg)}${pedido.itemsWithoutWeight > 0 ? ' *' : ''}' : 'sin peso'}',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: cs.onSurfaceVariant),
              ),
            ),
            PedidoFavorBanner(pedidoId: pedido.id, margin: const EdgeInsets.only(top: 4, bottom: 4)),
            if (claim != null && pedido.id != null) PedidoPayClaimBar(pedidoId: pedido.id!, claim: claim!, onChanged: () async => onRefresh()),
            const Divider(height: 12),
            Row(
              children: [
                if (!_hideAmounts) ...[
                  const Text('Total:', style: TextStyle(fontWeight: FontWeight.bold)),
                  const SizedBox(width: 8),
                  PriceText(formatted: cp.format(pedido.total),
                      style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: cs.primary)),
                  if (pedido.discountAmount > 0) ...[
                    const SizedBox(width: 8),
                    Text('(con descuento de ${cp.format(pedido.discountAmount)})',
                        style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: Color(0xFFB45309))),
                  ],
                ],
                const Spacer(),
                // Botones de acción
                _ActionMenu(pedido: pedido, cp: cp, statusLabels: statusLabels, onRefresh: onRefresh),
              ],
            ),

            if (pedido.status == 'entregado') ...[
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton.icon(
                    onPressed: () => showDeliveryDetail(context, pedido.id!, items: pedido.items, saleNumber: pedido.saleNumber),
                    icon: Icon(pedido.items.any((i) => i.isShortfall) ? Icons.warning_amber_rounded : Icons.local_shipping_outlined,
                        size: 18, color: pedido.items.any((i) => i.isShortfall) ? const Color(0xFFB45309) : null),
                    label: Text(pedido.items.any((i) => i.isShortfall) ? 'Entrega incompleta — ver detalle' : 'Ver detalle de la entrega'),
                    style: pedido.items.any((i) => i.isShortfall)
                        ? OutlinedButton.styleFrom(foregroundColor: const Color(0xFFB45309), side: const BorderSide(color: Color(0xFFF59E0B)))
                        : null,
                  ),
                ),
              ),
            ],
            if (pedido.notes?.isNotEmpty == true)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Row(children: [
                  Icon(Icons.notes_rounded, size: 14, color: cs.onSurfaceVariant),
                  const SizedBox(width: 6),
                  Expanded(child: Text(pedido.notes!,
                      style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant))),
                ]),
              ),
          ],
        ),
      ),
      ),
    );
  }
}

class _ActionMenu extends StatelessWidget {
  final Pedido pedido;
  final CurrencyProvider cp;
  final Map<String, String> statusLabels;
  final VoidCallback onRefresh;

  const _ActionMenu({required this.pedido, required this.cp,
      required this.statusLabels, required this.onRefresh});

  /// Facturado es un dato del pedido (tiene su venta), no solo un estado: desde "Facturado" en adelante cuenta como facturado.
  bool get _invoiced => pedido.invoicedAt != null || pedido.saleNumber != null;
  bool get _beyondInvoice => const ['listo_despacho', 'en_ruta', 'entregado'].contains(pedido.status);
  bool get _isAdmin => !RoleSession.active || RoleSession.role == 'admin';

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        // El botón principal cambia según la etapa del flujo Vendedor ->
        // Oficina -> Almacén -> Despacho: un pedido "nuevo" primero se
        // revisa (igual que al cargarlo en Ventas: artículos, descuento,
        // crédito, aviso de crédito disponible/facturas vencidas) y de
        // ahí se envía a Almacén, en vez de facturarlo de una vez. Recién
        // cuando Almacén lo deja "listo para despacho" aparece "Facturar"
        // (lo que antes hacía "Cargar en Ventas" para cualquier estado).
        if (_beyondInvoice && !_invoiced)
          Row(mainAxisSize: MainAxisSize.min, children: [
            Container(
              margin: const EdgeInsets.only(right: 8),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
              decoration: BoxDecoration(color: const Color(0xFFDC2626).withAlpha(24), borderRadius: BorderRadius.circular(8)),
              child: const Text('Sin facturar', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: Color(0xFFB91C1C))),
            ),
            FilledButton.icon(
              icon: const Icon(Icons.shopping_cart_checkout_rounded, size: 16),
              label: const Text('Facturar', style: TextStyle(fontSize: 12)),
              onPressed: () => _invoice(context),
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
            ),
          ])
        else if (pedido.status == 'preparado' && _invoiced)
          // ya tiene su venta (se facturó antes de regresarlo): no se factura otra vez, solo se pasa a Facturado
          Row(mainAxisSize: MainAxisSize.min, children: [
            Container(
              margin: const EdgeInsets.only(right: 8),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
              decoration: BoxDecoration(color: const Color(0xFF2E7D32).withAlpha(26), borderRadius: BorderRadius.circular(8)),
              child: Text('Ya facturado${pedido.saleNumber == null ? '' : ' · venta #${pedido.saleNumber}'}', style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: Color(0xFF2E7D32))),
            ),
            FilledButton.icon(
              icon: const Icon(Icons.check_circle_outline_rounded, size: 16),
              label: const Text('Pasar a Facturado', style: TextStyle(fontSize: 12)),
              onPressed: () => _passToInvoiced(context),
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
            ),
          ])
        else if (pedido.status == 'nuevo')
          FilledButton.icon(
            icon: const Icon(Icons.fact_check_outlined, size: 16),
            label: const Text('Revisar y aprobar', style: TextStyle(fontSize: 12)),
            onPressed: () => _openEdit(context),
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
          )
        else if (pedido.status == 'preparado' && pedido.prepChanges)
          Row(mainAxisSize: MainAxisSize.min, children: [
            Tooltip(
              message: 'Almacén preparó menos de lo pedido: revísalo antes de facturar',
              child: Container(
                margin: const EdgeInsets.only(right: 8),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                decoration: BoxDecoration(color: const Color(0xFFD97706).withAlpha(30), borderRadius: BorderRadius.circular(8)),
                child: const Text('Cambios de Almacén', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: Color(0xFFB45309))),
              ),
            ),
            FilledButton.icon(
              icon: const Icon(Icons.shopping_cart_checkout_rounded, size: 16),
              label: const Text('Facturar', style: TextStyle(fontSize: 12)),
              onPressed: () => _invoice(context),
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
            ),
          ])
        else if (pedido.status == 'preparado')
          // Almacén ya lo preparó: "Facturar" abre la venta del pedido (cuenta por cobrar, descuento de inventario e historial
          // de ventas, con el mismo número del pedido) y lo deja "Facturado". Solo así puede ir en una ruta.
          FilledButton.icon(
            icon: const Icon(Icons.shopping_cart_checkout_rounded, size: 16),
            label: const Text('Facturar', style: TextStyle(fontSize: 12)),
            onPressed: () => _invoice(context),
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
          )
        else if (pedido.status == 'listo_despacho')
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            decoration: BoxDecoration(color: kPedidoStatusColors['listo_despacho']!.withAlpha(28), borderRadius: BorderRadius.circular(8)),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.check_circle_rounded, size: 15, color: kPedidoStatusColors['listo_despacho']),
              const SizedBox(width: 5),
              Text('Facturado', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: kPedidoStatusColors['listo_despacho'])),
            ]),
          )
        else if (pedido.status == 'aprobado' || pedido.status == 'preparando')
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            decoration: BoxDecoration(
              color: (_PedidosScreenState._statusColors[pedido.status] ?? Colors.grey).withAlpha(30),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text('En Almacén',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700,
                    color: _PedidosScreenState._statusColors[pedido.status])),
          ),
        const SizedBox(width: 8),
        // Menú de tres puntos
        PopupMenuButton<String>(
          tooltip: 'Más opciones',
          icon: const Icon(Icons.more_vert_rounded),
          onSelected: (value) {
            if (value == '__view__') {
              Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => PedidoInvoiceScreen(pedido: pedido),
              ));
            } else if (value == '__uninvoice__') {
              _uninvoice(context);
            } else if (value == '__edit__') {
              _openEdit(context);
            } else if (value == '__track__') {
              showPedidoTrackingShare(context, pedidoId: pedido.id!, clientName: pedido.clientName);
            } else if (value == '__delivered_at__') {
              _editDeliveredAt(context);
            } else if (value == '__prepare__') {
              Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => AlmacenPedidoDetailScreen(pedidoId: pedido.id!, clientName: pedido.clientName, notes: pedido.notes),
              )).then((_) => onRefresh());
            } else {
              _updateStatus(context, value);
            }
          },
          itemBuilder: (_) => [
            const PopupMenuItem(
              value: '__view__',
              child: Row(children: [
                Icon(Icons.receipt_long_outlined, size: 18),
                SizedBox(width: 10),
                Text('Ver pedido'),
              ]),
            ),
            // Deshace la venta entera (inventario y cuenta por cobrar). Cualquiera con acceso a Pedidos la puede pedir,
            // pero queda sujeta al código OTP de devoluciones (lo autoriza un administrador o quien esté en Cobranza).
            if (pedido.status == 'listo_despacho' && pedido.rutaId == null)
              const PopupMenuItem(
                value: '__uninvoice__',
                child: Row(children: [
                  Icon(Icons.undo_rounded, size: 18),
                  SizedBox(width: 10),
                  Text('Deshacer facturado / devolver'),
                ]),
              ),
            if (['nuevo', 'aprobado', 'listo_despacho'].contains(pedido.status))
              const PopupMenuItem(
                value: '__edit__',
                child: Row(children: [
                  Icon(Icons.edit_outlined, size: 18),
                  SizedBox(width: 10),
                  Text('Editar pedido'),
                ]),
              ),
            if (['aprobado', 'preparando'].contains(pedido.status))
              const PopupMenuItem(
                value: '__prepare__',
                child: Row(children: [
                  Icon(Icons.qr_code_scanner_rounded, size: 18),
                  SizedBox(width: 10),
                  Text('Preparar (escanear)'),
                ]),
              ),
            const PopupMenuItem(
              value: '__track__',
              child: Row(children: [
                Icon(Icons.local_shipping_outlined, size: 18),
                SizedBox(width: 10),
                Text('Compartir seguimiento'),
              ]),
            ),
            // Solo para corregir casos como un despachador sin internet que marcó la entrega
            // tarde (o no la marcó) y deja al pedido con una fecha de vencimiento distinta a la
            // de otro pedido del mismo cliente entregado el mismo día.
            if (pedido.status == 'entregado' && _isAdmin)
              const PopupMenuItem(
                value: '__delivered_at__',
                child: Row(children: [
                  Icon(Icons.calendar_month_outlined, size: 18),
                  SizedBox(width: 10),
                  Text('Cambiar fecha de entrega'),
                ]),
              ),
            const PopupMenuDivider(),
            ...statusLabels.entries
                // un pedido facturado no retrocede por aquí (quedaría con venta y sin poder avanzar): para regresarlo, «Deshacer facturado / devolver»
                .where((e) => e.key != pedido.status && (_invoiced ? !const ['nuevo', 'aprobado', 'preparando', 'preparado'].contains(e.key) : !const ['listo_despacho', 'en_ruta', 'entregado'].contains(e.key)))
                .map((e) => PopupMenuItem(value: e.key, child: Text(e.value))),
          ],
        ),
      ],
    );
  }

  /// Pedido que ya tiene su venta pero quedó «Preparado»: se pasa a Facturado sin crear otra venta.
  Future<void> _passToInvoiced(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Pasar a Facturado'),
        content: Text(
          'El pedido #${pedido.id} ya tiene su venta${pedido.saleNumber == null ? '' : ' (#${pedido.saleNumber})'}, así que no se factura de nuevo. '
          'Pasa a «Facturado» para poder ir en una ruta.'
          '${pedido.prepChanges ? '\n\nOjo: Almacén preparó menos de lo pedido. Si la venta fue por más de lo que salió, ajústala con «Deshacer facturado / devolver».' : ''}',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Pasar a Facturado')),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    await _updateStatus(context, 'listo_despacho');
  }

  Future<void> _updateStatus(BuildContext context, String status) async {
    try {
      await SupabaseService.updatePedidoStatus(pedido.id!, status);
    } catch (e) {
      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_cleanError(e))));
    }
    onRefresh();
  }

  /// Corrige la fecha/hora de entrega (p. ej. el despachador tuvo un corte de internet y la marcó
  /// tarde o nunca, dejando una fecha de vencimiento distinta a la de otro pedido del mismo cliente).
  Future<void> _editDeliveredAt(BuildContext context) async {
    final now = DateTime.now();
    final initial = pedido.deliveredAt?.toLocal() ?? now;
    final date = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(now.year - 2),
      lastDate: now,
      helpText: 'Fecha de entrega',
    );
    if (date == null || !context.mounted) return;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(initial),
      helpText: 'Hora de entrega',
      cancelText: 'Cancelar',
      confirmText: 'ACEPTAR',
      hourLabelText: 'Hora',
      minuteLabelText: 'Minuto',
      initialEntryMode: TimePickerEntryMode.input,
      // El español cae en formato 24 horas por defecto: se fuerza el locale en-US solo para que el
      // reloj quede en 12 horas con a. m./p. m. (los textos de arriba lo dejan igual en español).
      builder: (ctx, child) => Localizations.override(
        context: ctx,
        locale: const Locale('en', 'US'),
        child: MediaQuery(
          data: MediaQuery.of(ctx).copyWith(alwaysUse24HourFormat: false),
          child: child!,
        ),
      ),
    );
    if (time == null || !context.mounted) return;
    final chosen = DateTime(date.year, date.month, date.day, time.hour, time.minute);
    try {
      await SupabaseService.updatePedidoDeliveredAt(pedido.id!, chosen);
    } catch (e) {
      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_cleanError(e))));
    }
    onRefresh();
  }

  List<PreloadedSaleItem> _cartItemsFromPedido(BuildContext context) {
    final ip = Provider.of<InventoryProvider>(context, listen: false);
    final cartItems = <PreloadedSaleItem>[];
    for (final item in pedido.items) {
      final product = ip.products.firstWhere(
        (p) => p.id == item.productId || p.name == item.productName,
        orElse: () => Product(
          id: item.productId,
          name: item.productName,
          sku: item.productSku,
          price: item.unitPrice,
          quantity: 0,
          minStock: 0,
          category: '',
        ),
      );
      // si Almacén preparó menos, se factura lo que salió (los que no salieron se quedan fuera de la factura)
      final qty = pedido.prepChanges ? item.scannedQty : item.quantity;
      if (qty <= 0) continue;
      cartItems.add(PreloadedSaleItem(product: product, quantity: qty, unitPrice: item.unitPrice > 0 ? item.unitPrice : null));
    }
    return cartItems;
  }

  String _cleanError(Object e) => '$e'.replaceFirst(RegExp(r'^.*?message: '), '').replaceAll(RegExp(r', code:.*$'), '');

  /// Facturar: abre la venta del pedido con sus artículos, precios, descuento y condiciones de pago ya cargados.
  /// Al registrarla se crea la cuenta por cobrar (si es a crédito), se descuenta el inventario, queda en el historial de
  /// ventas (con el mismo número del pedido) y el pedido pasa a "Facturado".
  Future<void> _invoice(BuildContext context) async {
    // un pedido ya facturado no se factura otra vez, aunque se haya retrocedido su estado
    try {
      final info = await SupabaseService.pedidoInvoiceInfo(pedido.id!);
      if (info.saleNumber != null || info.invoicedAt != null) {
        if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('El pedido #${pedido.id} ya está facturado (venta #${info.saleNumber ?? '?'}).')));
        onRefresh();
        return;
      }
    } catch (_) {}
    if (!context.mounted) return;
    if (pedido.prepChanges) {
      // Almacén preparó menos de lo pedido: Oficina lo ve antes de facturar
      final changed = pedido.items.where((i) => i.scannedQty < i.quantity).toList();
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Hubo cambios en el pedido'),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Almacén preparó menos de lo pedido. Se factura solo lo que salió; el pedido conserva todas sus líneas.', style: TextStyle(fontSize: 13)),
              const SizedBox(height: 10),
              for (final i in changed)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Text('• ${skuName(i.productSku, i.productName)}: pedido ${i.quantity}, salió ${i.scannedQty}${i.scannedQty == 0 ? ' (no se despachó)' : ''}', style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
                ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Entendido, facturar')),
          ],
        ),
      );
      if (ok != true || !context.mounted) return;
    }
    if (!context.mounted) return;
    Navigator.of(context).push<bool>(MaterialPageRoute(
      builder: (_) => SalesScreen(
        preloadedItems: _cartItemsFromPedido(context),
        preloadedClientId: pedido.clientId,
        preloadedClientName: pedido.clientName,
        preloadedClientRif: pedido.clientRif,
        sourcePedidoId: pedido.id,
        preloadedSellerId: pedido.sellerId,
        preloadedSellerName: pedido.sellerName,
        preloadedPaymentType: pedido.paymentType,
        preloadedCreditDays: pedido.creditDays,
        preloadedPaymentMethod: pedido.paymentMethod,
        preloadedReceiptUrl: pedido.paymentReceiptUrl,
        preloadedDiscountPct: pedido.discountPercent,
      ),
    )).then((_) {
      onRefresh();
      Future.delayed(const Duration(milliseconds: 800), onRefresh);
    });
  }

  /// Deshacer facturado: se abre la devolución de esa venta, donde se elige qué artículos (y cuántos) se devuelven.
  /// Lo devuelto regresa al inventario y baja la cuenta por cobrar; si se devuelve todo, el pedido vuelve a "Preparado".
  Future<void> _uninvoice(BuildContext context) async {
    void snack(String m) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
    if (pedido.rutaId != null) {
      snack('El pedido ya está en una ruta: sácalo de la ruta primero.');
      return;
    }
    final purchaseId = pedido.salePurchaseId;
    if (purchaseId == null) {
      // facturado antes de que existiera este enlace: no hay venta que devolver, solo se regresa a "Preparado"
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Deshacer facturado'),
          content: const Text('Este pedido no tiene una venta enlazada. Volverá a "Preparado".'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Deshacer')),
          ],
        ),
      );
      if (ok != true) return;
      // misma autorización por código que una devolución normal (la pide un administrador o quien esté en Cobranza).
      final ref = 'pedido_${pedido.id}';
      try {
        final approvers = await SupabaseService.getDevolucionApprovers();
        if (approvers.isNotEmpty) {
          if (!context.mounted) return;
          final codeId = await showDialog<String>(
            context: context,
            barrierDismissible: false,
            builder: (_) => ApproveCodeDialog(
              isDevolucion: true,
              approvers: approvers,
              payload: {'kind': 'devolucion', 'ref': ref},
              summary: {'what': 'Pedido #${pedido.id}', 'client': pedido.clientName ?? 'Sin cliente', 'items': 'Deshacer facturado (sin venta enlazada)', 'amount': '—', 'reason': 'Deshacer facturado'},
              headline: 'Deshacer facturado · Pedido #${pedido.id}\n${pedido.clientName ?? 'Sin cliente'}',
            ),
          );
          if (codeId == null) return;
          await SupabaseService.devolucionUseCode(codeId, ref);
        }
      } catch (e) {
        snack(_cleanError(e));
        return;
      }
      try {
        await SupabaseService.applyPedidoReturn(
            pedidoId: pedido.id!, salePurchaseId: '', returnedAmount: 0, returnedUnitsByProduct: const {}, fullyReturned: true);
        onRefresh();
      } catch (e) {
        snack(_cleanError(e));
      }
      return;
    }
    try {
      final movs = (await SupabaseService.getStockMovementsByPurchaseId(purchaseId)).where((m) => m.type == 'Salida').toList();
      if (movs.isEmpty) {
        snack('No se encontró el detalle de la venta de este pedido.');
        return;
      }
      if (!context.mounted) return;
      final provider = Provider.of<InventoryProvider>(context, listen: false);
      final res = await showReturnDialog(context, items: movs, provider: provider, openInvoice: false);
      if (res == null) return;
      final sold = <int, int>{};
      for (final m in movs) {
        if (m.productId != null) sold[m.productId!] = (sold[m.productId!] ?? 0) + m.quantityChange.abs();
      }
      final returned = <int, int>{};
      for (final it in res.items) {
        if (it.productId != null) returned[it.productId!] = (returned[it.productId!] ?? 0) + it.quantity;
      }
      final full = sold.entries.every((e) => (returned[e.key] ?? 0) >= e.value);
      await SupabaseService.applyPedidoReturn(
        pedidoId: pedido.id!,
        salePurchaseId: purchaseId,
        returnedAmount: res.devolucion.totalAmount,
        returnedUnitsByProduct: returned,
        fullyReturned: full,
      );
      snack(full ? 'Devolución completa: el pedido volvió a "Preparado".' : 'Devolución registrada: el pedido conserva lo que no se devolvió.');
      onRefresh();
    } catch (e) {
      snack(_cleanError(e));
    }
  }

  /// Pedido "nuevo": Oficina revisa/ajusta todo (artículos, descuento,
  /// crédito) igual que al facturar, pero en vez de "Realizar Venta" el
  /// botón dice "Enviar a Almacén" y solo cambia el estado a "aprobado".
  /// Clic en el pedido: nuevo → editar/aprobar; los demás → ver.
  void open(BuildContext context) {
    if (pedido.status == 'nuevo') {
      _openEdit(context);
    } else {
      Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => PedidoInvoiceScreen(pedido: pedido),
      ));
    }
  }

  void _openEdit(BuildContext context) {
    Navigator.of(context).push<dynamic>(MaterialPageRoute(
      builder: (_) => OficinaEditPedidoScreen(
        allowSendToAlmacen: true,
        pedido: RolePedido(
          id: pedido.id!,
          clientName: pedido.clientName,
          clientRif: pedido.clientRif,
          clientPhone: pedido.clientPhone,
          sellerId: pedido.sellerId,
          sellerName: pedido.sellerName,
          status: pedido.status,
          total: pedido.total,
          notes: pedido.notes,
          createdAt: pedido.createdAt,
          itemCount: pedido.items.length,
        ),
      ),
    )).then((r) async {
      onRefresh();
      Future.delayed(const Duration(milliseconds: 800), onRefresh);
    });
  }
}

/// Elegir si se imprimen todos los pedidos ya filtrados en pantalla, o solo algunos a mano,
/// antes de generar el PDF con el comprobante de cada uno (uno por página).
class _BatchPrintDialog extends StatefulWidget {
  final List<Pedido> pedidos;
  const _BatchPrintDialog({required this.pedidos});

  @override
  State<_BatchPrintDialog> createState() => _BatchPrintDialogState();
}

class _BatchPrintDialogState extends State<_BatchPrintDialog> {
  bool _all = true;
  late final Set<int> _picked = {for (final p in widget.pedidos) if (p.id != null) p.id!};

  @override
  Widget build(BuildContext context) {
    final n = _all ? widget.pedidos.length : _picked.length;
    return AlertDialog(
      title: const Text('Imprimir comprobantes'),
      content: SizedBox(
        width: 420,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Se genera un PDF con el comprobante de cada pedido (igual al que ves al entrar a uno), uno por página.', style: TextStyle(fontSize: 12.5, color: Theme.of(context).colorScheme.onSurfaceVariant)),
          const SizedBox(height: 10),
          RadioListTile<bool>(
            contentPadding: EdgeInsets.zero,
            dense: true,
            value: true,
            groupValue: _all,
            onChanged: (v) => setState(() => _all = v!),
            title: Text('Todos los que ves con este filtro (${widget.pedidos.length})'),
          ),
          RadioListTile<bool>(
            contentPadding: EdgeInsets.zero,
            dense: true,
            value: false,
            groupValue: _all,
            onChanged: (v) => setState(() => _all = v!),
            title: const Text('Elegir pedidos uno por uno'),
          ),
          if (!_all) ...[
            const Divider(height: 1),
            SizedBox(
              height: 280,
              child: ListView.builder(
                itemCount: widget.pedidos.length,
                itemBuilder: (_, i) {
                  final p = widget.pedidos[i];
                  final id = p.id;
                  if (id == null) return const SizedBox.shrink();
                  return CheckboxListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    value: _picked.contains(id),
                    onChanged: (v) => setState(() => v == true ? _picked.add(id) : _picked.remove(id)),
                    title: Text('#${p.id.toString().padLeft(4, '0')} · ${p.clientName ?? 'Sin cliente'}', style: const TextStyle(fontSize: 13)),
                  );
                },
              ),
            ),
          ],
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancelar')),
        FilledButton(
          onPressed: n == 0 ? null : () => Navigator.pop(context, _all ? widget.pedidos : widget.pedidos.where((p) => p.id != null && _picked.contains(p.id)).toList()),
          child: Text('Imprimir ($n)'),
        ),
      ],
    );
  }
}
