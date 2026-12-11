import '../utils/app_visible.dart';
import '../utils/rif_search.dart';
import '../widgets/method_icon.dart';
import '../models/pedido_status_colors.dart';
import '../widgets/client_favor.dart';
import '../widgets/pedido_pay_claim.dart';
import '../widgets/role_sidebar_shell.dart' show RoleRoutes;
import '../widgets/offline_banner.dart';
import '../widgets/cash_delivery.dart';
import '../services/offline_store.dart';
import '../services/offline_actions.dart';
import '../utils/open_pedido_document.dart';
import '../widgets/cobranza_toast.dart';
import '../widgets/order_toast.dart';
import '../widgets/success_banner.dart';
import '../services/cobranza_watcher.dart';
import '../models/cobranza.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'reset_password_screen.dart' show openChangeMyPassword;
import 'package:intl/intl.dart';
import '../models/role_pedido.dart';
import '../models/role_ruta.dart';
import '../services/role_session.dart';
import 'role_clients_screen.dart';
import 'role_cxc_screen.dart';
import 'cobranza_screen.dart';
import 'mi_efectivo_screen.dart';
import '../widgets/cobranza_badge.dart';
import '../widgets/collapsible_header.dart';
import '../widgets/pager_bar.dart';
import '../widgets/pedido_status_sheet.dart';
import '../widgets/pedido_tracking_share.dart';
import '../services/live_location.dart';
import '../services/supabase_service.dart';
import 'oficina_approve_dialog.dart';
import 'oficina_plan_ruta_screen.dart';
import 'oficina_rutas_screen.dart';
import 'oficina_edit_pedido_screen.dart';
import 'vendor_create_pedido_screen.dart';
import 'vendor_catalog_screen.dart';
import 'role_presupuestos_screen.dart';
import 'mostrario_por_vendedor_screen.dart';
import 'almacen_pedido_detail_screen.dart';
import 'ruta_detail_screen.dart';
import 'delivery_history_screen.dart';
import '../widgets/role_sidebar_shell.dart';
import '../widgets/vendor_home.dart';
import '../widgets/payment_accounts_sheet.dart';

/// Pantalla única para el staff operativo (Vendedor/Oficina/Almacén/
/// Despachador): lista los pedidos que le corresponden a su rol según
/// get_role_pedidos(), con un botón para avanzar cada uno a su
/// siguiente estado (Fase 1: solo tablero + cambio de estado; el
/// detalle con escaneo de artículos llega en la Fase 3).
/// Pantallas de los roles que tienen su propia URL (#/r/clave).
Widget? roleRouteScreen(String key) => switch (key) {
      'mis-cobros' => const CobranzaScreen(office: false),
      'cobros-hoy' => const CobranzaScreen(office: false, initialPeriod: 'hoy'),
      'pedidos-hoy' => const RoleBoardScreen(pedidosOnly: true, todayOnly: true),
      'cobranza' => CobranzaScreen(office: RoleSession.role == 'oficina' || RoleSession.role == 'admin'),
      'cobranza-oficina' => const CobranzaScreen(office: true),
      'cxc' => const RoleCxcScreen(),
      'vencidas' => const RoleCxcScreen(initialFilter: 'vencidas'),
      'clientes' => const RoleClientsScreen(),
      'nuevo-cliente' => const RoleClientFormScreen(),
      'catalogo' => const VendorCatalogScreen(),
      'pedidos' => const RoleBoardScreen(pedidosOnly: true),
      'nuevo-pedido' => const VendorCreatePedidoScreen(),
      'cotizaciones' => const RolePresupuestosScreen(),
      'historial-entregas' => const DeliveryHistoryScreen(),
      'rutas' => const OficinaRutasScreen(),
      'plan-ruta' => const OficinaPlanRutaScreen(),
      _ => null,
    };

class RoleBoardScreen extends StatefulWidget {
  /// Vendedor: true = la pantalla "Pedidos" (la lista); false = el inicio (accesos y resumen del día).
  final bool pedidosOnly;
  /// Abre la lista ya filtrada a los pedidos de hoy (desde la tarjeta "Vendido hoy").
  final bool todayOnly;
  const RoleBoardScreen({super.key, this.pedidosOnly = false, this.todayOnly = false});

  @override
  State<RoleBoardScreen> createState() => _RoleBoardScreenState();
}

class _RoleBoardScreenState extends State<RoleBoardScreen> {
  List<RolePedido> _pedidos = [];
  CobranzaRates? _rates; // tasa Binance (Bs por USDT) y tasa de pesos con que se reciben los pagos
  List<CobranzaPago> _pagos = []; // vendedor: sus cobros (para el resumen del día)

  // Solo vendedor: filtro por situación del pedido, para consultarlo rápido
  // (en visita o cuando el cliente llama).
  String _vFilter = RoleSession.role == 'almacen' ? 'pend' : 'all';
  DateTimeRange? _vRange; // fechas de los pedidos (null = todas)
  String _vSortBy = 'fecha'; // fecha | cliente | monto
  bool _vAsc = false; // ascendente o descendente

  static DateTimeRange _todayRange() {
    final n = DateTime.now();
    final t = DateTime(n.year, n.month, n.day);
    return DateTimeRange(start: t, end: t);
  }

  DateTimeRange _rangeFor(String k) {
    final t = _todayRange().start;
    return switch (k) {
      'hoy' => DateTimeRange(start: t, end: t),
      'semana' => DateTimeRange(start: t.subtract(Duration(days: t.weekday - 1)), end: t),
      _ => DateTimeRange(start: DateTime(t.year, t.month, 1), end: t),
    };
  }

