import '../widgets/method_icon.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'dart:typed_data';
import '../services/cobranza_watcher.dart';
import 'package:printing/printing.dart';
import '../utils/cobranza_list_export.dart';
import '../utils/document_email.dart';
import '../utils/file_download.dart';
import '../utils/open_pedido_document.dart';
import '../utils/notification_helper.dart';
import '../utils/whatsapp_pdf.dart';
import '../services/dashboard_access.dart';
import '../services/role_session.dart';
import 'package:provider/provider.dart';
import '../providers/currency_provider.dart';
import '../utils/cobranza_receipt_pdf.dart';
import '../widgets/cobranza_receipt_buttons.dart';
import '../widgets/change_pago_rate_dialog.dart';
import '../widgets/advance_payment.dart';
import '../widgets/app_bar_action.dart';
import 'mi_resumen_screen.dart';
import '../widgets/collapsible_header.dart';
import 'mi_efectivo_screen.dart';
import 'role_cxc_screen.dart';
import '../widgets/role_sidebar_shell.dart' show pushRoleScreen;
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../models/cobranza.dart';
import '../models/cuenta_por_cobrar.dart';
import '../models/payment_setup.dart';
import '../services/supabase_service.dart';
import '../widgets/cash_delivery.dart';
import '../widgets/pager_bar.dart';
import '../widgets/search_field_box.dart';
import 'petty_cash_screen.dart';
import '../widgets/product_gallery.dart';
import '../widgets/zelle_verify_panel.dart';
import 'cobranza_register_screen.dart';

/// Cobranza. Vendedor: sus cobros (qué tiene en tránsito, qué espera confirmación).
/// Oficina / administrador: pagos por confirmar, efectivo en tránsito por vendedor
/// (con la recepción de la entrega: cuenta, compara y aprueba) e historial.
class CobranzaScreen extends StatefulWidget {
  final bool office;
  final VoidCallback? onBack; // embebida en otra pantalla (con su barra lateral)
  /// 'por_confirmar': solo esa bandeja, sin barra superior (se usa dentro de Bancos).
  final String? section;
  /// 'hoy' | 'semana' | 'mes': abre la lista ya filtrada a ese período.
  final String? initialPeriod;
  /// Vendedor: abre con este texto en el buscador (p. ej. el N° de pedido) y en la vista indicada (0 Resumen · 1 Por factura · 2 Movimientos).
  final String? initialQuery;
  final int? initialView;
  const CobranzaScreen({super.key, required this.office, this.onBack, this.section, this.initialPeriod, this.initialQuery, this.initialView});

  @override
  State<CobranzaScreen> createState() => _CobranzaScreenState();
}

class _CobranzaScreenState extends State<CobranzaScreen> with SingleTickerProviderStateMixin {
  List<CobranzaPago> _all = [];
  List<ZelleSession> _zelleSessions = []; // enlaces de verificación de Zelle (solo Oficina)
  Map<int, String> _zelleMarks = {}; // decisión de la otra persona por pago: verificado | no_encontrado
  bool _loading = true;
  String? _error;
  final _qCtrl = TextEditingController(); // buscador de los cobros pendientes
  final Set<int> _openCards = {}; // tarjetas del vendedor desplegadas
  final Set<int> _sel = {}; // cobros marcados en la tabla de Por confirmar (para confirmarlos en lote)
  Map<int, List<String>> _warns = {}; // avisos de posible pago duplicado por cobro (solo Oficina / Cobranza)
  List<Map<String, dynamic>> _pedidoClaims = []; // comprobantes de pedidos de contado sin facturar, pendientes (solo Oficina / admin)
  List<Map<String, dynamic>> _pedidoClaimsFacturados = []; // caso anómalo: se facturó sin aprobar el comprobante (ya no se puede aprobar aquí; hay que abonar en Cuentas x Cobrar)
  bool _facturadosExpanded = true; // encoger/expandir el aviso de "Facturados sin aprobar el pago"
  final Set<int> _cobrandoClaim = {}; // pedido_id con el botón Cobrar en progreso (evita doble tap)
  late final TabController _tabs = TabController(length: widget.office ? 2 : 4, initialIndex: widget.office ? 0 : 3, vsync: this);
  static final _date = DateFormat('dd/MM/yyyy HH:mm');
  int _vView = 2; // vendedor: 0 Resumen · 1 Por factura · 2 Movimientos (la lista de siempre)
  int _pageSize = 5; // siempre abre en 5
  final Map<String, int> _pageOf = {}; // página actual de cada pestaña
  // filtros de las pestañas Aprobados y Todos
  final _fClient = TextEditingController();
  int? _fSeller;
  DateTimeRange? _fRange;
  String? _fMethod; // método de pago (Zelle, Binance…)
  String? _fAccount; // cuenta a la que se pagó
  bool _fMismatch = false; // solo cobros cuyo monto no coincide con el comprobante
  String _fSortBy = 'fecha'; // fecha | monto | cliente
  bool _fAsc = false; // ascendente (viejo→nuevo, menor→mayor, A→Z) o descendente

  @override
  void initState() {
    super.initState();
    if (widget.initialPeriod != null) _fRange = _rangeFor(widget.initialPeriod!);
    if (widget.initialQuery != null) _qCtrl.text = widget.initialQuery!;
    if (widget.initialView != null) _vView = widget.initialView!;
    _load();
    // cuando entra, se confirma o se rechaza un pago (aquí o en otra cuenta), la lista se actualiza sola
    CobranzaWatcher.tick.addListener(_onTick);
  }

  void _onTick() {
    if (mounted) _load(silent: true);
  }

  @override
  void dispose() {
    CobranzaWatcher.tick.removeListener(_onTick);
    _tabs.dispose();
    _fClient.dispose();
    _qCtrl.dispose();
    super.dispose();
  }

