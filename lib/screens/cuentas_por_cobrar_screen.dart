import '../utils/seller_name.dart';
import '../services/accounting_service.dart';
import 'cxc_internas_tab.dart';
import '../utils/app_visible.dart';
import '../utils/rif_search.dart';
import '../widgets/cxc_invoice_detail.dart';
import '../widgets/advance_payment.dart';
import '../widgets/app_bar_action.dart';
import 'petty_cash_screen.dart';
import '../services/cobranza_watcher.dart';
import 'dart:async';
import '../utils/document_email.dart';
import '../widgets/pager_bar.dart';
import 'package:flutter/material.dart';
import '../models/cobranza.dart';
import 'cobranza_register_screen.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/cuenta_por_cobrar.dart';
import 'cobranza_screen.dart';
import '../widgets/cobranza_pagos_section.dart';
import '../widgets/collapsible_header.dart';
import '../widgets/filter_select_box.dart';
import '../models/cpc_abono.dart';
import '../services/supabase_service.dart';
import '../utils/notification_helper.dart';
import '../services/dashboard_access.dart';
import '../services/role_session.dart';
import '../services/cxc_export_service.dart';
import 'sale_invoice_screen.dart';
import '../widgets/search_field_box.dart';

final _dateFmt = DateFormat('dd/MM/yyyy');
final _currFmt = NumberFormat('#,##0.00', 'es');

// Anchos de columna compartidos entre el encabezado y cada fila, para que
// N° Factura, Total, Saldo, etc. queden siempre alineados entre cuentas
// (el nombre del cliente es más ancho a pedido del usuario).
// Cliente · N° Factura · Total · Abonado · Saldo · Emisión · Vencimiento ·
// Vence en · Vendedor · Acciones
const List<int> _kColFlex = [8, 2, 2, 2, 2, 2, 2, 2, 4, 5];

// "Marcar pagado" está oculto: cierra la factura sin registrar el cobro (no entra a Caja ni Bancos). Se reactiva con una función nueva.
const bool _kShowMarkPaid = false;

// Columna "Antigüedad" (días desde la emisión): solo la ven Cobranza y los administradores. Va entre "Vence en" y "Vendedor".
const int _kAgeFlex = 2;
bool _kShowAge = false;
({bool enabled, int days, String basis})? _kAgeRule; // regla de "factura antigua" (días y desde cuándo se cuentan)

/// Días desde la emisión, en verde; en rojo cuando ya cumplieron la regla (solo pueden despacharse de contado).
Widget _ageCell(CuentaPorCobrar c, TextStyle valueStyle) {
  var text = '—';
  Color? color;
  if (!c.isPaid) {
    final n = DateTime.now();
    final today = DateTime(n.year, n.month, n.day);
    int diff(DateTime d) => today.difference(DateTime(d.year, d.month, d.day)).inDays;
    final fromIssue = diff(c.issueDate);
    text = '$fromIssue ${fromIssue == 1 ? 'día' : 'días'}';
    final r = _kAgeRule;
    if (r != null && r.enabled) {
      final counted = r.basis == 'vencimiento' ? diff(c.dueDate) : fromIssue;
      color = counted >= r.days ? const Color(0xFFD32F2F) : const Color(0xFF2E7D32);
    }
  }
  return Expanded(
    flex: _kAgeFlex,
    child: Padding(
      padding: const EdgeInsets.only(right: 20),
      child: Text(text, textAlign: TextAlign.center, overflow: TextOverflow.ellipsis, style: valueStyle.copyWith(color: color, fontWeight: color == null ? null : FontWeight.w800)),
    ),
  );
}

/// ¿La factura ya cumple la regla de antigüedad (días tomados de las reglas de crédito)? Debe coincidir con lo que se pinta en rojo en la columna.
bool _isOldInvoice(CuentaPorCobrar c) {
  if (c.isPaid) return false;
  final r = _kAgeRule;
  final n = DateTime.now();
  final today = DateTime(n.year, n.month, n.day);
  final d = r != null && r.basis == 'vencimiento' ? c.dueDate : c.issueDate;
  return today.difference(DateTime(d.year, d.month, d.day)).inDays >= (r?.days ?? 50);
}

class CuentasPorCobrarScreen extends StatefulWidget {
  // Cuando se pasa un token, la pantalla carga los datos por el enlace de
  // demo (sin sesión) y queda en modo de solo lectura: sin botón de
  // imprimir/exportar y sin las acciones (extender/abonar/pagado) de cada
  // fila, ya que esas cuentas no tienen id real con el que operar.
  final String? demoToken;
  final bool viewerMode;
  final bool openCobranza; // abre directo en Cobranza (submenú de la barra lateral)
  const CuentasPorCobrarScreen({super.key, this.demoToken, this.viewerMode = false, this.openCobranza = false});

  @override
  State<CuentasPorCobrarScreen> createState() => _CuentasPorCobrarScreenState();
}

// Campos de ordenamiento disponibles
enum _SortField { cliente, factura, total, abonado, saldo, emision, vencimiento, vendedor, antiguedad }

// Ventas (purchase_id) con detalle cargado: solo a esas se les muestra el
// ícono de ver comprobante.
final Set<String> _kCxcWithDetail = {};
/// Con filtro por método/cuenta: lo realmente acreditado por factura (se recalcula en cada filtrado).
final Map<int, double> _kPaidFilter = {};

class _CuentasPorCobrarScreenState extends State<CuentasPorCobrarScreen> {
  List<CuentaPorCobrar> _cuentas = [];
  bool _loading = true;
  String _filter = 'porcobrar';
  String? _typeFilter; // null = todas, 'contado' o 'credito'
  Map<String, String> _sellerByPurchase = {};
  String? _sellerFilter;
  /// Con el estado "Pagado" o "Parcial" las fechas son del día en que se pagó (abonos); con los demás estados, de la emisión de la factura.
  /// Sin fechas, "Pagado" muestra todo lo pagado, de hoy hacia atrás.
  bool get _dateByPayment => _filter == 'pagado' || _filter == 'parcial';
  // pagos de cada factura (método y cuenta destino) para filtrar por cómo se pagó
  Map<int, List<CobranzaPago>> _pagosByCuenta = {};
  List<Map<String, dynamic>> _creditList = []; // clientes con saldo a favor (separado de lo que deben)
  String? _methodFilter; // "Zelle", "Efectivo"... (el nombre del método)
  String? _accountFilter; // cuenta destino (por ejemplo "Trading Group LLC")
  DateTime? _fromDate;
  DateTime? _toDate;

  // Paginación
  int _pageSize = PagerBar.initialSize(20); // en celular abre en 5
  int _page = 0;

  // Servidor: cada página trae solo sus filas (get_cxc_page). Con el filtro por método/cuenta (o en demo/visor) se carga todo, como antes.
  bool _legacy = false; // _cuentas tiene TODAS las facturas
  bool _ready = false;
  bool _pageLoading = false;
  int _reqId = 0;
  String _sig = '';
  String _sigSearch = '';
  Timer? _queryTimer;
  int _totalCount = 0;
  double _sumTotal = 0, _sumPaid = 0, _sumBalance = 0;
  Map<String, dynamic> _summary = {};
  List<({String method, String account})> _payOpts = [];
  List<CuentaPorCobrar>? _printPool; // facturas del informe en curso (modo servidor)

  bool get _needLegacy => widget.demoToken != null || widget.viewerMode || _methodFilter != null || _accountFilter != null;

  /// Todo lo que cambia el resultado de la lista: si cambia, se pide la página de nuevo al servidor.
  String _currentSig() => [_filter, _typeFilter, _sellerFilter, _searchCtrl.text.trim(), _fromDate, _toDate, _sortField.name, _sortAsc, _page, _pageSize, _methodFilter, _accountFilter].join('|');

  String? _sellerOf(CuentaPorCobrar c) =>
      c.sellerName ?? (c.purchaseId == null ? null : _sellerByPurchase[c.purchaseId]);

  List<String> get _allSellerNames {
    if (!_legacy && _summary['sellers'] is List) return [for (final x in (_summary['sellers'] as List)) '$x'];
    final names = <String>{
      ..._sellerByPurchase.values,
      ..._cuentas.where((c) => c.sellerName != null).map((c) => c.sellerName!),
    };
    return names.toList()..sort();
  }

  // Búsqueda y orden
  final _searchCtrl = TextEditingController();
  // Por defecto: la factura más reciente primero (fecha de vencimiento
  // descendente) — suele ser lo que se necesita ver de un vistazo.
  _SortField _sortField = _SortField.vencimiento;
  bool _sortAsc = false;

  static const _kPrefFilter = 'cxc_filter';
  static const _kPrefSortField = 'cxc_sort_field';
  static const _kPrefSortAsc = 'cxc_sort_asc';
  static const _kPrefSeller = 'cxc_seller_filter';
  static const _kPrefPageSize = 'cxc_page_size';

  @override
  void initState() {
    super.initState();
    _kShowAge = _esAdminCxc && !DashboardAccess.cxcReadOnly;
    if (_kShowAge) {
      SupabaseService.getCreditAgeRule().then((r) {
        if (mounted) setState(() => _kAgeRule = r);
      }).catchError((_) {});
    }
    _restorePrefs().then((_) => _load());
    if (widget.demoToken == null && !widget.viewerMode) _checkOther();
    _searchCtrl.addListener(() => setState(() => _page = 0));
  }

  /// Recuerda el último filtro, vendedor y orden que se usaron, para no
  /// tener que volver a elegirlos cada vez que se entra a esta pantalla.
  Future<void> _restorePrefs() async {
    final prefs = await SharedPreferences.getInstance();
    final filter = prefs.getString(_kPrefFilter);
    if (filter != null) _filter = filter == 'pendiente' ? 'porcobrar' : filter; // "Pendiente" ya no existe como filtro aparte de "Con deuda"
    final sortFieldName = prefs.getString(_kPrefSortField);
    if (sortFieldName != null) {
      _sortField = _SortField.values.firstWhere(
          (f) => f.name == sortFieldName, orElse: () => _SortField.vencimiento);
    }
    _sortAsc = prefs.getBool(_kPrefSortAsc) ?? _sortAsc;
    _sellerFilter = prefs.getString(_kPrefSeller);
    if (!PagerBar.isNarrow) _pageSize = prefs.getInt(_kPrefPageSize) ?? _pageSize; // en celular siempre abre en 5
  }