  static bool _sameDay(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;

  String? get _vPeriodKey {
    final r = _vRange;
    if (r == null) return null;
    for (final k in const ['hoy', 'semana', 'mes']) {
      final x = _rangeFor(k);
      if (_sameDay(r.start, x.start) && _sameDay(r.end, x.end)) return k;
    }
    return null;
  }

  String _vRangeLabel() {
    final r = _vRange;
    if (r == null) return 'Fechas…';
    final f = DateFormat('dd/MM');
    return _sameDay(r.start, r.end) ? f.format(r.start) : '${f.format(r.start)} – ${f.format(r.end)}';
  }

  Future<void> _pickVRange() async {
    final now = DateTime.now();
    final picked = await showDateRangePicker(context: context, firstDate: DateTime(now.year - 3), lastDate: DateTime(now.year + 1), initialDateRange: _vRange, locale: const Locale('es'));
    if (picked != null) {
      setState(() {
        _vRange = picked;
        _page = 0;
      });
    }
  }
  final _vSearch = TextEditingController();

  static const _vFilters = <String, ({String label, List<String> statuses})>{
    'nuevo': (label: 'Recién realizados', statuses: ['nuevo']),
    'prep': (label: 'En preparación', statuses: ['aprobado', 'preparando']),
    'prepd': (label: 'Preparados', statuses: ['preparado']),
    'desp': (label: 'Facturados', statuses: ['listo_despacho']),
    'ruta': (label: 'En ruta', statuses: ['en_ruta']),
    'entregado': (label: 'Entregados', statuses: ['entregado']),
  };

  // Almacén: su cola de trabajo y el historial de lo que ya preparó.
  static const _aFilters = <String, ({String label, List<String> statuses})>{
    'pend': (label: 'Por preparar', statuses: ['aprobado']),
    'prep': (label: 'Preparando', statuses: ['preparando']),
    'listo': (label: 'Preparados', statuses: ['preparado']),
    'desp': (label: 'Facturados', statuses: ['listo_despacho']),
    'ruta': (label: 'En ruta', statuses: ['en_ruta']),
    'entregado': (label: 'Entregados', statuses: ['entregado']),
  };

  Map<String, ({String label, List<String> statuses})> get _filtersForRole =>
      RoleSession.role == 'almacen' ? _aFilters : _vFilters;

  List<RolePedido> get _visible {
    if (RoleSession.role != 'vendedor' && RoleSession.role != 'almacen') return _pedidos;
    final q = _vSearch.text.trim().toLowerCase();
    final out = _pedidos.where((p) {
      if (_vFilter != 'all' && !(_filtersForRole[_vFilter]?.statuses.contains(p.status) ?? true)) return false;
      final r = _vRange;
      if (r != null) {
        final l = p.createdAt.toLocal();
        final d = DateTime(l.year, l.month, l.day);
        if (d.isBefore(r.start) || d.isAfter(r.end)) return false;
        if (_vPeriodKey == 'hoy' && p.status == 'cancelado') return false;
      }
      if (q.isEmpty) return true;
      return textMatches(p.clientName, q) || '${p.id}' == q || rifMatches(p.clientRif, q);
    }).toList();
    out.sort((a, b) {
      final c = switch (_vSortBy) {
        'cliente' => (a.clientName ?? '').toLowerCase().compareTo((b.clientName ?? '').toLowerCase()),
        'monto' => a.total.compareTo(b.total),
        _ => a.createdAt.compareTo(b.createdAt),
      };
      return _vAsc ? c : -c;
    });
    return out;
  }

  /// Panel de filtros: estado, período y orden (los mismos de las otras pantallas).
  Future<void> _openVFilters() async {
    int countOf(List<String> st) => _pedidos.where((p) => st.contains(p.status)).length;
    final defaultFilter = RoleSession.role == 'almacen' ? 'pend' : 'all';
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.88, maxWidth: 640),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (ctx) => StatefulBuilder(builder: (ctx, setSheet) {
        void apply(VoidCallback f) {
          setState(() {
            f();
            _page = 0;
          });
          setSheet(() {});
        }

        Widget title(String t) => Padding(padding: const EdgeInsets.only(top: 14, bottom: 8), child: Text(t, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700)));
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  const Expanded(child: Text('Filtros', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800))),
                  TextButton(
                      onPressed: () => apply(() {
                            _vFilter = defaultFilter;
                            _vRange = null;
                            _vSortBy = 'fecha';
                            _vAsc = false;
                          }),
                      child: const Text('Limpiar')),
                ]),
                title('Estado'),
                Wrap(spacing: 8, runSpacing: 4, children: [
                  ChoiceChip(label: Text('Todos · ${_pedidos.length}'), selected: _vFilter == 'all', onSelected: (_) => apply(() => _vFilter = 'all')),
                  for (final e in _filtersForRole.entries)
                    ChoiceChip(label: Text('${e.value.label} · ${countOf(e.value.statuses)}'), selected: _vFilter == e.key, onSelected: (_) => apply(() => _vFilter = e.key)),
                ]),
                title('Periodo (fecha del pedido)'),
                Wrap(spacing: 8, runSpacing: 4, children: [
                  for (final p in const [('hoy', 'Hoy'), ('semana', 'Esta semana'), ('mes', 'Este mes')])
                    ChoiceChip(label: Text(p.$2), selected: _vPeriodKey == p.$1, onSelected: (_) => apply(() => _vRange = _vPeriodKey == p.$1 ? null : _rangeFor(p.$1))),
                  ActionChip(
                    avatar: const Icon(Icons.date_range_rounded, size: 16),
                    label: Text(_vRange != null && _vPeriodKey == null ? _vRangeLabel() : 'Elegir fechas…'),
                    onPressed: () async {
                      await _pickVRange();
                      setSheet(() {});
                    },
                  ),
                ]),
                title('Ordenar por'),
                Wrap(spacing: 8, runSpacing: 4, children: [
                  for (final o in const [('fecha', 'Fecha'), ('cliente', 'Cliente (A–Z)'), ('monto', 'Monto')])
                    ChoiceChip(label: Text(o.$2), selected: _vSortBy == o.$1, onSelected: (_) => apply(() => _vSortBy = o.$1)),
                ]),
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: SegmentedButton<bool>(
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(value: true, icon: Icon(Icons.arrow_upward_rounded, size: 18), label: Text('Ascendente')),
                      ButtonSegment(value: false, icon: Icon(Icons.arrow_downward_rounded, size: 18), label: Text('Descendente')),
                    ],
                    selected: {_vAsc},
                    onSelectionChanged: (v) => apply(() => _vAsc = v.first),
                  ),
                ),
                const SizedBox(height: 18),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(onPressed: () => Navigator.pop(ctx), child: Text('Ver ${_visible.length} pedido${_visible.length == 1 ? '' : 's'}')),
                ),
              ]),
            ),
          ),
        );
      }),
    );
  }

  /// Una sola línea: buscador, estado (lista) y botón de filtros.
  Widget _vendorFilters() {
    int countOf(List<String> st) => _pedidos.where((p) => st.contains(p.status)).length;
    final activeLabel = _vFilter == 'all' ? 'Todos' : (_filtersForRole[_vFilter]?.label ?? 'Todos');
    final q = _vSearch.text.trim();
    final defaultFilter = RoleSession.role == 'almacen' ? 'pend' : 'all';
    final active = (_vFilter != defaultFilter ? 1 : 0) + (_vRange != null ? 1 : 0) + ((_vSortBy != 'fecha' || _vAsc) ? 1 : 0);
    InputDecoration dec(String l) => InputDecoration(labelText: l, isDense: true, border: const OutlineInputBorder(), contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9));
    final cs = Theme.of(context).colorScheme;
    return CollapsibleHeader(
      summary: '$activeLabel · ${_visible.length} pedido${_visible.length == 1 ? '' : 's'}${q.isEmpty ? '' : ' · "$q"'}',
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
        child: SizedBox(height: 44, child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Expanded(
            flex: 12,
            child: TextField(
              controller: _vSearch,
              style: const TextStyle(fontSize: 13),
              expands: true,
              maxLines: null,
              minLines: null,
              textAlignVertical: TextAlignVertical.center,
              onChanged: (_) => setState(() => _page = 0),
              decoration: InputDecoration(
                isDense: true,
                border: const OutlineInputBorder(),
                contentPadding: const EdgeInsets.symmetric(horizontal: 10),
                hintText: 'Cliente, RIF o N° pedido',
                hintStyle: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
                prefixIcon: const Icon(Icons.search_rounded, size: 18),
                prefixIconConstraints: const BoxConstraints(minWidth: 30),
                suffixIcon: _vSearch.text.isEmpty
                    ? null
                    : GestureDetector(
                        onTap: () => setState(() {
                          _vSearch.clear();
                          _page = 0;
                        }),
                        child: const Icon(Icons.close_rounded, size: 16)),
              ),
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            flex: 10,
            // InputDecorator con expands: la caja ocupa todo el alto de la línea, igual que el buscador
            child: InputDecorator(
              expands: true,
              isEmpty: false,
              decoration: dec('Estado'),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<String>(
                  value: _vFilter,
                  isExpanded: true,
                  isDense: true,
                  style: TextStyle(fontSize: 13, color: cs.onSurface),
                  items: [
                    DropdownMenuItem(value: 'all', child: Text('Todos ${_pedidos.length}', overflow: TextOverflow.ellipsis)),
                    for (final e in _filtersForRole.entries) DropdownMenuItem(value: e.key, child: Text('${e.value.label} ${countOf(e.value.statuses)}', overflow: TextOverflow.ellipsis)),
                  ],
                  onChanged: (v) {
                    if (v != null) {
                      setState(() {
                        _vFilter = v;
                        _page = 0;
                      });
                    }
                  },
                ),
              ),
            ),
          ),
          const SizedBox(width: 6),
          Badge(
            isLabelVisible: active > 0,
            smallSize: 9,
            child: IconButton.outlined(tooltip: 'Filtros', onPressed: _openVFilters, icon: const Icon(Icons.tune_rounded)),
          ),
        ])),
      ),
    );
  }
  List<RoleRuta> _rutas = [];
  int _pageSize = 5; // siempre abre en 5; el cambio dura mientras la pantalla está abierta
  int _page = 0;

  List<RolePedido> get _paged {
    final all = _visible;
    final p = PagerBar.clampPage(_page, all.length, _pageSize);
    return all.skip(p * _pageSize).take(_pageSize).toList();
  }

  List<RoleRuta> get _pagedRutas {
    final p = PagerBar.clampPage(_page, _rutas.length, _pageSize);
    return _rutas.skip(p * _pageSize).take(_pageSize).toList();
  }

  bool _loading = true;
  bool get _isDespachador => RoleSession.role == 'despachador';

  static final _fmt = NumberFormat('#,##0.00', 'es');

  static const _roleLabels = {
    'vendedor': 'Vendedor',
    'oficina': 'Oficina',
    'almacen': 'Almacén',
    'despachador': 'Despachador',
  };

  // Ni Almacén ni Despachador tienen botones de acción aquí: al tocar la
  // tarjeta entran a su pantalla de detalle (escaneo / ruta y entrega).
  // Oficina tampoco: su "Aprobar" abre un diálogo en vez de solo avanzar
  // el estado. _actionsFor() queda devolviendo siempre vacío por ahora;
  // _advance() se deja listo para un futuro paso que sí sea un simple
  // cambio de estado con un botón.

  static const _statusLabels = {
    'nuevo': 'Nuevo',
    'aprobado': 'Aprobado',
    'preparando': 'En preparación',
    'preparado': 'Preparado',
    'listo_despacho': 'Facturado',
    'en_ruta': 'En ruta',
    'entregado': 'Entregado',
    'cancelado': 'Cancelado',
  };

  static const _statusColors = kPedidoStatusColors;

  @override
  void initState() {
    super.initState();
    if (widget.todayOnly) _vRange = _todayRange();
    _load();
    // al refrescar la página (F5 o deslizando) se vuelve a la pantalla que estaba abierta, según la URL
    final pend = RoleRoutes.pending;
    RoleRoutes.pending = null;
    if (pend != null && !widget.pedidosOnly) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final s = roleRouteScreen(pend);
        if (s != null && mounted) pushRoleScreen(context, s, route: pend);
      });
    }
    // Vendedor: los pedidos hechos sin internet se envían solos; al llegar todos, se recarga la lista.
    if (RoleSession.role == 'vendedor') {
      _lastPending = PendingPedidos.instance.count + PendingActions.instance.count;
      PendingPedidos.instance.addListener(_onPendingChanged);
      PendingPedidos.instance.start();
      PendingActions.instance.addListener(_onPendingChanged);
      PendingActions.instance.start();
      OfflineStore.startWarming(); // deja guardados los datos del vendedor para trabajar sin señal
    }
    // Despachador: lo que escaneó/confirmó/entregó sin señal se envía solo; al llegar todo, se recarga la lista.
    if (RoleSession.role == 'despachador') {
      _lastPending = PendingActions.instance.count;
      PendingActions.instance.addListener(_onPendingChanged);
      PendingActions.instance.start();
      OfflineStore.startWarmingDespachador(); // deja guardados los pedidos de sus rutas para despachar sin señal
    }
    // Despachador: la ubicación en vivo es obligatoria. Se retoma sola si ya había permiso; si no, una ventana que
    // no se puede cerrar la pide (el permiso del navegador solo sale desde un botón).
    if (RoleSession.role == 'despachador') {
      LiveLocation.instance.addListener(_checkGate);
      LiveLocation.instance.start().then((_) => _checkGate());
    }
    // Oficina: aviso emergente cuando llega un pago nuevo por confirmar
    if (RoleSession.role == 'oficina') {
      _cobWatching = true;
      CobranzaWatcher.start();
      _cobSub = CobranzaWatcher.events.listen(_onNewCobranzas);
      _verifSub = CobranzaWatcher.verifications.listen(_onNewVerification);
      _orderPoll = Timer.periodic(const Duration(seconds: 20), (_) {
        if (appIsVisible()) _pollNewOrders();
      });
    } else if (RoleSession.role == 'almacen' || RoleSession.role == 'despachador') {
      // Almacén y despachador: la lista se actualiza sola y avisa cuando les llega un pedido
      _orderPoll = Timer.periodic(const Duration(seconds: 20), (_) {
        if (appIsVisible()) _pollNewOrders();
      });
    } else if (RoleSession.role == 'vendedor') {
      _cobWatching = true;
      CobranzaWatcher.start(vendor: true); // sus cobros aprobados se reflejan sin recargar
      CobranzaWatcher.tick.addListener(_loadPagos);
      // avisa cuando la oficina recibe su efectivo
      _recvSub = CobranzaWatcher.receivedEvents.listen((list) {
        if (!mounted) return;
        final usd = list.where((p) => p.currency == 'USD').fold<double>(0, (s, p) => s + p.amount);
        final cop = list.where((p) => p.currency == 'COP').fold<double>(0, (s, p) => s + p.amount);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          duration: const Duration(seconds: 8),
          content: Text('La oficina recibió tu efectivo: ${[if (usd > 0) '\$${usd.toStringAsFixed(2)}', if (cop > 0) 'COP ${cop.toStringAsFixed(0)}'].join(' y ')} (${list.length} cobro${list.length == 1 ? '' : 's'}).'),
        ));
      });
    }
    // Nota: pedir el permiso de cámara aquí (sin que el usuario haya
    // tocado nada) no funciona en iOS/Safari — WebKit exige que el
    // permiso se pida justo dentro de un toque real, si no lo bloquea
    // en silencio sin mostrar ningún aviso. Por eso el permiso se pide
    // recién al entrar al pedido y tocar "Escanear" (ver
    // almacen_pedido_detail_screen.dart), no desde aquí.
  }

  int _lastPending = 0;

  void _onPendingChanged() {
    final now = PendingPedidos.instance.count + PendingActions.instance.count;
    if (now < _lastPending && mounted) _load(); // se enviaron pedidos guardados: se refresca el tablero
    _lastPending = now;
  }

  bool _gateOpen = false;

  void _checkGate() {
    if (!mounted || !_isDespachador || _gateOpen || LiveLocation.instance.sharing) return;
    if (ModalRoute.of(context)?.isCurrent != true) return; // si hay otra pantalla encima, se pide al volver
    _gateOpen = true;
    showDialog<void>(context: context, barrierDismissible: false, builder: (_) => const LiveLocationGateDialog()).then((_) {
      _gateOpen = false;
      _checkGate();
    });
  }

  StreamSubscription<List<CobranzaPago>>? _cobSub;
  StreamSubscription<int>? _verifSub;
  StreamSubscription<List<CobranzaPago>>? _recvSub;
  bool _cobWatching = false;
  Timer? _orderPoll;
  Set<int>? _knownNuevos; // pedidos "nuevo" ya vistos (la primera lectura solo los registra)

  /// Avisa cuando llega un pedido a la cola del rol (oficina: nuevos; almacén: por preparar; despachador: listos para despacho),
  /// en cualquier pantalla donde esté, y deja la lista al día sin recargar.
  Future<void> _pollNewOrders() async {
    try {
      final watched = switch (RoleSession.role) {
        'almacen' => 'aprobado',
        'despachador' => 'listo_despacho',
        _ => 'nuevo',
      };
      final data = await SupabaseService.getRolePedidos();
      if (!mounted) return;
      final nuevos = data.where((p) => p.status == watched).toList();
      final ids = nuevos.map((p) => p.id).toSet();
      final known = _knownNuevos;
      _knownNuevos = ids;
      setState(() => _pedidos = data);
      _loadClaims();
      if (known == null) return;
      final fresh = nuevos.where((p) => !known.contains(p.id)).toList();
      if (fresh.isEmpty) return;
      final first = fresh.first;
      OrderToast.show(
        context,
        title: switch (RoleSession.role) {
          'almacen' => fresh.length > 1 ? '📦 ¡${fresh.length} pedidos por preparar!' : '📦 ¡Pedido por preparar!',
          'despachador' => fresh.length > 1 ? '🚚 ¡${fresh.length} pedidos listos para despacho!' : '🚚 ¡Pedido listo para despacho!',
          _ => fresh.length > 1 ? '📦 ¡${fresh.length} pedidos nuevos!' : '📦 ¡Pedido nuevo!',
        },
        detail: fresh.length > 1
            ? fresh.take(3).map((p) => '#${p.id.toString().padLeft(4, '0')} · ${p.clientName ?? 'Sin cliente'}').join(' · ')
            : '#${first.id.toString().padLeft(4, '0')} · ${first.clientName ?? 'Sin cliente'}',
        accent: Theme.of(context).colorScheme.primary,
        topOffset: 16,
        onOpen: () => _load(),
      );
    } catch (_) {
      // sin red: se vuelve a intentar en la próxima vuelta
    }
  }

  void _onNewVerification(int n) {
    if (!mounted) return;
    CobranzaToast.showText(
      context,
      title: '📋 ¡Verificación de Zelle recibida!',
      detail: n > 1 ? '$n verificaciones esperan que les des entrada.' : 'La persona terminó de verificar los pagos Zelle. Dale entrada para acreditarlos.',
      buttonLabel: 'Revisar y dar entrada',
      accent: Theme.of(context).colorScheme.primary,
      onOpen: () => pushRoleScreen(context, const CobranzaScreen(office: true), route: 'cobranza-oficina'),
    );
  }

  void _onNewCobranzas(List<CobranzaPago> news) {
    if (!mounted) return;
    CobranzaToast.show(
      context,
      news,
      accent: Theme.of(context).colorScheme.primary,
      onOpen: () => pushRoleScreen(context, const CobranzaScreen(office: true), route: 'cobranza-oficina'),
    );
  }

  @override
  void dispose() {
    PendingPedidos.instance.removeListener(_onPendingChanged);
    PendingActions.instance.removeListener(_onPendingChanged);
    LiveLocation.instance.removeListener(_checkGate);
    _orderPoll?.cancel();
    OrderToast.dismiss();
    _cobSub?.cancel();
    _verifSub?.cancel();
    _recvSub?.cancel();
    CobranzaToast.dismiss();
    if (_cobWatching) {
      if (RoleSession.role == 'vendedor') CobranzaWatcher.tick.removeListener(_loadPagos);
      CobranzaWatcher.stop();
    }
    super.dispose();
  }

  Future<void> _loadPagos() async {
    if (RoleSession.role != 'vendedor') return;
    try {
      final l = await SupabaseService.getRoleCobranzas();
      if (mounted) setState(() => _pagos = l);
    } catch (_) {}
  }

  Future<void> _openPedidos() async {
    await pushRoleScreen(context, const RoleBoardScreen(pedidosOnly: true), route: 'pedidos');
    _load();
  }

  /// Tasas del día para el vendedor: Binance (Bs por USDT) y los pesos con que se reciben los pagos.
  Widget _ratesCard(ColorScheme cs) {
    final r = _rates;
    final bs = NumberFormat('#,##0.00', 'es');
    final cop = NumberFormat('#,##0', 'es');
    String ago(DateTime d) {
      final m = DateTime.now().difference(d).inMinutes;
      return m < 1 ? 'ahora' : (m < 60 ? 'hace $m min' : 'hace ${m ~/ 60} h');
    }

    Widget cell(IconData icon, Color color, String label, String value, String sub) => Expanded(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12), border: Border.all(color: const Color(0xFFFFD2A8))),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                MethodIcon(label, icon, size: 15, color: color),
                const SizedBox(width: 4),
                Expanded(child: Text(label, style: TextStyle(fontSize: 11.5, color: cs.onSurface, fontWeight: FontWeight.w700))),
              ]),
              const SizedBox(height: 4),
              FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text(value, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800))),
              if (sub.isNotEmpty) Text(sub, style: TextStyle(fontSize: 10.5, color: cs.onSurfaceVariant)),
            ]),
          ),
        );

    if (RoleSession.role != 'vendedor') return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(children: [
        cell(Icons.currency_bitcoin_rounded, const Color(0xFFF0B90B), 'Tasa Binance', r?.ves == null ? '—' : 'Bs ${bs.format(r!.ves)}',
            r?.vesFetchedAt == null ? 'por USDT' : 'por USDT · ${ago(r!.vesFetchedAt!)}'),
        const SizedBox(width: 8),
        cell(Icons.payments_outlined, const Color(0xFF2563EB), 'Tasa en pesos', r?.cop == null ? '—' : '${cop.format(r!.cop)} COP', 'por dólar, pagos recibidos'),
      ]),
    );
  }

  Widget _homeBody(ColorScheme cs) {
    int count(List<String> st) => _pedidos.where((p) => st.contains(p.status)).length;
    final nuevos = count(['nuevo']), prep = count(['aprobado', 'preparando']), ruta = count(['en_ruta']);
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          _ratesCard(cs),
          Card(
            color: Colors.white,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: const BorderSide(color: Color(0xFFFFD2A8))),
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: _openPedidos,
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Row(children: [
                  Icon(Icons.receipt_long_outlined, color: cs.primary, size: 28),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      const Text('Mis pedidos', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                      const SizedBox(height: 2),
                      Text(
                        _loading ? 'Cargando…' : '${_pedidos.length} pedido${_pedidos.length == 1 ? '' : 's'} · $nuevos recién realizado${nuevos == 1 ? '' : 's'} · $prep en preparación · $ruta en ruta',
                        style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
                      ),
                    ]),
                  ),
                  const Icon(Icons.chevron_right_rounded),
                ]),
              ),
            ),
          ),
          Card(
            color: Colors.white,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: const BorderSide(color: Color(0xFFFFD2A8))),
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: () => showPaymentAccounts(context),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Row(children: [
                  Icon(Icons.account_balance_outlined, color: cs.primary, size: 28),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      const Text('Métodos de pago', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                      const SizedBox(height: 2),
                      Text('Cuentas autorizadas · envíalas por WhatsApp o correo', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
                    ]),
                  ),
                  const Icon(Icons.chevron_right_rounded),
                ]),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _newCobranza() async {
    await pushRoleScreen(context, const RoleCxcScreen(), route: 'cxc');
    _loadPagos();
  }

  Future<void> _loadRates() async {
    try {
      final r = await SupabaseService.getCobranzaRates();
      if (mounted) setState(() => _rates = r);
    } catch (_) {}
  }

  Future<void> _load() async {
    _loadPagos();
    if (RoleSession.role == 'vendedor') _loadRates();
    setState(() => _loading = true);
    final early = RoleSession.takePrefetch(); // ya pedida al iniciar sesión
    if (_isDespachador) {
      final data = early != null ? await early as List<RoleRuta> : await SupabaseService.getRoleRutas();
      if (!mounted) return;
      setState(() {
        _rutas = data;
        _loading = false;
      });
      return;
    }
    final data = early != null ? await early as List<RolePedido> : await SupabaseService.getRolePedidos();
    if (!mounted) return;
    final watched = switch (RoleSession.role) { 'almacen' => 'aprobado', 'despachador' => 'listo_despacho', _ => 'nuevo' };
    _knownNuevos ??= data.where((p) => p.status == watched).map((p) => p.id).toSet();
    setState(() {
      _pedidos = data;
      _loading = false;
    });
    _loadClaims();
  }

  /// Comprobantes de pago de los pedidos de contado sin facturar (el vendedor los adjunta, Oficina los aprueba).
  Map<int, Map<String, dynamic>> _claims = const {};
  Future<void> _loadClaims() async {
    if (RoleSession.role != 'vendedor' && RoleSession.role != 'oficina') return;
    try {
      final c = await SupabaseService.getPedidoPayClaims();
      if (mounted) setState(() => _claims = c);
    } catch (_) {}
  }

  Future<void> _planRuta() async {
    final id = await pushRoleScreen<int>(context, const OficinaPlanRutaScreen(), route: 'plan-ruta');
    if (id != null) {
      await _load();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Ruta #$id creada.')));
    }
  }

  List<({String from, String to, String label})> _actionsFor(String status) => const [];

  Future<void> _advance(RolePedido p, String newStatus) async {
    try {
      await SupabaseService.advanceRolePedido(p.id, newStatus);
      await _load();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Pedido #${p.id} actualizado a "${_statusLabels[newStatus]}"')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('No se pudo actualizar: $e')),
      );
    }
  }

  Future<void> _approve(RolePedido p) async {
    final ok = await showOficinaApproveDialog(context, p);
    if (ok == true) {
      await _load();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Pedido #${p.id} aprobado.')));
    }
  }

  Future<void> _newPedido() async {
    final result = await pushRoleScreen<int>(context, const VendorCreatePedidoScreen(), route: 'nuevo-pedido');
    if (result != null) {
      await _load();
      if (!mounted) return;
      if (result == 0) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Sin internet: el pedido quedó guardado en tu teléfono y se enviará solo al volver la conexión.'),
          duration: Duration(seconds: 6),
        ));
      } else {
        // la orden de pedido se puede descargar o mandar por WhatsApp al cliente
        showSuccessBanner(
          context,
          text: 'Pedido #$result enviado.',
          actionLabel: 'Ver orden',
          duration: const Duration(seconds: 8),
          onAction: () {
            final i = _pedidos.indexWhere((x) => x.id == result);
            if (i >= 0) openPedidoDocument(context, _pedidos[i]);
          },
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return RoleDesktopShell(child: _buildScaffold(context));
  }

  Widget _buildScaffold(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    // En celular los botones no caben en la barra (empujaban "Cerrar sesión" fuera de la pantalla):
    // pasan a una fila deslizable debajo del título y "Cerrar sesión" queda siempre a la vista.
    final narrow = MediaQuery.of(context).size.width < 1000;
    final vendorNarrow = narrow && RoleSession.role == 'vendedor';
    final vendorHome = RoleSession.role == 'vendedor' && !widget.pedidosOnly;
    final buttons = <Widget>[
          if (RoleSession.role == 'vendedor' && !widget.pedidosOnly)
            TextButton.icon(
              icon: const Icon(Icons.receipt_long_outlined, size: 18),
              label: const Text('Pedidos'),
              onPressed: _openPedidos,
            ),
          if (RoleSession.role == 'despachador')
            TextButton.icon(
              icon: const Icon(Icons.history_rounded, size: 18),
              label: const Text('Historial de entregas'),
              onPressed: () => pushRoleScreen(context, const DeliveryHistoryScreen(), route: 'historial-entregas'),
            ),
          if (RoleSession.role == 'vendedor' || RoleSession.role == 'oficina')
            () {
              final btn = TextButton.icon(
                icon: const Icon(Icons.payments_outlined, size: 18),
                label: Text(RoleSession.role == 'vendedor' ? 'Mis cobros' : 'Cuentas por cobrar'),
                onPressed: () => pushRoleScreen(context, CobranzaScreen(office: RoleSession.role == 'oficina' || RoleSession.role == 'admin'), route: 'cobranza'),
              );
              return RoleSession.role == 'oficina' ? CobranzaBadge(child: btn) : btn;
            }(),
          if (RoleSession.role == 'vendedor')
            TextButton.icon(
              icon: const Icon(Icons.receipt_long_outlined, size: 18),
              label: const Text('Mis recibos'),
              onPressed: () => showEntregasRecibos(context),
            ),
          if (RoleSession.role == 'vendedor')
            TextButton.icon(
              icon: const Icon(Icons.payments_outlined, size: 18),
              label: const Text('Efectivo recibido'),
              onPressed: () => pushRoleScreen(context, const MiEfectivoScreen()),
            ),
          if (RoleSession.role == 'vendedor')
            TextButton.icon(
              icon: const Icon(Icons.request_quote_outlined, size: 18),
              label: Text(narrow ? 'Por cobrar' : 'Cuentas por cobrar'),
              onPressed: () => pushRoleScreen(context, const RoleCxcScreen(), route: 'cxc'),
            ),
          if (RoleSession.role == 'vendedor' || RoleSession.role == 'oficina')
            TextButton.icon(
              icon: const Icon(Icons.people_alt_outlined, size: 18),
              label: Text(RoleSession.role == 'vendedor' ? 'Mis clientes' : 'Clientes'),
              onPressed: () => pushRoleScreen(context, const RoleClientsScreen(), route: 'clientes'),
            ),
          if (RoleSession.role == 'vendedor' || RoleSession.role == 'oficina')
            TextButton.icon(
              icon: const Icon(Icons.description_outlined, size: 18),
              label: const Text('Cotizaciones'),
              onPressed: () => pushRoleScreen(context, const RolePresupuestosScreen(), route: 'cotizaciones'),
            ),
          if (RoleSession.role == 'oficina')
            TextButton.icon(
              icon: const Icon(Icons.route_outlined, size: 18),
              label: const Text('Rutas'),
              onPressed: () async {
                await pushRoleScreen(context, const OficinaRutasScreen(), route: 'rutas');
                await _load();
              },
            ),
    ];
    return Scaffold(
      drawer: vendorNarrow && !widget.pedidosOnly
          ? VendorDrawer(
              onPedidos: _openPedidos,
              onNewPedido: _newPedido,
              onNewCobranza: _newCobranza,
              onMisCobros: () => pushRoleScreen(context, const CobranzaScreen(office: false), route: 'mis-cobros'),
              onMisRecibos: () => showEntregasRecibos(context),
              onEfectivo: () => pushRoleScreen(context, const MiEfectivoScreen()),
              onVencidas: () => pushRoleScreen(context, const RoleCxcScreen(initialFilter: 'vencidas'), route: 'vencidas'),
              onNuevoCliente: () => pushRoleScreen(context, const RoleClientFormScreen(), route: 'nuevo-cliente'),
              onClientes: () => pushRoleScreen(context, const RoleClientsScreen(), route: 'clientes'),
              onCatalog: () => pushRoleScreen(context, const VendorCatalogScreen(), route: 'catalogo'),
              onTransit: () => showVendorTransit(context, _pagos),
              onMisMuestras: () => pushRoleScreen(context, const MostrarioPorVendedorScreen(showSellerHeader: false, title: 'Mis Muestras'), route: 'mis-muestras'),
              onCotizaciones: () => pushRoleScreen(context, const RolePresupuestosScreen(), route: 'cotizaciones'),
            )
          : null,
      appBar: AppBar(
        // vendedor: barra blanca (el logo tiene fondo blanco) con menú naranja en recuadro y línea naranja inferior
        backgroundColor: RoleSession.role == 'vendedor' ? Colors.white : null,
        surfaceTintColor: Colors.transparent,
        foregroundColor: RoleSession.role == 'vendedor' ? const Color(0xFFF2600C) : null,
        shape: RoleSession.role == 'vendedor' ? const Border(bottom: BorderSide(color: Color(0xFFF2600C), width: 2.5)) : null,
        leading: vendorNarrow && !widget.pedidosOnly
            ? Builder(builder: (ctx) => Center(
                child: InkWell(
                  borderRadius: BorderRadius.circular(9),
                  onTap: () => Scaffold.of(ctx).openDrawer(),
                  child: Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(border: Border.all(color: const Color(0xFFF2600C), width: 1.5), borderRadius: BorderRadius.circular(9)),
                    child: const Icon(Icons.menu_rounded, color: Color(0xFFF2600C), size: 22),
                  ),
                ),
              ))
            : null,
        title: vendorHome
            ? Image.asset('assets/diservenca_logo.png', height: 30, errorBuilder: (_, __, ___) => Text(RoleSession.companyName, style: const TextStyle(color: Colors.black)))
            : (RoleSession.role == 'almacen' || RoleSession.role == 'despachador') && !widget.pedidosOnly
                // Almacén y Despacho: el logo de Diservenca y, a su lado, el nombre del módulo. Se encoge (FittedBox)
                // para que en celular nunca se monte sobre los íconos de acción (llave de contraseña, salir).
                ? FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Image.asset('assets/diservenca_logo.png', height: 28, errorBuilder: (_, __, ___) => const SizedBox.shrink()),
                      const SizedBox(width: 10),
                      Container(width: 1.5, height: 20, color: const Color(0xFFFFD2A8)),
                      const SizedBox(width: 10),
                      Text(RoleSession.role == 'almacen' ? 'Almacén' : 'Despacho', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15, color: Color(0xFFF2600C))),
                    ]),
                  )
                : Text(widget.pedidosOnly ? 'Pedidos' : (vendorNarrow ? RoleSession.companyName : '${_roleLabels[RoleSession.role] ?? 'Staff'} · ${RoleSession.companyName}'), overflow: TextOverflow.ellipsis),
        // En escritorio el botón de salir ya está en la barra lateral (RoleDesktopShell).
        actions: vendorNarrow
            ? const <Widget>[]
            : narrow
                ? [
                    IconButton(icon: const Icon(Icons.key_rounded), onPressed: () => openChangeMyPassword(context), tooltip: 'Cambiar mi contraseña'),
                    IconButton(icon: const Icon(Icons.logout_rounded), onPressed: RoleSession.logout, tooltip: 'Cerrar sesión'),
                  ]
                : buttons,
        bottom: narrow && !vendorNarrow && buttons.isNotEmpty
            ? PreferredSize(
                preferredSize: const Size.fromHeight(44),
                // en el celular los enlaces se reparten el ancho y se ven completos (antes se cortaban en el borde derecho)
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: Row(children: [
                    for (final b in buttons) Expanded(child: FittedBox(fit: BoxFit.scaleDown, child: b)),
                  ]),
                ),
              )
            : null,
      ),
      // En escritorio, las tarjetas estiradas a todo el ancho se ven muy
      // sueltas/vacías — se limita el ancho del contenido y se centra,
      // igual que hace el panel principal con sus módulos.
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: Column(
            children: [
              if (RoleSession.role == 'vendedor' || RoleSession.role == 'despachador') const OfflineBanner(),
              if (RoleSession.role == 'despachador') const DespachadorSyncBanner(),
              if (RoleSession.role == 'vendedor') const SellerDebtBanner(),
              if (vendorHome)
                VendorHomeHeader(
                  today: VendorToday.of(_pedidos, _pagos),
                  onNewPedido: _newPedido,
                  onNewCobranza: _newCobranza,
                  onCatalog: () => pushRoleScreen(context, const VendorCatalogScreen(), route: 'catalogo'),
                  onSold: () async {
                    await pushRoleScreen(context, const RoleBoardScreen(pedidosOnly: true, todayOnly: true), route: 'pedidos-hoy');
                    _load();
                  },
                  onCollected: () => pushRoleScreen(context, const CobranzaScreen(office: false, initialPeriod: 'hoy'), route: 'cobros-hoy'),
                  onTransit: () => showVendorTransit(context, _pagos),
                ),
              if (!vendorHome && (RoleSession.role == 'vendedor' || RoleSession.role == 'almacen')) _vendorFilters(),
              Expanded(
                child: vendorHome ? _homeBody(cs) : Column(children: [
                  Expanded(child: RefreshIndicator(
        onRefresh: _load,
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : _isDespachador
                ? _buildRutasList(cs)
                : _visible.isEmpty
                ? ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    children: [
                      const SizedBox(height: 120),
                      Center(
                        child: Column(
                          children: [
                            Icon(Icons.inbox_outlined, size: 56, color: cs.outlineVariant),
                            const SizedBox(height: 12),
                            Text((RoleSession.role == 'vendedor' || RoleSession.role == 'almacen') ? 'No hay pedidos en esta vista.' : 'No hay pedidos pendientes para ti.',
                                style: TextStyle(color: cs.onSurfaceVariant)),
                          ],
                        ),
                      ),
                    ],
                  )
                : ListView.builder(
                    physics: const AlwaysScrollableScrollPhysics(), // deslizar hacia abajo siempre refresca
                    padding: const EdgeInsets.all(16),
                    itemCount: _paged.length,
                    itemBuilder: (context, i) {
                      final p = _paged[i];
                      final actions = _actionsFor(p.status);
                      final statusColor = _statusColors[p.status] ?? cs.primary;
                      final isAlmacen = RoleSession.role == 'almacen';
                      final card = Container(
                        margin: const EdgeInsets.only(bottom: 10),
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: cs.surface,
                          borderRadius: BorderRadius.circular(14),
                          border: Border(left: BorderSide(color: statusColor, width: 4)),
                          boxShadow: const [
                            BoxShadow(color: Color(0x0F000000), blurRadius: 4, offset: Offset(0, 1)),
                          ],
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Text('Pedido #${p.id}',
                                      style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
                                ),
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                  decoration: BoxDecoration(
                                    color: statusColor.withAlpha(30),
                                    borderRadius: BorderRadius.circular(20),
                                  ),
                                  child: Text(_statusLabels[p.status] ?? p.status,
                                      style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: statusColor)),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            Text(p.clientName ?? 'Sin cliente', style: const TextStyle(fontSize: 13)),
                            const SizedBox(height: 2),
                            Text(
                              '${p.itemCount} artículo${p.itemCount != 1 ? 's' : ''} · \$${_fmt.format(p.total)}'
                              '${p.sellerName != null ? ' · Vendedor: ${p.sellerName}' : ''}',
                              style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
                            ),
                            if ((p.notes ?? '').isNotEmpty)
  Container(width: double.infinity, margin: const EdgeInsets.only(top: 8), padding: const EdgeInsets.all(8), decoration: BoxDecoration(color: Colors.amber.withAlpha(35), borderRadius: BorderRadius.circular(8)), child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [const Icon(Icons.sticky_note_2_outlined, size: 16), const SizedBox(width: 6), Expanded(child: Text('Nota del vendedor: ${p.notes}', style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)))])),
                            PedidoFavorBanner(pedidoId: p.id, margin: const EdgeInsets.only(top: 8)),
                            if (_claims[p.id] != null)
                              PedidoPayClaimBar(pedidoId: p.id, claim: _claims[p.id]!, onChanged: () async => _loadClaims()),
                            if (actions.isNotEmpty ||
                                (RoleSession.role == 'oficina' &&
                                    ['nuevo', 'aprobado', 'listo_despacho'].contains(p.status))) ...[
                              const SizedBox(height: 10),
                              Align(
                                alignment: Alignment.centerRight,
                                child: Wrap(
                                  spacing: 8,
                                  children: [
                                    if (RoleSession.role == 'oficina' &&
                                        ['nuevo', 'aprobado', 'listo_despacho'].contains(p.status))
                                      OutlinedButton(
                                        onPressed: () async {
                                          final changed = await pushRoleScreen<bool>(
                                              context, OficinaEditPedidoScreen(pedido: p));
                                          if (changed == true) await _load();
                                        },
                                        child: const Text('Editar'),
                                      ),
                                    if (RoleSession.role == 'oficina' && p.status == 'nuevo')
                                      FilledButton(
                                        onPressed: () => _approve(p),
                                        child: const Text('Aprobar'),
                                      ),
                                    for (final a in actions)
                                      FilledButton(
                                        onPressed: () => _advance(p, a.to),
                                        child: Text(a.label),
                                      ),
                                  ],
                                ),
                              ),
                            ],
                            if (!isAlmacen && p.status != 'cancelado' && (RoleSession.role == 'vendedor' || RoleSession.role == 'oficina')) ...[
                              const SizedBox(height: 6),
                              Align(
                                alignment: Alignment.centerRight,
                                child: TextButton.icon(
                                  style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                                  onPressed: () => showPedidoTrackingShare(context, pedidoId: p.id, clientName: p.clientName),
                                  icon: const Icon(Icons.local_shipping_outlined, size: 18),
                                  label: const Text('Compartir seguimiento'),
                                ),
                              ),
                            ],
                            if (isAlmacen) ...[
                              const SizedBox(height: 8),
                              Align(
                                alignment: Alignment.centerRight,
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(p.status == 'aprobado' ? 'Preparar pedido' : (p.status == 'preparando' ? 'Continuar preparando' : 'Ver pedido'), // ya preparado, facturado, en ruta o entregado: solo consulta
                                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: cs.primary)),
                                    Icon(Icons.chevron_right_rounded, size: 18, color: cs.primary),
                                  ],
                                ),
                              ),
                            ],
                          ],
                        ),
                      );
                      if (isAlmacen) {
                        return InkWell(
                          borderRadius: BorderRadius.circular(14),
                          onTap: () async {
                            // Ya preparado (historial): solo consulta.
                            if (p.status != 'aprobado' && p.status != 'preparando') {
                              await showPedidoStatusSheet(context, p);
                              return;
                            }
                            await pushRoleScreen<bool>(context, AlmacenPedidoDetailScreen(pedidoId: p.id, clientName: p.clientName, notes: p.notes));
                            await _load(); // el pedido pudo pasar a "Preparando" o a "Preparado"
                            
                          },
                          child: card,
                        );
                      }
                      if (RoleSession.role == 'vendedor') {
                        return InkWell(
                          borderRadius: BorderRadius.circular(14),
                          onTap: () => showPedidoStatusSheet(context, p),
                          child: card,
                        );
                      }
                      return card;
                    },
                  ),
          )),
                  if (!_isDespachador && !_loading && _visible.isNotEmpty)
                    PagerBar(
                      total: _visible.length,
                      pageSize: _pageSize,
                      page: PagerBar.clampPage(_page, _visible.length, _pageSize),
                      itemsLabel: 'Pedidos',
                      sizes: const [5, 10, 20, 50],
                      endInset: RoleSession.role == 'oficina' && MediaQuery.of(context).size.width < 700 ? 150 : 0, // el botón del vendedor flota encima de la barra de páginas
                      onPageSizeChanged: (v) => setState(() {
                        _pageSize = v;
                        _page = 0;
                      }),
                      onPageChanged: (pg) => setState(() => _page = pg),
                    ),
                  if (_isDespachador && !_loading && _rutas.isNotEmpty)
                    PagerBar(
                      total: _rutas.length,
                      pageSize: _pageSize,
                      page: PagerBar.clampPage(_page, _rutas.length, _pageSize),
                      itemsLabel: 'Rutas',
                      sizes: const [5, 10, 20, 50],
                      onPageSizeChanged: (v) => setState(() {
                        _pageSize = v;
                        _page = 0;
                      }),
                      onPageChanged: (pg) => setState(() => _page = pg),
                    ),
                ]),
              ),
            ],
          ),
        ),
      ),
      floatingActionButton: RoleSession.role == 'vendedor'
          ? (widget.pedidosOnly
              // mismo botón compacto que "Nuevo cliente" en Mis clientes
              ? Theme(
                  data: Theme.of(context).copyWith(
                    floatingActionButtonTheme: Theme.of(context).floatingActionButtonTheme.copyWith(
                          extendedSizeConstraints: const BoxConstraints.tightFor(height: 36),
                          extendedPadding: const EdgeInsetsDirectional.only(start: 12, end: 14),
                          extendedIconLabelSpacing: 6,
                        ),
                  ),
                  // flota justo encima de la barra de páginas para no taparle la flecha en celulares angostos (Android)
                  child: Padding(
                    padding: EdgeInsets.only(bottom: !_loading && _visible.isNotEmpty ? 66 : 0),
                    child: FloatingActionButton.extended(
                      onPressed: _newPedido,
                      icon: const Icon(Icons.add_shopping_cart_rounded, size: 18),
                      label: const Text('Nuevo pedido', style: TextStyle(fontSize: 13)),
                    ),
                  ),
                )
              : null)
          : RoleSession.role == 'oficina'
              ? FloatingActionButton.extended(
                  onPressed: _planRuta,
                  icon: const Icon(Icons.route_outlined),
                  label: const Text('Planificar ruta'),
                )
              : null,
    );
  }

  Widget _buildRutasList(ColorScheme cs) {
    if (_rutas.isEmpty) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          const SizedBox(height: 120),
          Center(
            child: Column(
              children: [
                Icon(Icons.route_outlined, size: 56, color: cs.outlineVariant),
                const SizedBox(height: 12),
                Text('No tienes ninguna ruta asignada todavía.',
                    style: TextStyle(color: cs.onSurfaceVariant)),
              ],
            ),
          ),
        ],
      );
    }
    // Rutas ya iniciadas: se destacan arriba de todo para retomarlas con un toque (en cualquier página).
    final active = _rutas.where((r) => r.inProgress).toList();
    final paged = _pagedRutas;
    return ListView.builder(
      physics: const AlwaysScrollableScrollPhysics(), // deslizar hacia abajo siempre refresca
      padding: const EdgeInsets.all(16),
      itemCount: paged.length + active.length + 1,
      itemBuilder: (context, idx) {
        if (idx == 0) return const Padding(padding: EdgeInsets.only(bottom: 12), child: LiveLocationStatus());
        idx -= 1;
        if (idx < active.length) return _activeRutaBanner(context, cs, active[idx]);
        final i = idx - active.length;
        final r = paged[i];
        final allDone = r.totalParadas > 0 && r.paradasEntregadas == r.totalParadas;
        final color = allDone ? const Color(0xFF10B981) : Theme.of(context).colorScheme.primary;
        return Container(
          margin: const EdgeInsets.only(bottom: 10),
          decoration: BoxDecoration(
            color: cs.surface,
            borderRadius: BorderRadius.circular(14),
            border: Border(left: BorderSide(color: color, width: 4)),
            boxShadow: const [BoxShadow(color: Color(0x0F000000), blurRadius: 4, offset: Offset(0, 1))],
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: () async {
              await pushRoleScreen(context, RutaDetailScreen(rutaId: r.id, zones: r.zones));
              await _load();
              _checkGate();
            },
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Row(
                children: [
                  Icon(Icons.route_outlined, color: color),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(children: [
                          Flexible(
                            child: Text('Ruta ${r.fecha.day}/${r.fecha.month}/${r.fecha.year}',
                                style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
                          ),
                          if (r.inProgress) ...[
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                              decoration: BoxDecoration(color: const Color(0xFFFFF1CC), borderRadius: BorderRadius.circular(10)),
                              child: const Text('EN CURSO', style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: Color(0xFFB45309))),
                            ),
                          ],
                        ]),
                        if ((r.zones ?? '').isNotEmpty) ...[
                          const SizedBox(height: 3),
                          Row(children: [
                            Icon(Icons.place_outlined, size: 14, color: color),
                            const SizedBox(width: 3),
                            Flexible(child: Text(r.zones!, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: color))),
                          ]),
                        ],
                        const SizedBox(height: 2),
                        Text('${r.paradasEntregadas} de ${r.totalParadas} paradas entregadas',
                            style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                      ],
                    ),
                  ),
                  Icon(Icons.chevron_right_rounded, color: cs.onSurfaceVariant),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  /// Aviso en el inicio del despachador: la ruta que ya arrancó, con su avance y acceso directo.
  Widget _activeRutaBanner(BuildContext context, ColorScheme cs, RoleRuta r) {
    const amber = Color(0xFFF59E0B);
    final progress = r.totalParadas == 0 ? 0.0 : r.paradasEntregadas / r.totalParadas;
    final left = r.totalParadas - r.paradasEntregadas;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF8E6),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: amber, width: 1.5),
        boxShadow: const [BoxShadow(color: Color(0x22F59E0B), blurRadius: 10, offset: Offset(0, 3))],
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () async {
          await pushRoleScreen(context, RutaDetailScreen(rutaId: r.id, zones: r.zones));
          await _load();
        },
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              const Icon(Icons.local_shipping_rounded, color: amber, size: 26),
              const SizedBox(width: 10),
              const Expanded(
                child: Text('Ruta de entregas en curso', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16, color: Color(0xFF92400E))),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                decoration: BoxDecoration(color: amber, borderRadius: BorderRadius.circular(10)),
                child: const Text('EN CURSO', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: Colors.white)),
              ),
            ]),
            const SizedBox(height: 6),
            Text(
              'Ruta ${r.fecha.day}/${r.fecha.month}/${r.fecha.year}${(r.zones ?? '').isEmpty ? '' : ' · ${r.zones}'}',
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
            ),
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: LinearProgressIndicator(value: progress, minHeight: 8, backgroundColor: const Color(0xFFFDE7B0), color: const Color(0xFF10B981)),
            ),
            const SizedBox(height: 6),
            Text(
              '${r.paradasEntregadas} de ${r.totalParadas} paradas entregadas · ${left == 1 ? 'falta 1' : 'faltan $left'}',
              style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
            ),
            const SizedBox(height: 10),
            const LiveLocationStatus(),
            const SizedBox(height: 10),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton.icon(
                style: FilledButton.styleFrom(backgroundColor: amber, foregroundColor: Colors.white),
                onPressed: () async {
                  await pushRoleScreen(context, RutaDetailScreen(rutaId: r.id, zones: r.zones));
                  await _load();
                },
                icon: const Icon(Icons.play_arrow_rounded),
                label: const Text('Continuar ruta'),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}
