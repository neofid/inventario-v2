import '../utils/app_visible.dart';
import '../widgets/method_icon.dart';
import 'dart:async';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/material.dart';
import '../providers/currency_provider.dart';
import '../services/flujo_export_service.dart';
import 'cambios_screen.dart';
import 'cobranza_screen.dart';
import 'package:intl/intl.dart';
import '../services/supabase_service.dart';
import 'bank_adjustment_screen.dart';
import 'bank_reconcile_screen.dart';
import 'payment_methods_screen.dart';
import '../widgets/cobranza_pagos_section.dart';
import '../widgets/movement_receipts.dart';
import '../widgets/pager_bar.dart';
import '../services/role_session.dart';
import '../services/dashboard_access.dart';
import '../models/petty_cash_movement.dart';

final _dateFmt = DateFormat('dd/MM/yyyy HH:mm');
final _numFmt = NumberFormat('#,##0.00', 'es');

/// La fecha real de la operación (movement_date, la del comprobante) con la hora de registro
/// (created_at): si el movimiento se registró días después de que ocurrió de verdad (p. ej. un
/// ajuste de cierre o una conciliación tardía), esto es lo que hay que mostrar y usar para filtrar
/// por fecha -- created_at solo (cuándo se metió al sistema) no sirve para eso.
DateTime? _movDate(Map<String, dynamic> m) {
  final created = DateTime.tryParse('${m['created_at']}')?.toLocal();
  final mov = DateTime.tryParse('${m['movement_date']}');
  if (mov == null) return created;
  if (created == null) return mov;
  return DateTime(mov.year, mov.month, mov.day, created.hour, created.minute, created.second);
}

/// Cuentas de Bancos (el efectivo físico queda en Caja, no aquí).
class _BankAccount {
  final String key;
  final String label;
  final String currency;
  final IconData icon;
  final Color color;
  const _BankAccount(this.key, this.label, this.currency, this.icon, this.color);
}

const _accounts = <_BankAccount>[
  _BankAccount('bs', 'Bolívares (Bs)', 'VES', Icons.swap_horiz_rounded, Color(0xFFD32F2F)),
  _BankAccount('zelle', 'Zelle', 'USD', Icons.account_balance_outlined, Color(0xFF6D1ED4)),
  _BankAccount('binance_pay', 'Binance (USDT)', 'USD', Icons.currency_bitcoin_rounded, Color(0xFFC99A00)),
  _BankAccount('bancolombia', 'Bancolombia (COP)', 'COP', Icons.account_balance_rounded, Color(0xFF1E4DA1)),
  _BankAccount('banco_usd', 'Bancamiga USD', 'USD', Icons.savings_outlined, Color(0xFF0F766E)),
  _BankAccount('otro', 'Otros', 'USD', Icons.more_horiz_rounded, Color(0xFF546E7A)),
];

_BankAccount _accountOf(String key) => _accounts.firstWhere((a) => a.key == key, orElse: () => _accounts.last);

String _money(String currency, double v) => switch (currency) {
      'VES' => 'Bs. ${_numFmt.format(v)}',
      'COP' => 'COP \$${_numFmt.format(v)}',
      _ => '\$${_numFmt.format(v)}',
    };

/// Sub menú "Bancos" del Flujo de caja: saldo por cuenta y movimientos
/// enlazados a la cobranza (vendedor, cliente y factura). Al tocar un movimiento
/// se ve el detalle del pago, con su comprobante.
class BankView extends StatefulWidget {
  /// 'porconfirmar': abre directo la bandeja de cobros por confirmar.
  final String? initialSub;
  const BankView({super.key, this.initialSub});

  /// Subpantalla abierta dentro de Bancos (para el camino "Flujo de caja › Bancos › …" de la barra superior): su nombre y cómo volver.
  static final ValueNotifier<({String label, VoidCallback close})?> subView = ValueNotifier(null);

  @override
  State<BankView> createState() => _BankViewState();
}

class _BankViewState extends State<BankView> {
  bool _loading = true;
  String? _error;
  Map<String, ({double balance, double usd, double disponible, double disponibleUsd, double porConfirmar, double pending})> _balances = {};
  List<Map<String, dynamic>> _movements = [];
  String? _account; // filtro
  String? _sub; // cuenta concreta dentro del método elegido (id de la cuenta o 'none')
  List<Map<String, dynamic>> _byAccount = const []; // saldos por cuenta
  DateTimeRange? _range; // filtro por fechas
  String _rangeLabel = 'Fechas';
  String? _seller; // filtro por vendedor
  String? _statusFilter; // 'conf' = confirmados, 'pend' = sin confirmar, 'rech' = rechazados
  String _query = '';
  int _pageSize = 5; // la última cantidad por página que se eligió (se recuerda)
  int _page = 0;

  Timer? _auto;
  bool _reconciling = false;
  bool _pending = false; // cobros por confirmar (antes en Cobranza), dentro de esta misma pantalla
  int _pendingCount = 0;
  bool _changing = false; // cambio entre cuentas, dentro de esta misma pantalla
  bool _managing = false; // métodos de pago y cuentas, dentro de esta misma pantalla // conciliación del estado de cuenta, dentro de esta misma pantalla
  bool _adjusting = false; // ajuste manual (p. ej. interés bancario), dentro de esta misma pantalla

  /// El "≈ $" de cada cuenta en Bs/COP: a tasa de hoy (bal/tasa_actual) o a costo histórico
  /// (suma de lo que valió en dólares cada movimiento, a su propia tasa del día que ocurrió).
  bool _usdAtMarketRate = true;