  Future<void> _savePrefs() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kPrefFilter, _filter);
    await prefs.setString(_kPrefSortField, _sortField.name);
    await prefs.setBool(_kPrefSortAsc, _sortAsc);
    await prefs.setInt(_kPrefPageSize, _pageSize);
    if (_sellerFilter != null) {
      await prefs.setString(_kPrefSeller, _sellerFilter!);
    } else {
      await prefs.remove(_kPrefSeller);
    }
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  List<CxcExportRow> _toExportRows(List<CuentaPorCobrar> list, [Map<int, List<CxcPayLine>> pays = const {}]) {
    return list
        .map((c) => CxcExportRow(
              groupName: c.clientName ?? 'Sin cliente',
              contactRif: c.clientRif,
              saleNumber: c.saleNumber != null ? '#${c.saleNumber}' : '—',
              total: c.totalAmount,
              paid: _kPaidFilter[c.id] ?? c.collectedAmount,
              balance: c.balance,
              issueDate: c.issueDate,
              dueDate: c.dueDate,
              status: (!c.isPaid && !c.isContado) ? _estadoConDias(c) : c.statusLabel,
              seller: _sellerOf(c) ?? '',
              pays: c.id == null ? const [] : (pays[c.id!] ?? const []),
            ))
        .toList();
  }

  /// Pagos recibidos por factura (método, día y reparto cuando un pago cubrió varias facturas). Si no se pueden traer, el reporte sale sin ese detalle.
  Future<Map<int, List<CxcPayLine>>> _loadPayLines() async {
    final out = <int, List<CxcPayLine>>{};
    try {
      final all = await SupabaseService.getRoleCobranzas();
      for (final p in all) {
        if (p.status == 'rechazado') continue;
        // lo que aún se debe de cada factura (con todas las cuentas, aunque el filtro de la lista no las muestre)
        double? owed(int? id) {
          for (final c in (_printPool ?? _cuentas)) {
            if (c.id == id) return c.balance;
          }
          return null;
        }

        final inv = <({String sale, double usd, double? balance, int? cuentaId})>[
          for (final i in p.invoices) (sale: i.saleNumber != null ? '#${i.saleNumber}' : '#${i.cuentaId}', usd: i.usd, balance: owed(i.cuentaId), cuentaId: i.cuentaId),
        ];
        if (inv.isEmpty) inv.add((sale: p.saleNumber != null ? '#${p.saleNumber}' : '#${p.cuentaId}', usd: p.amountUsd, balance: owed(p.cuentaId), cuentaId: p.cuentaId));
        final ids = p.invoices.isEmpty ? [p.cuentaId] : [for (final i in p.invoices) if (i.cuentaId != null) i.cuentaId!];
        for (final id in ids) {
          final mine = p.invoices.isEmpty ? p.amountUsd : p.invoices.firstWhere((i) => i.cuentaId == id).usd;
          out.putIfAbsent(id, () => []).add(CxcPayLine(
                pagoId: p.id,
                client: p.clientName,
                method: p.methodLabel,
                date: p.createdAt,
                thisUsd: mine,
                totalUsd: inv.fold<double>(0, (s, i) => s + i.usd),
                invoices: inv,
              ));
        }
      }
    } catch (_) {}
    return out;
  }

  void _showPrintSheet(List<CuentaPorCobrar> list) {
    var groupBy = CxcGroupBy.cliente;
    var stateOpt = 'pantalla'; // qué estados incluir en el informe (además de lo que ya filtró la pantalla)
    String? methodOpt; // solo facturas con pagos de este método
    var paidOnlyReport = false;
    var useScreen = true; // imprime la lista tal como está en pantalla hasta que se cambie una opción de la hoja
    final isDesktop = MediaQuery.of(context).size.width >= 760;

    bool matchesState(CuentaPorCobrar c) {
      switch (stateOpt) {
        case 'pendiente':
          return c.status == 'pendiente';
        case 'parcial':
          return c.status == 'parcial';
        case 'vencido':
          return c.isOverdue;
        case 'pagado':
          return c.isPaid;
        case 'condeuda':
          return !c.isPaid;
        default:
          return true;
      }
    }

    Widget builder(BuildContext ctx, StateSetter setModal) {
      Future<void> run(Future<void> Function(List<CxcExportRow>, CxcGroupBy) action) async {
        Navigator.pop(ctx);
        final pays = await _loadPayLines();
        final base = [for (final c in list) if (matchesState(c)) c];
        // si un pago cubrió otra factura que el filtro dejó fuera, esa factura entra también al reporte (el pago se ve completo)
        final ids = {for (final c in base) c.id};
        final extra = <CuentaPorCobrar>[];
        for (final c in base) {
          for (final p in pays[c.id] ?? const <CxcPayLine>[]) {
            for (final i in p.invoices) {
              if (i.cuentaId == null || ids.contains(i.cuentaId)) continue;
              final other = (_printPool ?? _cuentas).where((x) => x.id == i.cuentaId).firstOrNull;
              if (other != null) {
                ids.add(i.cuentaId);
                extra.add(other);
              }
            }
          }
        }
        // con un método de pago elegido el informe es de cobros: solo esas facturas y los totales son de lo cobrado
        var rows = _toExportRows([...base, ...(methodOpt == null ? extra : const <CuentaPorCobrar>[])], pays);
        if (methodOpt != null) rows = [for (final r in rows) if (r.pays.any((p) => p.method == methodOpt)) r];
        paidOnlyReport = methodOpt != null || _methodFilter != null || _accountFilter != null;
        if (rows.isEmpty) {
          if (!mounted) return;
          NotificationHelper.showError(context, message: 'No hay cuentas con esas opciones');
          return;
        }
        try {
          await action(rows, groupBy);
        } catch (_) {
          if (!mounted) return;
          NotificationHelper.showError(context, message: 'No se pudo completar la acción');
        }
      }

      Widget groupOption(CxcGroupBy g, String label, IconData icon) {
        final selected = groupBy == g;
        final cs = Theme.of(ctx).colorScheme;
        return GestureDetector(
          onTap: () => setModal(() => groupBy = g),
          child: Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: selected ? cs.primaryContainer.withAlpha(90) : cs.surfaceContainerHighest.withAlpha(90),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: selected ? cs.primary : Colors.transparent, width: 1.4),
            ),
            child: Row(
              children: [
                Icon(icon, size: 18, color: selected ? cs.primary : cs.onSurfaceVariant),
                const SizedBox(width: 10),
                Text(label,
                    style: TextStyle(
                        fontWeight: FontWeight.w600, color: selected ? cs.primary : cs.onSurface)),
                const Spacer(),
                if (selected) Icon(Icons.check_circle_rounded, size: 18, color: cs.primary),
              ],
            ),
          ),
        );
      }

      Widget actionButton(IconData icon, String label, VoidCallback onTap) {
        return OutlinedButton.icon(
          onPressed: onTap,
          icon: Icon(icon, size: 18),
          label: Text(label),
          style: OutlinedButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            alignment: Alignment.centerLeft,
          ),
        );
      }

      return Padding(
        padding: EdgeInsets.fromLTRB(20, 16, 20, 20 + MediaQuery.of(ctx).viewInsets.bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Imprimir / Exportar', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
            const SizedBox(height: 4),
            Text('${[for (final c in list) if (matchesState(c)) c].length} cuentas (según el filtro y búsqueda de la pantalla y lo que elijas aquí)',
                style: TextStyle(fontSize: 12, color: Theme.of(ctx).colorScheme.onSurfaceVariant)),
            const SizedBox(height: 10),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              value: useScreen,
              title: Text('Usar los filtros de la pantalla (${[for (final c in list) if (matchesState(c)) c].length})', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
              subtitle: const Text('Imprime lo mismo que estás viendo. Si cambias una opción de abajo se arma con esa opción.', style: TextStyle(fontSize: 11.5)),
              onChanged: (v) => setModal(() {
                useScreen = v;
                if (v) {
                  stateOpt = 'pantalla';
                  methodOpt = null;
                }
              }),
            ),
            const SizedBox(height: 14),
            const Text('Qué incluir en el informe', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
            const SizedBox(height: 6),
            DropdownButtonFormField<String>(
              value: stateOpt,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Estado', isDense: true, border: OutlineInputBorder()),
              items: const [
                DropdownMenuItem(value: 'pantalla', child: Text('Todas las de la lista')),
                DropdownMenuItem(value: 'condeuda', child: Text('Con deuda (no pagadas)')),
                DropdownMenuItem(value: 'parcial', child: Text('Con abonos')),
                DropdownMenuItem(value: 'vencido', child: Text('Vencidas')),
                DropdownMenuItem(value: 'pagado', child: Text('Pagadas')),
              ],
              onChanged: (v) => setModal(() {
                useScreen = false;
                stateOpt = v ?? 'pantalla';
              }),
            ),
            if (_methodOptions.isNotEmpty) ...[
              const SizedBox(height: 10),
              DropdownButtonFormField<String?>(
                value: _methodOptions.contains(methodOpt) ? methodOpt : null,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Método de pago', isDense: true, border: OutlineInputBorder()),
                items: [
                  const DropdownMenuItem<String?>(value: null, child: Text('Todos los métodos')),
                  for (final m in _methodOptions) DropdownMenuItem<String?>(value: m, child: Text(m)),
                ],
                onChanged: (v) => setModal(() {
                  useScreen = false;
                  methodOpt = v;
                }),
              ),
            ],
            const SizedBox(height: 16),
            const Text('Agrupar por', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
            const SizedBox(height: 8),
            groupOption(CxcGroupBy.cliente, 'Cliente', Icons.person_outline_rounded),
            groupOption(CxcGroupBy.vendedor, 'Vendedor', Icons.badge_outlined),
            groupOption(CxcGroupBy.ninguno, 'Sin agrupar (lista simple)', Icons.list_alt_rounded),
            const SizedBox(height: 12),
            const Text('Acción', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                actionButton(Icons.print_outlined, 'Imprimir',
                    () => run((rows, g) => CxcExportService.printPdf(title: 'Cuentas por Cobrar', rows: rows, groupBy: g, paidOnly: paidOnlyReport))),
                actionButton(Icons.picture_as_pdf_outlined, 'Exportar PDF', () => run((rows, g) =>
                    CxcExportService.sharePdf(
                        title: 'Cuentas por Cobrar', rows: rows, groupBy: g, filename: 'cuentas_por_cobrar.pdf', paidOnly: paidOnlyReport))),
                actionButton(Icons.grid_on_outlined, 'Exportar Excel', () => run((rows, g) =>
                    CxcExportService.exportCsv(rows: rows, groupBy: g, filename: 'cuentas_por_cobrar.csv'))),
                actionButton(Icons.description_outlined, 'Exportar TXT', () => run((rows, g) =>
                    CxcExportService.exportTxt(
                        title: 'Cuentas por Cobrar', rows: rows, groupBy: g, filename: 'cuentas_por_cobrar.txt'))),
                actionButton(Icons.chat_outlined, 'Enviar por WhatsApp', () => run((rows, g) =>
                    CxcExportService.shareWhatsApp(context: context, title: 'Cuentas por Cobrar', rows: rows, groupBy: g))),
                actionButton(Icons.mail_outline_rounded, 'Enviar por correo', () => run((rows, g) async {
                      final pdf = CxcExportService.pdfBytes(title: 'Cuentas por Cobrar', rows: rows, groupBy: g, paidOnly: paidOnlyReport)..ignore();
                      if (!mounted) return;
                      await showEmailPdf(context,
                          docTitle: 'Cuentas por Cobrar', pdf: pdf, filename: 'cuentas_por_cobrar.pdf', summary: [['Cuentas', '${rows.length}']]);
                    })),
              ],
            ),
          ],
        ),
      );
    }

    if (isDesktop) {
      // En escritorio, panel deslizante desde el borde derecho (alto
      // completo, con su propio scroll) en vez de una hoja inferior, que
      // en pantallas anchas quedaba cortada fuera del viewport.
      showGeneralDialog(
        context: context,
        barrierDismissible: true,
        barrierLabel: 'Imprimir',
        barrierColor: Colors.black.withAlpha(70),
        transitionDuration: const Duration(milliseconds: 220),
        pageBuilder: (ctx, anim, secAnim) => const SizedBox.shrink(),
        transitionBuilder: (ctx, anim, secAnim, child) {
          return Align(
            alignment: Alignment.centerRight,
            child: SlideTransition(
              position: Tween<Offset>(begin: const Offset(1, 0), end: Offset.zero)
                  .animate(CurvedAnimation(parent: anim, curve: Curves.easeOutCubic)),
              child: Material(
                elevation: 8,
                child: SizedBox(
                  width: 340,
                  height: MediaQuery.of(ctx).size.height,
                  child: StatefulBuilder(
                    builder: (ctx, setModal) => SingleChildScrollView(
                      child: builder(ctx, setModal),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      );
      return;
    }

    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => StatefulBuilder(builder: (ctx, setModal) => builder(ctx, setModal)),
    );
  }

  bool get _isDemo => widget.demoToken != null || widget.viewerMode;

  /// Entrada de toda recarga (al abrir y después de cada acción): trae la página actual y las tarjetas.
  Future<void> _load() async {
    if (_needLegacy) {
      await _loadAll();
      return;
    }
    await _fetchServer(full: true);
  }

  Future<void> _fetchServer({required bool full}) async {
    final id = ++_reqId;
    _sig = _currentSig();
    _sigSearch = _searchCtrl.text.trim();
    if (mounted) {
      setState(() {
        if (!_ready) _loading = true;
        _pageLoading = true;
      });
    }
    try {
      final pageF = SupabaseService.getCxcPage(
        filter: _filter, type: _typeFilter, seller: _sellerFilter, search: _searchCtrl.text,
        from: _fromDate, to: _toDate, sort: _sortField.name, asc: _sortAsc, page: _page, size: _pageSize,
      );
      final sumF = (full || _summary.isEmpty) ? SupabaseService.getCxcSummary() : null;
      final credF = full ? SupabaseService.getClientCreditsList().catchError((_) => <Map<String, dynamic>>[]) : null;
      final optF = (full || _payOpts.isEmpty) ? SupabaseService.getCxcPayOptions().catchError((_) => <({String method, String account})>[]) : null;
      final page = await pageF;
      final sum = sumF == null ? null : await sumF;
      final cred = credF == null ? null : await credF;
      final opts = optF == null ? null : await optF;
      if (id != _reqId || !mounted) return; // llegó una consulta más nueva: esta ya no sirve
      setState(() {
        _legacy = false;
        _cuentas = page.rows;
        _totalCount = page.total;
        _sumTotal = page.sumTotal;
        _sumPaid = page.sumPaid;
        _sumBalance = page.sumBalance;
        CuentaPorCobrar.transitUsd
          ..clear()
          ..addAll(page.transit);
        _kCxcWithDetail
          ..clear()
          ..addAll(page.withDetail);
        _kPaidFilter.clear();
        _pagosByCuenta = {};
        _sellerByPurchase = {};
        if (sum != null) _summary = sum;
        if (cred != null) _creditList = cred;
        if (opts != null) _payOpts = opts;
        // un filtro de vendedor recordado que ya no existe se descarta (si no, la lista sale vacía)
        if (_sellerFilter != null && sum != null && !((sum['sellers'] as List? ?? const []).map((x) => '$x').contains(_sellerFilter))) {
          _sellerFilter = null;
          _savePrefs();
        }
        _loading = false;
        _pageLoading = false;
        _ready = true;
      });
    } catch (e) {
      if (!mounted || id != _reqId) return;
      setState(() {
        _loading = false;
        _pageLoading = false;
        _ready = true;
      });
      NotificationHelper.showError(context, message: 'No se pudieron cargar las cuentas. Intenta de nuevo.');
    }
  }

  /// Cambió algo de la consulta (página, filtro, orden o búsqueda).
  void _onQueryChanged(bool searchChanged) {
    if (!mounted || !_ready) return;
    if (_needLegacy) {
      if (!_legacy) _loadAll(); // se eligió método/cuenta: hace falta todo el historial de cobros
      return;
    }
    _queryTimer?.cancel();
    _queryTimer = Timer(Duration(milliseconds: searchChanged ? 400 : 0), () {
      if (mounted) _fetchServer(full: _legacy);
    });
  }

  /// Informe: trae todas las filas que coinciden con los filtros (solo en ese momento, no al abrir la pantalla).
  Future<void> _openPrint(List<CuentaPorCobrar> shown) async {
    if (_legacy) {
      _printPool = null;
      _showPrintSheet(shown);
      return;
    }
    NotificationHelper.showInfo(context, message: 'Preparando el informe…');
    try {
      final all = await SupabaseService.getCxcPage(
        filter: _filter, type: _typeFilter, seller: _sellerFilter, search: _searchCtrl.text,
        from: _fromDate, to: _toDate, sort: _sortField.name, asc: _sortAsc, page: 0, size: 100000,
      );
      if (!mounted) return;
      _printPool = all.rows;
      _showPrintSheet(all.rows);
    } catch (_) {
      if (mounted) NotificationHelper.showError(context, message: 'No se pudo preparar el informe. Intenta de nuevo.');
    }
  }

  Future<void> _loadAll() async {
    final id = ++_reqId;
    _sig = _currentSig();
    setState(() => _loading = true);
    if (widget.demoToken != null || widget.viewerMode) {
      // Ya trae el nombre del vendedor incluido por fila; no hace falta
      // el cruce por purchase_id que usa la sesión autenticada.
      final data = widget.viewerMode
          ? await SupabaseService.getViewerCuentasPorCobrar()
          : await SupabaseService.getDemoCuentasPorCobrar(widget.demoToken!);
      if (!mounted) return;
      setState(() {
        _legacy = true;
        _ready = true;
        _sellerByPurchase = {};
        _cuentas = data;
        _loading = false;
      });
      return;
    }
    // Una sola llamada trae las cuentas con abonos y vendedor, y qué ventas tienen detalle (cada viaje al servidor cuesta ~0,4 s).
    // Siempre datos del servidor: es dinero, no se muestra una copia guardada.
    final (r, pagos, credits) = await (
      SupabaseService.getCuentasPorCobrarScreen(),
      SupabaseService.getRoleCobranzas().catchError((_) => <CobranzaPago>[]),
      SupabaseService.getClientCreditsList().catchError((_) => <Map<String, dynamic>>[]),
    ).wait;
    if (!mounted) return;
    _creditList = credits;
    final byCuenta = <int, List<CobranzaPago>>{};
    for (final p in pagos) {
      if (p.status == 'rechazado') continue; // rechazados y anulados no cuentan
      for (final id in p.cuentaIds) {
        byCuenta.putIfAbsent(id, () => []).add(p);
      }
    }
    _pagosByCuenta = byCuenta;
    CuentaPorCobrar.transitUsd.clear();
    for (final p in pagos) {
      if (p.status != 'en_transito' && p.status != 'por_confirmar') continue;
      if (p.invoices.isNotEmpty) {
        for (final i in p.invoices) {
          if (i.cuentaId != null) CuentaPorCobrar.transitUsd[i.cuentaId!] = (CuentaPorCobrar.transitUsd[i.cuentaId!] ?? 0) + i.usd;
        }
      } else {
        CuentaPorCobrar.transitUsd[p.cuentaId] = (CuentaPorCobrar.transitUsd[p.cuentaId] ?? 0) + p.amountUsd;
      }
    }
    _kCxcWithDetail
      ..clear()
      ..addAll(r.withDetail);
    if (id != _reqId) return;
    setState(() {
      _legacy = true;
      _ready = true;
      _sellerByPurchase = {};
      _cuentas = r.cuentas;
      // un filtro de vendedor recordado que ya no tiene cuentas se descarta (si no, la lista sale vacía)
      final names = {for (final c in r.cuentas) if (c.sellerName != null) c.sellerName!};
      if (_sellerFilter != null && !names.contains(_sellerFilter)) {
        _sellerFilter = null;
        _savePrefs();
      }
      _loading = false;
    });
    _sig = _currentSig();
  }

  Widget _searchField() {
    return SearchFieldBox(
      controller: _searchCtrl,
      hintText: 'Buscar cliente, RIF, monto, fecha…',
    );
  }

  static const _sortFieldLabels = {
    _SortField.cliente: 'Cliente',
    _SortField.emision: 'Fecha de emisión',
    _SortField.vencimiento: 'Fecha de vencimiento',
    _SortField.total: 'Total',
    _SortField.saldo: 'Saldo',
    _SortField.factura: 'N° de pedido',
    _SortField.abonado: 'Abonado',
    _SortField.vendedor: 'Vendedor',
    _SortField.antiguedad: 'Antigüedad',
  };

  Widget _sortButton() {
    final colorScheme = Theme.of(context).colorScheme;
    return PopupMenuButton<_SortField>(
      tooltip: 'Ordenar',
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      onSelected: (f) {
        setState(() {
          if (_sortField == f) {
            _sortAsc = !_sortAsc;
          } else {
            _sortField = f;
            _sortAsc = true;
          }
          _page = 0;
        });
        _savePrefs();
      },
      itemBuilder: (context) => [
        for (final f in _SortField.values.where((f) => f != _SortField.antiguedad || _kShowAge))
          HoverMenuItem.popupItem(
            f,
            Row(
              children: [
                Icon(
                  _sortField == f
                      ? (_sortAsc ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded)
                      : Icons.sort_rounded,
                  size: 16,
                  color: _sortField == f ? colorScheme.primary : colorScheme.onSurfaceVariant,
                ),
                const SizedBox(width: 8),
                Text(_sortFieldLabels[f]!,
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: _sortField == f ? FontWeight.w700 : FontWeight.normal,
                        color: _sortField == f ? colorScheme.primary : null)),
                if (_sortField == f) ...[
                  const Spacer(),
                  Text(_sortAsc ? 'Asc' : 'Desc',
                      style: TextStyle(fontSize: 12, color: colorScheme.primary)),
                ],
              ],
            ),
          ),
      ],
      child: FilterChipShell(icon: _sortAsc ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded, label: 'Ordenar'),
    );
  }

  Widget _printButton(List<CuentaPorCobrar> filtered) {
    return Tooltip(
      message: 'Imprimir / Exportar',
      child: IconButton(
        onPressed: filtered.isEmpty ? null : () => _openPrint(filtered),
        icon: const Icon(Icons.print_rounded),
      ),
    );
  }

  // En móvil, "Desde"/"Hasta"/"Ordenar" quedan detrás de un botón de
  // filtros en vez de apilarse como filas propias en la barra superior.
  void _showMobileFiltersSheet(BuildContext context) {
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModal) => Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Filtros', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
              const SizedBox(height: 16),
              Text(_dateByPayment ? 'Rango de fechas (día del pago)' : (_filter == 'todos' ? 'Rango de fechas (emitidas o pagadas en esos días)' : 'Rango de fechas (emisión de la factura)'), style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
              const SizedBox(height: 8),
              const SizedBox(height: 8),
              _dateRangeButton(),
              if (_methodOptions.isNotEmpty || _accountOptions.isNotEmpty) ...[
                const SizedBox(height: 16),
                const Text('Cómo se pagó', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                const SizedBox(height: 8),
                StatefulBuilder(builder: (ctx, setSheet) => Wrap(spacing: 12, runSpacing: 6, children: [
                      ..._payDropdowns(after: () => setSheet(() {})),
                    ])),
              ],
              const SizedBox(height: 16),
              const Text('Orden', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
              const SizedBox(height: 8),
              _sortButton(),
            ],
          ),
        ),
      ),
    );
  }

  /// Un solo botón para el rango de fechas (desde/hasta en un solo selector), igual que en Pedidos.
  Widget _dateRangeButton() => DateRangeFilterButton(
        from: _fromDate,
        to: _toDate,
        onChanged: (f, t) => setState(() {
          _fromDate = f;
          _toDate = t;
          _page = 0;
          _savePrefs();
        }),
      );

  /// Para los filtros por método/cuenta solo cuentan los pagos ya acreditados: los que están por confirmar todavía no son ingreso.
  bool _credited(CobranzaPago p) => p.status != 'por_confirmar';

  /// El abono automático con el excedente de un pago cuenta bajo el método y la cuenta de ese pago (si fue Zelle, es Zelle).
  CobranzaPago _origin(CobranzaPago p) {
    final src = p.sourcePagoId;
    if (src == null) return p;
    for (final ps in _pagosByCuenta.values) {
      for (final x in ps) {
        if (x.id == src) return x;
      }
    }
    return p;
  }

  List<String> get _methodOptions => (!_legacy && _payOpts.isNotEmpty) ? ({for (final o in _payOpts) o.method}.toList()..sort()) : ({for (final ps in _pagosByCuenta.values) for (final p in ps) if (_credited(p)) _origin(p).methodLabel}.toList()..sort());
  /// Cuentas del método elegido (solo se ofrecen cuando hay un método elegido).
  List<String> get _accountOptions => _methodFilter == null
      ? const []
      : (!_legacy && _payOpts.isNotEmpty)
          ? ({for (final o in _payOpts) if (o.method == _methodFilter && o.account.isNotEmpty) o.account}.toList()..sort())
          : ({for (final ps in _pagosByCuenta.values) for (final p in ps) if (_credited(p) && _origin(p).methodLabel == _methodFilter && (_origin(p).accountLabel ?? '').isNotEmpty) _origin(p).accountLabel!}.toList()..sort());

  bool _payMatches(CobranzaPago p) =>
      _credited(p) && _credited(_origin(p)) && (_methodFilter == null || _origin(p).methodLabel == _methodFilter) && (_accountFilter == null || _origin(p).accountLabel == _accountFilter);

  /// Filtros "Método de pago" y "Cuenta": una lista desplegable cada uno.
  Widget _statusDropdown() {
    final labels = <String, String>{
      'todos': 'Todos los estados', 'parcial': 'Con abonos', 'vencido': 'Vencido', 'pagado': 'Pagado', 'porcobrar': 'Saldo',
      // con la regla de crédito: los días salen de Configuración > Reglas de crédito
      if (_kShowAge) 'antiguas': 'Antigüedad ≥ ${_kAgeRule?.days ?? 50} días',
    };
    return FilterSelectBox<String>(
      hint: 'Todos los estados',
      selected: labels.containsKey(_filter) ? _filter : 'todos',
      items: [for (final e in labels.entries) DropdownMenuItem<String?>(value: e.key, child: Text(e.value, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)))],
      onChanged: (v) => setState(() { _filter = v ?? 'todos'; _page = 0; _savePrefs(); }),
    );
  }

  Widget _typeDropdown() => FilterSelectBox<String>(
        hint: 'Contado y crédito',
        selected: _typeFilter,
        items: const [
          DropdownMenuItem<String?>(value: null, child: Text('Contado y crédito', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600))),
          DropdownMenuItem<String?>(value: 'contado', child: Text('De contado', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600))),
          DropdownMenuItem<String?>(value: 'credito', child: Text('A crédito', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600))),
        ],
        onChanged: (v) => setState(() { _typeFilter = v; _page = 0; }),
      );

  /// Saldos a favor de los clientes: lo que ya pagaron de más o por adelantado y se descuenta de su próxima factura.
  void _showCreditList() {
    final total = _creditList.fold<double>(0, (s, c) => s + ((c['balance'] as num?)?.toDouble() ?? 0));
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Saldos a favor · \$${_currFmt.format(total)}'),
        content: SizedBox(
          width: 460,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Dinero que el cliente ya pagó de más o por adelantado. Se descuenta solo de su próxima factura y no cuenta como deuda.',
                style: TextStyle(fontSize: 12, color: Theme.of(ctx).colorScheme.onSurfaceVariant)),
            const SizedBox(height: 10),
            Flexible(
              child: ListView(shrinkWrap: true, children: [
                for (final c in _creditList)
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text('${c['client_name']}', style: const TextStyle(fontWeight: FontWeight.w600)),
                    subtitle: Text('${c['seller_name'] ?? 'Sin vendedor'}'),
                    trailing: Text('\$${_currFmt.format((c['balance'] as num).toDouble())}', style: const TextStyle(fontWeight: FontWeight.w800, color: Color(0xFF00897B))),
                  ),
              ]),
            ),
          ]),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cerrar'))],
      ),
    );
  }

  List<Widget> _payDropdowns({VoidCallback? after}) {
    Widget dd(String hint, String all, String? value, List<String> options, ValueChanged<String?> onChanged) => FilterSelectBox<String>(
          hint: hint,
          selected: options.contains(value) ? value : null,
          items: [
            DropdownMenuItem<String?>(value: null, child: Text(all, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600))),
            ...options.map((n) => DropdownMenuItem<String?>(value: n, child: Text(shortSellerName(n), style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)))),
          ],
          onChanged: onChanged,
        );
    return [
      if (_methodOptions.isNotEmpty) dd('Método de pago', 'Todos los métodos', _methodFilter, _methodOptions, (v) { setState(() { _methodFilter = v; _accountFilter = null; _page = 0; }); after?.call(); }),
      if (_accountOptions.isNotEmpty) dd('Cuenta de ${_methodFilter ?? ''}', 'Todas las cuentas de ${_methodFilter ?? ''}', _accountFilter, _accountOptions, (v) { setState(() { _accountFilter = v; _page = 0; }); after?.call(); }),
    ];
  }

  List<CuentaPorCobrar> get _filtered {
    // Modo servidor: _cuentas ya es la página, filtrada y ordenada por el servidor
    if (!_legacy) {
      _kPaidFilter.clear();
      return _cuentas;
    }
    // 1. Filtro por estado
    Iterable<CuentaPorCobrar> list = _cuentas;
    if (_filter == 'vencido') {
      list = list.where((c) => c.isOverdue);
    } else if (_filter == 'porcobrar') {
      list = list.where((c) => !c.isPaid);
    } else if (_filter == 'antiguas') {
      list = list.where(_isOldInvoice);
    } else if (_filter == 'pagado') {
      list = list.where((c) => c.isPaid);
    } else if (_filter != 'todos') {
      list = list.where((c) => c.status == _filter);
    }

    if (_typeFilter != null) {
      list = list.where((c) => c.isContado == (_typeFilter == 'contado'));
    }
    if (_sellerFilter != null) {
      list = list.where((c) => _sellerOf(c) == _sellerFilter);
    }

    final byPay = _methodFilter != null || _accountFilter != null;
    _kPaidFilter.clear();
    if (byPay) {
      final from = _fromDate == null ? null : DateTime(_fromDate!.year, _fromDate!.month, _fromDate!.day);
      final to = _toDate == null ? null : DateTime(_toDate!.year, _toDate!.month, _toDate!.day, 23, 59, 59);
      bool inRange(DateTime d) {
        final day = DateTime(d.year, d.month, d.day);
        return (from == null || !day.isBefore(from)) && (to == null || !day.isAfter(to));
      }

      list = list.where((c) => (_pagosByCuenta[c.id] ?? const <CobranzaPago>[]).any((p) => _payMatches(p) && inRange(p.createdAt)));
      // con filtro por método/cuenta, "Abonado" es solo lo ya acreditado por ese método (no el efectivo en tránsito ni los pagos por confirmar)
      for (final c in list) {
        var sum = 0.0;
        for (final p in _pagosByCuenta[c.id] ?? const <CobranzaPago>[]) {
          if (!_payMatches(p) || !inRange(p.createdAt)) continue;
          final mine = p.invoices.where((i) => i.cuentaId == c.id);
          sum += mine.isEmpty ? p.amountUsd : mine.fold(0.0, (a, i) => a + i.usd);
        }
        _kPaidFilter[c.id!] = sum;
      }
    }

    // Rango de fechas: Pagado/Parcial miran el día del pago; Pendiente/Vencido, la emisión; Todos, las dos (emitidas o pagadas en esos días)
    if (!byPay && (_fromDate != null || _toDate != null)) {
      final from = _fromDate == null ? null : DateTime(_fromDate!.year, _fromDate!.month, _fromDate!.day);
      final to = _toDate == null ? null : DateTime(_toDate!.year, _toDate!.month, _toDate!.day, 23, 59, 59);
      bool inRange(DateTime d) {
        final l = d.toLocal();
        final day = DateTime(l.year, l.month, l.day);
        return (from == null || !day.isBefore(from)) && (to == null || !day.isAfter(to));
      }

      list = list.where((c) {
        final issued = inRange(c.issueDate);
        final paid = c.abonos.any((a) => inRange(a.paymentDate));
        if (_filter == 'todos') return issued || paid;
        return _dateByPayment ? paid : issued;
      });
    }

    // 2. Búsqueda por texto
    final q = _searchCtrl.text.toLowerCase().trim();
    if (q.isNotEmpty) {
      list = list.where((c) {
        return textMatches(c.clientName, q) ||
            (_sellerOf(c) ?? '').toLowerCase().contains(q) ||
            rifMatches(c.clientRif, q) ||
            (c.saleNumber?.toString() ?? '').contains(q) ||
            _currFmt.format(c.totalAmount).contains(q) ||
            _currFmt.format(c.balance).contains(q) ||
            _dateFmt.format(c.issueDate).contains(q) ||
            _dateFmt.format(c.dueDate).contains(q);
      });
    }

    // 3. Ordenamiento
    final result = list.toList();
    result.sort((a, b) {
      int cmp;
      switch (_sortField) {
        case _SortField.cliente:
          cmp = (a.clientName ?? '').compareTo(b.clientName ?? '');
        case _SortField.emision:
          cmp = a.issueDate.compareTo(b.issueDate);
        case _SortField.vencimiento:
          cmp = a.dueDate.compareTo(b.dueDate);
        case _SortField.total:
          cmp = a.totalAmount.compareTo(b.totalAmount);
        case _SortField.saldo:
          cmp = a.balance.compareTo(b.balance);
        case _SortField.factura:
          cmp = (a.saleNumber ?? 0).compareTo(b.saleNumber ?? 0);
        case _SortField.abonado:
          cmp = a.collectedAmount.compareTo(b.collectedAmount);
        case _SortField.vendedor:
          cmp = (a.sellerName ?? '').compareTo(b.sellerName ?? '');
        case _SortField.antiguedad:
          cmp = b.issueDate.compareTo(a.issueDate); // más días de antigüedad = emitida antes
      }
      return _sortAsc ? cmp : -cmp;
    });
    return result;
  }

  late bool _showCobranza = widget.openCobranza;
  bool _showOther = false; // ver aparte las cuentas por cobrar que no son de clientes (socios, personal)
  bool _canOther = false;

  Future<void> _checkOther() async {
    try {
      await AccountingService.cxcInternas();
      if (mounted) setState(() => _canOther = true);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    if (_showCobranza) {
      return CobranzaScreen(
        office: true,
        onBack: () {
          setState(() => _showCobranza = false);
          _load(); // los pagos confirmados o rechazados cambian los saldos
        },
      );
    }

    // Si cambió algo de la consulta (página, filtro, orden, búsqueda), se pide la página nueva al servidor.
    final querySig = _currentSig();
    if (_ready && querySig != _sig) {
      _sig = querySig;
      final searchChanged = _searchCtrl.text.trim() != _sigSearch;
      WidgetsBinding.instance.addPostFrameCallback((_) => _onQueryChanged(searchChanged));
    }
    // tarjetas: en modo servidor vienen calculadas por el servidor (sin bajar todas las facturas)
    final fromServer = !_legacy && _summary.isNotEmpty;
    double sv(String k) => ((_summary[k] as num?) ?? 0).toDouble();
    final pending = _cuentas.where((c) => !c.isPaid);
    final totalPending = fromServer ? sv('total_pending') : pending.fold<double>(0, (s, c) => s + c.balance);
    final totalOverdue = fromServer ? sv('total_overdue') : _cuentas.where((c) => c.isOverdue).fold<double>(0, (s, c) => s + c.balance);
    // tarjeta Pagado: lo cobrado hasta hoy (pagos recibidos, también los abonos de facturas que aún tienen saldo)
    final totalPaid = fromServer ? sv('total_paid') : _cuentas.fold<double>(0, (s, c) => s + c.collectedAmount);
    final clientsWithDebt = fromServer ? ((_summary['clients_with_debt'] as num?) ?? 0).toInt() : pending.map((c) => c.clientId).toSet().length;
    final filtered = _filtered;
    final count = _legacy ? filtered.length : _totalCount;
    final totalPages = count == 0 ? 1 : (count / _pageSize).ceil();
    if (_page >= totalPages) _page = totalPages - 1;
    if (_page < 0) _page = 0;
    final pageStart = _page * _pageSize;
    final pageEnd = _legacy ? (pageStart + _pageSize).clamp(0, filtered.length) : pageStart + filtered.length;
    final paged = _legacy ? filtered.sublist(pageStart.clamp(0, filtered.length), pageEnd) : filtered;
    final sumTotal = _legacy ? filtered.fold<double>(0, (s, c) => s + c.totalAmount) : _sumTotal;
    final sumPaid = _legacy ? filtered.fold<double>(0, (s, c) => s + (_kPaidFilter[c.id] ?? c.collectedAmount)) : _sumPaid;
    final sumBalance = _legacy ? filtered.fold<double>(0, (s, c) => s + c.balance) : _sumBalance;

    final isDesktop = MediaQuery.of(context).size.width >= 760;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Cuentas por Cobrar'),
        bottom: _canOther
            ? PreferredSize(
                preferredSize: const Size.fromHeight(52),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: Align(
                    alignment: Alignment.center,
                    child: SegmentedButton<bool>(
                      showSelectedIcon: false,
                      segments: const [
                        ButtonSegment(value: false, icon: Icon(Icons.groups_2_outlined, size: 18), label: Text('Clientes')),
                        ButtonSegment(value: true, icon: Icon(Icons.account_balance_wallet_outlined, size: 18), label: Text('Socios, personal y otras')),
                      ],
                      selected: {_showOther},
                      onSelectionChanged: (v) => setState(() => _showOther = v.first),
                    ),
                  ),
                ),
              )
            : null,
        actions: [
          if (!_isDemo && !DashboardAccess.cxcReadOnly)
            appBarAction(
              context,
              icon: Icons.savings_outlined,
              label: 'Pago adelantado',
              tooltip: 'Recibir un pago de un cliente que aún no tiene factura (queda como saldo a favor)',
              onPressed: () async {
                if (await startAdvancePayment(context) && mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Pago adelantado registrado. Queda como saldo a favor cuando se confirme.')));
                  _load();
                }
              },
            ),
          if (!_isDemo)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: DashboardAccess.cxcReadOnly ? const SizedBox.shrink() : const _PendingCobrosMenu(),
            ),
        ],
      ),
      body: _showOther
          ? const CxcInternasTab()
          : Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1650),
          child: SelectionArea(
          child: Column(
        children: [
          // Resumen: en escritorio, 4 tarjetas que también funcionan como
          // enlaces (tocar "Vencido" filtra las facturas vencidas, etc.);
          // en móvil, una sola franja compacta para dejar más espacio a
          // la lista.
          // En celular, resumen y filtros se pueden recoger a una línea para ver más facturas.
          CollapsibleHeader(
            summary: 'Por cobrar \$${_currFmt.format(totalPending)} · Vencido \$${_currFmt.format(totalOverdue)}',
            child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: isDesktop
                ? Row(
                    children: [
                      _SummaryCard(
                        label: 'Por cobrar',
                        amount: totalPending,
                        color: colorScheme.primary,
                        selected: _filter == 'porcobrar',
                        onTap: () => setState(() { _filter = 'porcobrar'; _page = 0; _savePrefs(); }),
                      ),
                      const SizedBox(width: 12),
                      _SummaryCard(
                        label: 'Vencido',
                        amount: totalOverdue,
                        color: const Color(0xFFD32F2F),
                        selected: _filter == 'vencido',
                        onTap: () => setState(() { _filter = 'vencido'; _page = 0; _savePrefs(); }),
                      ),
                      const SizedBox(width: 12),
                      _SummaryCard(
                        label: 'Pagado',
                        amount: totalPaid,
                        color: const Color(0xFF388E3C),
                        selected: _filter == 'pagado',
                        onTap: () => setState(() { _filter = 'pagado'; _page = 0; _savePrefs(); }),
                      ),
                      const SizedBox(width: 12),
                      _SummaryCard(
                        label: 'Clientes con deuda',
                        amount: clientsWithDebt.toDouble(),
                        color: const Color(0xFF6C4FC7),
                        isCount: true,
                        selected: _filter == 'porcobrar',
                        onTap: () => setState(() { _filter = 'porcobrar'; _page = 0; _savePrefs(); }),
                      ),
                      if (_creditList.isNotEmpty) ...[
                        const SizedBox(width: 12),
                        _SummaryCard(
                          label: 'Saldos a favor (${_creditList.length} clientes)',
                          amount: _creditList.fold<double>(0, (s, c) => s + ((c['balance'] as num?)?.toDouble() ?? 0)),
                          color: const Color(0xFF00897B),
                          onTap: _showCreditList,
                        ),
                      ],
                    ],
                  )
                : _SummaryStripMobile(totalPending: totalPending, totalOverdue: totalOverdue),
          ),

          // Barra de búsqueda + fechas + estado + vendedor + ordenar/imprimir.
          // En escritorio va todo fusionado en una sola franja (opción A
          // elegida); en móvil el buscador queda solo con un botón de
          // filtros aparte, para no apilar varias filas de controles.
          if (isDesktop)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                decoration: BoxDecoration(
                  color: colorScheme.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(16),
                ),
                // todo a la vista: si no cabe en una línea, baja a la siguiente (antes se desplazaba de lado y escondía Ordenar e Imprimir)
                child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      SizedBox(width: 280, child: _searchField()),
                      _dateRangeButton(),
                      _statusDropdown(),
                      _typeDropdown(),
                      if (_allSellerNames.isNotEmpty) ...[
                        FilterSelectBox<String>(
                          hint: 'Todos los vendedores',
                          selected: _sellerFilter,
                          items: [
                            const DropdownMenuItem<String?>(
                                value: null, child: Text('Todos los vendedores', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600))),
                            ..._allSellerNames.map(
                                (n) => DropdownMenuItem<String?>(value: n, child: Text(shortSellerName(n), style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)))),
                          ],
                          onChanged: (v) => setState(() { _sellerFilter = v; _page = 0; _savePrefs(); }),
                        ),
                      ],
                      ..._payDropdowns(),
                      _sortButton(),
                      _printButton(filtered),
                    ],
                  ),
              ),
            )
          else ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Row(
                children: [
                  Expanded(child: _searchField()),
                  const SizedBox(width: 8),
                  _MobileIconButton(
                    icon: Icons.tune_rounded,
                    tooltip: 'Filtros',
                    badge: _fromDate != null || _toDate != null,
                    onTap: () => _showMobileFiltersSheet(context),
                  ),
                  const SizedBox(width: 8),
                  _MobileIconButton(
                    icon: Icons.print_outlined,
                    tooltip: 'Imprimir',
                    onTap: filtered.isEmpty ? null : () => _openPrint(filtered),
                  ),
                ],
              ),
            ),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Row(
                children: [
                  _FilterChip(label: 'Con abonos', value: 'parcial', current: _filter, color: const Color(0xFFF57C00), onTap: (v) => setState(() { _filter = v; _page = 0; _savePrefs(); })),
                  const SizedBox(width: 8),
                  _FilterChip(label: 'Vencido', value: 'vencido', current: _filter, color: const Color(0xFFD32F2F), onTap: (v) => setState(() { _filter = v; _page = 0; _savePrefs(); })),
                  const SizedBox(width: 8),
                  _FilterChip(label: 'Pagado', value: 'pagado', current: _filter, color: const Color(0xFF388E3C), onTap: (v) => setState(() { _filter = v; _page = 0; _savePrefs(); })),
                  const SizedBox(width: 8),
                  _FilterChip(label: 'Todos', value: 'todos', current: _filter, onTap: (v) => setState(() { _filter = v; _page = 0; _savePrefs(); })),
                  const SizedBox(width: 8),
                  if (_kShowAge) ...[
                    _FilterChip(label: 'Antigüedad ≥ ${_kAgeRule?.days ?? 50} días', value: 'antiguas', current: _filter, color: const Color(0xFFD32F2F), onTap: (v) => setState(() { _filter = v; _page = 0; _savePrefs(); })),
                    const SizedBox(width: 8),
                  ],
                  ChoiceChip(label: const Text('De contado'), selected: _typeFilter == 'contado', onSelected: (v) => setState(() { _typeFilter = v ? 'contado' : null; _page = 0; })),
                  const SizedBox(width: 8),
                  ChoiceChip(label: const Text('A crédito'), selected: _typeFilter == 'credito', onSelected: (v) => setState(() { _typeFilter = v ? 'credito' : null; _page = 0; })),
                  if (_allSellerNames.isNotEmpty) ...[
                    const SizedBox(width: 12),
                    SizedBox(
                      height: 34,
                      child: DropdownButtonHideUnderline(
                        child: DropdownButton<String?>(
                          value: _sellerFilter,
                          hint: const Text('Vendedor', style: TextStyle(fontSize: 13)),
                          items: [
                            const DropdownMenuItem<String?>(
                                value: null, child: Text('Todos los vendedores')),
                            ..._allSellerNames.map(
                                (n) => DropdownMenuItem<String?>(value: n, child: Text(shortSellerName(n)))),
                          ],
                          onChanged: (v) => setState(() { _sellerFilter = v; _page = 0; _savePrefs(); }),
                        ),
                      ),
                    ),
                  ],
                  for (final w in _payDropdowns()) ...[const SizedBox(width: 12), w],
                ],
              ),
            ),
          ],
            ])),

          if (_pageLoading && !_loading) const LinearProgressIndicator(minHeight: 2),
          if (isDesktop && !_loading && filtered.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
              child: _CuentasTableHeader(
                sortField: _sortField,
                sortAsc: _sortAsc,
                onSort: (f) {
                  setState(() {
                    if (_sortField == f) {
                      _sortAsc = !_sortAsc;
                    } else {
                      _sortField = f;
                      _sortAsc = true;
                    }
                    _page = 0;
                  });
                  _savePrefs();
                },
              ),
            ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : filtered.isEmpty
                    ? Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.receipt_long_outlined,
                                size: 64,
                                color: colorScheme.onSurfaceVariant
                                    .withAlpha(100)),
                            const SizedBox(height: 12),
                            Text(
                              _searchCtrl.text.isNotEmpty
                                  ? 'Sin resultados para "${_searchCtrl.text}"'
                                  : 'No hay cuentas',
                              style: TextStyle(
                                  color: colorScheme.onSurfaceVariant),
                            ),
                          ],
                        ),
                      )
                    : RefreshIndicator(
                        onRefresh: _load,
                        child: ListView.builder(
                          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                          itemCount: paged.length,
                          itemBuilder: (ctx, i) => isDesktop
                              ? _CuentaRow(cuenta: paged[i], seller: _sellerOf(paged[i]), onRefresh: _load)
                              : _CuentaCardMobile(cuenta: paged[i], seller: _sellerOf(paged[i]), onRefresh: _load),
                        ),
                      ),
          ),
          if (!_loading && filtered.isNotEmpty && isDesktop)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
              child: _TotalsAndPagerBarDesktop(
                totalAmount: sumTotal,
                paidAmount: sumPaid,
                balance: sumBalance,
                start: pageStart + 1,
                end: pageEnd,
                total: count,
                pageSize: _pageSize,
                page: _page,
                totalPages: totalPages,
                onPageSizeChanged: (v) => setState(() { _pageSize = v; _page = 0; _savePrefs(); }),
                onPageChanged: (p) => setState(() => _page = p),
              ),
            ),
          if (!_loading && filtered.isNotEmpty && !isDesktop) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
              child: _CuentasTotalsRow(
                compact: true,
                totalAmount: sumTotal,
                paidAmount: sumPaid,
                balance: sumBalance,
              ),
            ),
            _PagerBar(
              start: pageStart + 1,
              end: pageEnd,
              total: count,
              pageSize: _pageSize,
              page: _page,
              totalPages: totalPages,
              compact: true,
              onPageSizeChanged: (v) => setState(() { _pageSize = v; _page = 0; _savePrefs(); }),
              onPageChanged: (p) => setState(() => _page = p),
            ),
          ],
        ],
          ),
          ),
        ),
      ),
    );
  }
}