  Future<void> _load({bool silent = false}) async {
    // en la recarga automática no se muestra el indicador de carga (la lista no parpadea)
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      // el estado de la verificación de Zelle sale a la vez que la lista (cada viaje al servidor cuesta ~0,4 s)
      final zelleF = widget.office
          ? SupabaseService.zelleVerificationState().then<Map<String, dynamic>?>((v) => v).catchError((_) => null)
          : Future<Map<String, dynamic>?>.value(null);
      final warnF = widget.office ? SupabaseService.getCobranzaPagoWarnings().catchError((_) => <int, List<String>>{}) : Future<Map<int, List<String>>>.value(<int, List<String>>{});
      final claimsF = widget.office ? SupabaseService.getPedidoPayClaims().catchError((_) => <int, Map<String, dynamic>>{}) : Future<Map<int, Map<String, dynamic>>>.value(const {});
      final data = await SupabaseService.getRoleCobranzas();
      final z = await zelleF;
      final warns = await warnF;
      final claims = await claimsF;
      if (!mounted) return;
      setState(() {
        _all = data;
        _warns = warns;
        _pedidoClaims = [for (final c in claims.values) if (c['status'] == 'pendiente' && c['invoiced'] != true) c];
        // caso que no debería pasar (se bloqueó al facturar), pero si quedó alguno viejo así, que no quede escondido.
        // una vez que su cuenta por cobrar queda "pagado" (se cobró a mano o con el botón Cobrar), ya no hace falta seguir avisando.
        // si falta la cuenta por cobrar (cxc_status null) se avisa igual aunque el comprobante ya esté aprobado: ahí el
        // problema no es el comprobante, es que el dinero de esa venta no quedó registrado en ningún lado.
        _pedidoClaimsFacturados = [
          for (final c in claims.values)
            if (c['payment_type'] == 'contado' &&
                c['invoiced'] == true &&
                (c['cxc_status'] == null || (c['status'] == 'pendiente' && c['cxc_status'] != 'pagado')))
              c
        ];
        if (z != null) {
          _zelleSessions = [for (final s in (z['sessions'] as List? ?? const [])) ZelleSession.fromJson(Map<String, dynamic>.from(s as Map))];
          _zelleMarks = {for (final e in ((z['marks'] as Map?) ?? const {}).entries) int.parse('${e.key}'): '${e.value}'};
        }
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  /// Cobros de la pestaña que se está viendo (con los filtros aplicados) y su título, para imprimir / exportar / enviar.
  ({List<CobranzaPago> list, String title, String filters})? _outputData() {
    final porConfirmar = _by({'por_confirmar'});
    final transit = _by({'en_transito'});
    final approved = _by({'recibido', 'confirmado'});
    final rejected = _by({'rechazado'});
    final i = _tabs.index;
    List<CobranzaPago> list;
    String title;
    var filtered = false;
    if (widget.office) {
      switch (i) {
        case 0:
          list = porConfirmar;
          title = 'Cobranza · Por confirmar';
        case 1:
          list = transit;
          title = 'Cobranza · En tránsito';
        case 2:
          list = _applyFilters(approved);
          title = 'Cobranza · Aprobados';
          filtered = true;
        default:
          list = _applyFilters(_all);
          title = 'Cobranza · Todos';
          filtered = true;
      }
    } else {
      switch (i) {
        case 0:
          list = [...transit, ...porConfirmar];
          title = 'Mis cobros · Pendientes';
        case 1:
          list = _applyFilters(approved);
          title = 'Mis cobros · Aprobados';
          filtered = true;
        case 2:
          list = _applyFilters(rejected);
          title = 'Mis cobros · Rechazados';
          filtered = true;
        default:
          list = _applyFilters(_all);
          title = 'Mis cobros · Todos';
          filtered = true;
      }
    }
    if (list.isEmpty) {
      NotificationHelper.showInfo(context, message: 'No hay cobros para mostrar');
      return null;
    }
    final fmt = DateFormat('dd/MM/yyyy');
    final parts = <String>[
      if (filtered && _fClient.text.trim().isNotEmpty) 'cliente "${_fClient.text.trim()}"',
      if (filtered && _fSeller != null) 'vendedor ${_all.where((p) => p.sellerId == _fSeller).map((p) => p.sellerName).firstOrNull ?? ''}',
      if (filtered && _fRange != null) 'del ${fmt.format(_fRange!.start)} al ${fmt.format(_fRange!.end)}',
    ];
    return (list: list, title: title, filters: parts.join(' · '));
  }

  Future<Uint8List> _pdfBytes(({List<CobranzaPago> list, String title, String filters}) d, {bool summary = false}) {
    final cp = Provider.of<CurrencyProvider>(context, listen: false);
    return buildCobranzaListPdf(list: d.list, title: d.title, company: cp.companyName, rif: cp.companyRif, logoUrl: cp.companyLogoUrl, filtersSummary: d.filters, summary: summary);
  }

  Future<void> _printList({bool summary = false}) async {
    final d = _outputData();
    if (d == null) return;
    try {
      final bytes = await _pdfBytes(d, summary: summary);
      await Printing.layoutPdf(name: 'cobranza.pdf', onLayout: (_) async => bytes);
    } catch (e) {
      if (mounted) NotificationHelper.showInfo(context, message: 'No se pudo preparar la impresión: $e');
    }
  }

  Future<void> _exportList(String kind) async {
    final d = _outputData();
    if (d == null) return;
    final stamp = DateFormat('yyyyMMdd_HHmm').format(DateTime.now());
    try {
      switch (kind) {
        case 'pdf':
          await saveBytes(await _pdfBytes(d), 'cobranza_$stamp.pdf', 'application/pdf');
        case 'resumen':
          await saveBytes(await _pdfBytes(d, summary: true), 'mi_resumen_cobros_$stamp.pdf', 'application/pdf');
        case 'xlsx':
          final bytes = cobranzaXlsxBytes(d.list, title: d.title, filters: d.filters);
          if (bytes != null) await saveBytes(bytes, 'cobranza_$stamp.xlsx', 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet');
        case 'csv':
          await saveBytes(cobranzaCsvBytes(d.list), 'cobranza_$stamp.csv', 'text/csv');
      }
    } catch (e) {
      if (mounted) NotificationHelper.showInfo(context, message: 'No se pudo exportar: $e');
    }
  }

  Future<void> _emailList() async {
    final d = _outputData();
    if (d == null) return;
    final pdf = _pdfBytes(d)..ignore(); // se va armando mientras se escribe el correo
    await showEmailPdf(
      context,
      docTitle: d.title,
      pdf: pdf,
      filename: 'cobranza.pdf',
      summary: [
        ['Cobros', '${d.list.length}'],
        if (d.filters.isNotEmpty) ['Filtros', d.filters],
      ],
    );
  }

  Future<void> _whatsappList() async {
    final d = _outputData();
    if (d == null) return;
    try {
      final bytes = await _pdfBytes(d);
      if (!mounted) return;
      await shareWhatsAppPdf(context, bytes: bytes, filename: 'cobranza.pdf', message: d.title);
    } catch (e) {
      if (mounted) NotificationHelper.showInfo(context, message: 'No se pudo preparar el PDF: $e');
    }
  }

  List<CobranzaPago> _applyFilters(List<CobranzaPago> list) {
    final q = _fClient.text.trim().toLowerCase();
    return list.where((p) {
      if (q.isNotEmpty && !p.clientName.toLowerCase().contains(q)) return false;
      if (_fSeller != null && p.sellerId != _fSeller) return false;
      if (_fRange != null) {
        final d = DateTime(p.createdAt.year, p.createdAt.month, p.createdAt.day);
        final from = DateTime(_fRange!.start.year, _fRange!.start.month, _fRange!.start.day);
        final to = DateTime(_fRange!.end.year, _fRange!.end.month, _fRange!.end.day);
        if (d.isBefore(from) || d.isAfter(to)) return false;
      }
      if (_fMethod != null && p.methodLabel != _fMethod) return false;
      if (_fAccount != null && p.accountLabel != _fAccount) return false;
      if (_fMismatch && !p.mismatch) return false;
      return true;
    }).toList()
      ..sort((a, b) {
        final c = switch (_fSortBy) {
          'monto' => a.amountUsd.compareTo(b.amountUsd),
          'cliente' => '${a.clientName}'.toLowerCase().compareTo('${b.clientName}'.toLowerCase()),
          _ => a.createdAt.compareTo(b.createdAt),
        };
        return _fAsc ? c : -c;
      });
  }

  StateSetter? _sheetSet; // hoja inferior de resumen y filtros, si está abierta

  void _up(VoidCallback f) {
    setState(f);
    _sheetSet?.call(() {});
  }

  bool get _hasFilters => _fClient.text.trim().isNotEmpty || _fSeller != null || _fRange != null || _fMethod != null || _fAccount != null || _fMismatch;

  static bool _sameDay(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;

  DateTimeRange _rangeFor(String k) {
    final n = DateTime.now();
    final t = DateTime(n.year, n.month, n.day);
    return switch (k) {
      'hoy' => DateTimeRange(start: t, end: t),
      'semana' => DateTimeRange(start: t.subtract(Duration(days: t.weekday - 1)), end: t),
      _ => DateTimeRange(start: DateTime(t.year, t.month, 1), end: t),
    };
  }

  /// Período rápido activo (hoy, semana o mes) según el rango elegido; null si es otro.
  String? get _periodKey {
    final r = _fRange;
    if (r == null) return null;
    for (final k in const ['hoy', 'semana', 'mes']) {
      final x = _rangeFor(k);
      if (_sameDay(r.start, x.start) && _sameDay(r.end, x.end)) return k;
    }
    return null;
  }

  void _setPeriod(String k) {
    _up(() {
      _fRange = _periodKey == k ? null : _rangeFor(k);
      _pageOf.clear();
    });
    if (_fRange != null) _loadRange(_fRange!);
  }

  Future<void> _pickRange() async {
    final now = DateTime.now();
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(now.year - 3),
      lastDate: DateTime(now.year + 1),
      initialDateRange: _fRange,
      locale: const Locale('es'),
    );
    if (picked != null) {
      _up(() {
        _fRange = picked;
        _pageOf.clear();
      });
      _loadRange(picked);
    }
  }

  /// get_role_cobranzas() (la que llena _all) solo trae las 800 cobranzas más recientes -- si hay más de 800
  /// desde el inicio del rango elegido, lo más viejo del rango ni siquiera llega a la app. Esto trae ese rango
  /// completo aparte (sin ese límite) y lo mezcla con lo ya cargado, para que el filtro de fecha no se quede corto.
  Future<void> _loadRange(DateTimeRange r) async {
    try {
      final rows = await SupabaseService.getRoleCobranzasRange(from: r.start, to: r.end);
      if (!mounted || _fRange != r) return;
      final byId = {for (final p in _all) p.id: p};
      for (final p in rows) {
        byId[p.id] = p;
      }
      _up(() => _all = byId.values.toList());
    } catch (_) {
      // si falla, se sigue mostrando lo que ya había en _all (puede quedar incompleto para fechas viejas)
    }
  }

  /// Barra de filtros (cliente, vendedor y rango de fechas) de las pestañas Aprobados y Todos.
  Widget _filterBar(List<CobranzaPago> source, {bool embedded = false}) {
    final cs = Theme.of(context).colorScheme;
    final methods = (<String>{for (final p in source) p.methodLabel}.toList()..sort());
    final accounts = (<String>{for (final p in source) if ((p.accountLabel ?? '').isNotEmpty) p.accountLabel!}.toList()..sort());
    final sellers = <int, String>{};
    for (final p in source) {
      if (p.sellerId != null) sellers[p.sellerId!] = p.sellerName ?? 'Vendedor ${p.sellerId}';
    }
    final fmt = DateFormat('dd/MM/yy');
    return Padding(
      padding: embedded ? const EdgeInsets.only(bottom: 12) : const EdgeInsets.fromLTRB(16, 10, 16, 0),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (embedded)
            SizedBox(
              width: 260,
              child: SearchFieldBox(
                controller: _qCtrl,
                hintText: 'Buscar por cliente, vendedor, referencia, pedido o monto…',
                onChanged: (_) => _up(() => _pageOf.clear()),
              ),
            ),
          for (final p in const [('hoy', 'Hoy'), ('semana', 'Esta semana')])
            ChoiceChip(label: Text(p.$2), selected: _periodKey == p.$1, visualDensity: VisualDensity.compact, onSelected: (_) => _setPeriod(p.$1)),
          OutlinedButton.icon(
            onPressed: _pickRange,
            icon: const Icon(Icons.date_range_rounded, size: 18),
            label: Text(_fRange == null ? 'Fechas' : (_sameDay(_fRange!.start, _fRange!.end) ? fmt.format(_fRange!.start) : '${fmt.format(_fRange!.start)} – ${fmt.format(_fRange!.end)}')),
          ),
          if (!embedded)
          SizedBox(
            width: 220,
            child: TextField(
              controller: _fClient,
              onChanged: (_) => _up(() => _pageOf.clear()),
              decoration: InputDecoration(
                isDense: true,
                prefixIcon: const Icon(Icons.search_rounded, size: 18),
                hintText: 'Cliente',
                border: const OutlineInputBorder(),
                suffixIcon: _fClient.text.isEmpty
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.close_rounded, size: 16),
                        onPressed: () => _up(() {
                          _fClient.clear();
                          _pageOf.clear();
                        }),
                      ),
              ),
            ),
          ),
          if (widget.office)
            SizedBox(
              width: 200,
              child: DropdownButtonFormField<int?>(
                key: ValueKey(_fSeller),
                initialValue: _fSeller,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Vendedor', isDense: true, border: OutlineInputBorder()),
                items: [
                  const DropdownMenuItem<int?>(value: null, child: Text('Todos')),
                  for (final e in sellers.entries) DropdownMenuItem<int?>(value: e.key, child: Text(e.value, overflow: TextOverflow.ellipsis)),
                ],
                onChanged: (v) => _up(() {
                  _fSeller = v;
                  _pageOf.clear();
                }),
              ),
            ),
          if (methods.isNotEmpty)
            SizedBox(
              width: 190,
              child: DropdownButtonFormField<String?>(
                key: ValueKey('m$_fMethod'),
                initialValue: _fMethod,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Método de pago', isDense: true, border: OutlineInputBorder()),
                items: [
                  const DropdownMenuItem<String?>(value: null, child: Text('Todos')),
                  for (final m in methods) DropdownMenuItem<String?>(value: m, child: Text(m, overflow: TextOverflow.ellipsis)),
                ],
                onChanged: (v) => _up(() {
                  _fMethod = v;
                  _pageOf.clear();
                }),
              ),
            ),
          if (accounts.length > 1)
            SizedBox(
              width: 210,
              child: DropdownButtonFormField<String?>(
                key: ValueKey('a$_fAccount'),
                initialValue: _fAccount,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Cuenta destino', isDense: true, border: OutlineInputBorder()),
                items: [
                  const DropdownMenuItem<String?>(value: null, child: Text('Todas')),
                  for (final a in accounts) DropdownMenuItem<String?>(value: a, child: Text(a, overflow: TextOverflow.ellipsis)),
                ],
                onChanged: (v) => _up(() {
                  _fAccount = v;
                  _pageOf.clear();
                }),
              ),
            ),
          FilterChip(
            label: const Text('Monto distinto al comprobante'),
            selected: _fMismatch,
            visualDensity: VisualDensity.compact,
            onSelected: (v) => _up(() {
              _fMismatch = v;
              _pageOf.clear();
            }),
          ),
          if (_hasFilters || _fSortBy != 'fecha' || _fAsc)
            TextButton.icon(
              onPressed: () => _up(() {
                _fClient.clear();
                _fSeller = null;
                _fRange = null;
                _fMethod = null;
                _fAccount = null;
                _fMismatch = false;
                _fSortBy = 'fecha';
                _fAsc = false;
                _pageOf.clear();
              }),
              icon: Icon(Icons.filter_alt_off_rounded, size: 18, color: cs.error),
              label: Text('Quitar filtros', style: TextStyle(color: cs.error)),
            ),
        ],
      ),
    );
  }

  _Tot _calc(List<CobranzaPago> items) {
    double usd(Iterable<CobranzaPago> l) => l.fold(0.0, (s, p) => s + p.amountUsd);
    final aprob = items.where((p) => p.status == 'recibido' || p.status == 'confirmado').toList();
    final pend = items.where((p) => p.status == 'en_transito' || p.status == 'por_confirmar').toList();
    final rech = items.where((p) => p.status == 'rechazado').toList();
    final byCur = <String, double>{};
    for (final p in [...aprob, ...pend]) {
      byCur[p.currency] = (byCur[p.currency] ?? 0) + p.amount;
    }
    return _Tot(aprob: usd(aprob), pend: usd(pend), rech: usd(rech), nAprob: aprob.length, nPend: pend.length, nRech: rech.length, byCur: byCur);
  }