  @override
  void initState() {
    super.initState();
    _load();
    _restorePageSize();
    _restoreUsdMode();
    if (widget.initialSub == 'porconfirmar') {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _openSub('porconfirmar');
      });
    }
    // los pagos de Binance Pay entran solos: Bancos se actualiza cada 30 s sin parpadeo
    _auto = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted && appIsVisible()) _load(silent: true);
    });
  }

  void _openSub(String which) {
    setState(() {
      _managing = which == 'metodos';
      _reconciling = which == 'conciliar';
      _changing = which == 'cambio';
      _pending = which == 'porconfirmar';
      _adjusting = which == 'ajuste';
    });
    BankView.subView.value = (
      label: which == 'metodos'
          ? 'Métodos de pago'
          : (which == 'cambio' ? 'Traspaso entre cuentas' : (which == 'porconfirmar' ? 'Por confirmar' : (which == 'ajuste' ? 'Registrar ajuste' : 'Conciliar estado de cuenta'))),
      close: _closeSub
    );
  }

  void _closeSub() {
    final reload = _reconciling || _changing || _pending || _adjusting;
    setState(() {
      _managing = false;
      _reconciling = false;
      _changing = false;
      _pending = false;
      _adjusting = false;
    });
    BankView.subView.value = null;
    if (reload) _load(silent: true);
  }

  @override
  void dispose() {
    Future.microtask(() => BankView.subView.value = null);
    _auto?.cancel();
    super.dispose();
  }

  /// Cambios entre cuentas por número: de ahí salen la comisión y el detalle de cada cambio.
  Map<int, Map<String, dynamic>> _cambios = {};

  static const _kPageSize = 'bank_page_size';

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

  static const _kUsdMode = 'bank_usd_at_market_rate';

  Future<void> _restoreUsdMode() async {
    try {
      final v = (await SharedPreferences.getInstance()).getBool(_kUsdMode);
      if (v != null && mounted) setState(() => _usdAtMarketRate = v);
    } catch (_) {}
  }

  Future<void> _setUsdMode(bool v) async {
    setState(() => _usdAtMarketRate = v);
    try {
      await (await SharedPreferences.getInstance()).setBool(_kUsdMode, v);
    } catch (_) {}
  }

  Future<void> _load({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _loading = _movements.isEmpty;
        _error = null;
      });
    }
    try {
      final res = await Future.wait([
        SupabaseService.getBankBalances(),
        SupabaseService.getBankMovements(),
        SupabaseService.getCobranzaPendingCount().then((c) => c.porConfirmar).catchError((_) => 0),
        SupabaseService.getCambios().catchError((_) => <Map<String, dynamic>>[]),
        SupabaseService.getBankBalancesByAccount().catchError((_) => <Map<String, dynamic>>[]),
      ]);
      if (!mounted) return;
      setState(() {
        _balances = res[0] as Map<String, ({double balance, double usd, double disponible, double disponibleUsd, double porConfirmar, double pending})>;
        _movements = res[1] as List<Map<String, dynamic>>;
        _pendingCount = res[2] as int;
        _byAccount = res[4] as List<Map<String, dynamic>>;
        _cambios = {for (final k in (res[3] as List<Map<String, dynamic>>)) (k['id'] as num).toInt(): k};
        _loading = false;
      });
      // _movements recién se pisó con los 500 más recientes de todas las cuentas: si hay un rango de fecha
      // activo que ya había traído más atrás, hay que volver a mezclarlo o se perdería (p. ej. con la
      // actualización automática cada 30 s) en cuanto ese rango quede fuera de esos 500 más recientes.
      if (_range != null) await _loadRange(_range!);
    } catch (e) {
      if (!mounted || silent) return;
      setState(() {
        _error = 'No se pudo cargar Bancos';
        _loading = false;
      });
    }
  }

  /// Saldo a mostrar como "el saldo de la cuenta": el disponible (confirmado), que es el que coincide con el
  /// saldo real verificado de la cuenta externa. "Por confirmar" se ve aparte, abajo, sin sumarlo aquí.
  double _displayBalance(String key) => _balances[key]?.disponible ?? 0;

  /// Cuentas del método elegido (solo si tiene más de una).
  List<Map<String, dynamic>> get _subs => _account == null ? const [] : [for (final b in _byAccount) if (b['account'] == _account) b];
  bool get _subActive => _sub != null && _subs.any((b) => '${b['payment_account_id'] ?? 'none'}' == _sub);

  Widget _subAccountsPanel(ColorScheme cs, {bool inner = false}) {
    final subs = _subs;
    if (subs.length < 2) return const SizedBox.shrink();
    final cp = context.watch<CurrencyProvider>();
    return Padding(
      padding: EdgeInsets.fromLTRB(inner ? 0 : 16, 8, inner ? 0 : 16, 0),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          Text('Cuentas de ${_accountOf(_account!).label.split(' (').first}:', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant, fontWeight: FontWeight.w700)),
          for (final b in subs)
            Builder(builder: (_) {
              final id = '${b['payment_account_id'] ?? 'none'}';
              final cur = '${b['currency']}';
              final bal = (b['balance'] as num).toDouble();
              final marketRate = cur == 'VES' ? cp.vesRate : (cur == 'COP' ? cp.copRate : 1.0);
              final usd = _usdAtMarketRate && marketRate > 0 ? bal / marketRate : (b['balance_usd'] as num).toDouble();
              final sel = _sub == id;
              return ChoiceChip(
                selected: sel,
                label: Text('${b['label']} · ${_money(cur, bal)}${cur != 'USD' ? ' (≈ ${_money('USD', usd)})' : ''}', style: const TextStyle(fontSize: 12)),
                onSelected: (_) => setState(() {
                  _sub = sel ? null : id;
                  _page = 0;
                }),
              );
            }),
        ]),
        const SizedBox(height: 4),
        Wrap(spacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
          Text('El "≈ \$" se calcula:', style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
          ChoiceChip(
            label: const Text('A tasa actual', style: TextStyle(fontSize: 11)),
            selected: _usdAtMarketRate,
            visualDensity: VisualDensity.compact,
            onSelected: (_) => _setUsdMode(true),
          ),
          ChoiceChip(
            label: const Text('Costo histórico', style: TextStyle(fontSize: 11)),
            selected: !_usdAtMarketRate,
            visualDensity: VisualDensity.compact,
            onSelected: (_) => _setUsdMode(false),
          ),
        ]),
      ]),
    );
  }

  List<Map<String, dynamic>> get _filtered {
    final q = _query.trim().toLowerCase();
    return _movements.where((m) {
      if (_account != null && m['account'] != _account) return false;
      if (_subActive && '${m['payment_account_id'] ?? 'none'}' != _sub) return false;
      if (_seller != null && (m['seller_name'] as String?) != _seller) return false;
      if (_statusFilter != null) {
        final st = (m['status'] as String?) ?? 'confirmado';
        final ok = switch (_statusFilter) {
          'conf' => st == 'confirmado',
          'pend' => st != 'confirmado' && st != 'rechazado',
          'rech' => st == 'rechazado',
          // Binance Pay confirma solo al entrar (ya es dinero real); lo que falta es decir de qué cobranza es
          'asig' => !(st == 'confirmado' && m['account'] == 'binance_pay' && m['type'] == 'ingreso' && m['pago_id'] == null && m['cambio_id'] == null),
          'noasig' => st == 'confirmado' && m['account'] == 'binance_pay' && m['type'] == 'ingreso' && m['pago_id'] == null && m['cambio_id'] == null,
          _ => true,
        };
        if (!ok) return false;
      }
      // un "Sin asignar" ya relacionado con un traspaso/retiro de caja/otro movimiento queda "rechazado" solo para
      // que no cuente aparte -- no es un pago rechazado de verdad, así que no estorba en el listado normal. Sigue
      // apareciendo si se entra explícitamente al filtro "Rechazados".
      if (_statusFilter != 'rech' && m['status'] == 'rechazado' && (m['cambio_id'] != null || m['caja_movement_id'] != null || m['duplicate_movement_id'] != null)) {
        return false;
      }
      // Ajuste de cuadre de saldo (no es un movimiento real del día a día): no estorba en el listado normal de Bancos.
      if ('${m['concept'] ?? ''}'.startsWith('Sinceración de saldo real')) return false;
      if (_range != null) {
        final d = _movDate(m);
        if (d == null) return false;
        final day = DateTime(d.year, d.month, d.day);
        if (day.isBefore(_range!.start) || day.isAfter(_range!.end)) return false;
      }
      if (q.isEmpty) return true;
      // también por ID de orden o referencia (la del movimiento y la del pago de la cobranza) y por quién envía
      final pg = m['cobranza_pagos'];
      final hay = [
        m['concept'], m['seller_name'], m['client_name'], m['sale_number'], m['amount'], m['reference'], m['sender_name'],
        if (pg is Map) pg['reference'],
        if (pg is Map) pg['sender_name'],
      ].map((e) => '${e ?? ''}').join(' ').toLowerCase();
      return hay.contains(q) || hay.replaceAll(RegExp(r'[\s.\-]'), '').contains(q.replaceAll(RegExp(r'[\s.\-]'), ''));
    }).toList();
  }

  bool get _filtering => _range != null || _seller != null || _statusFilter != null;

  /// Vendedores que aparecen en los movimientos (para el filtro).
  List<String> get _sellers => ({for (final m in _movements) if (((m['seller_name'] as String?) ?? '').isNotEmpty) m['seller_name'] as String}.toList()..sort());

  void _setRange(String label) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    setState(() {
      _page = 0;
      _rangeLabel = label;
      switch (label) {
        case 'Hoy':
          _range = DateTimeRange(start: today, end: today);
        case 'Ayer':
          final y = today.subtract(const Duration(days: 1));
          _range = DateTimeRange(start: y, end: y);
        case 'Esta semana':
          final mon = today.subtract(Duration(days: today.weekday - 1));
          _range = DateTimeRange(start: mon, end: today);
        case 'Este mes':
          _range = DateTimeRange(start: DateTime(today.year, today.month, 1), end: today);
        default:
          _range = null;
          _rangeLabel = 'Fechas';
      }
    });
    if (_range != null) _loadRange(_range!);
  }

  Future<void> _pickRange() async {
    final now = DateTime.now();
    final r = await showDateRangePicker(
      context: context,
      firstDate: DateTime(now.year - 3),
      lastDate: DateTime(now.year + 1),
      initialDateRange: _range,
      helpText: 'Fechas de los movimientos',
    );
    if (r == null || !mounted) return;
    String f(DateTime x) => '${x.day.toString().padLeft(2, '0')}/${x.month.toString().padLeft(2, '0')}';
    final range = DateTimeRange(start: DateTime(r.start.year, r.start.month, r.start.day), end: DateTime(r.end.year, r.end.month, r.end.day));
    setState(() {
      _page = 0;
      _range = range;
      _rangeLabel = r.start == r.end ? f(r.start) : '${f(r.start)} – ${f(r.end)}';
    });
    _loadRange(range);
  }

  /// getBankMovements() (la que llena _movements) solo trae los 500 movimientos más recientes de todas las
  /// cuentas -- si hay más de 500 desde el inicio del rango elegido, lo más viejo del rango ni siquiera llega
  /// a la app. Esto trae ese rango completo aparte (sin ese límite) y lo mezcla con lo ya cargado.
  Future<void> _loadRange(DateTimeRange r) async {
    try {
      final rows = await SupabaseService.getBankMovementsRange(from: r.start, to: r.end);
      if (!mounted || _range != r) return;
      final byId = {for (final m in _movements) m['id']: m};
      for (final m in rows) {
        byId[m['id']] = m;
      }
      // los recién traídos se agregan al final del mapa (no reemplazan la posición de los que ya
      // estaban): sin reordenar quedarían sueltos al final de la lista en vez de intercalados por fecha.
      final merged = byId.values.toList()..sort((a, b) => (_movDate(b) ?? DateTime(0)).compareTo(_movDate(a) ?? DateTime(0)));
      setState(() => _movements = merged);
    } catch (_) {
      // si falla, se sigue mostrando lo que ya había en _movements (puede quedar incompleto para fechas viejas)
    }
  }

  Widget _filterButton({required IconData icon, required String text, required bool active, required List<PopupMenuEntry<String>> items, required void Function(String) onSelected}) {
    final cs = Theme.of(context).colorScheme;
    return PopupMenuButton<String>(
      onSelected: onSelected,
      itemBuilder: (_) => items,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: active ? cs.primaryContainer.withAlpha(120) : null,
          border: Border.all(color: active ? cs.primary : cs.outlineVariant),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 16, color: active ? cs.primary : cs.onSurfaceVariant),
          const SizedBox(width: 6),
          Text(text, style: TextStyle(fontSize: 13, fontWeight: active ? FontWeight.w700 : FontWeight.w500, color: active ? cs.primary : null)),
          Icon(Icons.arrow_drop_down_rounded, size: 18, color: active ? cs.primary : cs.onSurfaceVariant),
        ]),
      ),
    );
  }

  Future<void> _editCommission(int pagoId, double amount) async {
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Comisión del banco'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Pago de ${_money('VES', amount)}. Escribe lo que cobró el banco (Bs), según el Provincial o Bancaribe.',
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
      await SupabaseService.setCobranzaCommission(pagoId, commission);
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Comisión registrada.')));
      await _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('${e is Exception ? e.toString().replaceFirst('Exception: ', '') : e}'.replaceAll(RegExp(r'^.*?message: '), '').replaceAll(RegExp(r', code:.*$'), ''))));
      }
    }
  }

  /// Un ingreso "Sin asignar" de Binance Pay que en realidad es el mismo dinero de un Traspaso entre cuentas
  /// (Binance Pay sincroniza solo lo que le llega y no distingue un traspaso propio de un pago de cliente).
  /// Se relaciona con ese traspaso en vez de dejarlo pendiente para siempre.
  /// Tarjeta de un traspaso para elegir: "sale" y "entra" en líneas separadas (amontonado en una sola línea, como
  /// texto corrido de un dropdown, era ilegible con varios traspasos del mismo método).
  Widget _cambioTile(ColorScheme cs, Map<String, dynamic> c, int? selected, void Function(int) onTap) {
    final id = (c['id'] as num).toInt();
    final sel = selected == id;
    final commission = (c['commission'] as num?)?.toDouble() ?? 0;
    final commissionSide = c['commission_side'] as String?;
    final toCurrency = '${c['to_currency']}';
    final toAmount = (c['to_amount'] as num).toDouble();
    final neto = commissionSide == 'destino' ? toAmount - commission : toAmount;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => onTap(id),
      child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: sel ? cs.primaryContainer.withAlpha(110) : cs.surfaceContainerLow,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: sel ? cs.primary : cs.outlineVariant, width: sel ? 1.6 : 1),
        ),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(sel ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded, size: 20, color: sel ? cs.primary : cs.onSurfaceVariant),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Traspaso N°$id', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5, color: sel ? cs.primary : cs.onSurfaceVariant)),
              const SizedBox(height: 4),
              Text('Sale ${_money('${c['from_currency']}', (c['from_amount'] as num).toDouble())}  ·  ${c['from_label']}',
                  style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant)),
              const SizedBox(height: 2),
              Text('Entra ${_money(toCurrency, toAmount)}  ·  ${c['to_label']}',
                  style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700)),
              if (commission > 0) ...[
                const SizedBox(height: 2),
                Text(
                  commissionSide == 'destino'
                      ? '− comisión ${_money(toCurrency, commission)}  =  neto ${_money(toCurrency, neto)}'
                      : '− comisión ${_money('${c['from_currency']}', commission)} (sale del origen, no afecta lo que entra)',
                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                ),
              ],
            ]),
          ),
        ]),
      ),
    );
  }

  /// Tarjeta de un retiro de caja chica para elegir, igual que la de un traspaso.
  Widget _cajaTile(ColorScheme cs, PettyCashMovement r, ({String kind, int id})? selected, void Function(int) onTap) {
    final sel = selected?.kind == 'caja' && selected?.id == r.id;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => onTap(r.id!),
      child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: sel ? cs.primaryContainer.withAlpha(110) : cs.surfaceContainerLow,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: sel ? cs.primary : cs.outlineVariant, width: sel ? 1.6 : 1),
        ),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(sel ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded, size: 20, color: sel ? cs.primary : cs.onSurfaceVariant),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Caja chica N°${r.id} · ${DateFormat('dd/MM/yyyy').format(r.movementDate)}', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5, color: sel ? cs.primary : cs.onSurfaceVariant)),
              const SizedBox(height: 4),
              Text('Retiro ${_money(r.currency, r.amount)}${(r.concept ?? '').isEmpty ? '' : '  ·  ${r.concept}'}', style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700)),
              if ((r.receivedBy ?? '').isNotEmpty) Text('Entregado a ${r.receivedBy}', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
            ]),
          ),
        ]),
      ),
    );
  }

  /// Tarjeta de otro movimiento bancario (ya confirmado, o la contraparte de un pase), para elegir.
  Widget _movTile(ColorScheme cs, Map<String, dynamic> mm, ({String kind, int id})? selected, String kind, void Function(int) onTap) {
    final id = (mm['id'] as num).toInt();
    final sel = selected?.kind == kind && selected?.id == id;
    final amount = (mm['amount'] as num).toDouble();
    final currency = (mm['currency'] as String?) ?? 'USD';
    final day = DateTime.tryParse('${mm['movement_date']}');
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => onTap(id),
      child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: sel ? cs.primaryContainer.withAlpha(110) : cs.surfaceContainerLow,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: sel ? cs.primary : cs.outlineVariant, width: sel ? 1.6 : 1),
        ),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(sel ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded, size: 20, color: sel ? cs.primary : cs.onSurfaceVariant),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Movimiento N°$id${day == null ? '' : ' · ${DateFormat('dd/MM/yyyy').format(day)}'}', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5, color: sel ? cs.primary : cs.onSurfaceVariant)),
              const SizedBox(height: 4),
              Text(_money(currency, amount), style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700)),
              if ('${mm['concept'] ?? ''}'.isNotEmpty) Text('${mm['concept']}', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
            ]),
          ),
        ]),
      ),
    );
  }

  /// Tarjeta de un candidato en modo "son varios" (checkbox, no radio): para cuando el duplicado es en realidad
  /// la suma de varios movimientos ya confirmados (p. ej. Binance sincronizó un solo envío que en realidad eran
  /// varios Anticipos a proveedores distintos).
  Widget _movTileCheckable(ColorScheme cs, Map<String, dynamic> mm, bool checked, void Function(bool) onTap) {
    final id = (mm['id'] as num).toInt();
    final amount = (mm['amount'] as num).toDouble();
    final currency = (mm['currency'] as String?) ?? 'USD';
    final day = DateTime.tryParse('${mm['movement_date']}');
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => onTap(!checked),
      child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: checked ? cs.primaryContainer.withAlpha(110) : cs.surfaceContainerLow,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: checked ? cs.primary : cs.outlineVariant, width: checked ? 1.6 : 1),
        ),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Checkbox(value: checked, onChanged: (v) => onTap(v ?? false), visualDensity: VisualDensity.compact),
          const SizedBox(width: 4),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Movimiento N°$id${day == null ? '' : ' · ${DateFormat('dd/MM/yyyy').format(day)}'}', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5, color: checked ? cs.primary : cs.onSurfaceVariant)),
              const SizedBox(height: 4),
              Text(_money(currency, amount), style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700)),
              if ('${mm['concept'] ?? ''}'.isNotEmpty) Text('${mm['concept']}', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
            ]),
          ),
        ]),
      ),
    );
  }

  Future<void> _relateDuplicate(int movId, String account, double amount, String type) async {
    // solo los traspasos que de verdad tienen su entrada confirmada en ESTA misma cuenta (lo que exige el
    // servidor al relacionar) -- así no se mezclan con traspasos hacia Bancolombia, Bancamiga, etc.
    final matchingIds = {for (final mm in _movements) if (mm['cambio_id'] != null && mm['account'] == account && mm['type'] == 'ingreso') (mm['cambio_id'] as num).toInt()};
    final cambios = _cambios.values.where((c) => c['voided'] != true && matchingIds.contains((c['id'] as num).toInt())).toList()..sort((a, b) => (b['id'] as num).compareTo(a['id'] as num));
    // retiros de caja chica con un monto parecido, que no estén ya relacionados con otro movimiento bancario.
    final linkedCajaIds = {for (final mm in _movements) if (mm['caja_movement_id'] != null) (mm['caja_movement_id'] as num).toInt()};
    List<PettyCashMovement> cajas = const [];
    try {
      final todas = await SupabaseService.getPettyCashMovements(currency: 'USD');
      cajas = [for (final r in todas) if (r.type == PettyCashType.retiro && r.id != null && !linkedCajaIds.contains(r.id) && (r.amount - amount).abs() <= 1) r];
    } catch (_) {}
    // otros movimientos bancarios ya confirmados, de la misma cuenta y mismo tipo (ingreso/egreso), con un monto
    // parecido -- ej. "Gastos operativos" registrado a mano que resultó ser el mismo pago que Binance sincronizó solo.
    final linkedDuplicateIds = {for (final mm in _movements) if (mm['duplicate_movement_id'] != null) (mm['duplicate_movement_id'] as num).toInt()};
    final otros = [
      for (final mm in _movements)
        if (mm['id'] != movId &&
            mm['account'] == account &&
            mm['type'] == type &&
            mm['status'] == 'confirmado' &&
            mm['cambio_id'] == null &&
            mm['pago_id'] == null &&
            !linkedDuplicateIds.contains((mm['id'] as num).toInt()) &&
            (((mm['amount'] as num?)?.toDouble() ?? 0) - amount).abs() <= 1)
          mm
    ]..sort((a, b) => (b['id'] as num).compareTo(a['id'] as num));
    // mismos candidatos, pero SIN exigir que el monto coincida 1 a 1 -- para cuando el duplicado es en realidad
    // la suma de varios (p. ej. un solo envío de Binance que en realidad eran varios Anticipos por separado).
    final otrosAmplio = [
      for (final mm in _movements)
        if (mm['id'] != movId &&
            mm['account'] == account &&
            mm['type'] == type &&
            mm['status'] == 'confirmado' &&
            mm['cambio_id'] == null &&
            mm['pago_id'] == null &&
            !linkedDuplicateIds.contains((mm['id'] as num).toInt()))
          mm
    ]..sort((a, b) => (b['id'] as num).compareTo(a['id'] as num));
    // la contraparte: otro "Sin asignar" del tipo contrario (si esto es egreso, un ingreso y viceversa), de un
    // monto parecido -- dinero que entró y volvió a salir por Binance sin quedarse en la cuenta.
    final tipoContrario = type == 'ingreso' ? 'egreso' : 'ingreso';
    final pases = [
      for (final mm in _movements)
        if (mm['id'] != movId &&
            mm['account'] == account &&
            mm['type'] == tipoContrario &&
            mm['status'] == 'recibido' &&
            mm['pago_id'] == null &&
            mm['cambio_id'] == null &&
            mm['caja_movement_id'] == null &&
            mm['duplicate_movement_id'] == null &&
            (((mm['amount'] as num?)?.toDouble() ?? 0) - amount).abs() <= 1)
          mm
    ]..sort((a, b) => (b['id'] as num).compareTo(a['id'] as num));
    if (cambios.isEmpty && cajas.isEmpty && otros.isEmpty && pases.isEmpty && otrosAmplio.length < 2) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No hay nada con un monto parecido para relacionar.')));
      return;
    }
    ({String kind, int id})? chosen;
    String? error;
    bool busy = false;
    bool modoGrupo = false;
    final grupo = <int>{};
    // el error se muestra DENTRO del propio diálogo (no con un snackbar, que queda detrás de la hoja de
    // detalle todavía abierta y casi no se alcanza a ver antes de desaparecer).
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setD) {
        Future<void> confirmar() async {
          setD(() {
            busy = true;
            error = null;
          });
          try {
            if (modoGrupo) {
              await SupabaseService.bankLinkDuplicateToGroup(movId, grupo.toList());
            } else if (chosen!.kind == 'cambio') {
              await SupabaseService.bankLinkDuplicateToCambio(movId, chosen!.id);
            } else if (chosen!.kind == 'caja') {
              await SupabaseService.bankLinkDuplicateToCaja(movId, chosen!.id);
            } else if (chosen!.kind == 'movimiento') {
              await SupabaseService.bankLinkDuplicateToMovement(movId, chosen!.id);
            } else {
              if (type == 'ingreso') {
                await SupabaseService.bankLinkPassThrough(movId, chosen!.id);
              } else {
                await SupabaseService.bankLinkPassThrough(chosen!.id, movId);
              }
            }
            if (ctx.mounted) Navigator.pop(ctx, true);
          } catch (e) {
            setD(() {
              busy = false;
              error = '${e is Exception ? e.toString().replaceFirst('Exception: ', '') : e}'.replaceAll(RegExp(r'^.*?message: '), '').replaceAll(RegExp(r', code:.*$'), '');
            });
          }
        }
        final cs = Theme.of(ctx).colorScheme;
        return AlertDialog(
          title: const Text('Relacionar'),
          content: SizedBox(
            width: 460,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(
                modoGrupo
                    ? 'Marca los movimientos cuya suma sea exactamente este monto (son el mismo gasto, repartido en varios).'
                    : 'Este movimiento no es aparte: es el mismo dinero de un traspaso o de un gasto que ya se pagó desde Caja chica. Elige cuál.',
                style: const TextStyle(fontSize: 12.5),
              ),
              if (otrosAmplio.length >= 2) ...[
                const SizedBox(height: 6),
                TextButton.icon(
                  onPressed: busy
                      ? null
                      : () => setD(() {
                            modoGrupo = !modoGrupo;
                            chosen = null;
                            grupo.clear();
                            error = null;
                          }),
                  icon: Icon(modoGrupo ? Icons.undo_rounded : Icons.splitscreen_rounded, size: 18),
                  label: Text(modoGrupo ? 'No, es uno solo' : '¿Son varios pagos que suman este monto?'),
                ),
              ],
              const SizedBox(height: 6),
              if (modoGrupo) ...[
                Builder(builder: (_) {
                  final suma = otrosAmplio.where((mm) => grupo.contains((mm['id'] as num).toInt())).fold<double>(0, (s, mm) => s + (mm['amount'] as num).toDouble());
                  final ok = (suma - amount).abs() <= 0.05;
                  return Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    margin: const EdgeInsets.only(bottom: 8),
                    decoration: BoxDecoration(color: (ok && grupo.isNotEmpty ? Colors.green : cs.surfaceContainerHighest).withAlpha(ok && grupo.isNotEmpty ? 30 : 255), borderRadius: BorderRadius.circular(10)),
                    child: Text(
                      'Elegido: ${_money('USD', suma)} de ${_money('USD', amount)}${ok && grupo.isNotEmpty ? ' ✓' : ''}',
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: ok && grupo.isNotEmpty ? Colors.green.shade700 : cs.onSurfaceVariant),
                    ),
                  );
                }),
              ],
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 340),
                child: SingleChildScrollView(
                  child: modoGrupo
                      ? Column(children: [
                          for (final mm in otrosAmplio)
                            _movTileCheckable(cs, mm, grupo.contains((mm['id'] as num).toInt()), busy
                                ? (_) {}
                                : (v) => setD(() {
                                      final id = (mm['id'] as num).toInt();
                                      if (v) {
                                        grupo.add(id);
                                      } else {
                                        grupo.remove(id);
                                      }
                                      error = null;
                                    })),
                        ])
                      : Column(children: [
                    for (final c in cambios)
                      _cambioTile(cs, c, chosen?.kind == 'cambio' ? chosen!.id : null, busy ? (_) {} : (v) => setD(() {
                            chosen = (kind: 'cambio', id: v);
                            error = null;
                          })),
                    if (cajas.isNotEmpty) ...[
                      if (cambios.isNotEmpty) const Padding(padding: EdgeInsets.symmetric(vertical: 4), child: Divider()),
                      for (final r in cajas)
                        _cajaTile(cs, r, chosen, busy ? (_) {} : (v) => setD(() {
                              chosen = (kind: 'caja', id: v);
                              error = null;
                            })),
                    ],
                    if (otros.isNotEmpty) ...[
                      if (cambios.isNotEmpty || cajas.isNotEmpty) const Padding(padding: EdgeInsets.symmetric(vertical: 4), child: Divider()),
                      for (final mm in otros)
                        _movTile(cs, mm, chosen, 'movimiento', busy ? (_) {} : (v) => setD(() {
                              chosen = (kind: 'movimiento', id: v);
                              error = null;
                            })),
                    ],
                    if (pases.isNotEmpty) ...[
                      if (cambios.isNotEmpty || cajas.isNotEmpty || otros.isNotEmpty) const Padding(padding: EdgeInsets.symmetric(vertical: 4), child: Divider()),
                      Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: Text('Entró y salió por Binance (no se quedó en la cuenta)', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: cs.onSurfaceVariant)),
                      ),
                      for (final mm in pases)
                        _movTile(cs, mm, chosen, 'pase', busy ? (_) {} : (v) => setD(() {
                              chosen = (kind: 'pase', id: v);
                              error = null;
                            })),
                    ],
                  ]),
                ),
              ),
              if (error != null) ...[
                const SizedBox(height: 10),
                Text(error!, style: TextStyle(color: cs.error, fontSize: 12.5, fontWeight: FontWeight.w600)),
              ],
            ]),
          ),
          actions: [
            TextButton(onPressed: busy ? null : () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
            FilledButton(
              onPressed: busy
                  ? null
                  : modoGrupo
                      ? (grupo.length >= 2 && (otrosAmplio.where((mm) => grupo.contains((mm['id'] as num).toInt())).fold<double>(0, (s, mm) => s + (mm['amount'] as num).toDouble()) - amount).abs() <= 0.05
                          ? confirmar
                          : null)
                      : (chosen == null ? null : confirmar),
              child: busy ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : Text(modoGrupo ? 'Relacionar ${grupo.length}' : 'Relacionar'),
            ),
          ],
        );
      }),
    );
    if (ok != true) return;
    if (mounted) {
      Navigator.pop(context);
      final texto = modoGrupo
          ? 'Relacionado con ${grupo.length} movimientos.'
          : switch (chosen!.kind) {
              'cambio' => 'Relacionado con el Traspaso N°${chosen!.id}.',
              'caja' => 'Relacionado con el retiro de Caja chica N°${chosen!.id}.',
              'pase' => 'Relacionado como entrada y salida (N°${chosen!.id}), no se quedó en la cuenta.',
              _ => 'Relacionado con el movimiento N°${chosen!.id}.',
            };
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(texto)));
    }
    await _load();
  }

  Future<void> _editNote(int movId, String? current) async {
    final ctrl = TextEditingController(text: current ?? '');
    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Nota del movimiento'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          maxLines: 3,
          decoration: const InputDecoration(labelText: 'Nota', border: OutlineInputBorder(), helperText: 'Por ejemplo: pertenece a noviembre'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Guardar')),
        ],
      ),
    );
    if (result != true || !mounted) return;
    try {
      await SupabaseService.updateBankMovementNote(movId, ctrl.text.trim());
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Nota guardada.')));
      await _load();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  void _showDetail(Map<String, dynamic> m) {
    final pagoId = (m['pago_id'] as num?)?.toInt();
    final movId = (m['id'] as num?)?.toInt();
    final unassigned = m['status'] == 'confirmado' && m['account'] == 'binance_pay' && m['type'] == 'ingreso' && m['pago_id'] == null && m['cambio_id'] == null;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.88, maxWidth: 640),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) {
        final cs = Theme.of(ctx).colorScheme;
        final a = _accountOf(m['account'] as String);
        final when = DateTime.tryParse('${m['created_at']}')?.toLocal();
        final day = DateTime.tryParse('${m['movement_date']}');
        final currency = (m['currency'] as String?) ?? 'USD';
        final amount = (m['amount'] as num?)?.toDouble() ?? 0;
        final usd = (m['amount_usd'] as num?)?.toDouble();
        final rate = (m['rate'] as num?)?.toDouble();
        final ingreso = m['type'] == 'ingreso';
        final status = (m['status'] as String?) ?? 'confirmado';
        final pa = m['payment_accounts'];
        final pago = m['cobranza_pagos'];
        String? s(String k) {
          final v = m[k];
          return v == null || '$v'.trim().isEmpty ? null : '$v'.trim();
        }
        String? fromPago(String k) => pago is Map && '${pago[k] ?? ''}'.trim().isNotEmpty ? '${pago[k]}'.trim() : s(k);
        final cambio = _cambios[(m['cambio_id'] as num?)?.toInt() ?? -1];
        final comm = (cambio?['commission'] as num?)?.toDouble() ?? 0;
        final commCur = '${cambio == null ? 'USD' : (cambio['commission_side'] == 'destino' ? cambio['to_currency'] : cambio['from_currency'])}';
        final isCommLeg = '${m['concept'] ?? ''}'.startsWith('Comisión del cambio');
        final rows = <(String, String)>[
          ('Tipo', ingreso ? 'Ingreso' : 'Egreso (sale dinero)'),
          ('Monto', '${ingreso ? '+' : '-'}${_money(currency, amount)}'),
          if (currency != 'USD' && usd != null) ('Equivale a', '${_money('USD', usd)}${rate != null ? '  (tasa ${_numFmt.format(rate)})' : ''}'),
          ('Estado', status == 'confirmado' ? 'Confirmado' : (status == 'recibido' ? 'Recibido en oficina' : 'Rechazado')),
          if (status == 'rechazado' && pago is Map && '${pago['reject_reason'] ?? ''}'.trim().isNotEmpty) ('Motivo del rechazo', '${pago['reject_reason']}'.trim()),
          if (status == 'rechazado' && pago is Map && DateTime.tryParse('${pago['reviewed_at']}') != null) ('Rechazado el', _dateFmt.format(DateTime.parse('${pago['reviewed_at']}').toLocal())),
          ('Cuenta', [a.label, if (pa is Map && '${pa['label'] ?? ''}'.isNotEmpty) '${pa['label']}'].join(' · ')),
          if (day != null) ('Fecha del movimiento', '${day.day.toString().padLeft(2, '0')}/${day.month.toString().padLeft(2, '0')}/${day.year}'),
          if (when != null) ('Registrado', _dateFmt.format(when)),
          if (s('client_name') != null) ('Cliente', s('client_name')!),
          if (s('seller_name') != null) ('Vendedor', s('seller_name')!),
          if (m['sale_number'] != null) ('Venta N°', '${m['sale_number']}'),
          if (fromPago('reference') != null) (m['account'] == 'binance_pay' ? 'ID de orden' : 'Referencia', fromPago('reference')!),
          if (fromPago('sender_name') != null) ('Quién envía', fromPago('sender_name')!),
          if (m['pago_id'] != null) ('Cobranza N°', '${m['pago_id']}'),
          if (m['import_id'] != null) ('Importación N°', '${m['import_id']}'),
          if (m['cambio_id'] != null) ('Traspaso N°', '${m['cambio_id']}'),
          if (s('notes') != null) ('Nota', s('notes')!),
          if (cambio != null) ...[
            ('Traspaso', '${_money('${cambio['from_currency']}', (cambio['from_amount'] as num).toDouble())} sale de ${cambio['from_label']}\n${_money('${cambio['to_currency']}', (cambio['to_amount'] as num).toDouble())} entra a ${cambio['to_label']}'),
            if ((cambio['rate'] as num?) != null) ('Tasa del cambio', _numFmt.format((cambio['rate'] as num).toDouble())),
            ('Comisión', comm > 0 ? '${_money(commCur, comm)}  (sale del ${cambio['commission_side'] == 'destino' ? 'destino' : 'origen'})${isCommLeg ? '  ← este movimiento' : ''}' : 'Sin comisión'),
            if ((cambio['delivered_by'] as String?)?.isNotEmpty ?? false) ('Entrega', '${cambio['delivered_by']}'),
            if ((cambio['received_by'] as String?)?.isNotEmpty ?? false) ('Recibe', '${cambio['received_by']}'),
            if ((cambio['approved_by'] as String?)?.isNotEmpty ?? false) ('Autorizado por', '${cambio['approved_by']}'),
          ],
          ('Movimiento N°', '${m['id']}'),
        ];
        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 28),
          // el texto del detalle se puede seleccionar (referencia, ID de orden, quién envía…)
          child: SelectionArea(child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(m['concept'] as String? ?? 'Ingreso', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
              const SizedBox(height: 10),
              for (final r in rows)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    SizedBox(width: 140, child: Text(r.$1, style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant))),
                    Expanded(child: SelectableText(r.$2, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700))),
                  ]),
                ),
              const Divider(height: 24),
              if (movId != null) ...[
                MovementReceipts(
                  kind: 'bank',
                  movementId: movId,
                  initial: [for (final u in ((m['receipts'] as List?) ?? const [])) '$u'],
                  extraActions: [
                    if (pagoId != null && currency == 'VES' && RoleSession.role != 'vendedor' && !DashboardAccess.cxcReadOnly)
                      OutlinedButton.icon(
                        onPressed: () {
                          Navigator.pop(ctx);
                          _editCommission(pagoId, amount);
                        },
                        icon: const Icon(Icons.percent_rounded, size: 16),
                        label: const Text('Comisión del banco'),
                      ),
                    if (unassigned && RoleSession.role != 'vendedor' && !DashboardAccess.cxcReadOnly)
                      OutlinedButton.icon(
                        onPressed: () => _relateDuplicate(movId, m['account'] as String, amount, m['type'] as String),
                        icon: const Icon(Icons.compare_arrows_rounded, size: 16),
                        label: const Text('Relacionar'),
                      ),
                    if (RoleSession.role != 'vendedor' && !DashboardAccess.cxcReadOnly)
                      OutlinedButton.icon(
                        onPressed: () {
                          Navigator.pop(ctx);
                          _editNote(movId, s('notes'));
                        },
                        icon: const Icon(Icons.edit_note_rounded, size: 16),
                        label: Text(s('notes') == null ? 'Agregar nota' : 'Editar nota'),
                      ),
                  ],
                ),
                const Divider(height: 24),
              ],
              if (pagoId != null)
                CobranzaPagosSection(pagoId: pagoId)
              else
                Text('Este movimiento no está enlazado a una cobranza.', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
            ],
          )),
        );
      },
    );
  }

  /// Cabecera para celular: fila 1 = selector de cuenta (con su saldo) + buscador + menú de acciones; fila 2 = filtros y saldos que se deslizan.
  Widget _narrowHeader(ColorScheme cs, List<_BankAccount> visibleAccounts, double totalUsd, int shown) {
    final accLabel = _account == null
        ? 'Todas · ${_money('USD', totalUsd)}'
        : '${_accountOf(_account!).label.split(' (').first} · ${_money(_accountOf(_account!).currency, _displayBalance(_account!))}';
    final accountPicker = PopupMenuButton<String>(
      onSelected: (v) => setState(() {
        _page = 0;
        _account = v == '__todas__' ? null : v;
        final bin = _account == 'binance_pay';
        if (bin && (_statusFilter == 'conf' || _statusFilter == 'pend' || _statusFilter == 'rech')) _statusFilter = null;
        if (!bin && (_statusFilter == 'asig' || _statusFilter == 'noasig')) _statusFilter = null;
      }),
      itemBuilder: (_) => [
        PopupMenuItem(value: '__todas__', child: Text('Todas las cuentas · ${_money('USD', totalUsd)}')),
        for (final a in visibleAccounts) PopupMenuItem(value: a.key, child: Text('${a.label} · ${_money(a.currency, _displayBalance(a.key))}')),
      ],
      child: Container(
        constraints: const BoxConstraints(maxWidth: 150),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
        decoration: BoxDecoration(
          color: _account != null ? cs.primaryContainer.withAlpha(120) : null,
          border: Border.all(color: _account != null ? cs.primary : cs.outlineVariant),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Flexible(child: Text(accLabel, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800))),
          const Icon(Icons.arrow_drop_down_rounded, size: 18),
        ]),
      ),
    );
    final actions = PopupMenuButton<String>(
      tooltip: 'Acciones',
      onSelected: _openSub,
      itemBuilder: (_) => [
        PopupMenuItem(value: 'porconfirmar', child: ListTile(dense: true, contentPadding: EdgeInsets.zero, leading: const Icon(Icons.pending_actions_rounded), title: Text('Por confirmar${_pendingCount > 0 ? ' ($_pendingCount)' : ''}'))),
        const PopupMenuItem(value: 'cambio', child: ListTile(dense: true, contentPadding: EdgeInsets.zero, leading: Icon(Icons.swap_horiz_rounded), title: Text('Traspasos'))),
        const PopupMenuItem(value: 'conciliar', child: ListTile(dense: true, contentPadding: EdgeInsets.zero, leading: Icon(Icons.fact_check_outlined), title: Text('Conciliar estado de cuenta'))),
        const PopupMenuItem(value: 'ajuste', child: ListTile(dense: true, contentPadding: EdgeInsets.zero, leading: Icon(Icons.add_card_rounded), title: Text('Registrar ajuste'))),
        const PopupMenuItem(value: 'metodos', child: ListTile(dense: true, contentPadding: EdgeInsets.zero, leading: Icon(Icons.account_balance_wallet_outlined), title: Text('Métodos y cuentas'))),
      ],
      child: Badge(
        isLabelVisible: _pendingCount > 0,
        label: Text('$_pendingCount'),
        child: Container(
          padding: const EdgeInsets.all(9),
          decoration: BoxDecoration(color: cs.primary, borderRadius: BorderRadius.circular(20)),
          child: Icon(Icons.menu_rounded, size: 20, color: cs.onPrimary),
        ),
      ),
    );
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
      decoration: BoxDecoration(color: cs.surface, border: Border(bottom: BorderSide(color: cs.outlineVariant.withAlpha(120)))),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Row(children: [
          accountPicker,
          const SizedBox(width: 6),
          Expanded(
            child: TextField(
              style: const TextStyle(fontSize: 13),
              decoration: const InputDecoration(isDense: true, prefixIcon: Icon(Icons.search_rounded, size: 18), hintText: 'Buscar (cliente, vendedor, ID de orden, referencia)', contentPadding: EdgeInsets.symmetric(vertical: 9)),
              onChanged: (v) => setState(() {
                _query = v;
                _page = 0;
              }),
            ),
          ),
          const SizedBox(width: 8),
          actions,
        ]),
        const SizedBox(height: 6),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(children: [
            _filterButton(
              icon: Icons.date_range_rounded,
              text: _rangeLabel,
              active: _range != null,
              items: const [
                PopupMenuItem(value: 'Todas', child: Text('Todas las fechas')),
                PopupMenuItem(value: 'Hoy', child: Text('Hoy')),
                PopupMenuItem(value: 'Ayer', child: Text('Ayer')),
                PopupMenuItem(value: 'Esta semana', child: Text('Esta semana')),
                PopupMenuItem(value: 'Este mes', child: Text('Este mes')),
                PopupMenuItem(value: '__rango__', child: Text('Elegir fechas…')),
              ],
              onSelected: (v) => v == '__rango__' ? _pickRange() : _setRange(v),
            ),
            const SizedBox(width: 6),
            _filterButton(
              icon: Icons.badge_outlined,
              text: _seller ?? 'Vendedor',
              active: _seller != null,
              items: [
                const PopupMenuItem(value: '__todos__', child: Text('Todos los vendedores')),
                for (final v in _sellers) PopupMenuItem(value: v, child: Text(v)),
              ],
              onSelected: (v) => setState(() {
                _page = 0;
                _seller = v == '__todos__' ? null : v;
              }),
            ),
            const SizedBox(width: 6),
            _filterButton(
              icon: Icons.verified_outlined,
              text: switch (_statusFilter) { 'conf' => 'Confirmados', 'pend' => 'Sin confirmar', 'rech' => 'Rechazados', 'asig' => 'Asignados', 'noasig' => 'Sin asignar', _ => 'Estado' },
              active: _statusFilter != null,
              items: _account == 'binance_pay'
                  ? const [
                      PopupMenuItem(value: '__todos__', child: Text('Todos')),
                      PopupMenuItem(value: 'asig', child: Text('Asignados')),
                      PopupMenuItem(value: 'noasig', child: Text('Sin asignar')),
                    ]
                  : const [
                      PopupMenuItem(value: '__todos__', child: Text('Todos los estados')),
                      PopupMenuItem(value: 'conf', child: Text('Confirmados')),
                      PopupMenuItem(value: 'pend', child: Text('Sin confirmar')),
                      PopupMenuItem(value: 'rech', child: Text('Rechazados')),
                    ],
              onSelected: (v) => setState(() {
                _page = 0;
                _statusFilter = v == '__todos__' ? null : v;
              }),
            ),
            if (_filtering) ...[
              const SizedBox(width: 4),
              TextButton.icon(
                onPressed: () => setState(() {
                  _page = 0;
                  _range = null;
                  _rangeLabel = 'Fechas';
                  _seller = null;
                  _statusFilter = null;
                }),
                icon: const Icon(Icons.close_rounded, size: 16),
                label: const Text('Limpiar'),
              ),
            ],
            const SizedBox(width: 10),
            // saldos de cada cuenta: tocar uno filtra por esa cuenta
            for (final a in visibleAccounts) ...[
              InkWell(
                borderRadius: BorderRadius.circular(16),
                onTap: () => setState(() {
                  _account = _account == a.key ? null : a.key;
                  _page = 0;
                }),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: a.color.withAlpha(_account == a.key ? 255 : 28),
                    border: Border.all(color: a.color),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Text('${a.label.split(' (').first} ${_money(a.currency, _displayBalance(a.key))}',
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: _account == a.key ? Colors.white : a.color)),
                ),
              ),
              const SizedBox(width: 6),
            ],
          ]),
        ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(_error!),
          const SizedBox(height: 8),
          OutlinedButton(onPressed: _load, child: const Text('Reintentar')),
        ]),
      );
    }
    final narrow = MediaQuery.of(context).size.width < 700;
    final totalUsd = _balances.values.fold<double>(0, (s, b) => s + b.disponibleUsd);
    final visibleAccounts = _accounts.where((a) => a.key != 'otro' || _balances.containsKey('otro')).toList();
    // un filtro de estado que no aplica a la cuenta elegida se quita (Binance: asignados; las demás: confirmados)
    BankExportHint.account = _account;
    BankExportHint.seller = _seller;
    BankExportHint.status = _statusFilter;
    BankExportHint.from = _range?.start;
    BankExportHint.to = _range?.end;
    final binSel = _account == 'binance_pay';
    if (binSel && (_statusFilter == 'conf' || _statusFilter == 'pend' || _statusFilter == 'rech')) _statusFilter = null;
    if (!binSel && (_statusFilter == 'asig' || _statusFilter == 'noasig')) _statusFilter = null;
    final all = _filtered;
    if (_managing) {
      return PaymentMethodsScreen(onClose: _closeSub);
    }
    if (_reconciling) {
      return BankReconcileScreen(onClose: _closeSub);
    }
    if (_changing) {
      return const CambiosScreen(embedded: true);
    }
    if (_pending) {
      return const CobranzaScreen(office: true, section: 'por_confirmar');
    }
    if (_adjusting) {
      return BankAdjustmentScreen(onClose: _closeSub);
    }
    final page = PagerBar.clampPage(_page, all.length, _pageSize);
    final items = all.skip(page * _pageSize).take(_pageSize).toList();

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1700),
        child: Column(
          children: [
            // Saldos y filtros: en celular se recogen a una línea para ver más movimientos
            // celular: cabecera compacta (cuenta + buscador + acciones en una fila, filtros y saldos deslizables en otra)
            if (narrow) _narrowHeader(cs, visibleAccounts, totalUsd, all.length),
            if (narrow) _subAccountsPanel(cs),
            if (!narrow)
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.5),
              child: SingleChildScrollView(child:
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // las tarjetas se reparten todo el ancho disponible (mismo ancho cada una)
                    LayoutBuilder(builder: (context, box) {
                      const gap = 10.0;
                      final n = visibleAccounts.length;
                      final cols = n == 0 ? 1 : ((box.maxWidth + gap) / (150 + gap)).floor().clamp(1, n);
                      final w = (box.maxWidth - gap * (cols - 1)) / cols;
                      return Wrap(
                        alignment: WrapAlignment.center,
                        runAlignment: WrapAlignment.center,
                        spacing: gap,
                        runSpacing: gap,
                        children: [
                          for (final a in visibleAccounts)
                            _AccountCard(
                              width: w,
                              compact: w < 200,
                              account: a,
                              balance: _displayBalance(a.key),
                              usd: _balances[a.key]?.disponibleUsd ?? 0,
                              pending: _balances[a.key]?.pending ?? 0,
                              // la tarjeta es el filtro: tocarla muestra solo esa cuenta; tocarla otra vez quita el filtro
                              selected: _account == a.key,
                              dimmed: _account != null && _account != a.key,
                              onTap: () => setState(() {
                                _account = _account == a.key ? null : a.key;
                                _page = 0;
                              }),
                            ),
                        ],
                      );
                    }),
                    _subAccountsPanel(cs, inner: true),
                    const SizedBox(height: 8),
                    Builder(builder: (context) {
                      final totalTxt = Row(mainAxisSize: MainAxisSize.min, children: [
                        Text(narrow ? 'Total' : 'Total (en dólares)', style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant)),
                        const SizedBox(width: 8),
                        Text(_money('USD', totalUsd), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
                        // cuenta filtrada (tocando su tarjeta): se muestra y se quita desde aquí
                        if (_account != null) ...[
                          const SizedBox(width: 8),
                          InputChip(
                            visualDensity: VisualDensity.compact,
                            label: Text(_accountOf(_account!).label, style: const TextStyle(fontSize: 12)),
                            onDeleted: () => setState(() {
                              _account = null;
                              _page = 0;
                            }),
                          ),
                        ],
                      ]);
                      final conciliar = OutlinedButton.icon(
                        onPressed: () => _openSub('conciliar'),
                        icon: const Icon(Icons.fact_check_outlined, size: 18),
                        label: Text(narrow ? 'Conciliar' : 'Conciliar estado de cuenta', overflow: TextOverflow.ellipsis),
                      );
                      final cambio = OutlinedButton.icon(
                        onPressed: () => _openSub('cambio'),
                        icon: const Icon(Icons.swap_horiz_rounded, size: 18),
                        label: const Text('Traspasos'),
                      );
                      final porConfirmar = Badge(
                        isLabelVisible: _pendingCount > 0,
                        label: Text('$_pendingCount'),
                        child: OutlinedButton.icon(
                          onPressed: () => _openSub('porconfirmar'),
                          icon: const Icon(Icons.pending_actions_rounded, size: 18),
                          label: Text(narrow ? 'Por confirmar' : 'Por confirmar'),
                        ),
                      );
                      final metodos = OutlinedButton.icon(
                        onPressed: () => _openSub('metodos'),
                        icon: const Icon(Icons.account_balance_wallet_outlined, size: 18),
                        label: Text(narrow ? 'Métodos' : 'Métodos y cuentas', overflow: TextOverflow.ellipsis),
                      );
                      final ajuste = OutlinedButton.icon(
                        onPressed: () => _openSub('ajuste'),
                        icon: const Icon(Icons.add_card_rounded, size: 18),
                        label: Text(narrow ? 'Ajuste' : 'Registrar ajuste', overflow: TextOverflow.ellipsis),
                      );
                      // total y botones en una sola línea (en celular, los botones se reparten el ancho debajo)
                      if (!narrow) {
                        return Row(children: [
                          totalTxt,
                          const Spacer(),
                          porConfirmar,
                          const SizedBox(width: 12),
                          cambio,
                          const SizedBox(width: 8),
                          conciliar,
                          const SizedBox(width: 8),
                          ajuste,
                          const SizedBox(width: 8),
                          metodos,
                        ]);
                      }
                      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        totalTxt,
                        const SizedBox(height: 6),
                        Wrap(spacing: 6, runSpacing: 6, children: [porConfirmar, cambio, conciliar, ajuste, metodos]),
                      ]);
                    }),
                    SizedBox(height: narrow ? 8 : 12),
                    if (!narrow) ...[
                      Text('Movimientos', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                      const SizedBox(height: 10),
                    ],
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        SizedBox(
                          width: narrow ? double.infinity : 240,
                          child: TextField(
                            decoration: const InputDecoration(
                              isDense: true,
                              prefixIcon: Icon(Icons.search_rounded, size: 20),
                              hintText: 'Buscar vendedor, cliente o pedido',
                            ),
                            onChanged: (v) => setState(() {
                              _query = v;
                              _page = 0;
                            }),
                          ),
                        ),
                        // cuenta (con "Todas" para ver todos los movimientos), fechas y vendedor: todo en una sola línea
                        _filterButton(
                          icon: Icons.account_balance_outlined,
                          text: _account == null ? 'Todas las cuentas' : _accountOf(_account!).label,
                          active: _account != null,
                          items: [
                            const PopupMenuItem(value: '__todas__', child: Text('Todas las cuentas')),
                            for (final a in visibleAccounts) PopupMenuItem(value: a.key, child: Text(a.label)),
                          ],
                          onSelected: (v) => setState(() {
                            _page = 0;
                            _account = v == '__todas__' ? null : v;
                            final bin = _account == 'binance_pay';
                            if (bin && (_statusFilter == 'conf' || _statusFilter == 'pend' || _statusFilter == 'rech')) _statusFilter = null;
                            if (!bin && (_statusFilter == 'asig' || _statusFilter == 'noasig')) _statusFilter = null;
                          }),
                        ),
                        // filtros por fechas y por vendedor
                        _filterButton(
                          icon: Icons.date_range_rounded,
                          text: _rangeLabel,
                          active: _range != null,
                          items: const [
                            PopupMenuItem(value: 'Todas', child: Text('Todas las fechas')),
                            PopupMenuItem(value: 'Hoy', child: Text('Hoy')),
                            PopupMenuItem(value: 'Ayer', child: Text('Ayer')),
                            PopupMenuItem(value: 'Esta semana', child: Text('Esta semana')),
                            PopupMenuItem(value: 'Este mes', child: Text('Este mes')),
                            PopupMenuItem(value: '__rango__', child: Text('Elegir fechas…')),
                          ],
                          onSelected: (v) => v == '__rango__' ? _pickRange() : _setRange(v),
                        ),
                        _filterButton(
                          icon: Icons.badge_outlined,
                          text: _seller ?? 'Vendedor',
                          active: _seller != null,
                          items: [
                            const PopupMenuItem(value: '__todos__', child: Text('Todos los vendedores')),
                            for (final v in _sellers) PopupMenuItem(value: v, child: Text(v)),
                          ],
                          onSelected: (v) => setState(() {
                            _page = 0;
                            _seller = v == '__todos__' ? null : v;
                          }),
                        ),
                        _filterButton(
                          icon: Icons.verified_outlined,
                          text: switch (_statusFilter) { 'conf' => 'Confirmados', 'pend' => 'Sin confirmar', 'rech' => 'Rechazados', 'asig' => 'Asignados', 'noasig' => 'Sin asignar', _ => 'Estado' },
                          active: _statusFilter != null,
                          items: _account == 'binance_pay'
                              // Binance se concilia automáticamente: se filtra por asignados / sin asignar
                              ? const [
                                  PopupMenuItem(value: '__todos__', child: Text('Todos')),
                                  PopupMenuItem(value: 'asig', child: Text('Asignados')),
                                  PopupMenuItem(value: 'noasig', child: Text('Sin asignar')),
                                ]
                              : const [
                                  PopupMenuItem(value: '__todos__', child: Text('Todos los estados')),
                                  PopupMenuItem(value: 'conf', child: Text('Confirmados')),
                                  PopupMenuItem(value: 'pend', child: Text('Sin confirmar')),
                                  PopupMenuItem(value: 'rech', child: Text('Rechazados')),
                                ],
                          onSelected: (v) => setState(() {
                            _page = 0;
                            _statusFilter = v == '__todos__' ? null : v;
                          }),
                        ),
                        if (_filtering)
                          TextButton.icon(
                            onPressed: () => setState(() {
                              _page = 0;
                              _range = null;
                              _rangeLabel = 'Fechas';
                              _seller = null;
                              _statusFilter = null;
                            }),
                            icon: const Icon(Icons.close_rounded, size: 16),
                            label: const Text('Limpiar'),
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),
                  ],
                ),
              ),
            ),
            ),
            Expanded(
              child: RefreshIndicator(
                onRefresh: _load,
                child: all.isEmpty
                    ? ListView(physics: const AlwaysScrollableScrollPhysics(), children: [
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 40, horizontal: 24),
                          child: Center(
                            child: Text(
                              _movements.isEmpty
                                  ? 'Aún no hay ingresos. Un pago de cobranza (Zelle o Bs) aparece como Recibido al registrarlo y pasa a Confirmado cuando se verifica en el banco.'
                                  : 'Sin movimientos que coincidan',
                              textAlign: TextAlign.center,
                              style: TextStyle(color: cs.onSurfaceVariant),
                            ),
                          ),
                        ),
                      ])
                    : ListView(
                        physics: const AlwaysScrollableScrollPhysics(), // deslizar hacia abajo siempre refresca
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                        children: [for (final m in items) _BankTile(m: m, onTap: () => _showDetail(m))],
                      ),
              ),
            ),
            if (all.isNotEmpty)
              Builder(builder: (context) {
                // sumatoria en dólares de lo que se ve con los filtros actuales (ingresos menos egresos; los rechazados no suman)
                var conf = 0.0, pendIn = 0.0, pendOut = 0.0;
                var nConf = 0, nPendIn = 0, nPendOut = 0;
                // con un método elegido (Bs, Binance, Bancolombia…) las sumas van en su propia moneda; si no, en dólares
                final curs = {for (final m in all) if (m['status'] != 'rechazado') (m['currency'] as String?) ?? 'USD'};
                final nativeCur = _account != null && curs.length == 1 ? curs.first : null;
                String fmt(double v) => nativeCur == null
                    ? _money('USD', v)
                    : (_account == 'binance_pay' ? 'USDT ${_numFmt.format(v)}' : _money(nativeCur, v));
                for (final m in all) {
                  final st = (m['status'] as String?) ?? 'confirmado';
                  if (st == 'rechazado') continue;
                  final cur = (m['currency'] as String?) ?? 'USD';
                  final amt = (m['amount'] as num?)?.toDouble() ?? 0;
                  final usd = (m['amount_usd'] as num?)?.toDouble() ?? (cur == 'USD' ? amt : 0);
                  final base = nativeCur != null ? amt : usd;
                  final ingreso = m['type'] == 'ingreso';
                  if (st == 'confirmado') {
                    conf += ingreso ? base : -base;
                    nConf++;
                  } else if (ingreso) {
                    // un ingreso "Sin asignar"/"Sin confirmar" todavía puede no llegar: no cuenta como disponible.
                    pendIn += base;
                    nPendIn++;
                  } else {
                    // un egreso "Sin asignar" (p. ej. Binance Pay) es dinero que YA salió de verdad, aunque el
                    // sistema no lo tenga como confirmado: se resta de lo disponible, no se suma a "por confirmar".
                    pendOut += base;
                    nPendOut++;
                  }
                }
                final bin = _account == 'binance_pay';
                // Para Binance, "Disponible"/"Por confirmar" son el mismo dato ya calculado en el servidor que se
                // ve en la tarjeta de arriba -- no se vuelven a totalizar aquí con lo que haya quedado visible
                // según los filtros (eso daba un número distinto al de la tarjeta, y confundía).
                final disponible = bin ? (_balances['binance_pay']?.disponible ?? 0) : conf - pendOut;
                // Para Binance esto es "No asignado": dinero ya confirmado (real) que aún no se ligó a una
                // cobranza -- no es que falte confirmarlo, es que falta decir de quién es.
                final porConfirmar = bin ? (_balances['binance_pay']?.porConfirmar ?? 0) : pendIn;
                final asignado = disponible - porConfirmar;
                final cs = Theme.of(context).colorScheme;
                Widget chip(String label, double v, int? n, Color c) => Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                      decoration: BoxDecoration(color: c.withAlpha(24), borderRadius: BorderRadius.circular(10), border: Border.all(color: c.withAlpha(90))),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        Text(n == null ? '$label  ' : '$label ($n)  ', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant, fontWeight: FontWeight.w600)),
                        Text(fmt(v), style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w800, color: c)),
                      ]),
                    );
                final seeConf = _statusFilter != 'pend' && _statusFilter != 'noasig' && _statusFilter != 'rech';
                final seePend = _statusFilter != 'conf' && _statusFilter != 'asig' && _statusFilter != 'rech';
                if (narrow) {
                  Widget mini(String label, double v, int? n, Color c) => Expanded(
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                          decoration: BoxDecoration(color: c.withAlpha(24), borderRadius: BorderRadius.circular(10), border: Border.all(color: c.withAlpha(90))),
                          child: Column(mainAxisSize: MainAxisSize.min, children: [
                            FittedBox(fit: BoxFit.scaleDown, child: Text(n == null ? label : '$label ($n)', style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant, fontWeight: FontWeight.w600))),
                            FittedBox(fit: BoxFit.scaleDown, child: Text(fmt(v), style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800, color: c))),
                          ]),
                        ),
                      );
                  final minis = <Widget>[
                    if (seeConf) mini(bin ? 'Disponible' : 'Confirmado', disponible, bin ? null : nConf, const Color(0xFF16A34A)),
                    if (bin && seeConf) mini('Asignado', asignado, null, const Color(0xFF2563EB)),
                    if (seePend) mini(bin ? 'No asignado' : 'Sin confirmar', porConfirmar, bin ? null : nPendIn, const Color(0xFFD97706)),
                    if (!bin && seeConf && seePend) mini('Total', disponible + porConfirmar, nConf + nPendIn + nPendOut, cs.primary),
                  ];
                  return Padding(
                    padding: const EdgeInsets.fromLTRB(12, 6, 12, 2),
                    child: Row(children: [for (var i = 0; i < minis.length; i++) ...[if (i > 0) const SizedBox(width: 6), minis[i]]]),
                  );
                }
                return Padding(
                  padding: const EdgeInsets.fromLTRB(16, 6, 16, 2),
                  child: Wrap(spacing: 10, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, alignment: WrapAlignment.end, children: [
                    if (seeConf) chip(bin ? 'Disponible' : 'Confirmado', disponible, bin ? null : nConf, const Color(0xFF16A34A)),
                    if (bin && seeConf) chip('Asignado', asignado, null, const Color(0xFF2563EB)),
                    if (seePend) chip(bin ? 'No asignado' : 'Sin confirmar', porConfirmar, bin ? null : nPendIn, const Color(0xFFD97706)),
                    if (!bin && seeConf && seePend) chip('Total', disponible + porConfirmar, nConf + nPendIn + nPendOut, cs.primary),
                  ]),
                );
              }),
            if (all.isNotEmpty)
              PagerBar(
                total: all.length,
                pageSize: _pageSize,
                page: page,
                itemsLabel: 'Movimientos',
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
          ],
        ),
      ),
    );
  }
}