/// Franja única de escritorio que fusiona los totales de la selección con
/// el paginador (antes eran dos filas separadas), para dar la misma
/// sensación de "una sola barra" que ya se usa en móvil.
class _TotalsAndPagerBarDesktop extends StatelessWidget {
  const _TotalsAndPagerBarDesktop({
    required this.totalAmount,
    required this.paidAmount,
    required this.balance,
    required this.start,
    required this.end,
    required this.total,
    required this.pageSize,
    required this.page,
    required this.totalPages,
    required this.onPageSizeChanged,
    required this.onPageChanged,
  });
  final double totalAmount;
  final double paidAmount;
  final double balance;
  final int start;
  final int end;
  final int total;
  final int pageSize;
  final int page;
  final int totalPages;
  final ValueChanged<int> onPageSizeChanged;
  final ValueChanged<int> onPageChanged;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final valueStyle = TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800, color: cs.onSurface);
    final textStyle = TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant);

    // Misma grilla de columnas que la tabla (_kColFlex): así el monto de
    // "Total"/"Abonado"/"Saldo" queda exactamente debajo de su encabezado
    // en la tabla, en vez de repetir la etiqueta aquí abajo.
    Widget cell(int flex, Widget child) =>
        Expanded(flex: flex, child: Padding(padding: const EdgeInsets.only(right: 20), child: child));

    Widget roundArrow(IconData icon, VoidCallback? onTap) => InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(17),
          child: Container(
            width: 32,
            height: 32,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: cs.surface,
              border: Border.all(color: cs.outlineVariant),
            ),
            child: Icon(icon, size: 18, color: onTap == null ? cs.onSurfaceVariant.withAlpha(90) : cs.primary),
          ),
        );

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: cs.primaryContainer.withAlpha(70),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: cs.primary.withAlpha(60)),
      ),
      child: Row(
        children: [
          cell(_kColFlex[0], const SizedBox.shrink()),
          cell(_kColFlex[1], const SizedBox.shrink()),
          cell(_kColFlex[2], FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text('\$${_currFmt.format(totalAmount)}', style: valueStyle))),
          cell(_kColFlex[3], FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text('\$${_currFmt.format(paidAmount)}', style: valueStyle))),
          cell(_kColFlex[4], FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text('\$${_currFmt.format(balance)}', style: valueStyle.copyWith(color: cs.error)))),
          Expanded(
            flex: _kColFlex[5] + _kColFlex[6] + _kColFlex[7] + (_kShowAge ? _kAgeFlex : 0) + _kColFlex[8] + _kColFlex[9],
            child: Align(
              alignment: Alignment.centerRight,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  roundArrow(Icons.chevron_left_rounded, page > 0 ? () => onPageChanged(page - 1) : null),
                  const SizedBox(width: 12),
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('Página ${page + 1} de $totalPages',
                          style: textStyle.copyWith(fontWeight: FontWeight.w700, color: cs.onSurface)),
                      const SizedBox(height: 2),
                      _PageSizeTrigger(
                        label: '$start–$end de $total · Ver $pageSize',
                        onTap: () => _showPageSizeSheet(context, pageSize, onPageSizeChanged),
                      ),
                    ],
                  ),
                  const SizedBox(width: 12),
                  roundArrow(Icons.chevron_right_rounded, page < totalPages - 1 ? () => onPageChanged(page + 1) : null),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Texto "1–20 de 32 · Ver 20" que abre la hoja para cambiar cuántas