  /// Vendedor: tablero con lo importante (confirmado hoy y del mes, por confirmar y en tránsito). Cada tarjeta abre la lista ya filtrada.
  Widget _vendorBoard() {
    final cs = Theme.of(context).colorScheme;
    final n = DateTime.now();
    final today = DateTime(n.year, n.month, n.day);
    bool conf(CobranzaPago p) => p.status == 'recibido' || p.status == 'confirmado';
    double usd(Iterable<CobranzaPago> l) => l.fold(0.0, (s, p) => s + p.amountUsd);
    final hoy = _all.where((p) => conf(p) && _sameDay(p.createdAt, today)).toList();
    final mes = _all.where((p) => conf(p) && p.createdAt.year == n.year && p.createdAt.month == n.month).toList();
    final porConf = _all.where((p) => p.status == 'por_confirmar').toList();
    final transito = _all.where((p) => p.status == 'en_transito').toList();
    Widget card(String t, List<CobranzaPago> l, Color c, VoidCallback onTap) => InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(12),
          child: Container(
            width: 150,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            decoration: BoxDecoration(color: c.withAlpha(22), borderRadius: BorderRadius.circular(12), border: Border.all(color: c.withAlpha(80))),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Text(t, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: cs.onSurfaceVariant)),
              const SizedBox(height: 2),
              FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text(fmtMoney(usd(l), 'USD'), style: TextStyle(fontSize: 17, fontWeight: FontWeight.w900, color: c))),
              Text('${l.length} ${l.length == 1 ? 'cobro' : 'cobros'}', style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
            ]),
          ),
        );
    // al tocar una tarjeta: se va a Movimientos con el estado y el período que corresponden
    void abrir({required int tab, DateTimeRange? range}) => _up(() {
          _vView = 2;
          _fRange = range;
          _fMethod = null;
          _fAccount = null;
          _fMismatch = false;
          _pageOf.clear();
          _tabs.animateTo(tab);
        });
    return SizedBox(
      height: 84,
      child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.fromLTRB(12, 8, 12, 2), children: [
        card('Confirmado hoy', hoy, Colors.green.shade700, () => abrir(tab: 1, range: DateTimeRange(start: today, end: today))),
        const SizedBox(width: 8),
        card('Confirmado del mes', mes, Colors.green.shade700, () => abrir(tab: 1, range: DateTimeRange(start: DateTime(n.year, n.month, 1), end: today))),
        const SizedBox(width: 8),
        card('Por confirmar', porConf, Colors.orange.shade800, () => abrir(tab: 0)),
        const SizedBox(width: 8),
        card('En tránsito', transito, cs.primary, () => abrir(tab: 0)),
      ]),
    );
  }

  /// Línea que queda cuando el tablero está recogido: lo confirmado hoy, lo por confirmar y lo que está en tránsito.
  String _boardSummary() {
    final n = DateTime.now();
    final today = DateTime(n.year, n.month, n.day);
    double usd(Iterable<CobranzaPago> l) => l.fold(0.0, (s, p) => s + p.amountUsd);
    final hoy = _all.where((p) => (p.status == 'recibido' || p.status == 'confirmado') && _sameDay(p.createdAt, today));
    final porConf = _all.where((p) => p.status == 'por_confirmar');
    final transito = _all.where((p) => p.status == 'en_transito');
    return 'Hoy ${fmtMoney(usd(hoy), 'USD')} · Por confirmar ${fmtMoney(usd(porConf), 'USD')} · En tránsito ${fmtMoney(usd(transito), 'USD')}';
  }

  /// Vendedor: Resumen · Por factura · Movimientos. Los filtros de arriba valen para las tres.
  Widget _vendorViews() => Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
        child: SizedBox(
          width: double.infinity,
          child: SegmentedButton<int>(
            showSelectedIcon: false,
            style: const ButtonStyle(visualDensity: VisualDensity.compact),
            segments: const [
              ButtonSegment(value: 0, label: Text('Resumen')),
              ButtonSegment(value: 1, label: Text('Por factura')),
              ButtonSegment(value: 2, label: Text('Movimientos')),
            ],
            selected: {_vView},
            onSelectionChanged: (v) => setState(() => _vView = v.first),
          ),
        ),
      );

  /// Vendedor: período rápido y pestañas de estado en dos filas finas; el resto de los filtros va en la hoja inferior.
  Widget _vendorHeader(int pend, int aprob, int rech, int all, List<List<CobranzaPago>> srcs) {
    final tabs = [('Pendientes', pend), ('Aprobados', aprob), ('Rechazados', rech), ('Todos', all)];
    InputDecoration dec(String l) => InputDecoration(labelText: l, isDense: true, border: const OutlineInputBorder(), contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9));
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      child: AnimatedBuilder(
        animation: _tabs,
        builder: (_, __) => SizedBox(height: 44, child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Expanded(
            flex: 12,
            child: TextField(
              controller: _qCtrl,
              style: const TextStyle(fontSize: 13),
              expands: true,
              maxLines: null,
              minLines: null,
              textAlignVertical: TextAlignVertical.center,
              onChanged: (_) => setState(() => _pageOf.clear()),
              decoration: InputDecoration(
                isDense: true,
                border: const OutlineInputBorder(),
                contentPadding: const EdgeInsets.symmetric(horizontal: 10),
                hintText: 'Cliente o N° factura',
                hintStyle: TextStyle(fontSize: 12.5, color: Theme.of(context).colorScheme.onSurfaceVariant),
                prefixIcon: const Icon(Icons.search_rounded, size: 18),
                prefixIconConstraints: const BoxConstraints(minWidth: 30),
                suffixIcon: _qCtrl.text.isEmpty
                    ? null
                    : GestureDetector(
                        onTap: () => setState(() {
                          _qCtrl.clear();
                          _pageOf.clear();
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
                child: DropdownButton<int>(
                  value: _tabs.index,
                  isExpanded: true,
                  isDense: true,
                  style: TextStyle(fontSize: 13, color: Theme.of(context).colorScheme.onSurface),
                  items: [for (var i = 0; i < tabs.length; i++) DropdownMenuItem(value: i, child: Text('${tabs[i].$1} ${tabs[i].$2}', overflow: TextOverflow.ellipsis))],
                  onChanged: (v) {
                    if (v != null) _tabs.animateTo(v);
                  },
                ),
              ),
            ),
          ),
          const SizedBox(width: 6),
          Badge(
            isLabelVisible: _hasFilters || _fSortBy != 'fecha' || _fAsc,
            smallSize: 9,
            child: IconButton.outlined(tooltip: 'Filtros', onPressed: () => _openSummarySheet(srcs), icon: const Icon(Icons.tune_rounded)),
          ),
        ])),
      ),
    );
  }

  List<Widget> _vendorActions() => [
        appBarAction(context, icon: Icons.payments_outlined, label: 'Efectivo recibido', tooltip: 'Mis cobros en efectivo y en qué estado está cada uno', onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const MiEfectivoScreen()))),
        appBarMenu<String>(
          context,
          tooltip: 'Imprimir, exportar o enviar',
          icon: Icons.ios_share_outlined,
          label: 'Exportar',
          onSelected: (v) {
            switch (v) {
              case 'print':
                _printList(summary: _vView != 2);
              case 'email':
                _emailList();
              case 'wa':
                _whatsappList();
              default:
                _exportList(v == 'pdf' && _vView != 2 ? 'resumen' : v);
            }
          },
          itemBuilder: (_) => const [
            PopupMenuItem(value: 'print', child: ListTile(leading: Icon(Icons.print_rounded), title: Text('Imprimir'), dense: true, contentPadding: EdgeInsets.zero)),
            PopupMenuItem(value: 'pdf', child: ListTile(leading: Icon(Icons.picture_as_pdf_outlined), title: Text('Descargar PDF'), dense: true, contentPadding: EdgeInsets.zero)),
            PopupMenuItem(value: 'resumen', child: ListTile(leading: Icon(Icons.picture_as_pdf_outlined), title: Text('Mi resumen en PDF'), dense: true, contentPadding: EdgeInsets.zero)),
            PopupMenuItem(value: 'xlsx', child: ListTile(leading: Icon(Icons.table_chart_outlined), title: Text('Exportar a Excel'), dense: true, contentPadding: EdgeInsets.zero)),
            PopupMenuItem(value: 'csv', child: ListTile(leading: Icon(Icons.description_outlined), title: Text('Exportar a CSV'), dense: true, contentPadding: EdgeInsets.zero)),
            PopupMenuItem(value: 'email', child: ListTile(leading: Icon(Icons.mail_outline_rounded), title: Text('Enviar por correo'), dense: true, contentPadding: EdgeInsets.zero)),
            PopupMenuItem(value: 'wa', child: ListTile(leading: Icon(Icons.chat_outlined), title: Text('Enviar por WhatsApp'), dense: true, contentPadding: EdgeInsets.zero)),
          ],
        ),
      ];

  /// Lista de una pestaña del vendedor (con la búsqueda y los filtros aplicados).
  Widget _vList(List<CobranzaPago> source, String emptyText, String key) {
    final filtered = _hasFilters || _qCtrl.text.trim().isNotEmpty;
    return _list(_sq(_applyFilters(source)), filtered && source.isNotEmpty ? 'Ningún cobro coincide con la búsqueda o los filtros.' : emptyText, pageKey: key);
  }

  /// Suma (en dólares) de los cobros que se ven con los filtros puestos; va a la derecha de la paginación.
  Widget _sumLabel(List<CobranzaPago> items) {
    final cs = Theme.of(context).colorScheme;
    final t = _calc(items);
    final onlyRej = t.nAprob + t.nPend == 0 && t.nRech > 0;
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.end, children: [
      Text(onlyRej ? 'Rechazado' : 'Total', style: TextStyle(fontSize: 10.5, color: cs.onSurfaceVariant)),
      Text(fmtMoney(onlyRej ? t.rech : t.total, 'USD'), style: TextStyle(fontSize: 14, fontWeight: FontWeight.w900, color: onlyRej ? cs.error : cs.primary)),
    ]);
  }

  Future<void> _openSummarySheet(List<List<CobranzaPago>> srcs) {
    final names = ['Pendientes', 'Aprobados', 'Rechazados', 'Todos'];
    final fmt = DateFormat('dd/MM/yy');
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setS) {
        _sheetSet = setS;
        final cs = Theme.of(ctx).colorScheme;
        final src = srcs[_tabs.index];
        final items = _sq(_applyFilters(src));
        final t = _calc(items);
        final onlyRej = t.nAprob + t.nPend == 0 && t.nRech > 0;
        final periodo = _fRange == null ? 'Todo el historial' : (_sameDay(_fRange!.start, _fRange!.end) ? fmt.format(_fRange!.start) : '${fmt.format(_fRange!.start)} – ${fmt.format(_fRange!.end)}');
        Widget line(String l, int n, double v, Color c) => Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(children: [
                Container(width: 10, height: 10, decoration: BoxDecoration(color: c, shape: BoxShape.circle)),
                const SizedBox(width: 10),
                Expanded(child: Text('$l ($n)')),
                Text(fmtMoney(v, 'USD'), style: const TextStyle(fontWeight: FontWeight.w800)),
              ]),
            );
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * .88),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(18, 0, 18, 16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('${names[_tabs.index]} · $periodo', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant, fontWeight: FontWeight.w700)),
                const SizedBox(height: 2),
                Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                  Text(fmtMoney(onlyRej ? t.rech : t.total, 'USD'), style: TextStyle(fontSize: 30, fontWeight: FontWeight.w900, color: onlyRej ? cs.error : cs.primary)),
                  const SizedBox(width: 10),
                  Padding(padding: const EdgeInsets.only(bottom: 5), child: Text('${items.length} ${items.length == 1 ? 'cobro' : 'cobros'}', style: TextStyle(color: cs.onSurfaceVariant))),
                ]),
                const SizedBox(height: 8),
                if (t.nAprob > 0) line('Aprobado', t.nAprob, t.aprob, Colors.green.shade700),
                if (t.nPend > 0) line('Pendiente', t.nPend, t.pend, Colors.orange.shade800),
                if (t.nRech > 0) line('Rechazado (no suma)', t.nRech, t.rech, Colors.red.shade700),
                if (t.byCur.isNotEmpty && (t.byCur.length > 1 || t.byCur.keys.first != 'USD')) ...[
                  const SizedBox(height: 4),
                  Text('Recibido en: ${[for (final e in t.byCur.entries) fmtMoney(e.value, e.key)].join('  ·  ')}', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
                ],
                Builder(builder: (_) {
                  final porCuenta = cobranzaSummaryRows(items);
                  if (porCuenta.isEmpty) return const SizedBox.shrink();
                  return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    const Divider(height: 26),
                    Text('Por método de pago', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: cs.onSurfaceVariant)),
                    const SizedBox(height: 6),
                    for (final r in porCuenta)
                      Padding(
                        padding: EdgeInsets.only(top: 5, bottom: 5, left: r[5] == 'cuenta' ? 16 : 0),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Row(children: [
                            Expanded(child: Text(r[0].trim(), style: TextStyle(fontWeight: r[5] == 'cuenta' ? FontWeight.w600 : FontWeight.w800, fontSize: r[5] == 'cuenta' ? 12.5 : 13.5))),
                            Text('${r[1]} ${r[1] == '1' ? 'cobro' : 'cobros'}', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                          ]),
                          const SizedBox(height: 2),
                          Text('Ingresos: ${r[2]}${r[3] == '-' ? '' : '  ·  ≈ ${r[3]}'}${r[4] == '-' ? '' : '  ·  Por confirmar: ${r[4]}'}', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
                        ]),
                      ),
                  ]);
                }),
                const Divider(height: 26),
                Text('Filtros', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: cs.onSurfaceVariant)),
                const SizedBox(height: 8),
                _filterBar(src, embedded: true),
                FilledButton(onPressed: () => Navigator.pop(ctx), child: Text('Ver ${items.length} ${items.length == 1 ? 'cobro' : 'cobros'}')),
              ]),
            ),
          ),
        );
      }),
    ).whenComplete(() => _sheetSet = null);
  }

  /// ¿El cobro coincide con lo escrito? Cliente, vendedor, referencia, quien envía, método, cuenta, número de pedido (#12250)
  /// o un monto: el total del pago o lo que aplica a cada pedido (un Zelle de $640 que cubre dos pedidos también se halla por $240,24).
  bool _matchQ(CobranzaPago p, String q) {
    final t = q.trim().toLowerCase().replaceAll('#', '').replaceAll(',', '.');
    if (t.isEmpty) return true;
    final texts = [p.clientName, p.sellerName, p.reference, p.senderName, p.methodName, p.accountLabel, p.method, p.status].whereType<String>();
    if (texts.any((x) => x.toLowerCase().contains(t))) return true;
    final nums = <String>[
      '${p.saleNumber ?? p.cuentaId}',
      for (final i in p.invoices) '${i.saleNumber ?? i.cuentaId}',
    ];
    if (nums.any((n) => n.contains(t))) return true;
    final amounts = <double>[p.amount, p.amountUsd, for (final i in p.invoices) i.usd];
    return amounts.any((v) => v.toStringAsFixed(2).contains(t) || v.toStringAsFixed(0) == t);
  }

  List<CobranzaPago> _sq(List<CobranzaPago> l) => _qCtrl.text.trim().isEmpty ? l : l.where((p) => _matchQ(p, _qCtrl.text)).toList();

  /// Encabezado de las bandejas de pendientes: panel de Zelle (solo Oficina) y buscador.
  Widget _pendingHeader(List<CobranzaPago> source) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (_pedidoClaimsFacturados.isNotEmpty) _pedidoClaimsFacturadosPanel(),
        if (_pedidoClaims.isNotEmpty) _pedidoClaimsPanel(),
        if (_zellePanel() != null) _zellePanel()!,
        _filterBar(source, embedded: true),
      ]);

  /// Se facturó un pedido de contado sin que su comprobante estuviera aprobado (ya no debería poder pasar,
  /// se bloqueó al facturar, pero si quedó alguno de antes de ese arreglo, se avisa aquí). Ya no se puede
  /// aprobar desde el comprobante del pedido: el cobro se registra como un abono normal en Cuentas x Cobrar.
  Widget _pedidoClaimsFacturadosPanel() {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: Colors.red.withValues(alpha: .08), borderRadius: BorderRadius.circular(12), border: Border.all(color: Colors.red.withValues(alpha: .4))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        InkWell(
          onTap: () => setState(() => _facturadosExpanded = !_facturadosExpanded),
          child: Row(children: [
            const Icon(Icons.warning_amber_rounded, color: Colors.red, size: 20),
            const SizedBox(width: 8),
            Expanded(child: Text('Contado facturado sin cobrar (${_pedidoClaimsFacturados.length})', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14, color: Colors.red))),
            Icon(_facturadosExpanded ? Icons.expand_less_rounded : Icons.expand_more_rounded, color: Colors.red),
          ]),
        ),
        if (_facturadosExpanded) ...[
          const Text('Pedidos de contado ya facturados cuyo pago no quedó resuelto: algunos se facturaron antes de aprobar el comprobante, y a otros nunca se les creó la cuenta por cobrar (ese dinero no está registrado en ningún lado). Cóbralo directamente aquí, o regístralo en Cuentas por Cobrar.', style: TextStyle(fontSize: 12)),
          const SizedBox(height: 8),
          for (final c in _pedidoClaimsFacturados)
            Container(
              margin: const EdgeInsets.only(top: 6),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(color: Theme.of(context).colorScheme.surface, borderRadius: BorderRadius.circular(10)),
              child: Row(children: [
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('Pedido #${c['pedido_id']} · ${c['client_name'] ?? 'Sin cliente'}', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                    Text('${fmtMoney(((c['total'] as num?) ?? 0).toDouble(), 'USD')} · ${c['method'] ?? ''}${c['seller_name'] != null ? ' · ${c['seller_name']}' : ''}', style: const TextStyle(fontSize: 12)),
                    if (c['cxc_status'] == null)
                      const Text('Sin cuenta por cobrar: el dinero no quedó registrado en ningún lado todavía.', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: Colors.red)),
                  ]),
                ),
                if ((c['url'] as String?)?.isNotEmpty == true)
                  IconButton(
                    tooltip: 'Ver comprobante',
                    icon: const Icon(Icons.receipt_long_outlined, size: 20),
                    onPressed: () => showDialog<void>(context: context, builder: (_) => Dialog(child: InteractiveViewer(child: Image.network('${c['url']}')))),
                  ),
                if (_canApprovePedidoClaims)
                  FilledButton.tonal(
                    onPressed: _cobrandoClaim.contains((c['pedido_id'] as num).toInt()) ? null : () => _cobrarPedidoClaim(c),
                    child: const Text('Cobrar'),
                  ),
              ]),
            ),
        ],
      ]),
    );
  }

  /// Abre el cobro (CobranzaRegisterScreen) directamente sobre la cuenta por cobrar de este pedido,
  /// para no tener que ir a buscarla a mano en Cuentas por Cobrar.
  Future<void> _cobrarPedidoClaim(Map<String, dynamic> c) async {
    final pedidoId = (c['pedido_id'] as num).toInt();
    setState(() => _cobrandoClaim.add(pedidoId));
    CuentaPorCobrar? cuenta;
    try {
      cuenta = await SupabaseService.getCuentaPorCobrarForPedido(pedidoId);
    } catch (_) {}
    if (cuenta == null) {
      // el pedido se facturó pero por una falla nunca creó su cuenta por cobrar: se le avisa y, si confirma, se crea ahora.
      if (!mounted) return;
      setState(() => _cobrandoClaim.remove(pedidoId));
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Falta la cuenta por cobrar'),
          content: Text(
              'El pedido #$pedidoId se facturó pero nunca se creó su cuenta por cobrar: el dinero no quedó registrado en ningún lado. '
              '¿Crearla ahora por ${fmtMoney(((c['total'] as num?) ?? 0).toDouble(), 'USD')} para poder cobrarla?'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Crearla')),
          ],
        ),
      );
      if (ok != true) return;
      setState(() => _cobrandoClaim.add(pedidoId));
      try {
        cuenta = await SupabaseService.createMissingCuentaPorCobrarForPedido(pedidoId);
      } catch (e) {
        if (!mounted) return;
        setState(() => _cobrandoClaim.remove(pedidoId));
        _snack('No se pudo crear la cuenta por cobrar: ${_errText(e)}');
        return;
      }
    }
    if (!mounted) return;
    setState(() => _cobrandoClaim.remove(pedidoId));
    if (cuenta.id == null) {
      _snack('No se encontró la cuenta por cobrar de este pedido.');
      return;
    }
    final cxc = cuenta;
    var pending = 0.0;
    var credit = 0.0;
    try {
      final r = await Future.wait<Object?>([SupabaseService.getRoleCobranzas(), SupabaseService.getClientCredits()]);
      final pagos = r[0] as List<CobranzaPago>;
      final credits = r[1] as Map<int, double>;
      for (final p in pagos) {
        if (p.status != 'por_confirmar') continue;
        if (p.invoices.isEmpty) {
          if (p.cuentaId == cxc.id) pending += p.amountUsd;
        } else {
          for (final i in p.invoices) {
            if (i.cuentaId == cxc.id) pending += i.usd;
          }
        }
      }
      if (cxc.clientId != null) credit = credits[cxc.clientId] ?? 0;
    } catch (_) {}
    if (!mounted) return;
    final ok = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => CobranzaRegisterScreen(
          clientName: cxc.clientName ?? c['client_name'] as String? ?? 'Cliente',
          credit: credit,
          immediate: true,
          invoices: [CobranzaInvoice(id: cxc.id!, saleNumber: cxc.saleNumber, total: cxc.totalAmount, paid: cxc.paidAmount, pendingUsd: pending, issueDate: cxc.issueDate)],
        ),
      ),
    );
    if (ok == true) {
      _snack('Cobranza registrada y acreditada.');
      await _load();
    }
  }

  /// Oficina ve el monto por aprobar pero no lo aprueba: eso lo hace Cobranza o un administrador.
  bool get _canApprovePedidoClaims => RoleSession.role != 'oficina';

  /// Comprobantes de pedidos de contado que aún no se facturan: no pasan por cobranza_pagos, así que
  /// se muestran aparte (misma acción de aprobar/rechazar que tiene el detalle del pedido).
  Widget _pedidoClaimsPanel() {
    final cs = Theme.of(context).colorScheme;
    final canApprove = _canApprovePedidoClaims;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: cs.primaryContainer.withValues(alpha: .25), borderRadius: BorderRadius.circular(12), border: Border.all(color: cs.primary.withValues(alpha: .3))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Comprobantes de pedidos sin facturar (${_pedidoClaims.length})', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
        Text(
          canApprove
              ? 'Pedidos de contado con comprobante enviado por el vendedor, todavía sin convertir en factura.'
              : 'Pedidos de contado con comprobante enviado por el vendedor, pendientes de que Cobranza o un administrador los apruebe.',
          style: const TextStyle(fontSize: 12),
        ),
        const SizedBox(height: 8),
        for (final c in _pedidoClaims)
          Container(
            margin: const EdgeInsets.only(top: 6),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(color: Theme.of(context).colorScheme.surface, borderRadius: BorderRadius.circular(10)),
            child: Row(children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Pedido #${c['pedido_id']} · ${c['client_name'] ?? 'Sin cliente'}', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                  Text('${fmtMoney(((c['total'] as num?) ?? 0).toDouble(), 'USD')} · ${c['method'] ?? ''}${c['seller_name'] != null ? ' · ${c['seller_name']}' : ''}', style: const TextStyle(fontSize: 12)),
                ]),
              ),
              if ((c['url'] as String?)?.isNotEmpty == true)
                IconButton(
                  tooltip: 'Ver comprobante',
                  icon: const Icon(Icons.receipt_long_outlined, size: 20),
                  onPressed: () => showDialog<void>(context: context, builder: (_) => Dialog(child: InteractiveViewer(child: Image.network('${c['url']}')))),
                ),
              if (canApprove) ...[
                OutlinedButton(onPressed: () => _reviewPedidoClaim(c, false), child: const Text('Rechazar')),
                const SizedBox(width: 6),
                FilledButton(onPressed: () => _reviewPedidoClaim(c, true), child: const Text('Aprobar')),
              ] else
                Text('Por aprobar', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: cs.primary)),
            ]),
          ),
      ]),
    );
  }

  Future<void> _reviewPedidoClaim(Map<String, dynamic> c, bool approve) async {
    try {
      await SupabaseService.reviewPedidoPayClaim((c['pedido_id'] as num).toInt(), approve: approve);
      _snack(approve ? 'Comprobante aprobado.' : 'Comprobante rechazado.');
      await _load();
    } catch (e) {
      _snack(_clean(e));
    }
  }

  String _pcEmpty() => _qCtrl.text.trim().isEmpty && !_hasFilters
      ? 'No hay pagos por confirmar.\nZelle, Binance Pay y transferencias aparecen aquí hasta que verifiques el ingreso.'
      : 'Ningún pago por confirmar coincide con la búsqueda.';

  /// ¿Este pago tiene tasa que Cobranza pueda ajustar? Pagos en bolívares o pesos que todavía están por confirmar.
  bool _canChangeRate(CobranzaPago p) => widget.office && DashboardAccess.allows('cxc') && p.status == 'por_confirmar' && p.currency != 'USD' && p.method != 'saldo_favor' && !p.coversSeveral;

  /// La comisión que cobra el banco (Provincial, Bancaribe…) solo se sabe al consultar la cuenta, así que se puede
  /// poner al confirmar o después, ya aprobado el pago. Solo en Bs; Oficina/Cobranza/admin, nunca el vendedor.
  bool _canEditCommission(CobranzaPago p) => p.currency == 'VES' && RoleSession.role != 'vendedor';

  Future<void> _editCommission(CobranzaPago p) async {
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Comisión del banco'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Pago de ${fmtMoney(p.amount, p.currency)} · ${p.clientName}. Escribe lo que cobró el banco (Bs), según el Provincial o Bancaribe.',
              style: const TextStyle(fontSize: 12.5)),
          const SizedBox(height: 10),
          TextField(
            controller: ctrl,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'Comisión (Bs)', border: OutlineInputBorder()),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Guardar')),
        ],
      ),
    );
    if (ok != true) return;
    final commission = double.tryParse(ctrl.text.replaceAll(',', '.')) ?? 0;
    try {
      await SupabaseService.setCobranzaCommission(p.id, commission);
      _snack('Comisión registrada.');
      await _load();
    } catch (e) {
      _snack(_clean(e));
    }
  }

  /// Un solo botón (⋮) para las acciones secundarias de un pago por confirmar (Cambiar método, Cambiar tasa,
  /// Comisión del banco), en vez de un icono por cada una, junto a Confirmar/Rechazar.
  Widget _pagoActionsMenu(CobranzaPago p) {
    final items = <PopupMenuEntry<String>>[];
    void add(String value, IconData icon, String label) {
      items.add(PopupMenuItem(value: value, child: Row(children: [Icon(icon, size: 18), const SizedBox(width: 10), Text(label)])));
    }

    if (p.method != 'efectivo' && p.method != 'saldo_favor') add('metodo', Icons.swap_horiz_rounded, 'Cambiar método');
    if (_canChangeRate(p)) add('tasa', Icons.currency_exchange_rounded, 'Cambiar la tasa');
    if (_canEditCommission(p)) add('comision', Icons.percent_rounded, 'Comisión del banco');
    if (p.method != 'efectivo' && p.method != 'saldo_favor') add('relacionar', Icons.compare_arrows_rounded, 'Relacionar con un traspaso');
    if (items.isEmpty) return const SizedBox.shrink();
    return PopupMenuButton<String>(
      tooltip: 'Más opciones',
      padding: EdgeInsets.zero,
      icon: const Icon(Icons.more_vert_rounded, size: 20),
      itemBuilder: (_) => items,
      onSelected: (v) {
        switch (v) {
          case 'metodo':
            _changeMethod(p);
          case 'tasa':
            _changeRate(p);
          case 'comision':
            _editCommission(p);
          case 'relacionar':
            _relateToCambio(p);
        }
      },
    );
  }

  /// Este "pago" no es de un cliente: es el mismo dinero que ya entró por un Traspaso entre cuentas (Binance Pay,
  /// y otros métodos, sincronizan solos lo que llega y no saben distinguir un traspaso propio de un cobro real).
  /// Se rechaza con un motivo claro en vez de dejarlo colgado para siempre en "Por confirmar".
  Future<void> _relateToCambio(CobranzaPago p) async {
    List<Map<String, dynamic>> cambios;
    try {
      cambios = await SupabaseService.getCambios();
    } catch (e) {
      _snack(_clean(e));
      return;
    }
    cambios = cambios.where((c) => c['voided'] != true).toList()..sort((a, b) => (b['id'] as num).compareTo(a['id'] as num));
    if (!mounted) return;
    if (cambios.isEmpty) {
      _snack('No hay traspasos registrados.');
      return;
    }
    int? chosen;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setD) {
        return AlertDialog(
          title: const Text('Relacionar con un traspaso'),
          content: SizedBox(
            width: 460,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Este cobro de \$${p.amountUsd.toStringAsFixed(2)} (${p.clientName}) no es un pago de ese cliente: es el mismo dinero de un traspaso entre cuentas. Elige cuál.',
                  style: const TextStyle(fontSize: 12.5)),
              const SizedBox(height: 12),
              DropdownButtonFormField<int>(
                initialValue: chosen,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Traspaso', border: OutlineInputBorder(), isDense: true),
                items: [
                  for (final c in cambios)
                    DropdownMenuItem(
                      value: (c['id'] as num).toInt(),
                      child: Text('N°${c['id']} · ${c['to_currency']} ${(c['to_amount'] as num).toStringAsFixed(2)} → ${c['to_label']}', overflow: TextOverflow.ellipsis),
                    ),
                ],
                onChanged: (v) => setD(() => chosen = v),
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
            FilledButton(onPressed: chosen == null ? null : () => Navigator.pop(ctx, true), child: const Text('Relacionar')),
          ],
        );
      }),
    );
    if (ok != true || chosen == null) return;
    try {
      await SupabaseService.rejectCobranzaPago(p.id, 'Relacionado con el Traspaso N°$chosen: es el mismo dinero que ya entró por ese traspaso, no un pago de cliente aparte.');
      _snack('Relacionado con el Traspaso N°$chosen.');
      await _load();
    } catch (e) {
      _snack(_clean(e));
    }
  }

  /// Cobranza cambia la tasa de un pago en Bs o pesos (el cliente recibió o se cobró a destiempo y toma la tasa actual).
  /// Se puede escribir la tasa o los dólares que se quieren recibir: el otro dato se calcula solo. Queda en el historial con el motivo.
  Future<void> _changeRate(CobranzaPago p) async {
    if (await showChangePagoRateDialog(context, p) && mounted) {
      _snack('Tasa cambiada. El pago ahora vale lo nuevo y la factura quedó actualizada.');
      await _load();
    }
  }

  /// Corrige el método de un cobro que todavía no está confirmado (lo puede hacer el vendedor de esa venta y quien maneja la cobranza).
  Future<void> _changeMethod(CobranzaPago p) async {
    PaymentSetup? setup;
    try {
      setup = await SupabaseService.getPaymentSetup();
    } catch (e) {
      if (mounted) _snack(_clean(e));
      return;
    }
    if (!mounted) return;
    final options = [for (final m in setup.methods) if ((m.active || m.accounts.any((a) => a.keepRegistrable)) && !m.cash && m.currencies.contains(p.currency)) m];
    if (options.isEmpty) {
      _snack('No hay otro método que cobre en ${p.currency}.');
      return;
    }
    var chosen = options.firstWhere((m) => m.base != p.method, orElse: () => options.first);
    int? accountId;
    final refCtrl = TextEditingController(text: p.reference ?? '');
    final reasonCtrl = TextEditingController();
    String? err;
    bool busy = false;
    final done = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setD) {
        final accs = chosen.registrableAccounts;
        if (accs.length == 1) accountId = accs.first.id;
        final isBinance = chosen.base == 'binance_pay';
        return AlertDialog(
          title: const Text('Cambiar el método del cobro'),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Cobro de \$${p.amountUsd.toStringAsFixed(2)} · ${p.clientName} · registrado como ${p.methodName ?? p.method}. Solo se puede cambiar mientras no esté confirmado.',
                    style: const TextStyle(fontSize: 12.5)),
                const SizedBox(height: 12),
                DropdownButtonFormField<PaymentMethodCfg>(
                  initialValue: chosen,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Método correcto', border: OutlineInputBorder(), isDense: true),
                  items: [for (final m in options) DropdownMenuItem(value: m, child: Text(m.label))],
                  onChanged: (v) => setD(() {
                    chosen = v ?? chosen;
                    accountId = null;
                    err = null;
                    if (chosen.base == 'binance_pay' && refCtrl.text == (p.reference ?? '')) refCtrl.clear();
                  }),
                ),
                if (accs.length > 1) ...[
                  const SizedBox(height: 10),
                  DropdownButtonFormField<int>(
                    initialValue: accountId,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Cuenta a la que se pagó', border: OutlineInputBorder(), isDense: true),
                    items: [for (final a in accs) DropdownMenuItem(value: a.id, child: Text(a.label))],
                    onChanged: (v) => setD(() => accountId = v),
                  ),
                ],
                const SizedBox(height: 10),
                TextField(
                  controller: refCtrl,
                  decoration: InputDecoration(
                    labelText: isBinance ? 'ID de orden de Binance Pay (obligatorio)' : 'Referencia (opcional)',
                    helperText: isBinance ? 'Con ese ID el pago se concilia solo con el que llegó a la cuenta.' : null,
                    border: const OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: reasonCtrl,
                  maxLines: 2,
                  decoration: const InputDecoration(labelText: 'Motivo del cambio (obligatorio)', hintText: 'Ej: se registró como Zelle pero fue Binance', border: OutlineInputBorder(), isDense: true),
                ),
                if (err != null) Padding(padding: const EdgeInsets.only(top: 10), child: Text(err!, style: TextStyle(color: Theme.of(ctx).colorScheme.error, fontSize: 12.5, fontWeight: FontWeight.w700))),
              ]),
            ),
          ),
          actions: [
            TextButton(onPressed: busy ? null : () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
            FilledButton(
              onPressed: busy
                  ? null
                  : () async {
                      if (reasonCtrl.text.trim().length < 5) return setD(() => err = 'Escribe el motivo del cambio.');
                      if (accs.length > 1 && accountId == null) return setD(() => err = 'Elige la cuenta a la que se pagó.');
                      setD(() {
                        busy = true;
                        err = null;
                      });
                      try {
                        await SupabaseService.changeCobranzaPagoMethod(
                            pagoId: p.id, methodId: chosen.id, accountId: accountId, reference: refCtrl.text.trim(), reason: reasonCtrl.text.trim());
                        if (ctx.mounted) Navigator.pop(ctx, true);
                      } catch (e) {
                        setD(() {
                          busy = false;
                          err = _clean(e);
                        });
                      }
                    },
              child: Text(busy ? 'Guardando…' : 'Cambiar método'),
            ),
          ],
        );
      }),
    );
    refCtrl.dispose();
    reasonCtrl.dispose();
    if (done == true) {
      if (mounted) _snack('Método cambiado a ${chosen.label}.');
      await _load(silent: true);
    }
  }

  List<CobranzaPago> _by(Set<String> statuses) => _all.where((p) => statuses.contains(p.status)).toList();

  void _snack(String m) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
  String _clean(Object e) => '$e'.replaceFirst(RegExp(r'^.*?message: '), '').replaceAll(RegExp(r', code:.*$'), '');

  String _errText(Object e) => e is PostgrestException ? e.message : '$e';

  Future<void> _zelleCreate() async {
    try {
      final r = await SupabaseService.zelleVerificationCreate();
      await _load(silent: true);
      if (!mounted) return;
      await showZelleLinkDialog(context,
          token: r['token'] as String, pin: r['pin'] as String, expiresAt: DateTime.parse(r['expires_at'] as String), count: (r['count'] as num).toInt());
    } catch (e) {
      if (mounted) _snack(_errText(e));
    }
  }

  Future<void> _zelleProcess(ZelleSession s) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Dar entrada a la verificación'),
        content: Text(s.verificados > 0
            ? 'Se confirmarán ${s.verificados} pagos Zelle que la persona marcó como verificados (se acreditan a la cobranza y a Bancos).'
                '${s.noEncontrados > 0 ? '\n\nLos ${s.noEncontrados} "no encontrados" quedarán RECHAZADOS (los verás con ese estatus en la lista).' : ''}'
            : 'No hay pagos verificados que acreditar. Se cierra esta verificación.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Confirmar')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      final r = await SupabaseService.zelleVerificationProcess(s.id);
      if (mounted) _snack('Listo: ${r['confirmados']} confirmados${(r['rechazados'] as num?) != 0 ? ' · ${r['rechazados']} rechazados' : ''}${(r['omitidos'] as num?) != 0 ? ' · ${r['omitidos']} ya estaban resueltos' : ''}.');
    } catch (e) {
      if (mounted) _snack(_errText(e));
    }
    await _load(silent: true);
    CobranzaWatcher.refreshNow();
  }

  Future<void> _zelleRevoke(ZelleSession s) async {
    try {
      await SupabaseService.zelleVerificationRevoke(s.id);
    } catch (e) {
      if (mounted) _snack(_errText(e));
    }
    await _load(silent: true);
  }

  Widget? _zellePanel() => widget.office
      ? ZelleVerifyPanel(
          zellePending: _all.where((p) => p.status == 'por_confirmar' && p.method == 'zelle').length,
          sessions: _zelleSessions,
          onCreate: _zelleCreate,
          onProcess: _zelleProcess,
          onRevoke: _zelleRevoke,
        )
      : null;

  Future<void> _confirm(CobranzaPago p) async {
    if (p.mismatch) return _confirmWithDifference(p);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Confirmar pago'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('¿Ya verificaste que ${fmtMoney(p.amount, p.currency)} (${p.methodLabel}) entró a la cuenta? '
              'Se descontará ${fmtMoney(p.amountUsd, 'USD')} del pedido #${p.saleNumber ?? p.cuentaId}.'),
          if ((_warns[p.id] ?? const []).isNotEmpty) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(color: const Color(0xFFFFF7E6), borderRadius: BorderRadius.circular(8), border: Border.all(color: const Color(0xFFF59E0B))),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('⚠ Posible pago duplicado', style: TextStyle(fontWeight: FontWeight.w800, color: Color(0xFF92400E))),
                for (final w in _warns[p.id]!) Padding(padding: const EdgeInsets.only(top: 4), child: Text(w, style: const TextStyle(fontSize: 12.5, color: Color(0xFF92400E)))),
              ]),
            ),
          ],
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Todavía no')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text((_warns[p.id] ?? const []).isNotEmpty ? 'Ya lo verifiqué, confirmar' : 'Sí, confirmar')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      final msg = await SupabaseService.confirmCobranzaPago(p.id);
      final rechazado = msg.startsWith('Rechazado');
      _snack(msg);
      await _load();
      if (!rechazado) _emailReceipt(p.id);
    } catch (e) {
      _snack(_clean(e));
    }
  }

  /// Correo "Cobranza recibida" al cliente (solo si tiene correo registrado). Sin bloquear la pantalla.
  Future<void> _emailReceipt(int pagoId, {bool quiet = false}) async {
    final cp = Provider.of<CurrencyProvider>(context, listen: false);
    final matches = _all.where((x) => x.id == pagoId);
    if (matches.isEmpty) return;
    // activo o no, y a quién va: lo decide la configuración del módulo Correos (nada fijo)
    var sendClient = true;
    var extra = <String>[];
    try {
      final cfg = await Supabase.instance.client.rpc('email_kind_config', params: {'p_kind': 'cobranza_recibida'});
      if (cfg is Map) {
        if (cfg['enabled'] == false) return;
        final rc = cfg['recipients'] is Map ? cfg['recipients'] as Map : const {};
        sendClient = rc['client'] != false;
        final ce = '${cfg['company_email'] ?? ''}'.trim();
        extra = [
          if (rc['company'] == true && ce.isNotEmpty) ce,
          for (final e in (rc['extra'] is List ? rc['extra'] as List : const [])) '$e',
        ];
      }
    } catch (_) {/* sin configuración legible: se mantiene el envío al cliente */}
    if (!sendClient && extra.isEmpty) return;
    final r = await emailCobranzaReceiptTo(matches.first,
        company: cp.companyName, rif: cp.companyRif, logoUrl: cp.companyLogoUrl, client: sendClient, seller: false, extra: extra);
    // solo se avisa cuando salió el correo (si el cliente no tiene correo, no se molesta)
    if (!quiet && r.sent.isNotEmpty && mounted) await showReceiptResultDialog(context, matches.first, r);
  }

  /// El monto del comprobante no coincide con lo cobrado: solo se confirma si Oficina lo autoriza, con nota.
  Future<void> _confirmWithDifference(CobranzaPago p) async {
    final ctrl = TextEditingController();
    final note = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Pago con diferencia'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('El comprobante dice ${p.detectedAmount == null ? '—' : fmtMoney(p.detectedAmount!, p.currency)} '
                'y el vendedor cobró ${fmtMoney(p.amount, p.currency)}.\n'
                'Solo la oficina puede autorizar esta diferencia. Verifica contra la cuenta antes de confirmar.'),
            const SizedBox(height: 12),
            TextField(
              controller: ctrl,
              autofocus: true,
              maxLines: 2,
              decoration: const InputDecoration(labelText: 'Nota de autorización (obligatoria)', border: OutlineInputBorder()),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
          FilledButton(
            onPressed: () => ctrl.text.trim().isEmpty ? null : Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('Autorizar y confirmar'),
          ),
        ],
      ),
    );
    if (note == null || note.isEmpty) return;
    try {
      final msg = await SupabaseService.confirmCobranzaPago(p.id, note: note);
      final rechazado = msg.startsWith('Rechazado');
      _snack(rechazado ? msg : 'Pago confirmado con la diferencia autorizada.');
      await _load();
      if (!rechazado) _emailReceipt(p.id);
    } catch (e) {
      _snack(_clean(e));
    }
  }

  Future<void> _reject(CobranzaPago p) async {
    final ctrl = TextEditingController();
    final reason = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Rechazar pago'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          maxLines: 2,
          decoration: const InputDecoration(labelText: 'Motivo (obligatorio)', border: OutlineInputBorder()),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Theme.of(ctx).colorScheme.error),
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('Rechazar'),
          ),
        ],
      ),
    );
    if (reason == null) return;
    if (reason.isEmpty) {
      _snack('Escribe el motivo.');
      return;
    }
    try {
      await SupabaseService.rejectCobranzaPago(p.id, reason);
      _snack(p.status == 'en_transito' ? 'Pago rechazado: la deuda del pedido se restituyó.' : 'Pago rechazado.');
      await _load();
    } catch (e) {
      _snack(_clean(e));
    }
  }

  // ---- recibir el efectivo que entrega el vendedor (se cuentan los billetes por denominación)
  Future<void> _receive(int sellerId, String sellerName, List<CobranzaPago> transit) async {
    final done = await showReceiveCashDialog(context, sellerId: sellerId, sellerName: sellerName, transit: transit, onChanged: () => _load());
    if (done == true) {
      _snack('Ingreso registrado en Flujo de caja.');
      await _load();
    }
  }

  // ---- tarjetas
  Widget _card(CobranzaPago p, {List<Widget> actions = const []}) {
    final cs = Theme.of(context).colorScheme;
    // Vendedor (celular): tarjeta recogida por defecto; se toca para ver todo el detalle. Oficina la ve completa.
    final compact = !widget.office;
    final open = !compact || _openCards.contains(p.id);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: compact ? () => setState(() => open ? _openCards.remove(p.id) : _openCards.add(p.id)) : null,
      child: Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border(left: BorderSide(color: p.statusColor, width: 4), top: BorderSide(color: cs.outlineVariant.withAlpha(90)), right: BorderSide(color: cs.outlineVariant.withAlpha(90)), bottom: BorderSide(color: cs.outlineVariant.withAlpha(90))),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (p.status == 'por_confirmar' && (_warns[p.id] ?? const []).isNotEmpty)
            Container(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(color: const Color(0xFFFFF7E6), borderRadius: BorderRadius.circular(8), border: Border.all(color: const Color(0xFFF59E0B))),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Icon(Icons.warning_amber_rounded, size: 18, color: Color(0xFFB45309)),
                const SizedBox(width: 6),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    const Text('Posible pago duplicado', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5, color: Color(0xFF92400E))),
                    for (final w in _warns[p.id]!) Text(w, style: const TextStyle(fontSize: 12, color: Color(0xFF92400E))),
                  ]),
                ),
              ]),
            ),
          Row(
            children: [
              MethodIcon(p.method, methodByKey(p.method).icon, size: 18, color: cs.primary),
              const SizedBox(width: 6),
              Expanded(child: Text('${p.methodLabel} · ${fmtMoney(p.amount, p.currency)}', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14))),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(color: p.statusColor.withAlpha(30), borderRadius: BorderRadius.circular(10)),
                child: Text(p.statusLabel, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: p.statusColor)),
              ),
              if (_zelleMarks[p.id] != null) ...[
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                      color: (_zelleMarks[p.id] == 'verificado' ? const Color(0xFF16A34A) : const Color(0xFFDC2626)).withAlpha(28), borderRadius: BorderRadius.circular(10)),
                  child: Text(_zelleMarks[p.id] == 'verificado' ? 'Verificado ✓' : 'No encontrado ✗',
                      style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: _zelleMarks[p.id] == 'verificado' ? const Color(0xFF16A34A) : const Color(0xFFDC2626))),
                ),
              ],
              if (compact) Icon(open ? Icons.keyboard_arrow_up_rounded : Icons.keyboard_arrow_down_rounded, size: 20, color: cs.onSurfaceVariant),
            ],
          ),
          const SizedBox(height: 4),
          Text.rich(TextSpan(style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600), children: [
            TextSpan(text: '${p.clientName} · ${p.coversSeveral && !open ? '${p.invoices.length} pedidos' : 'Pedido #${p.saleNumber ?? p.cuentaId}'}  '),
            WidgetSpan(
              alignment: PlaceholderAlignment.middle,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(color: (p.isContado ? const Color(0xFF185FA5) : const Color(0xFF854F0B)).withAlpha(30), borderRadius: BorderRadius.circular(6)),
                child: Text(p.isContado ? 'CONTADO' : 'CRÉDITO', style: TextStyle(fontSize: 9.5, fontWeight: FontWeight.w800, color: p.isContado ? const Color(0xFF185FA5) : const Color(0xFF854F0B))),
              ),
            ),
          ])),
          if (!open) Text(_date.format(p.createdAt), style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
          if (open) ...[
          Text(
            [
              if (p.currency != 'USD') '= ${fmtMoney(p.amountUsd, 'USD')} (tasa ${NumberFormat('#,##0.##', 'es').format(p.rate)})',
              if ((p.accountLabel ?? '').isNotEmpty) 'Cuenta: ${p.accountLabel}',
              if (widget.office && p.sellerName != null) 'Vendedor: ${p.sellerName}',
              _date.format(p.createdAt),
            ].join(' · '),
            style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
          ),
          if ((p.note ?? '').isNotEmpty) Text('Nota: ${p.note}', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
          if (p.coversSeveral)
            Text('Pago que cubre varios pedidos: ${p.invoices.map((i) => '#${i.saleNumber ?? i.cuentaId} \$${p.invoices.isEmpty ? '' : i.usd.toStringAsFixed(2)}').join(' · ')}',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: cs.primary)),
          if (p.creditUsd > 0.004)
            Text('Excedente de \$${p.creditUsd.toStringAsFixed(2)}: al confirmarse se aplica solo a otra factura abierta del cliente; si no hay, queda a favor para su próximo pedido.',
                style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: Color(0xFF16A34A))),
          if (p.excessAppliedText != null)
            Text('Excedente aplicado a: ${p.excessAppliedText}', style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: Color(0xFF16A34A))),
          if ((p.senderName ?? '').isNotEmpty) Text('Envía: ${p.senderName}', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
          if (p.reference != null || p.proofDate != null || p.detectedAmount != null)
            Text(
              [
                if (p.detectedAmount != null) 'Comprobante: ${fmtMoney(p.detectedAmount!, p.currency)}',
                if (p.proofDate != null) 'Fecha del comprobante: ${DateFormat('dd/MM/yyyy').format(p.proofDate!)}',
                if (p.reference != null) 'Ref. ${p.reference}',
              ].join(' · '),
              style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
            ),
          if (p.mismatch)
            Text(
              p.authorizedNote == null
                  ? 'CON DIFERENCIA: el comprobante no coincide con el monto cobrado. Solo Oficina puede autorizarlo.'
                  : 'Diferencia autorizada por Oficina: ${p.authorizedNote}',
              style: TextStyle(fontSize: 12.5, color: cs.error, fontWeight: FontWeight.w700),
            ),
          if ((p.rejectReason ?? '').isNotEmpty) Text('Motivo del rechazo: ${p.rejectReason}', style: TextStyle(fontSize: 12.5, color: cs.error, fontWeight: FontWeight.w700)),
          CobranzaReceiptButtons(pago: p),
          if (p.photos.isNotEmpty) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                for (var i = 0; i < p.photos.length; i++)
                  InkWell(
                    onTap: () => showProductGallery(context, name: '${p.methodLabel} · ${fmtMoney(p.amount, p.currency)}', urls: p.photos, subtitle: p.clientName, initialIndex: i),
                    child: Container(
                      margin: const EdgeInsets.only(right: 8),
                      width: 56,
                      height: 56,
                      decoration: BoxDecoration(borderRadius: BorderRadius.circular(8), border: Border.all(color: cs.outlineVariant)),
                      clipBehavior: Clip.antiAlias,
                      child: Image.network(p.photos[i], fit: BoxFit.cover, errorBuilder: (_, __, ___) => const Icon(Icons.image_outlined)),
                    ),
                  ),
                Text('Toca para ver', style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
              ],
            ),
          ],
          if (!widget.office)
            for (final id in (p.invoices.isEmpty ? [p.cuentaId] : [for (final i in p.invoices) if (i.cuentaId != null) i.cuentaId!]))
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: () async {
                      // el mismo documento de Mis pedidos (PDF, WhatsApp, correo, imprimir); si la factura no tiene pedido, su detalle
                      final ok = await openPedidoDocumentForCuenta(context, id);
                      if (!ok && mounted) showDialog<void>(context: context, builder: (d) => AlertDialog(title: const Text('No se pudo abrir el pedido'), content: const Text('Revisa tu conexión e intenta de nuevo.'), actions: [TextButton(onPressed: () => Navigator.pop(d), child: const Text('Entendido'))]));
                    },
                    icon: const Icon(Icons.description_outlined, size: 18),
                    label: Text(p.invoices.length > 1 ? 'Ver pedido #${p.invoices.firstWhere((i) => i.cuentaId == id).saleNumber ?? id} · estado y artículos' : 'Ver pedido · estado y artículos'),
                  ),
                ),
              ),
          if (actions.isNotEmpty) ...[const SizedBox(height: 8), Wrap(spacing: 8, runSpacing: 6, children: actions)],
          ],
        ],
      ),
    ),
    );
  }

  // ---- tabla de "Por confirmar" (Oficina): un cobro por fila, títulos una sola vez, selección múltiple y detalle en un modal
  static const _tableMinWidth = 1500.0;
  static final _dayFmt = DateFormat('dd/MM/yyyy');

  /// Avisos cortos de un cobro: (texto, color). Al tocarlos se abre el detalle completo.
  List<(String, Color)> _badges(CobranzaPago p) {
    const warn = Color(0xFFB45309), good = Color(0xFF16A34A);
    return [
      if ((_warns[p.id] ?? const []).isNotEmpty) ('⚠ Posible duplicado', warn),
      if (p.coversSeveral) ('${p.invoices.length} pedidos', Theme.of(context).colorScheme.primary),
      if (p.creditShown > 0.004) ('+\$${p.creditShown.toStringAsFixed(2)} a favor', good),
      if (p.excessAppliedText != null) ('Excedente aplicado', good),
      if (p.mismatch) (p.authorizedNote == null ? 'Con diferencia' : 'Diferencia autorizada', Theme.of(context).colorScheme.error),
      if ((p.note ?? '').isNotEmpty) ('Nota', Theme.of(context).colorScheme.onSurfaceVariant),
    ];
  }

  Widget _pcTable(List<CobranzaPago> paged) {
    final cs = Theme.of(context).colorScheme;
    _sel.removeWhere((id) => !_all.any((x) => x.id == id && x.status == 'por_confirmar'));
    final selected = [for (final p in _all) if (_sel.contains(p.id) && p.status == 'por_confirmar') p];
    final allOnPage = paged.isNotEmpty && paged.every((p) => _sel.contains(p.id));
    Widget cell(int flex, Widget child) => Expanded(flex: flex, child: Padding(padding: const EdgeInsets.symmetric(horizontal: 6), child: child));
    Widget head(String t, int flex, {bool right = false, String? sortKey}) {
      final style = TextStyle(fontSize: 11, fontWeight: FontWeight.w800, letterSpacing: .4, color: cs.onSurfaceVariant);
      if (sortKey == null) {
        return cell(flex, Align(alignment: right ? Alignment.centerRight : Alignment.centerLeft, child: Text(t.toUpperCase(), style: style)));
      }
      final active = _fSortBy == sortKey;
      return cell(
        flex,
        InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: () => _up(() {
            if (_fSortBy == sortKey) {
              _fAsc = !_fAsc;
            } else {
              _fSortBy = sortKey;
              _fAsc = false;
            }
            _pageOf.clear();
          }),
          child: Row(
            mainAxisAlignment: right ? MainAxisAlignment.end : MainAxisAlignment.start,
            children: [
              Flexible(child: Text(t.toUpperCase(), style: style, maxLines: 1, overflow: TextOverflow.ellipsis)),
              const SizedBox(width: 3),
              Icon(
                active ? (_fAsc ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded) : Icons.unfold_more_rounded,
                size: 14,
                color: active ? cs.primary : cs.onSurfaceVariant.withAlpha(110),
              ),
            ],
          ),
        ),
      );
    }
    Widget txt(String s, {bool bold = false, bool right = false}) => Align(alignment: right ? Alignment.centerRight : Alignment.centerLeft, child: Text(s.isEmpty ? '—' : s, style: TextStyle(fontSize: 13, fontWeight: bold ? FontWeight.w800 : FontWeight.w500)));
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (selected.isNotEmpty)
        Container(
          margin: const EdgeInsets.only(bottom: 8),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(color: cs.primaryContainer.withAlpha(120), borderRadius: BorderRadius.circular(10)),
          child: Wrap(spacing: 10, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
            Text('${selected.length} seleccionado${selected.length == 1 ? '' : 's'} · ${fmtMoney(selected.fold<double>(0, (s, p) => s + p.amountUsd), 'USD')}', style: const TextStyle(fontWeight: FontWeight.w800)),
            FilledButton.icon(onPressed: () => _confirmMany(selected), icon: const Icon(Icons.done_all_rounded, size: 18), label: const Text('Confirmar seleccionados')),
            TextButton(onPressed: () => setState(_sel.clear), child: const Text('Limpiar selección')),
          ]),
        ),
      Container(
        decoration: BoxDecoration(color: cs.surface, borderRadius: BorderRadius.circular(10), border: Border.all(color: cs.outlineVariant.withAlpha(110))),
        clipBehavior: Clip.antiAlias,
        child: LayoutBuilder(builder: (ctx, c) {
          final w = c.maxWidth < _tableMinWidth ? _tableMinWidth : c.maxWidth;
          return SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: SizedBox(
              width: w,
              child: Column(children: [
                Container(
                  color: cs.surfaceContainerHighest.withAlpha(120),
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(children: [
                    SizedBox(width: 44, child: Checkbox(value: allOnPage, onChanged: (v) => setState(() { for (final p in paged) { v == true ? _sel.add(p.id) : _sel.remove(p.id); } }))),
                    head('Fecha', 9, sortKey: 'fecha'), head('Método', 9), head('Monto', 9, right: true, sortKey: 'monto'), head('Cliente', 24, sortKey: 'cliente'), head('Pedido', 9), head('Cuenta destino', 12),
                    head('Vendedor', 11), head('Envía', 12), head('Referencia', 13), head('Comp.', 5),
                    const SizedBox(width: 340, child: Padding(padding: EdgeInsets.only(left: 6, right: 14), child: Text('ACCIONES', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, letterSpacing: .4)))),
                  ]),
                ),
                for (final p in paged)
                  InkWell(
                    onTap: () => _showPagoModal(p),
                    child: Container(
                      decoration: BoxDecoration(border: Border(top: BorderSide(color: cs.outlineVariant.withAlpha(90)))),
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
                        SizedBox(width: 44, child: Checkbox(value: _sel.contains(p.id), onChanged: (v) => setState(() => v == true ? _sel.add(p.id) : _sel.remove(p.id)))),
                        cell(9, txt(_date.format(p.createdAt))),
                        cell(9, Row(children: [MethodIcon(p.method, methodByKey(p.method).icon, size: 16, color: cs.primary), const SizedBox(width: 5), Flexible(child: Text(p.methodLabel, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)))])),
                        cell(9, txt(fmtMoney(p.amount, p.currency), bold: true, right: true)),
                        cell(24, Row(children: [Flexible(child: txt(p.clientName)), if (_badges(p).isNotEmpty) const Padding(padding: EdgeInsets.only(left: 4), child: Icon(Icons.info_outline_rounded, size: 15, color: Color(0xFFB45309)))])),
                        cell(9, txt(p.coversSeveral ? p.invoices.map((i) => '#${i.saleNumber ?? i.cuentaId}').join(' + ') : '#${p.saleNumber ?? p.cuentaId}${p.isContado ? ' · contado' : ''}')),
                        cell(12, txt(p.accountLabel ?? '')),
                        cell(11, txt(p.sellerName ?? '')),
                        cell(12, txt(p.senderName ?? '')),
                        cell(13, txt(p.reference ?? '')),
                        cell(5, p.photos.isEmpty
                            ? const SizedBox.shrink()
                            : Align(
                                alignment: Alignment.centerLeft,
                                child: InkWell(
                                  onTap: () => showProductGallery(context, name: '${p.methodLabel} · ${fmtMoney(p.amount, p.currency)}', urls: p.photos, subtitle: p.clientName),
                                  child: Container(
                                    width: 30, height: 38,
                                    decoration: BoxDecoration(borderRadius: BorderRadius.circular(4), border: Border.all(color: cs.outlineVariant)),
                                    clipBehavior: Clip.antiAlias,
                                    child: Image.network(p.photos.first, fit: BoxFit.cover, errorBuilder: (_, __, ___) => const Icon(Icons.image_outlined, size: 16)),
                                  ),
                                ),
                              )),
                        SizedBox(
                          width: 340,
                          child: Padding(
                            padding: const EdgeInsets.only(left: 6, right: 14),
                            child: Row(mainAxisSize: MainAxisSize.min, children: [
                              FilledButton(style: FilledButton.styleFrom(visualDensity: VisualDensity.compact), onPressed: () => _confirm(p), child: const Text('Confirmar')),
                              const SizedBox(width: 8),
                              OutlinedButton(style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact), onPressed: () => _reject(p), child: const Text('Rechazar')),
                              _pagoActionsMenu(p),
                            ]),
                          ),
                        ),
                      ]),
                    ),
                  ),
              ]),
            ),
          );
        }),
      ),
    ]);
  }

  /// Modal con TODO lo relacionado con un cobro: datos del pago, avisos y facturas a las que se aplica.
  Future<void> _showPagoModal(CobranzaPago p) {
    final cs = Theme.of(context).colorScheme;
    final warns = _warns[p.id] ?? const <String>[];
    Widget sec(String t) => Padding(padding: const EdgeInsets.only(top: 14, bottom: 6), child: Text(t, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14)));
    Widget kv(String k, String? v) => (v == null || v.isEmpty)
        ? const SizedBox.shrink()
        : Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SizedBox(width: 150, child: Text(k, style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant))),
              Expanded(child: SelectableText(v, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600))),
            ]),
          );
    Widget note(String title, List<String> lines, Color color) => Container(
          width: double.infinity,
          margin: const EdgeInsets.only(top: 8),
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(color: color.withAlpha(24), borderRadius: BorderRadius.circular(8), border: Border.all(color: color.withAlpha(130))),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5, color: color)),
            for (final l in lines) Padding(padding: const EdgeInsets.only(top: 3), child: Text(l, style: TextStyle(fontSize: 12.5, color: color))),
          ]),
        );
    final invoices = p.invoices.isNotEmpty ? p.invoices : [(cuentaId: p.cuentaId as int?, saleNumber: p.saleNumber, usd: p.amountUsd)];
    return showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        insetPadding: const EdgeInsets.all(16),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760, maxHeight: 760),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 8, 0),
              child: Row(children: [
                MethodIcon(p.method, methodByKey(p.method).icon, size: 22, color: cs.primary),
                const SizedBox(width: 8),
                Expanded(child: Text('${p.methodLabel} · ${fmtMoney(p.amount, p.currency)}', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 18))),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(color: p.statusColor.withAlpha(30), borderRadius: BorderRadius.circular(10)),
                  child: Text(p.statusLabel, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: p.statusColor)),
                ),
                IconButton(onPressed: () => Navigator.pop(ctx), icon: const Icon(Icons.close_rounded)),
              ]),
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  if (warns.isNotEmpty) note('⚠ Posible pago duplicado', warns, const Color(0xFFB45309)),
                  if (p.mismatch)
                    note(p.authorizedNote == null ? 'Con diferencia' : 'Diferencia autorizada', [
                      p.authorizedNote == null
                          ? 'El comprobante dice ${p.detectedAmount == null ? '—' : fmtMoney(p.detectedAmount!, p.currency)} y el vendedor cobró ${fmtMoney(p.amount, p.currency)}. Solo Oficina puede autorizarlo.'
                          : '${p.authorizedNote}',
                    ], cs.error),
                  if (p.coversSeveral)
                    note('Pago que cubre varios pedidos', [for (final i in p.invoices) '#${i.saleNumber ?? i.cuentaId}: \$${i.usd.toStringAsFixed(2)}'], cs.primary),
                  if (p.creditUsd > 0.004)
                    note('Excedente de \$${p.creditUsd.toStringAsFixed(2)}', ['Al confirmarse se aplica solo a otra factura abierta del cliente; si no hay, queda a favor para su próximo pedido.'], const Color(0xFF16A34A)),
                  if (p.excessAppliedText != null) note('Excedente aplicado', ['Aplicado a: ${p.excessAppliedText}'], const Color(0xFF16A34A)),
                  sec('Pago'),
                  kv('Registrado', DateFormat('dd/MM/yyyy HH:mm').format(p.createdAt)),
                  kv('Método', p.methodLabel),
                  kv('Monto', fmtMoney(p.amount, p.currency)),
                  if (p.currency != 'USD') kv('Equivale a', '${fmtMoney(p.amountUsd, 'USD')} (tasa ${NumberFormat('#,##0.##', 'es').format(p.rate)})'),
                  kv('Cuenta destino', p.accountLabel),
                  kv('Vendedor', p.sellerName),
                  kv('Tipo de venta', p.isContado ? 'De contado' : 'A crédito'),
                  kv('Envía', p.senderName),
                  kv('Referencia', p.reference),
                  kv('Monto del comprobante', p.detectedAmount == null ? null : fmtMoney(p.detectedAmount!, p.currency)),
                  kv('Fecha del comprobante', p.proofDate == null ? null : _dayFmt.format(p.proofDate!)),
                  kv('Nota', p.note),
                  kv('Motivo de rechazo', p.rejectReason),
                  if (_canEditCommission(p)) ...[
                    const SizedBox(height: 6),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: OutlinedButton.icon(
                        onPressed: () {
                          Navigator.pop(ctx);
                          _editCommission(p);
                        },
                        icon: const Icon(Icons.percent_rounded, size: 16),
                        label: const Text('Comisión del banco'),
                      ),
                    ),
                  ],
                  sec('Cliente y facturas'),
                  kv('Cliente', p.clientName),
                  for (final i in invoices)
                    Container(
                      margin: const EdgeInsets.only(top: 6),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(borderRadius: BorderRadius.circular(8), border: Border.all(color: cs.outlineVariant)),
                      child: Row(children: [
                        Expanded(child: Text('Pedido / factura #${i.saleNumber ?? i.cuentaId}', style: const TextStyle(fontWeight: FontWeight.w700))),
                        Text('Se aplica: \$${i.usd.toStringAsFixed(2)}', style: const TextStyle(fontWeight: FontWeight.w800)),
                      ]),
                    ),
                  if (!p.coversSeveral && p.invoiceTotal > 0) ...[
                    const SizedBox(height: 6),
                    kv('Total de la factura', fmtMoney(p.invoiceTotal, 'USD')),
                    kv('Pagado hasta ahora', fmtMoney(p.invoicePaid, 'USD')),
                    kv('Saldo pendiente', fmtMoney((p.invoiceTotal - p.invoicePaid).clamp(0, double.infinity).toDouble(), 'USD')),
                  ],
                  CobranzaReceiptButtons(pago: p),
                  if (p.photos.isNotEmpty) ...[
                    sec('Comprobantes'),
                    Wrap(spacing: 8, runSpacing: 8, children: [
                      for (var i = 0; i < p.photos.length; i++)
                        InkWell(
                          onTap: () => showProductGallery(context, name: '${p.methodLabel} · ${fmtMoney(p.amount, p.currency)}', urls: p.photos, subtitle: p.clientName, initialIndex: i),
                          child: Container(
                            width: 96, height: 96,
                            decoration: BoxDecoration(borderRadius: BorderRadius.circular(8), border: Border.all(color: cs.outlineVariant)),
                            clipBehavior: Clip.antiAlias,
                            child: Image.network(p.photos[i], fit: BoxFit.cover, errorBuilder: (_, __, ___) => const Icon(Icons.image_outlined)),
                          ),
                        ),
                    ]),
                  ],
                ]),
              ),
            ),
            if (p.status == 'por_confirmar') ...[
              const Divider(height: 1),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
                child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  if ((p.method != 'efectivo' && p.method != 'saldo_favor') || _canChangeRate(p)) ...[
                    Row(children: [
                      if (p.method != 'efectivo' && p.method != 'saldo_favor')
                        Expanded(child: OutlinedButton.icon(onPressed: () { Navigator.pop(ctx); _changeMethod(p); }, icon: const Icon(Icons.swap_horiz_rounded, size: 18), label: const Text('Cambiar método'))),
                      if (p.method != 'efectivo' && p.method != 'saldo_favor' && _canChangeRate(p)) const SizedBox(width: 10),
                      if (_canChangeRate(p))
                        Expanded(child: OutlinedButton.icon(onPressed: () { Navigator.pop(ctx); _changeRate(p); }, icon: const Icon(Icons.currency_exchange_rounded, size: 18), label: const Text('Cambiar tasa'))),
                    ]),
                    const SizedBox(height: 10),
                  ],
                  Row(children: [
                    Expanded(child: OutlinedButton.icon(onPressed: () { Navigator.pop(ctx); _reject(p); }, icon: const Icon(Icons.close_rounded, size: 18), label: const Text('Rechazar'))),
                    const SizedBox(width: 10),
                    Expanded(child: FilledButton.icon(onPressed: () { Navigator.pop(ctx); _confirm(p); }, icon: const Icon(Icons.check_rounded, size: 18), label: const Text('Confirmar'))),
                  ]),
                ]),
              ),
            ],
          ]),
        ),
      ),
    );
  }

  /// Confirma varios cobros de una vez. Los que tienen diferencia de monto se dejan fuera (necesitan una nota de autorización cada uno).
  Future<void> _confirmMany(List<CobranzaPago> sel) async {
    final skipped = [for (final p in sel) if (p.mismatch) p];
    final todo = [for (final p in sel) if (!p.mismatch) p];
    if (todo.isEmpty) {
      _snack('Los cobros marcados tienen diferencia de monto: confírmalos uno por uno con su nota.');
      return;
    }
    final warned = todo.where((p) => (_warns[p.id] ?? const []).isNotEmpty).toList();
    final total = todo.fold<double>(0, (s, p) => s + p.amountUsd);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Confirmar ${todo.length} cobro${todo.length == 1 ? '' : 's'}'),
        content: SizedBox(
          width: 460,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('¿Ya verificaste en las cuentas que estos pagos entraron? Total: ${fmtMoney(total, 'USD')}.'),
              const SizedBox(height: 8),
              for (final p in todo)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Text('• ${p.methodLabel} ${fmtMoney(p.amount, p.currency)} · ${p.clientName} · #${p.saleNumber ?? p.cuentaId}${(_warns[p.id] ?? const []).isNotEmpty ? '  ⚠' : ''}', style: const TextStyle(fontSize: 12.5)),
                ),
              if (warned.isNotEmpty) ...[
                const SizedBox(height: 10),
                Text('⚠ ${warned.length} tiene${warned.length == 1 ? '' : 'n'} aviso de posible duplicado (marcados con ⚠). Revísalos antes de confirmar.', style: const TextStyle(fontSize: 12.5, color: Color(0xFF92400E), fontWeight: FontWeight.w700)),
              ],
              if (skipped.isNotEmpty) ...[
                const SizedBox(height: 10),
                Text('${skipped.length} con diferencia de monto no se incluyen (se confirman uno por uno).', style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
              ],
            ]),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Todavía no')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Sí, confirmar todos')),
        ],
      ),
    );
    if (ok != true) return;
    final done = <int>[];
    final rejected = <int>[];
    final failed = <String>[];
    for (final p in todo) {
      try {
        final msg = await SupabaseService.confirmCobranzaPago(p.id);
        if (msg.startsWith('Rechazado')) {
          rejected.add(p.id);
        } else {
          done.add(p.id);
        }
      } catch (e) {
        failed.add('${p.clientName} #${p.saleNumber ?? p.cuentaId}: ${_clean(e)}');
      }
    }
    setState(() => _sel.removeAll({...done, ...rejected}));
    final parts = <String>[
      if (done.isNotEmpty) '${done.length} confirmado${done.length == 1 ? '' : 's'}',
      if (rejected.isNotEmpty) '${rejected.length} rechazado${rejected.length == 1 ? '' : 's'} (no coincide con Binance Pay)',
      if (failed.isNotEmpty) '${failed.length} con error: ${failed.first}',
    ];
    _snack(parts.join(', '));
    await _load();
    for (final id in done) {
      await _emailReceipt(id, quiet: true);
    }
  }

  Widget _empty(String t) => ListView(children: [
        const SizedBox(height: 90),
        Center(child: Padding(padding: const EdgeInsets.symmetric(horizontal: 30), child: Text(t, textAlign: TextAlign.center, style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)))),
      ]);

  Widget _list(List<CobranzaPago> items, String emptyText, {bool actions = false, String? pageKey, Widget? header}) {
    if (items.isEmpty) {
      return RefreshIndicator(
        onRefresh: _load,
        child: header == null ? _empty(emptyText) : ListView(padding: const EdgeInsets.all(16), children: [header, const SizedBox(height: 40), Center(child: Text(emptyText, textAlign: TextAlign.center))]),
      );
    }
    final key = pageKey ?? emptyText;
    final page = PagerBar.clampPage(_pageOf[key] ?? 0, items.length, _pageSize);
    final paged = items.skip(page * _pageSize).take(_pageSize).toList();
    return Column(
      children: [
        Expanded(
          child: RefreshIndicator(
            onRefresh: _load,
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (header != null) header,
                // Oficina: tabla con selección múltiple; el resto, tarjetas (1 columna en celular, 2 en pantallas anchas y 3 en muy anchas)
                if (actions && widget.office)
                  _pcTable(paged)
                else
                LayoutBuilder(builder: (ctx, c) {
                  final cols = c.maxWidth >= 1500 ? 3 : (c.maxWidth >= 950 ? 2 : 1);
                  final w = (c.maxWidth - (cols - 1) * 12) / cols;
                  return Wrap(spacing: 12, runSpacing: 0, children: [
                    for (final p in paged)
                      SizedBox(
                        width: w,
                        child: _card(p, actions: [
                    if (actions && widget.office && p.status == 'por_confirmar') ...[
                      FilledButton.icon(onPressed: () => _confirm(p), icon: const Icon(Icons.check_rounded, size: 18), label: const Text('Confirmar')),
                      OutlinedButton.icon(onPressed: () => _reject(p), icon: const Icon(Icons.close_rounded, size: 18), label: const Text('Rechazar')),
                    ],
                    // se registró con un método equivocado (p. ej. Zelle y era Binance): se corrige mientras no esté confirmado
                    if (p.status == 'por_confirmar' && p.method != 'efectivo' && p.method != 'saldo_favor')
                      OutlinedButton.icon(onPressed: () => _changeMethod(p), icon: const Icon(Icons.swap_horiz_rounded, size: 18), label: const Text('Cambiar método')),
                    if (_canChangeRate(p))
                      OutlinedButton.icon(onPressed: () => _changeRate(p), icon: const Icon(Icons.currency_exchange_rounded, size: 18), label: const Text('Cambiar tasa')),
                  ]),
                      ),
                  ]);
                }),
              ],
            ),
          ),
        ),
        PagerBar(
          total: items.length,
          pageSize: _pageSize,
          page: page,
          itemsLabel: 'Cobros',
          trailing: widget.office ? null : _sumLabel(items),
          sizes: const [5, 10, 20, 50],
          onPageSizeChanged: (v) => setState(() {
            _pageSize = v;
            _pageOf.clear();
          }),
          onPageChanged: (pg) => setState(() => _pageOf[key] = pg),
        ),
      ],
    );
  }

  Widget _transitTab() {
    final transit = _by({'en_transito'});
    if (transit.isEmpty) {
      return RefreshIndicator(onRefresh: _load, child: _empty(widget.office ? 'Ningún vendedor tiene efectivo en tránsito.' : 'No tienes efectivo en tránsito.'));
    }
    final bySeller = <int, List<CobranzaPago>>{};
    for (final p in transit) {
      bySeller.putIfAbsent(p.sellerId ?? -1, () => []).add(p);
    }
    final cs = Theme.of(context).colorScheme;
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          for (final e in bySeller.entries) ...[
            Container(
              padding: const EdgeInsets.all(12),
              margin: const EdgeInsets.only(bottom: 8),
              decoration: BoxDecoration(color: Colors.amber.withAlpha(35), borderRadius: BorderRadius.circular(12)),
              child: Row(
                children: [
                  Icon(Icons.local_shipping_outlined, color: Colors.amber.shade900),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(e.value.first.sellerName ?? 'Sin vendedor', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                        Text(
                          widget.office ? 'Tiene en tránsito: ' : 'Tienes en tránsito: ',
                          style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
                        ),
                        Text(
                          [
                            fmtMoney(e.value.where((p) => p.currency == 'USD').fold<double>(0, (s, p) => s + p.amount), 'USD'),
                            fmtMoney(e.value.where((p) => p.currency == 'COP').fold<double>(0, (s, p) => s + p.amount), 'COP'),
                          ].join('   +   '),
                          style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14),
                        ),
                      ],
                    ),
                  ),
                  if (widget.office && e.key != -1)
                    FilledButton.icon(
                      onPressed: () => _receive(e.key, e.value.first.sellerName ?? 'vendedor', e.value),
                      icon: const Icon(Icons.inventory_rounded, size: 18),
                      label: const Text('Recibir entrega'),
                    ),
                ],
              ),
            ),
            for (final p in e.value)
              _card(p, actions: [
                if (widget.office) OutlinedButton.icon(onPressed: () => _reject(p), icon: const Icon(Icons.close_rounded, size: 18), label: const Text('Rechazar')),
              ]),
            const SizedBox(height: 8),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final porConfirmar = _by({'por_confirmar'});
    final transit = _by({'en_transito'});
    final approved = _by({'recibido', 'confirmado'});
    final rejected = _by({'rechazado'});
    if (widget.section == 'por_confirmar') {
      if (_loading) return const Center(child: CircularProgressIndicator());
      if (_error != null) {
        return Center(child: Column(mainAxisSize: MainAxisSize.min, children: [Text('No se pudo cargar la cobranza.\n$_error', textAlign: TextAlign.center), const SizedBox(height: 8), OutlinedButton(onPressed: _load, child: const Text('Reintentar'))]));
      }
      return Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 2200),
          child: _list(_sq(_applyFilters(porConfirmar)), _pcEmpty(), actions: true, pageKey: 'pc', header: _pendingHeader(porConfirmar)),
        ),
      );
    }
    final vSrcs = <List<CobranzaPago>>[[...transit, ...porConfirmar], approved, rejected, _all];
    return Scaffold(
      appBar: AppBar(
        leading: widget.onBack == null ? null : IconButton(icon: const Icon(Icons.arrow_back), onPressed: widget.onBack),
        automaticallyImplyLeading: widget.onBack == null,
        title: Text(widget.office ? 'Cobranza' : 'Mis cobros'),
        // Pestañas centradas (en celular, con desplazamiento si no caben)
        bottom: !widget.office ? null : PreferredSize(
          preferredSize: const Size.fromHeight(kTextTabBarHeight),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 2200),
              child: TabBar(
                controller: _tabs,
                isScrollable: MediaQuery.of(context).size.width < 560,
                tabAlignment: MediaQuery.of(context).size.width < 560 ? TabAlignment.start : TabAlignment.fill,
                tabs: widget.office
                    ? [Tab(text: 'Por confirmar (${porConfirmar.length})'), Tab(text: 'En tránsito (${transit.length})')]
                    : [Tab(text: 'Pendientes (${porConfirmar.length + transit.length})'), Tab(text: 'Aprobados (${approved.length})'), Tab(text: 'Rechazados (${rejected.length})'), Tab(text: 'Todos (${_all.length})')],
              ),
            ),
          ),
        ),
        // barra unificada: imprimir, exportar, enviar por correo y por WhatsApp (la lista se actualiza sola)
        actions: !widget.office ? _vendorActions() : [
          if (!widget.office) Tooltip(message: 'Mis recibos de entrega de efectivo', child: IconButton(onPressed: () => showEntregasRecibos(context), icon: const Icon(Icons.receipt_long_outlined))),
          if (!DashboardAccess.cxcReadOnly)
            appBarAction(
              context,
              icon: Icons.savings_outlined,
              label: 'Pago adelantado',
              tooltip: 'Recibir un pago de un cliente que aún no tiene factura (queda como saldo a favor)',
              onPressed: () async {
                if (await startAdvancePayment(context) && mounted) {
                  _snack('Pago adelantado registrado. Queda como saldo a favor cuando lo confirmes.');
                  await _load();
                }
              },
            ),
          Tooltip(message: 'Imprimir', child: IconButton(onPressed: _printList, icon: const Icon(Icons.print_rounded))),
          PopupMenuButton<String>(
            tooltip: 'Exportar',
            icon: const Icon(Icons.download_rounded),
            onSelected: _exportList,
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'pdf', child: ListTile(leading: Icon(Icons.picture_as_pdf_outlined), title: Text('PDF'), dense: true, contentPadding: EdgeInsets.zero)),
              PopupMenuItem(value: 'xlsx', child: ListTile(leading: Icon(Icons.table_chart_outlined), title: Text('Excel (.xlsx)'), dense: true, contentPadding: EdgeInsets.zero)),
              PopupMenuItem(value: 'csv', child: ListTile(leading: Icon(Icons.description_outlined), title: Text('CSV'), dense: true, contentPadding: EdgeInsets.zero)),
            ],
          ),
          Tooltip(message: 'Enviar por correo', child: IconButton(onPressed: _emailList, icon: const Icon(Icons.mail_outline_rounded))),
          Tooltip(message: 'Enviar por WhatsApp (PDF)', child: IconButton(onPressed: _whatsappList, icon: const Icon(Icons.chat_outlined))),
          const SizedBox(width: 4),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(child: Column(mainAxisSize: MainAxisSize.min, children: [Text('No se pudo cargar la cobranza.\n$_error', textAlign: TextAlign.center), const SizedBox(height: 8), OutlinedButton(onPressed: _load, child: const Text('Reintentar'))]))
              : Align(
                  alignment: Alignment.topCenter,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 2200),
                    child: Column(children: [
                      if (!widget.office) ...[
                        // el tablero de tarjetas se puede recoger a una línea con lo esencial (en celular) y volver a abrir con un toque
                        CollapsibleHeader(summary: _boardSummary(), child: _vendorBoard()),
                        _vendorViews(),
                        _vendorHeader(porConfirmar.length + transit.length, approved.length, rejected.length, _all.length, vSrcs),
                      ],
                      if (!widget.office && _vView != 2)
                        Expanded(
                          child: AnimatedBuilder(
                            animation: _tabs,
                            builder: (_, __) {
                              // mismos filtros y misma lista (según el estado elegido) que en Movimientos; los rechazados solo salen si se elige «Rechazados»
                              var l = _sq(_applyFilters(vSrcs[_tabs.index]));
                              if (_tabs.index != 2) l = l.where((p) => p.status != 'rechazado').toList();
                              return _vView == 0
                                  ? ResumenPorMetodo(pagos: l, selectedMethod: _fMethod, onMethod: (m) => _up(() => _fMethod = m))
                                  : IngresosPorFactura(pagos: l, onOpenInvoice: (id) => pushRoleScreen(context, RoleCxcScreen(openCuentaId: id, initialFilter: 'todas')));
                            },
                          ),
                        )
                      else
                      Expanded(child: TabBarView(
                      controller: _tabs,
                      children: widget.office
                          ? [
                              _list(_sq(_applyFilters(porConfirmar)), _pcEmpty(), actions: true, pageKey: 'pc', header: _pendingHeader(porConfirmar)),
                              _transitTab(),
                            ]
                          : [
                              _vList(vSrcs[0], 'No tienes cobros pendientes.\nLo que cobres aparece aquí hasta que lo entregues en la oficina o Oficina lo confirme.', 'pend'),
                              _vList(vSrcs[1], 'Todavía no hay cobros aprobados.', 'apr'),
                              _vList(vSrcs[2], 'No tienes cobros rechazados.', 'rech'),
                              _vList(vSrcs[3], 'Todavía no hay cobros.', 'todos'),
                            ],
                    )),
                      if (widget.office)
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                          decoration: BoxDecoration(color: cs.surfaceContainerHighest.withAlpha(90), border: Border(top: BorderSide(color: cs.outlineVariant))),
                          child: Wrap(alignment: WrapAlignment.center, crossAxisAlignment: WrapCrossAlignment.center, spacing: 8, children: [
                            Text('Los cobros ya aprobados están en:', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
                            TextButton.icon(
                              onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const PettyCashScreen(initialBank: true))),
                              icon: const Icon(Icons.account_balance_outlined, size: 18),
                              label: const Text('Bancos (Zelle, Bs, Binance, Bancolombia)'),
                            ),
                            TextButton.icon(
                              onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const PettyCashScreen())),
                              icon: const Icon(Icons.payments_outlined, size: 18),
                              label: const Text('Caja (efectivo)'),
                            ),
                          ]),
                        ),
                    ]),
                  ),
                ),
      backgroundColor: cs.surface,
    );
  }
}

/// Totales de lo que se ve en una lista de cobros (en dólares; los rechazados no suman).
class _Tot {
  final double aprob, pend, rech;
  final int nAprob, nPend, nRech;
  final Map<String, double> byCur;
  const _Tot({required this.aprob, required this.pend, required this.rech, required this.nAprob, required this.nPend, required this.nRech, required this.byCur});
  double get total => aprob + pend;
}