class _AccountCard extends StatelessWidget {
  final _BankAccount account;
  final double balance;
  final double usd;
  final double pending; // dólares recibidos que aún no se confirman
  final double width;
  final bool compact; // celular: tarjeta más baja, para que quepan los movimientos
  final bool selected; // es el filtro activo
  final bool dimmed; // hay otro filtro activo
  final VoidCallback? onTap;
  const _AccountCard({required this.account, required this.balance, required this.usd, this.pending = 0, required this.width, this.compact = false, this.selected = false, this.dimmed = false, this.onTap});

  @override
  Widget build(BuildContext context) {
    return Opacity(
      opacity: dimmed ? 0.55 : 1,
      child: GestureDetector(
        onTap: onTap,
        child: _card(),
      ),
    );
  }

  Widget _card() {
    return Container(
      width: width,
      height: compact ? 58 : 64, // bajitas y todas del mismo tamaño
      padding: EdgeInsets.symmetric(horizontal: compact ? 10 : 12, vertical: compact ? 6 : 8),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [account.color, account.color.withAlpha(170)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(12),
        border: selected ? Border.all(color: Colors.white, width: 3) : null,
        boxShadow: selected ? [BoxShadow(color: account.color.withAlpha(140), blurRadius: 10, offset: const Offset(0, 3))] : null,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            MethodIcon(account.key, account.icon, size: 16, color: Colors.white70),
            const SizedBox(width: 6),
            Flexible(child: Text(account.label, overflow: TextOverflow.ellipsis, style: TextStyle(color: Colors.white70, fontSize: compact ? 11 : 12))),
            // equivalente en dólares (monedas distintas) o dólares por confirmar, en la misma línea
            if (account.currency != 'USD' || pending > 0.004) ...[
              const Spacer(),
              Text(
                pending > 0.004
                    ? (account.key == 'binance_pay' ? '${_money('USD', pending)} no asig.' : '+${_money('USD', pending)} por conf.')
                    : '≈ ${_money('USD', usd)}',
                maxLines: 1,
                style: TextStyle(color: Colors.white70, fontSize: compact ? 9.5 : 10.5),
              ),
            ],
          ]),
          const SizedBox(height: 1),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(_money(account.currency, balance),
                style: TextStyle(color: Colors.white, fontSize: compact ? 15 : 17, fontWeight: FontWeight.w800)),
          ),
        ],
      ),
    );
  }
}