/// filas ver por página. Lleva una flechita para que se note que es
/// tocable (antes era texto plano, sin ninguna pista de que hacía algo).
class _PageSizeTrigger extends StatelessWidget {
  const _PageSizeTrigger({required this.label, required this.onTap});
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(20),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(label, style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
            const SizedBox(width: 2),
            Icon(Icons.keyboard_arrow_down_rounded, size: 14, color: cs.onSurfaceVariant),
          ],
        ),
      ),
    );
  }
}

void _showPageSizeSheet(BuildContext context, int current, ValueChanged<int> onChanged) {
  showModalBottomSheet(
    context: context,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
    builder: (ctx) => Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 28),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Cuentas por página', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
          const SizedBox(height: 12),
          for (final n in const [5, 10, 20, 50, 100])
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text('$n'),
              trailing: current == n
                  ? Icon(Icons.check_circle_rounded, color: Theme.of(ctx).colorScheme.primary)
                  : null,
              onTap: () {
                onChanged(n);
                Navigator.pop(ctx);
              },
            ),
        ],
      ),
    ),
  );
}

class _PagerBar extends StatelessWidget {
  const _PagerBar({
    required this.start,
    required this.end,
    required this.total,
    required this.pageSize,
    required this.page,
    required this.totalPages,
    required this.onPageSizeChanged,
    required this.onPageChanged,
    this.compact = false,
  });
  final int start;
  final int end;
  final int total;
  final int pageSize;
  final int page;
  final int totalPages;
  final ValueChanged<int> onPageSizeChanged;
  final ValueChanged<int> onPageChanged;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final textStyle = TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant);

    if (compact) {
      Widget roundArrow(IconData icon, VoidCallback? onTap) => InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(20),
            child: Container(
              width: 38,
              height: 38,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: cs.surface,
                border: Border.all(color: cs.outlineVariant),
              ),
              child: Icon(icon, size: 20, color: onTap == null ? cs.onSurfaceVariant.withAlpha(90) : cs.primary),
            ),
          );

      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        decoration: BoxDecoration(
          color: cs.surface,
          border: Border(top: BorderSide(color: cs.outlineVariant.withAlpha(120))),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            roundArrow(Icons.chevron_left_rounded, page > 0 ? () => onPageChanged(page - 1) : null),
            const SizedBox(width: 16),
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('Página ${page + 1} de $totalPages',
                    style: textStyle.copyWith(fontWeight: FontWeight.w700, color: cs.onSurface)),
                const SizedBox(height: 2),
                _PageSizeTrigger(
                  label: '$start–$end de $total · Ver $pageSize',
                  onTap: () => _showPageSizeSheet(context, pageSize, onPageSizeChanged),
                ),
              ],
            ),
            const SizedBox(width: 16),
            roundArrow(Icons.chevron_right_rounded, page < totalPages - 1 ? () => onPageChanged(page + 1) : null),
          ],
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        color: cs.surface,
        border: Border(top: BorderSide(color: cs.outlineVariant.withAlpha(120))),
      ),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 12,
        runSpacing: 8,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Mostrando $start–$end de $total', style: textStyle),
              const SizedBox(width: 14),
              Text('Ver', style: textStyle),
              const SizedBox(width: 6),
              DropdownButtonHideUnderline(
                child: DropdownButton<int>(
                  value: pageSize,
                  style: textStyle.copyWith(color: cs.onSurface),
                  items: const [10, 20, 50, 100]
                      .map((n) => DropdownMenuItem(value: n, child: Text('$n')))
                      .toList(),
                  onChanged: (v) {
                    if (v != null) onPageSizeChanged(v);
                  },
                ),
              ),
              const SizedBox(width: 6),
              Text('por página', style: textStyle),
            ],
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.first_page_rounded, size: 18),
                onPressed: page > 0 ? () => onPageChanged(0) : null,
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.chevron_left_rounded, size: 18),
                onPressed: page > 0 ? () => onPageChanged(page - 1) : null,
              ),
              Text('Página ${page + 1} de $totalPages',
                  style: textStyle.copyWith(fontWeight: FontWeight.w700, color: cs.onSurface)),
              IconButton(
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.chevron_right_rounded, size: 18),
                onPressed: page < totalPages - 1 ? () => onPageChanged(page + 1) : null,
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.last_page_rounded, size: 18),
                onPressed: page < totalPages - 1 ? () => onPageChanged(totalPages - 1) : null,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _SummaryCard extends StatelessWidget {
  const _SummaryCard({
    required this.label,
    required this.amount,
    required this.color,
    this.isCount = false,
    this.selected = false,
    this.onTap,
  });
  final String label;
  final double amount;
  final Color color;
  final bool isCount;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final textColor = isDark ? Colors.white : color;
    final valueText = isCount ? amount.toInt().toString() : '\$${_currFmt.format(amount)}';
    return Expanded(
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(16),
          child: Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: isDark ? color.withAlpha(40) : color.withAlpha(20),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: selected ? color : color.withAlpha(isDark ? 100 : 60),
                width: selected ? 2 : 1,
              ),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(label,
                        style: TextStyle(color: textColor, fontSize: 12, fontWeight: FontWeight.w600)),
                    const SizedBox(height: 4),
                    Text(
                      valueText,
                      style: TextStyle(
                          color: textColor, fontSize: 18, fontWeight: FontWeight.w800),
                    ),
                  ],
                ),
                if (onTap != null)
                  Icon(Icons.chevron_right_rounded, color: textColor.withAlpha(150), size: 20),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Franja compacta con "Por cobrar" y "Vencido" en una sola línea, en vez
/// de dos tarjetas separadas — pensada para móvil, donde el espacio
/// vertical importa más que en escritorio.
class _SummaryStripMobile extends StatelessWidget {
  const _SummaryStripMobile({required this.totalPending, required this.totalOverdue});
  final double totalPending;
  final double totalOverdue;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: cs.primaryContainer.withAlpha(60),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Text('Por cobrar', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
          const SizedBox(width: 4),
          Text('\$${_currFmt.format(totalPending)}',
              style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800, color: cs.primary)),
          const SizedBox(width: 10),
          Text('·', style: TextStyle(color: cs.onSurfaceVariant)),
          const SizedBox(width: 10),
          Text('Vencido', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
          const SizedBox(width: 4),
          Text('\$${_currFmt.format(totalOverdue)}',
              style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800, color: Color(0xFFD32F2F))),
        ],
      ),
    );
  }
}

/// Botón cuadrado de ícono para la barra superior en móvil (filtros,
/// imprimir), con un punto naranja cuando ese filtro está activo.
class _MobileIconButton extends StatelessWidget {
  const _MobileIconButton({required this.icon, required this.tooltip, required this.onTap, this.badge = false});
  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;
  final bool badge;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          width: 42,
          height: 42,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            border: Border.all(color: cs.outline.withAlpha(60)),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Icon(icon, size: 19, color: onTap == null ? cs.onSurfaceVariant.withAlpha(100) : cs.onSurfaceVariant),
              if (badge)
                Positioned(
                  right: -2,
                  top: -2,
                  child: Container(
                    width: 8,
                    height: 8,
                    decoration: const BoxDecoration(color: Color(0xFFE07B1A), shape: BoxShape.circle),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FilterChip extends StatelessWidget {
  const _FilterChip({
    required this.label,
    required this.value,
    required this.current,
    required this.onTap,
    this.color,
  });
  final String label;
  final String value;
  final String current;
  final ValueChanged<String> onTap;
  // Mismo color que el estado que representa (verde=Pagado, rojo=Vencido,
  // amarillo=Pendiente/Parcial); si es null usa el color de acento normal.
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final selected = current == value;
    final colorScheme = Theme.of(context).colorScheme;
    final bg = color?.withAlpha(35) ?? colorScheme.primaryContainer;
    final fg = color ?? colorScheme.onPrimaryContainer;
    return GestureDetector(
      onTap: () => onTap(value),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
        decoration: BoxDecoration(
          color: selected ? bg : colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(20),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected ? fg : colorScheme.onSurfaceVariant,
            fontWeight: FontWeight.w600,
            fontSize: 13,
          ),
        ),
      ),
    );
  }
}