class _BankTile extends StatelessWidget {
  final Map<String, dynamic> m;
  final VoidCallback onTap;
  const _BankTile({required this.m, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final a = _accountOf(m['account'] as String);
    final currency = m['currency'] as String;
    final amount = (m['amount'] as num).toDouble();
    final usd = (m['amount_usd'] as num?)?.toDouble();
    final rate = (m['rate'] as num?)?.toDouble();
    final isIngreso = m['type'] == 'ingreso';
    final status = (m['status'] as String?) ?? 'confirmado';
    // un pago de Binance ya es dinero real desde que entra (status='confirmado'); si todavía no se ligó a
    // ninguna cobranza, se ve como "Sin asignar" en vez de "Confirmado" -- no le falta confirmarse, le falta nombre.
    final unassigned = status == 'confirmado' && m['account'] == 'binance_pay' && isIngreso && m['pago_id'] == null && m['cambio_id'] == null;
    final statusColor = unassigned ? const Color(0xFFD97706) : (status == 'confirmado' ? const Color(0xFF16A34A) : (status == 'recibido' ? const Color(0xFFD97706) : cs.error));
    final statusLabel = unassigned ? 'Sin asignar' : (status == 'confirmado' ? 'Confirmado' : (status == 'recibido' ? 'Recibido' : 'Rechazado'));
    final when = _movDate(m);
    final seller = m['seller_name'] as String?;
    final pago = m['cobranza_pagos'];
    // referencia y quién envía: los del pago de la cobranza; si no hay (p. ej. pago de Binance Pay que llegó solo), los del propio movimiento
    final reference = (pago is Map ? pago['reference'] as String? : null) ?? m['reference'] as String?;
    final sender = (pago is Map ? pago['sender_name'] as String? : null) ?? m['sender_name'] as String?;
    final refLabel = m['account'] == 'binance_pay' ? 'ID de orden' : 'Referencia';
    final pa = m['payment_accounts'];
    final accountLabel = pa is Map ? pa['label'] as String? : null;
    final sub = [
      a.label,
      if (when != null) _dateFmt.format(when),
      if ((accountLabel ?? '').isNotEmpty) 'Cuenta: $accountLabel',
      if (seller != null && seller.isNotEmpty) 'Vendedor: $seller',
      if (currency != 'USD' && rate != null) 'Tasa ${_numFmt.format(rate)}',
    ].join(' · ');
    final amountColor = status != 'confirmado' ? statusColor : (isIngreso ? Colors.green : cs.error);
    final extra = [
      if ((reference ?? '').isNotEmpty) '$refLabel: $reference',
      if ((sender ?? '').isNotEmpty) 'Envía: $sender',
    ].join('   ·   ');
    // pantalla ancha: concepto arriba y debajo todos los datos completos (sin cortar), monto y estado a la derecha
    final wide = InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
          a.key == 'zelle'
              ? ClipRRect(borderRadius: BorderRadius.circular(9), child: Image.asset('assets/zelle_logo.png', width: 36, height: 36))
              : a.key == 'binance_pay'
                  ? ClipOval(child: Image.asset('assets/binance_logo.png', width: 36, height: 36))
                  : CircleAvatar(radius: 18, backgroundColor: a.color.withAlpha(30), child: Icon(a.icon, color: a.color, size: 19)),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(m['concept'] as String? ?? 'Ingreso', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5)),
              const SizedBox(height: 3),
              Text(sub, style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
              if (extra.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(extra, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: cs.onSurface)),
              ],
              const SizedBox(height: 2),
              Text('Toca para ver el comprobante', style: TextStyle(fontSize: 11, color: cs.primary)),
            ]),
          ),
          const SizedBox(width: 16),
          Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.end, children: [
            Text('${isIngreso ? '+' : '-'}${_money(currency, amount)}${currency != 'USD' && usd != null ? '  ≈ ${_money('USD', usd)}' : ''}',
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 14, color: amountColor)),
            const SizedBox(height: 4),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(color: statusColor.withAlpha(30), borderRadius: BorderRadius.circular(8)),
              child: Text(statusLabel, style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: statusColor)),
            ),
          ]),
        ]),
      ),
    );
    // celular: una fila compacta (icono, concepto, fecha y datos en una línea, monto y estado)
    final compactSub = [
      if (when != null) _dateFmt.format(when),
      if (seller != null && seller.isNotEmpty) seller,
      if ((sender ?? '').isNotEmpty) sender!,
      if ((reference ?? '').isNotEmpty) reference!,
    ].join(' · ');
    final compact = InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        child: Row(children: [
          a.key == 'zelle'
              ? ClipRRect(borderRadius: BorderRadius.circular(7), child: Image.asset('assets/zelle_logo.png', width: 28, height: 28))
              : a.key == 'binance_pay'
                  ? ClipOval(child: Image.asset('assets/binance_logo.png', width: 28, height: 28))
                  : CircleAvatar(radius: 14, backgroundColor: a.color.withAlpha(30), child: Icon(a.icon, color: a.color, size: 16)),
          const SizedBox(width: 8),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(m['concept'] as String? ?? 'Ingreso', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5)),
              Text(status == 'rechazado' ? 'Rechazado · $compactSub' : compactSub, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: status == 'rechazado' ? cs.error : cs.onSurfaceVariant)),
            ]),
          ),
          const SizedBox(width: 8),
          Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.end, children: [
            Text('${isIngreso ? '+' : '-'}${_money(currency, amount)}', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5, color: amountColor)),
            Row(mainAxisSize: MainAxisSize.min, children: [
              Container(width: 7, height: 7, decoration: BoxDecoration(color: statusColor, shape: BoxShape.circle)),
              const SizedBox(width: 4),
              Text(statusLabel, style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: statusColor)),
            ]),
          ]),
        ]),
      ),
    );
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: LayoutBuilder(builder: (context, box) => box.maxWidth >= 900 ? wide : box.maxWidth < 600 ? compact : ListTile(
        onTap: onTap,
        leading: a.key == 'zelle'
            ? ClipRRect(borderRadius: BorderRadius.circular(10), child: Image.asset('assets/zelle_logo.png', width: 40, height: 40))
            : a.key == 'binance_pay'
                ? ClipOval(child: Image.asset('assets/binance_logo.png', width: 40, height: 40))
                : CircleAvatar(
                backgroundColor: a.color.withAlpha(30),
                child: Icon(a.icon, color: a.color, size: 20),
              ),
        title: Text(m['concept'] as String? ?? 'Ingreso', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(sub, style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
            if ((reference ?? '').isNotEmpty || (sender ?? '').isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  [
                    if ((reference ?? '').isNotEmpty) '$refLabel: $reference',
                    if ((sender ?? '').isNotEmpty) 'Envía: $sender',
                  ].join('   ·   '),
                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: cs.onSurface),
                ),
              ),
            if (status == 'rechazado')
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  [
                    'Rechazado',
                    if (pago is Map && '${pago['reject_reason'] ?? ''}'.trim().isNotEmpty) 'Motivo: ${'${pago['reject_reason']}'.trim()}',
                    if (pago is Map && DateTime.tryParse('${pago['reviewed_at']}') != null) _dateFmt.format(DateTime.parse('${pago['reviewed_at']}').toLocal()),
                  ].join('  ·  '),
                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: cs.error),
                ),
              ),
            Text('Toca para ver el comprobante', style: TextStyle(fontSize: 11, color: cs.primary)),
          ],
        ),
        isThreeLine: true,
        trailing: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Text('${isIngreso ? '+' : '-'}${_money(currency, amount)}',
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13, color: status != 'confirmado' ? statusColor : (isIngreso ? Colors.green : cs.error))),
            if (currency != 'USD' && usd != null)
              Text('≈ ${_money('USD', usd)}', style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
            const SizedBox(height: 3),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(color: statusColor.withAlpha(30), borderRadius: BorderRadius.circular(8)),
              child: Text(statusLabel, style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: statusColor)),
            ),
          ],
        ),
      )),
    );
  }
}