class _CuentasTableHeader extends StatelessWidget {
  const _CuentasTableHeader({required this.sortField, required this.sortAsc, required this.onSort});
  final _SortField sortField;
  final bool sortAsc;
  final void Function(_SortField) onSort;

  @override
  Widget build(BuildContext context) {
    // Estilo invertido: el título de cada columna ahora se ve como se veía
    // el dato (grande y en negrita), a pedido del usuario.
    final style = TextStyle(
      fontSize: 13.5,
      fontWeight: FontWeight.w800,
      color: Theme.of(context).colorScheme.onSurface,
    );
    final cs = Theme.of(context).colorScheme;
    Widget cell(int flex, String text, {TextAlign align = TextAlign.left, _SortField? field}) {
      final label = Text(text, style: style, maxLines: 1, overflow: TextOverflow.visible, softWrap: false);
      if (field == null) {
        return Expanded(
            flex: flex,
            child: Padding(
              padding: const EdgeInsets.only(right: 20),
              child: Text(text, style: style, textAlign: align, maxLines: 1, overflow: TextOverflow.visible, softWrap: false),
            ));
      }
      final active = sortField == field;
      return Expanded(
        flex: flex,
        child: Padding(
          padding: const EdgeInsets.only(right: 12),
          child: InkWell(
            borderRadius: BorderRadius.circular(6),
            onTap: () => onSort(field),
            child: Row(
              mainAxisAlignment: align == TextAlign.center
                  ? MainAxisAlignment.center
                  : (align == TextAlign.right ? MainAxisAlignment.end : MainAxisAlignment.start),
              mainAxisSize: MainAxisSize.max,
              children: [
                Flexible(child: FittedBox(fit: BoxFit.scaleDown, child: label)),
                const SizedBox(width: 3),
                Icon(
                  active ? (sortAsc ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded) : Icons.unfold_more_rounded,
                  size: 16,
                  color: active ? cs.primary : cs.onSurfaceVariant.withAlpha(110),
                ),
              ],
            ),
          ),
        ),
      );
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest.withAlpha(120),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          cell(_kColFlex[0], 'Cliente', field: _SortField.cliente),
          cell(_kColFlex[1], 'N° Pedido', align: TextAlign.center, field: _SortField.factura),
          cell(_kColFlex[2], 'Total', align: TextAlign.center, field: _SortField.total),
          cell(_kColFlex[3], 'Abonado', align: TextAlign.center, field: _SortField.abonado),
          cell(_kColFlex[4], 'Saldo', align: TextAlign.center, field: _SortField.saldo),
          cell(_kColFlex[5], 'Emisión', align: TextAlign.center, field: _SortField.emision),
          cell(_kColFlex[6], 'Vencimiento', align: TextAlign.center, field: _SortField.vencimiento),
          cell(_kColFlex[7], 'Vence en', align: TextAlign.center, field: _SortField.vencimiento),
          if (_kShowAge) cell(_kAgeFlex, 'Antigüedad', align: TextAlign.center, field: _SortField.antiguedad),
          cell(_kColFlex[8], 'Vendedor', align: TextAlign.center, field: _SortField.vendedor),
          cell(_kColFlex[9], 'Acciones', align: TextAlign.right),
        ],
      ),
    );
  }
}

class _CuentasTotalsRow extends StatelessWidget {
  const _CuentasTotalsRow({
    required this.totalAmount,
    required this.paidAmount,
    required this.balance,
    this.compact = false,
  });
  final double totalAmount;
  final double paidAmount;
  final double balance;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final labelStyle = TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: cs.onSurfaceVariant);
    final valueStyle = TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800, color: cs.onSurface);

    if (compact) {
      // Si no hay nada abonado, Total y Saldo son el mismo número — no
      // hace falta repetirlo dos veces ni mostrar un "Abonado $0,00".
      // Solo se muestran las 3 cifras cuando de verdad difieren. Sin caja
      // de color: una línea discreta, el paginador (debajo) es lo que
      // más llama la atención en esta franja.
      final hasAbonos = paidAmount != 0;
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 4),
        child: hasAbonos
            ? Wrap(
                spacing: 18,
                runSpacing: 6,
                children: [
                  Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                    Text('Total', style: labelStyle),
                    Text('\$${_currFmt.format(totalAmount)}', style: valueStyle),
                  ]),
                  Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                    Text('Abonado', style: labelStyle),
                    Text('\$${_currFmt.format(paidAmount)}', style: valueStyle),
                  ]),
                  Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                    Text('Saldo', style: labelStyle),
                    Text('\$${_currFmt.format(balance)}', style: valueStyle.copyWith(color: cs.error)),
                  ]),
                ],
              )
            : Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('Total de esta selección', style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
                  Text('\$${_currFmt.format(balance)}',
                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: cs.error)),
                ],
              ),
      );
    }

    Widget cell(int flex, Widget child) =>
        Expanded(flex: flex, child: Padding(padding: const EdgeInsets.only(right: 20), child: child));
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: cs.primaryContainer.withAlpha(70),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: cs.primary.withAlpha(60)),
      ),
      child: Row(
        children: [
          cell(_kColFlex[0], Text('Total de esta selección', style: labelStyle)),
          cell(_kColFlex[1], const SizedBox.shrink()),
          cell(_kColFlex[2], FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text('\$${_currFmt.format(totalAmount)}', style: valueStyle))),
          cell(_kColFlex[3], FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text('\$${_currFmt.format(paidAmount)}', style: valueStyle))),
          cell(_kColFlex[4], FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text('\$${_currFmt.format(balance)}', style: valueStyle.copyWith(color: cs.error)))),
          cell(_kColFlex[5], const SizedBox.shrink()),
          cell(_kColFlex[6], const SizedBox.shrink()),
          cell(_kColFlex[7], const SizedBox.shrink()),
          if (_kShowAge) cell(_kAgeFlex, const SizedBox.shrink()),
          cell(_kColFlex[8], const SizedBox.shrink()),
          cell(_kColFlex[9], const SizedBox.shrink()),
        ],
      ),
    );
  }
}

/// Tarjeta apilada para pantallas angostas (móvil): la tabla de columnas
/// fijas no cabe en un teléfono, así que aquí cada dato va en su propia
/// línea con etiqueta y valor.
class _CuentaCardMobile extends StatefulWidget {
  const _CuentaCardMobile({required this.cuenta, required this.onRefresh, this.seller});
  final CuentaPorCobrar cuenta;
  final String? seller;
  final VoidCallback onRefresh;

  @override
  State<_CuentaCardMobile> createState() => _CuentaCardMobileState();
}

class _CuentaCardMobileState extends State<_CuentaCardMobile> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final c = widget.cuenta;
    final seller = widget.seller;
    final cs = Theme.of(context).colorScheme;
    final statusColor = c.statusColor;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bgColor = isDark ? statusColor.withAlpha(40) : c.statusColorLight;
    final chipTextColor = isDark ? Colors.white : statusColor;
    final accentTextColor = isDark ? Colors.white70 : statusColor;
    final labelStyle = TextStyle(fontSize: 10.5, color: cs.onSurfaceVariant, fontWeight: FontWeight.w600);
    const valueStyle = TextStyle(fontSize: 13, fontWeight: FontWeight.w700);

    Widget field(String label, String value, {Color? color}) => SizedBox(
          width: 108,
          child: Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: labelStyle),
                Text(value, style: valueStyle.copyWith(color: color), overflow: TextOverflow.ellipsis),
              ],
            ),
          ),
        );

    final helper = _CuentaRow(cuenta: c, onRefresh: widget.onRefresh, seller: seller);
    final diasLabel = c.isPaid
        ? null
        : c.isContado
            ? 'Pago no recibido todavía'
            : c.daysText;

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: Theme.of(context).cardColor,
        borderRadius: BorderRadius.circular(12),
        border: Border(left: BorderSide(color: statusColor, width: 4)),
        boxShadow: [BoxShadow(color: Colors.black.withAlpha(10), blurRadius: 2, offset: const Offset(0, 1))],
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => setState(() => _expanded = !_expanded),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Cabecera siempre visible: cliente, estado, N° factura, días
              // y saldo — lo mínimo para reconocer la cuenta de un vistazo.
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(c.clientName ?? 'Sin cliente',
                            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14, height: 1.25)),
                        const SizedBox(height: 2),
                        Text(
                          [
                            if (c.saleNumber != null) '#${c.saleNumber}',
                            if (c.isContado) 'CONTADO',
                            if (diasLabel != null) diasLabel,
                          ].join(' · '),
                          style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: bgColor,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: statusColor.withAlpha(80)),
                    ),
                    child: Text(
                      c.statusLabel,
                      style: TextStyle(color: chipTextColor, fontWeight: FontWeight.w700, fontSize: 12),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text('Saldo \$${_currFmt.format(c.balance)}',
                      style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                          color: c.isPaid ? Colors.grey : accentTextColor)),
                  Icon(_expanded ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                      color: cs.onSurfaceVariant, size: 22),
                ],
              ),
              if (_expanded) ...[
                const SizedBox(height: 4),
                Wrap(
                  children: [
                    field('N° Pedido', c.saleNumber != null ? '#${c.saleNumber}' : '—'),
                    field('Total', '\$${_currFmt.format(c.totalAmount)}'),
                    field('Abonado', '\$${_currFmt.format(_kPaidFilter[c.id] ?? c.collectedAmount)}'),
                    field('Saldo', '\$${_currFmt.format(c.balance)}', color: c.isPaid ? Colors.grey : accentTextColor),
                    field('Emisión', _dateFmt.format(c.issueDate)),
                    field('Vencimiento', c.isContado ? 'Sin vencimiento' : _dateFmt.format(c.dueDate), color: accentTextColor),
                    field(
                        c.isContado ? 'Estado' : 'Días',
                        c.isPaid ? '—' : (c.isContado ? 'Pago no recibido' : c.daysText),
                        color: accentTextColor),
                    field('Vendedor', seller ?? '—'),
                  ],
                ),
                const Divider(height: 1),
                const SizedBox(height: 6),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    if (c.abonos.isNotEmpty || c.id != null)
                      TextButton.icon(
                        onPressed: () => helper._showAbonosSheet(context),
                        icon: const Icon(Icons.list_alt_rounded, size: 16),
                        label: const Text('Abonos y cobranzas', style: TextStyle(fontSize: 12)),
                      ),
                    helper._actionsMenu(context),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _CuentaRow extends StatelessWidget {
  const _CuentaRow({required this.cuenta, required this.onRefresh, this.seller});
  final CuentaPorCobrar cuenta;
  final String? seller;
  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) {
    final c = cuenta;
    final statusColor = c.statusColor;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accentTextColor = isDark ? Colors.white70 : statusColor;
    // Estilo invertido: el dato ahora se ve pequeño y discreto (como se
    // veía antes el título de la columna), a pedido del usuario.
    final valueStyle = TextStyle(
      fontSize: 11,
      fontWeight: FontWeight.w600,
      letterSpacing: .2,
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    );

    Widget valueCell(int flex, String text, {Color? color}) => Expanded(
          flex: flex,
          child: Padding(
            padding: const EdgeInsets.only(right: 20),
            child: Text(text,
                textAlign: TextAlign.center, style: valueStyle.copyWith(color: color), overflow: TextOverflow.ellipsis),
          ),
        );

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: Theme.of(context).cardColor,
        borderRadius: BorderRadius.circular(10),
        border: Border(left: BorderSide(color: statusColor, width: 4)),
        boxShadow: [BoxShadow(color: Colors.black.withAlpha(10), blurRadius: 2, offset: const Offset(0, 1))],
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () => _showAbonosSheet(context),
        child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              flex: _kColFlex[0],
              child: Padding(
                padding: const EdgeInsets.only(right: 20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(c.clientName ?? 'Sin cliente',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14, height: 1.25)),
                    if (c.clientRif != null && c.clientRif!.isNotEmpty)
                      Text(c.clientRif!,
                          style: TextStyle(fontSize: 11.5, color: Theme.of(context).colorScheme.onSurfaceVariant)),
                  ],
                ),
              ),
            ),
            valueCell(_kColFlex[1], c.saleNumber != null ? '#${c.saleNumber}' : '—'),
            valueCell(_kColFlex[2], '\$${_currFmt.format(c.totalAmount)}'),
            (c.abonos.isNotEmpty || c.id != null)
                ? Expanded(
                    flex: _kColFlex[3],
                    child: GestureDetector(
                      onTap: () => _showAbonosSheet(context),
                      child: Center(
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Flexible(child: Text('\$${_currFmt.format(_kPaidFilter[c.id] ?? c.collectedAmount)}', style: valueStyle, overflow: TextOverflow.ellipsis)),
                          ],
                        ),
                      ),
                    ),
                  )
                : valueCell(_kColFlex[3], '\$${_currFmt.format(_kPaidFilter[c.id] ?? c.collectedAmount)}'),
            valueCell(_kColFlex[4], '\$${_currFmt.format(c.balance)}',
                color: c.isPaid ? Colors.grey : accentTextColor),
            valueCell(_kColFlex[5], _dateFmt.format(c.issueDate)),
            valueCell(_kColFlex[6], c.isContado ? '—' : _dateFmt.format(c.dueDate), color: accentTextColor),
            valueCell(
                _kColFlex[7],
                c.isPaid
                    ? (c.hasTransit ? 'Pago en tránsito' : 'Pagado')
                    : c.isContado
                        ? 'Pago no recibido'
                    : c.isOverdue
                        ? c.daysText
                        : c.daysText,
                color: c.isPaid ? (c.hasTransit ? const Color(0xFFF57C00) : const Color(0xFF388E3C)) : accentTextColor),
            if (_kShowAge) _ageCell(c, valueStyle),
            valueCell(_kColFlex[8], seller ?? '—'),
            Expanded(
              flex: _kColFlex[9],
              child: Align(alignment: Alignment.centerRight, child: _actionsMenu(context)),
            ),
          ],
        ),
      ),
      ),
    );
  }

  /// Un solo botón (⋮) con la lista de acciones de la factura, en vez de un icono por cada una (ya eran 6: difícil
  /// de recordar cuál es cuál). Mismo patrón que el menú de Pedidos.
  Widget _actionsMenu(BuildContext context) {
    final c = cuenta;
    final cs = Theme.of(context).colorScheme;
    final items = <PopupMenuEntry<String>>[];
    void add(String value, IconData icon, String label, {Color? color}) {
      items.add(PopupMenuItem(
        value: value,
        child: Row(children: [
          Icon(icon, size: 18, color: color ?? cs.primary),
          const SizedBox(width: 10),
          Text(label),
        ]),
      ));
    }

    if (DashboardAccess.allows('comprobantes') && c.purchaseId != null && c.purchaseId!.isNotEmpty && _kCxcWithDetail.contains(c.purchaseId)) {
      add('comprobante', Icons.receipt_long_outlined, 'Ver comprobante');
    }
    if (!c.isPaid) {
      if (_esAdminCxc && c.id != null && !DashboardAccess.cxcReadOnly) add('condicion', Icons.swap_horiz_rounded, 'Cambiar a contado / crédito');
      if (_esAdminCxc && c.id != null && c.totalAmount < 0 && !DashboardAccess.cxcReadOnly) add('cruzar_nc', Icons.call_merge_rounded, 'Cruzar esta nota de crédito con su factura');
      if (_esAdminCxc && c.id != null && c.totalAmount > 0 && !DashboardAccess.cxcReadOnly) add('nc', Icons.local_offer_outlined, 'Nota de crédito');
      if (_esAdminCxc && c.id != null && c.totalAmount > 0 && !DashboardAccess.cxcReadOnly) add('nd', Icons.price_change_outlined, 'Nota de débito');
      if (c.id != null && !DashboardAccess.cxcReadOnly) {
        add('extender', Icons.calendar_month_outlined, 'Extender días');
        add('abonar', Icons.payments_outlined, 'Abonar');
        if (_kShowMarkPaid) add('marcar_pagado', Icons.check_circle_outline, 'Marcar pagado', color: const Color(0xFF388E3C));
      }
    }
    if (items.isEmpty) return const SizedBox.shrink();
    return PopupMenuButton<String>(
      tooltip: 'Más opciones',
      icon: const Icon(Icons.more_vert_rounded),
      itemBuilder: (_) => items,
      onSelected: (v) {
        switch (v) {
          case 'comprobante':
            _verComprobante(context);
          case 'condicion':
            _showCondicionDialog(context);
          case 'cruzar_nc':
            _showCruzarNcDialog(context);
          case 'nc':
            _showNotaCreditoDialog(context);
          case 'nd':
            _showNotaDebitoDialog(context);
          case 'extender':
            _showExtendDialog(context);
          case 'abonar':
            _showAbonoDialog(context);
          case 'marcar_pagado':
            _markPaid(context);
        }
      },
    );
  }

  void _showAbonosSheet(BuildContext context) {
    showCxcInvoiceDetail(context, cuenta, seller: seller, onChanged: onRefresh);
  }

  Future<void> _verComprobante(BuildContext context) async {
    if (cuenta.purchaseId == null || cuenta.purchaseId!.isEmpty) return;
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => const Center(child: CircularProgressIndicator()),
    );
    try {
      final items = await SupabaseService.getStockMovementsByPurchaseId(
          cuenta.purchaseId!);
      if (!context.mounted) return;
      Navigator.pop(context);
      if (items.isEmpty) {
        NotificationHelper.showError(context,
            message: 'No se encontró el comprobante de esta venta');
        return;
      }
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => SaleInvoiceScreen(
            items: items,
            isCredit: true,
            creditDays: cuenta.creditDays,
          ),
        ),
      );
    } catch (_) {
      if (!context.mounted) return;
      Navigator.pop(context);
      NotificationHelper.showError(context,
          message: 'Error al cargar el comprobante');
    }
  }

  /// Abonar usa la misma pantalla de cobranza que el vendedor: método de pago (efectivo, Zelle, Binance Pay, Bs, Bancolombia…),
  /// comprobante y la cuenta de destino a donde cae el dinero.
  Future<void> _showAbonoDialog(BuildContext context) async {
    if (cuenta.id == null) return;
    var pending = 0.0;
    var credit = 0.0;
    try {
      final r = await Future.wait<Object?>([SupabaseService.getRoleCobranzas(), SupabaseService.getClientCredits()]);
      final pagos = r[0] as List<CobranzaPago>;
      final credits = r[1] as Map<int, double>;
      for (final p in pagos) {
        if (p.status != 'por_confirmar') continue;
        if (p.invoices.isEmpty) {
          if (p.cuentaId == cuenta.id) pending += p.amountUsd;
        } else {
          for (final i in p.invoices) {
            if (i.cuentaId == cuenta.id) pending += i.usd;
          }
        }
      }
      if (cuenta.clientId != null) credit = credits[cuenta.clientId] ?? 0;
    } catch (_) {}
    if (!context.mounted) return;
    final ok = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => CobranzaRegisterScreen(
          clientName: cuenta.clientName ?? 'Cliente',
          credit: credit,
          immediate: true,
          invoices: [CobranzaInvoice(id: cuenta.id!, saleNumber: cuenta.saleNumber, total: cuenta.totalAmount, paid: cuenta.paidAmount, pendingUsd: pending, issueDate: cuenta.issueDate)],
        ),
      ),
    );
    if (ok == true) {
      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Cobranza registrada y acreditada.')));
      onRefresh();
    }
  }

  /// Cambiar la factura entre contado y crédito (solo administradores). Al pasar a crédito, el vencimiento se calcula solo:
  /// fecha de emisión + los días de crédito del cliente (que se pueden ajustar antes de guardar).
  /// Una nota de crédito importada del sistema anterior no estaba cruzada con la factura que afecta: aquí se elige la factura y se cruzan.
  Future<void> _showCruzarNcDialog(BuildContext context) async {
    if (cuenta.id == null) return;
    List<Map<String, dynamic>> facturas;
    try {
      facturas = await SupabaseService.getFacturasParaNc(cuenta.id!);
    } catch (e) {
      if (context.mounted) NotificationHelper.showError(context, message: 'No se pudieron cargar las facturas del cliente.');
      return;
    }
    if (!context.mounted) return;
    if (facturas.isEmpty) {
      NotificationHelper.showInfo(context, message: 'Este cliente no tiene facturas con saldo para cruzar con la nota de crédito.');
      return;
    }
    final nc = -cuenta.balance; // lo que le queda por aplicar a la nota
    final money = NumberFormat('#,##0.00', 'es');
    final df = DateFormat('dd/MM/yyyy');
    int? sel = facturas.length == 1 ? (facturas.first['id'] as num).toInt() : null;
    // si una factura tiene exactamente el monto de la nota, se propone esa
    for (final f in facturas) {
      if (((f['pending'] as num).toDouble() - nc).abs() < 0.005) sel = (f['id'] as num).toInt();
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setD) {
        final cs = Theme.of(ctx).colorScheme;
        final chosen = sel == null ? null : facturas.firstWhere((f) => (f['id'] as num).toInt() == sel);
        final aplica = chosen == null ? 0.0 : [nc, (chosen['pending'] as num).toDouble()].reduce((a, b) => a < b ? a : b);
        return AlertDialog(
          title: const Text('Cruzar nota de crédito'),
          content: SizedBox(
            width: 460,
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Nota de crédito N° ${cuenta.saleNumber ?? cuenta.id} · \$${money.format(nc)} a favor del cliente', style: const TextStyle(fontWeight: FontWeight.w800)),
                const SizedBox(height: 4),
                Text('Elige la factura que afecta. Se descuenta el menor entre el saldo de la factura y lo que queda de la nota; el total del cliente no cambia.', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
                const SizedBox(height: 8),
                for (final f in facturas)
                  RadioListTile<int>(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    value: (f['id'] as num).toInt(),
                    groupValue: sel,
                    onChanged: (v) => setD(() => sel = v),
                    title: Text('Factura ${f['sale_number'] ?? f['id']} · saldo \$${money.format((f['pending'] as num).toDouble())}', style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700)),
                    subtitle: Text('Emitida ${f['issue_date'] == null ? '' : df.format(DateTime.parse('${f['issue_date']}').toLocal())}', style: const TextStyle(fontSize: 12)),
                  ),
                if (chosen != null)
                  Container(
                    width: double.infinity,
                    margin: const EdgeInsets.only(top: 8),
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(color: cs.primaryContainer.withAlpha(100), borderRadius: BorderRadius.circular(10)),
                    child: Text('Se aplican \$${money.format(aplica)} a la factura ${chosen['sale_number'] ?? chosen['id']}.', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                  ),
              ]),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
            FilledButton(onPressed: sel == null ? null : () => Navigator.pop(ctx, true), child: const Text('Cruzar')),
          ],
        );
      }),
    );
    if (ok != true || sel == null) return;
    try {
      final r = await SupabaseService.cruzarNotaCredito(cuenta.id!, sel!);
      onRefresh();
      if (context.mounted) NotificationHelper.showSuccess(context, message: 'Nota de crédito cruzada: \$${money.format((r['monto'] as num).toDouble())} aplicados a la factura ${r['factura']}.');
    } catch (e) {
      if (context.mounted) NotificationHelper.showError(context, message: '${e is Exception ? e.toString().replaceFirst('Exception: ', '') : e}'.replaceAll(RegExp(r'^.*?message: '), '').replaceAll(RegExp(r', code:.*$'), ''));
    }
  }

  Future<void> _showCondicionDialog(BuildContext context) async {
    if (cuenta.id == null) return;
    int? clientDays;
    if (cuenta.clientId != null) {
      try {
        clientDays = await SupabaseService.getClientCreditDays(cuenta.clientId!);
      } catch (_) {}
    }
    if (!context.mounted) return;
    var tipo = cuenta.isContado ? 'contado' : 'credito';
    final base = cuenta.creditDays > 0 ? cuenta.creditDays : (clientDays ?? 0);
    final ctrl = TextEditingController(text: base > 0 ? '$base' : '');
    final fmt = DateFormat('dd/MM/yyyy');
    String? err;
    final done = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setD) {
        final n = int.tryParse(ctrl.text.trim());
        final due = tipo == 'credito' && n != null && n > 0 ? cuenta.issueDate.add(Duration(days: n)) : cuenta.issueDate;
        return AlertDialog(
          title: Text('Condición de pago · #${cuenta.saleNumber ?? ''}'),
          content: SizedBox(
            width: 420,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(cuenta.clientName ?? '', style: const TextStyle(fontWeight: FontWeight.w800)),
              Text('Emitida el ${fmt.format(cuenta.issueDate)} · hoy: ${cuenta.isContado ? 'contado' : 'crédito de ${cuenta.creditDays} días'}', style: const TextStyle(fontSize: 12.5)),
              const SizedBox(height: 14),
              SegmentedButton<String>(
                segments: const [ButtonSegment(value: 'contado', label: Text('Contado')), ButtonSegment(value: 'credito', label: Text('Crédito'))],
                selected: {tipo},
                onSelectionChanged: (v) => setD(() {
                  tipo = v.first;
                  err = null;
                }),
              ),
              const SizedBox(height: 14),
              if (tipo == 'credito') ...[
                TextField(
                  controller: ctrl,
                  keyboardType: TextInputType.number,
                  onChanged: (_) => setD(() => err = null),
                  decoration: InputDecoration(
                    labelText: 'Días de crédito',
                    suffixText: 'días',
                    border: const OutlineInputBorder(),
                    helperText: clientDays != null && clientDays > 0 ? 'Predeterminado del cliente: $clientDays días' : 'El cliente no tiene días predeterminados',
                  ),
                ),
                const SizedBox(height: 10),
              ],
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(color: Theme.of(ctx).colorScheme.primaryContainer.withValues(alpha: .4), borderRadius: BorderRadius.circular(10)),
                child: Text(
                  tipo == 'credito' ? 'Vencerá el ${fmt.format(due)}${n != null && n > 0 ? ' (emisión + $n días)' : ''}' : 'Contado: vence el día de la emisión (${fmt.format(cuenta.issueDate)})',
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
              ),
              if (err != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(err!, style: const TextStyle(color: Colors.red))),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
            ElevatedButton(
              onPressed: () {
                if (tipo == 'credito' && (n == null || n <= 0)) {
                  setD(() => err = 'Escribe los días de crédito');
                  return;
                }
                Navigator.pop(ctx, true);
              },
              child: const Text('Guardar'),
            ),
          ],
        );
      }),
    );
    if (done != true) return;
    try {
      await SupabaseService.setCuentaCondicion(cuenta.id!, tipo, dias: tipo == 'credito' ? int.parse(ctrl.text.trim()) : null);
      onRefresh();
      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tipo == 'credito' ? 'Factura a crédito: vence el ${fmt.format(cuenta.issueDate.add(Duration(days: int.parse(ctrl.text.trim()))))}' : 'Factura a contado')));
    } catch (e) {
      final t = '$e';
      final m = t.contains('message: ') ? t.split('message: ').last.split(', code').first : 'No se pudo cambiar la condición de pago.';
      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
    }
  }

  Future<void> _showExtendDialog(BuildContext context) async {
    final ctrl = TextEditingController(text: '15');
    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Extender Plazo'),
        content: TextField(
          controller: ctrl,
          keyboardType: TextInputType.number,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'Días adicionales',
            suffixText: 'días',
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancelar')),
          ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Extender')),
        ],
      ),
    );
    if (result == true && cuenta.id != null) {
      final days = int.tryParse(ctrl.text) ?? 0;
      if (days <= 0) return;
      await SupabaseService.extendCuentaDays(cuenta.id!, days);
      onRefresh();
    }
  }

  static const _ncScenarios = [
    (value: 'error_facturacion', label: 'Error de facturación'),
    (value: 'descuento_posterior', label: 'Descuento posterior'),
  ];

  /// Nota de crédito contra esta factura (no es devolución de mercancía): baja el saldo sin contar como cobrado.
  Future<void> _showNotaCreditoDialog(BuildContext context) async {
    if (cuenta.id == null) return;
    final pending = cuenta.balance;
    var scenario = _ncScenarios.first.value;
    final amountCtrl = TextEditingController();
    final reasonCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setD) {
        return AlertDialog(
          title: const Text('Nota de crédito'),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Saldo pendiente: ${fmtMoney(pending, 'USD')}', style: const TextStyle(fontSize: 12, color: Color(0xFF6B6B66))),
              const SizedBox(height: 10),
              DropdownButtonFormField<String>(
                initialValue: scenario,
                decoration: const InputDecoration(labelText: 'Motivo', border: OutlineInputBorder()),
                items: [for (final s in _ncScenarios) DropdownMenuItem(value: s.value, child: Text(s.label))],
                onChanged: (v) => setD(() => scenario = v ?? scenario),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: amountCtrl,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(labelText: 'Monto (USD)', border: OutlineInputBorder()),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: reasonCtrl,
                maxLines: 2,
                decoration: const InputDecoration(labelText: 'Detalle (opcional)', border: OutlineInputBorder()),
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Registrar')),
          ],
        );
      }),
    );
    if (ok != true) return;
    final amount = double.tryParse(amountCtrl.text.replaceAll(',', '.'));
    if (amount == null || amount <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Pon un monto mayor que cero.')));
      return;
    }
    try {
      await SupabaseService.registerCxcCreditNote(cuentaId: cuenta.id!, amount: amount, scenario: scenario, reason: reasonCtrl.text.trim().isEmpty ? null : reasonCtrl.text.trim());
      onRefresh();
      if (context.mounted) NotificationHelper.showSuccess(context, message: 'Nota de crédito registrada: ${fmtMoney(amount, 'USD')}.');
    } catch (e) {
      if (context.mounted) {
        NotificationHelper.showError(context, message: '${e is Exception ? e.toString().replaceFirst('Exception: ', '') : e}'.replaceAll(RegExp(r'^.*?message: '), '').replaceAll(RegExp(r', code:.*$'), ''));
      }
    }
  }

  static const _ndScenarios = [
    (value: 'interes_moratorio', label: 'Interés moratorio'),
    (value: 'cobro_de_menos', label: 'Se cobró de menos (corrección)'),
    (value: 'cargo_adicional', label: 'Cargo adicional acordado'),
  ];

  /// Nota de débito contra esta factura: sube lo que debe el cliente.
  Future<void> _showNotaDebitoDialog(BuildContext context) async {
    if (cuenta.id == null) return;
    var scenario = _ndScenarios.first.value;
    final amountCtrl = TextEditingController();
    final reasonCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setD) {
        return AlertDialog(
          title: const Text('Nota de débito'),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Total actual: ${fmtMoney(cuenta.totalAmount, 'USD')}', style: const TextStyle(fontSize: 12, color: Color(0xFF6B6B66))),
              const SizedBox(height: 10),
              DropdownButtonFormField<String>(
                initialValue: scenario,
                decoration: const InputDecoration(labelText: 'Motivo', border: OutlineInputBorder()),
                items: [for (final s in _ndScenarios) DropdownMenuItem(value: s.value, child: Text(s.label))],
                onChanged: (v) => setD(() => scenario = v ?? scenario),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: amountCtrl,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(labelText: 'Monto a sumar (USD)', border: OutlineInputBorder()),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: reasonCtrl,
                maxLines: 2,
                decoration: const InputDecoration(labelText: 'Detalle (opcional)', border: OutlineInputBorder()),
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Registrar')),
          ],
        );
      }),
    );
    if (ok != true) return;
    final amount = double.tryParse(amountCtrl.text.replaceAll(',', '.'));
    if (amount == null || amount <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Pon un monto mayor que cero.')));
      return;
    }
    try {
      await SupabaseService.registerCxcDebitNote(cuentaId: cuenta.id!, amount: amount, scenario: scenario, reason: reasonCtrl.text.trim().isEmpty ? null : reasonCtrl.text.trim());
      onRefresh();
      if (context.mounted) NotificationHelper.showSuccess(context, message: 'Nota de débito registrada: ${fmtMoney(amount, 'USD')}.');
    } catch (e) {
      if (context.mounted) {
        NotificationHelper.showError(context, message: '${e is Exception ? e.toString().replaceFirst('Exception: ', '') : e}'.replaceAll(RegExp(r'^.*?message: '), '').replaceAll(RegExp(r', code:.*$'), ''));
      }
    }
  }

  Future<void> _markPaid(BuildContext context) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Marcar como Pagado'),
        content: const Text('¿Confirmas que esta cuenta fue cancelada en su totalidad?'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancelar')),
          ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Confirmar')),
        ],
      ),
    );
    if (confirm == true && cuenta.id != null) {
      await SupabaseService.markCuentaPagada(cuenta.id!);
      onRefresh();
    }
  }

  Future<void> _deleteAbono(BuildContext context, CpcAbono abono) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Eliminar abono'),
        content: Text(
            '¿Eliminar el abono de \$${abono.amount.toStringAsFixed(2)}? Esta acción no se puede deshacer.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancelar')),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
              foregroundColor: Theme.of(ctx).colorScheme.onError,
            ),
            child: const Text('Eliminar'),
          ),
        ],
      ),
    );
    if (confirm == true && abono.id != null && cuenta.id != null) {
      await SupabaseService.deleteAbono(abono.id!, cuenta.id!);
      onRefresh();
    }
  }
}

/// Lo que espera a Oficina de la cobranza, con el contador de cada bandeja: los cobros digitales por confirmar (en Bancos)
/// y el efectivo en tránsito con los vendedores (en Caja).
class _PendingCobrosMenu extends StatefulWidget {
  const _PendingCobrosMenu();

  @override
  State<_PendingCobrosMenu> createState() => _PendingCobrosMenuState();
}

class _PendingCobrosMenuState extends State<_PendingCobrosMenu> {
  int _porConfirmar = 0;
  int _enTransito = 0;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _load();
    _timer = Timer.periodic(const Duration(seconds: 45), (_) {
      if (appIsVisible()) _load();
    });
    CobranzaWatcher.tick.addListener(_load);
  }

  @override
  void dispose() {
    CobranzaWatcher.tick.removeListener(_load);
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final c = await SupabaseService.getCobranzaPendingCount();
      if (mounted) {
        setState(() {
          _porConfirmar = c.porConfirmar;
          _enTransito = c.enTransito;
        });
      }
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final total = _porConfirmar + _enTransito;
    return PopupMenuButton<String>(
      tooltip: 'Cobros pendientes',
      onSelected: (v) => Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => v == 'bancos' ? const PettyCashScreen(initialBank: true, openPorConfirmar: true) : const PettyCashScreen()),
      ),
      itemBuilder: (_) => [
        PopupMenuItem(value: 'bancos', child: ListTile(dense: true, contentPadding: EdgeInsets.zero, leading: const Icon(Icons.account_balance_outlined), title: Text('Por confirmar en Bancos ($_porConfirmar)'))),
        PopupMenuItem(value: 'caja', child: ListTile(dense: true, contentPadding: EdgeInsets.zero, leading: const Icon(Icons.payments_outlined), title: Text('Efectivo en tránsito, en Caja ($_enTransito)'))),
      ],
      child: Badge(
        isLabelVisible: total > 0,
        label: Text('$total'),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(color: Theme.of(context).colorScheme.secondaryContainer, borderRadius: BorderRadius.circular(20)),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.pending_actions_rounded, size: 18),
            const SizedBox(width: 6),
            const Text('Cobros pendientes'),
            const Icon(Icons.arrow_drop_down_rounded),
          ]),
        ),
      ),
    );
  }
}

/// Estado para los reportes: las por vencer llevan «+» («Pendiente +15 días»), el día que vencen dice «Vence hoy» y las vencidas llevan «-» («-15 días»).
String _estadoConDias(CuentaPorCobrar c) {
  final d = c.daysRemaining;
  if (d == 0) return 'Vence hoy';
  final n = d.abs();
  final txt = '$n ${n == 1 ? 'día' : 'días'}';
  return c.isOverdue ? '-$txt' : 'Pendiente +$txt';
}

/// Solo los administradores (o el dueño) pueden cambiar la condición de pago de una factura.
bool get _esAdminCxc => !RoleSession.active || RoleSession.role == 'admin';
