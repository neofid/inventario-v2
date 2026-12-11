import 'dart:typed_data';
import 'package:excel/excel.dart' as xl;
import '../services/cxc_export_service.dart';
import '../utils/document_email.dart';
import '../utils/file_download.dart';
import '../utils/notification_helper.dart';
import '../utils/open_pedido_document.dart';
import '../services/offline_actions.dart';
import '../utils/rif_search.dart';
import '../widgets/cobranza_receipt_buttons.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../models/cobranza.dart';
import '../models/role_product.dart';
import '../services/supabase_service.dart';
import '../services/cobranza_watcher.dart';
import '../services/role_session.dart';
import '../widgets/product_gallery.dart';
import '../widgets/cobranza_pagos_section.dart' show showCobranzaPagoDetail;
import '../widgets/pager_bar.dart';
import '../widgets/client_statement_share.dart';
import '../widgets/collapsible_header.dart';
import '../widgets/role_sidebar_shell.dart';
import '../widgets/app_bar_action.dart';
import 'cobranza_screen.dart' show CobranzaScreen;
import 'cobranza_register_screen.dart';
import 'notas_credito_tab.dart' show NotaCreditoScreen;
import '../widgets/draggable_sheet.dart';

/// Factura a crédito de un cliente, tal como la ve una cuenta de rol.
class RoleCxc {
  final int id;
  final int? saleNumber;
  final int? clientId;
  final String clientName;
  final String? clientRif;
  final double total;
  final double paid;
  final double returned; // parte de lo abonado que es devolución (nota de crédito), no dinero cobrado
  final int? creditDays;
  final DateTime? issueDate;
  final DateTime? dueDate;
  final String status;
  final int abonosCount;
  final String paymentType;

  const RoleCxc({
    required this.id,
    this.saleNumber,
    this.clientId,
    required this.clientName,
    this.clientRif,
    required this.total,
    required this.paid,
    this.returned = 0,
    this.creditDays,
    this.issueDate,
    this.dueDate,
    required this.status,
    required this.abonosCount,
    this.paymentType = 'credito',
  });

  bool get isContado => paymentType == 'contado';

  /// La misma cuenta con un cobro más ya descontado (cobro hecho sin internet que todavía no se envió).
  RoleCxc withExtraPaid(double x) => RoleCxc(
        id: id, saleNumber: saleNumber, clientId: clientId, clientName: clientName, clientRif: clientRif, total: total, paid: paid + x, returned: returned,
        creditDays: creditDays, issueDate: issueDate, dueDate: dueDate, status: status, abonosCount: abonosCount, paymentType: paymentType,
      );

  /// Dinero realmente cobrado (sin las devoluciones). El saldo sigue siendo total − abonado.
  double get collected => (paid - returned).clamp(0, double.infinity);

  double get balance => (total - paid).clamp(0, double.infinity);
  bool get isPaid => status == 'pagado' || balance <= 0.004;
  bool get isOverdue {
    if (isPaid || isContado || dueDate == null) return false; // el contado no vence
    final today = DateTime.now();
    return dueDate!.isBefore(DateTime(today.year, today.month, today.day));
  }

  /// Días que faltan para vencer (negativo si ya venció). Null si no tiene fecha de vencimiento (contado).
  int? get daysRemaining {
    if (dueDate == null) return null;
    final today = DateTime.now();
    return DateTime(dueDate!.year, dueDate!.month, dueDate!.day).difference(DateTime(today.year, today.month, today.day)).inDays;
  }

  factory RoleCxc.fromJson(Map<String, dynamic> j) => RoleCxc(
        id: (j['id'] as num).toInt(),
        saleNumber: (j['sale_number'] as num?)?.toInt(),
        clientId: (j['client_id'] as num?)?.toInt(),
        clientName: j['client_name'] as String? ?? 'Sin cliente',
        clientRif: j['client_rif'] as String?,
        total: (j['total_amount'] as num?)?.toDouble() ?? 0,
        paid: (j['paid_amount'] as num?)?.toDouble() ?? 0,
        returned: (j['returned_amount'] as num?)?.toDouble() ?? 0,
        creditDays: (j['credit_days'] as num?)?.toInt(),
        issueDate: j['issue_date'] == null ? null : DateTime.parse(j['issue_date'] as String).toLocal(),
        dueDate: j['due_date'] == null ? null : DateTime.parse(j['due_date'] as String).toLocal(),
        status: j['status'] as String? ?? 'pendiente',
        abonosCount: (j['abonos_count'] as num?)?.toInt() ?? 0,
        paymentType: j['payment_type'] as String? ?? 'credito',
      );
}

/// Cuentas por cobrar de los clientes del vendedor (solo lectura): para
/// consultarlas con el cliente al lado o cuando llama.
class RoleCxcScreen extends StatefulWidget {
  /// Filtro con el que abre: porcobrar, parciales, vencidas, pagadas o todas.
  final String initialFilter;

  /// Abre directamente el detalle de esta factura (desde Mis cobros).
  final int? openCuentaId;
  const RoleCxcScreen({super.key, this.initialFilter = 'porcobrar', this.openCuentaId});

  @override
  State<RoleCxcScreen> createState() => _RoleCxcScreenState();
}

class _RoleCxcScreenState extends State<RoleCxcScreen> {
  static final _money = NumberFormat('#,##0.00', 'es');
  static final _date = DateFormat('dd/MM/yyyy');

  List<RoleCxc> _all = [];
  Map<int, double> _offline = {}; // cobros hechos sin internet por cuenta (ya descontados del saldo; se envían al volver la señal)
  bool _loading = true;
  String? _error;
  bool _autoOpened = false;
  String _sortBy = 'deuda'; // deuda | cliente
  bool _sortAsc = false; // ascendente o descendente
  String? _method; // filtro por método de pago de los cobros de la factura (null = todos)
  late String _filter = widget.initialFilter; // porcobrar | vencidas | rechazados | pagadas | todas
  DateTimeRange? _range; // fecha de la factura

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

  String? get _periodKey {
    final r = _range;
    if (r == null) return null;
    for (final k in const ['hoy', 'semana', 'mes']) {
      final x = _rangeFor(k);
      if (_sameDay(r.start, x.start) && _sameDay(r.end, x.end)) return k;
    }
    return null;
  }

  void _setPeriod(String k) => setState(() {
        _range = _periodKey == k ? null : _rangeFor(k);
        _page = 0;
      });

  Future<void> _pickRange() async {
    final now = DateTime.now();
    final r = await showDateRangePicker(context: context, firstDate: DateTime(now.year - 3), lastDate: DateTime(now.year + 1), initialDateRange: _range, locale: const Locale('es'));
    if (r != null) setState(() {
      _range = r;
      _page = 0;
    });
  }

  bool _inRange(DateTime? d) {
    final r = _range;
    if (r == null) return true;
    if (d == null) return false;
    final x = DateTime(d.year, d.month, d.day);
    return !x.isBefore(DateTime(r.start.year, r.start.month, r.start.day)) && !x.isAfter(DateTime(r.end.year, r.end.month, r.end.day));
  }
  int _pageSize = 5; // siempre abre en 5; el cambio solo dura mientras la pantalla está abierta
  int _page = 0;
  final _search = TextEditingController();
  List<CobranzaPago> _pagos = [];
  Map<int, double> _credits = {};
  bool _collapsed = false; // resumen y filtros recogidos para ver más facturas
  String? _multiKey; // cliente en modo "Cobrar varias"
  final Set<int> _selected = {};

  @override
  void initState() {
    super.initState();
    _load();
    CobranzaWatcher.tick.addListener(_onTick);
    PendingActions.instance.addListener(_onTick); // al enviarse un cobro guardado, se recarga con los datos reales
  }

  void _onTick() {
    if (mounted) _load(silent: true);
  }

  @override
  void dispose() {
    CobranzaWatcher.tick.removeListener(_onTick);
    PendingActions.instance.removeListener(_onTick);
    _search.dispose();
    super.dispose();
  }

  Future<void> _load({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      // los cobros registrados y el saldo a favor son un complemento: si fallan, la lista igual se ve
      List<CobranzaPago> pagos = [];
      Map<int, double> credits = {};
      Future<void> loadPagos() async {
        try {
          pagos = await SupabaseService.getRoleCobranzas();
        } catch (_) {}
      }

      Future<void> loadCredits() async {
        try {
          credits = await SupabaseService.getClientCredits();
        } catch (_) {}
      }

      // Las tres consultas salen a la vez.
      final results = await Future.wait<Object?>([SupabaseService.getRoleCxc(), loadPagos(), loadCredits()]);
      final fetched = results[0] as List<RoleCxc>;
      // Cobros hechos sin internet: se descuentan del saldo desde ya (primero la factura más antigua) y se avisa que falta enviarlos.
      final off = <int, double>{};
      for (final a in PendingActions.instance.items) {
        if (a.kind != 'cobro') continue;
        var left = ((a.payload['usd'] as num?) ?? 0).toDouble();
        final mine = [for (final id in (a.payload['cuentaIds'] as List? ?? const [])) for (final c in fetched) if (c.id == (id as num).toInt()) c]
          ..sort((x, y) => (x.issueDate ?? DateTime(2000)).compareTo(y.issueDate ?? DateTime(2000)));
        for (final c in mine) {
          if (left <= 0.004) break;
          final room = (c.balance - (off[c.id] ?? 0)).clamp(0.0, double.infinity);
          final take = left < room ? left : room;
          if (take > 0.004) off[c.id] = (off[c.id] ?? 0) + take;
          left -= take;
        }
      }
      final data = [for (final c in fetched) off.containsKey(c.id) ? c.withExtraPaid(off[c.id]!) : c];
      if (!mounted) return;
      setState(() {
        _offline = off;
        _all = data;
        _pagos = pagos;
        _credits = credits;
        _loading = false;
      });
      final oid = widget.openCuentaId;
      if (oid != null && !_autoOpened) {
        _autoOpened = true;
        final c = _all.where((x) => x.id == oid).firstOrNull;
        if (c != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _showAbonos(c);
          });
        }
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  /// Cobros registrados por factura (un pago que cubre varias facturas aparece en cada una).
  List<({CobranzaPago pago, double usd})> _cobrosDe(RoleCxc c) {
    final out = <({CobranzaPago pago, double usd})>[];
    for (final p in _pagos) {
      if (p.invoices.isEmpty) {
        if (p.cuentaId == c.id) out.add((pago: p, usd: p.amountUsd));
      } else {
        for (final i in p.invoices) {
          if (i.cuentaId == c.id) out.add((pago: p, usd: i.usd));
        }
      }
    }
    return out; // ya vienen del más reciente al más antiguo
  }

  /// Dólares del cliente que están en tránsito (efectivo que aún no llega a Oficina): ya están descontados del saldo.
  double _transitUsd(RoleCxc c) => _cobrosDe(c).where((x) => x.pago.status == 'en_transito').fold(0.0, (a, x) => a + x.usd);

  /// Lo que de verdad le resta por pagar: el saldo menos lo que ya entregó y espera confirmación (Zelle, Bs, etc.).
  /// El efectivo en tránsito ya viene descontado del saldo.
  double _restaUsd(RoleCxc c) => (c.balance - _pendingUsd(c)).clamp(0.0, double.infinity);

  /// Dólares ya cubiertos por pagos que esperan la confirmación de Oficina.
  double _pendingUsd(RoleCxc c) => _cobrosDe(c).where((x) => x.pago.status == 'por_confirmar').fold(0.0, (a, x) => a + x.usd);

  static String _statusText(String st) => switch (st) {
        'por_confirmar' => 'Por aprobar',
        'en_transito' => 'En tránsito',
        'recibido' => 'Recibido en oficina',
        'confirmado' => 'Confirmado',
        'rechazado' => 'Rechazado',
        _ => st,
      };

  Widget _cobroChip(({CobranzaPago pago, double usd}) x) {
    final p = x.pago;
    // se toca para ver el cobro con todos sus detalles (comprobante, referencia, a qué pedidos aplica…)
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: () => showCobranzaPagoDetail(context, p.id),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        decoration: BoxDecoration(color: p.statusColor.withAlpha(32), borderRadius: BorderRadius.circular(8), border: Border.all(color: p.statusColor.withAlpha(110))),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Flexible(
            child: Text('${_statusText(p.status)} · \$${_money.format(x.usd)} · ${p.methodLabel}',
                maxLines: 2, overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: p.statusColor)),
          ),
          const SizedBox(width: 2),
          Icon(Icons.chevron_right_rounded, size: 16, color: p.statusColor),
        ]),
      ),
    );
  }

  /// Pago adelantado: el cliente paga sin tener factura abierta; el dinero queda como saldo a favor y se aplica solo a su próximo pedido a crédito.
  Future<void> _advancePayment() async {
    List<RoleClient> clients;
    try {
      clients = await SupabaseService.getRoleClients();
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No se pudieron cargar los clientes.')));
      return;
    }
    if (!mounted) return;
    final q = TextEditingController();
    final picked = await showDialog<RoleClient>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setS) {
        final text = q.text.trim().toLowerCase();
        final list = [for (final c in clients) if (text.isEmpty || textMatches(c.name, text) || rifMatches(c.rif, text)) c];
        return AlertDialog(
          title: const Text('¿De qué cliente es el pago?'),
          content: SizedBox(
            width: 420,
            height: 420,
            child: Column(children: [
              TextField(controller: q, autofocus: true, decoration: const InputDecoration(prefixIcon: Icon(Icons.search_rounded), hintText: 'Buscar cliente o RIF', isDense: true), onChanged: (_) => setS(() {})),
              const SizedBox(height: 8),
              Expanded(
                child: list.isEmpty
                    ? const Center(child: Text('Ningún cliente coincide.'))
                    : ListView.builder(
                        itemCount: list.length,
                        itemBuilder: (_, i) => ListTile(dense: true, title: Text(list[i].name), subtitle: (list[i].rif ?? '').isEmpty ? null : Text(list[i].rif!), onTap: () => Navigator.pop(ctx, list[i])),
                      ),
              ),
            ]),
          ),
          actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar'))],
        );
      }),
    );
    if (picked == null || !mounted) return;
    final ok = await pushRoleScreen<bool>(
      context,
      CobranzaRegisterScreen(
        clientName: picked.name,
        invoices: const [],
        advanceClientId: picked.id,
        immediate: RoleSession.role == 'oficina',
      ),
    );
    if (ok == true) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Pago adelantado registrado. Queda como saldo a favor cuando se confirme.')));
      await _load();
    }
  }

  Future<void> _openCobro(String clientName, List<RoleCxc> invs) async {
    final cid = invs.first.clientId;
    final ok = await pushRoleScreen<bool>(
      context,
      CobranzaRegisterScreen(
        clientName: clientName,
        credit: cid == null ? 0 : (_credits[cid] ?? 0),
        immediate: RoleSession.role == 'oficina', // Oficina acredita de inmediato; el vendedor entrega y espera confirmación
        invoices: [
          for (final c in invs)
            CobranzaInvoice(id: c.id, saleNumber: c.saleNumber, total: c.total, paid: c.paid, pendingUsd: _pendingUsd(c), issueDate: c.issueDate),
        ],
      ),
    );
    if (ok == true) {
      if (mounted) {
        setState(() {
          _multiKey = null;
          _selected.clear();
        });
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Cobranza registrada.')));
      }
      await _load();
    }
  }

  Widget _pagoDetail(({CobranzaPago pago, double usd}) x) {
    final p = x.pago;
    final cs = Theme.of(context).colorScheme;
    final lines = <String>[
      '${p.methodLabel} · ${p.currency == 'USD' ? '\$' : ''}${_money.format(p.amount)}${p.currency == 'USD' ? '' : ' ${p.currency}'}',
      if (p.currency != 'USD') '≈ \$${_money.format(p.amountUsd)} (tasa ${_money.format(p.rate)})',
      if (p.coversSeveral) 'Pago que cubre varios pedidos: ${p.invoices.map((i) => '#${i.saleNumber ?? i.cuentaId} \$${i.usd.toStringAsFixed(2)}').join(' · ')}',
      if ((p.accountLabel ?? '').isNotEmpty) 'Cuenta: ${p.accountLabel}',
      if ((p.senderName ?? '').isNotEmpty) 'Envía: ${p.senderName}',
      if ((p.reference ?? '').isNotEmpty) 'Referencia: ${p.reference}',
      if (p.proofDate != null) 'Fecha del comprobante: ${_date.format(p.proofDate!)}',
      'Registrado: ${_date.format(p.createdAt)}',
      if (p.excessAppliedText != null) 'Excedente aplicado a: ${p.excessAppliedText}',
      if (p.creditShown > 0.004) 'Quedó a favor del cliente: \$${_money.format(p.creditShown)}',
      if ((p.rejectReason ?? '').isNotEmpty) 'Motivo del rechazo: ${p.rejectReason}',
      if ((p.authorizedNote ?? '').isNotEmpty) 'Diferencia autorizada por Oficina: ${p.authorizedNote}',
    ];
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(color: p.statusColor.withAlpha(14), borderRadius: BorderRadius.circular(10), border: Border.all(color: p.statusColor.withAlpha(90))),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _cobroChip(x),
              const Spacer(),
              Text('\$${_money.format(x.usd)} a este pedido', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800)),
            ],
          ),
          const SizedBox(height: 6),
          for (final l in lines) Text(l, style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
          CobranzaReceiptButtons(pago: p),
          if (p.photos.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (var i = 0; i < p.photos.length; i++)
                  InkWell(
                    onTap: () => showProductGallery(context,
                        name: p.isCash ? 'Billetes cobrados' : 'Comprobante de pago', urls: p.photos, subtitle: p.clientName, initialIndex: i),
                    child: Container(
                      width: 72,
                      height: 72,
                      decoration: BoxDecoration(borderRadius: BorderRadius.circular(8), border: Border.all(color: cs.outlineVariant)),
                      clipBehavior: Clip.antiAlias,
                      child: Image.network(p.photos[i], fit: BoxFit.cover, errorBuilder: (_, __, ___) => const Icon(Icons.image_outlined)),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 4),
            Text(p.isCash ? 'Toca una foto para verla (billetes).' : 'Toca la imagen para ver el comprobante.', style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
          ],
        ],
      ),
    );
  }

  Future<void> _showAbonos(RoleCxc c) async {
    List<({double amount, DateTime? date, String? notes})> abonos = [];
    String? err;
    List<({String name, String sku, int quantity, double unitPrice, int unitsPerBox, String? notes})> items = [];
    var devs = <Map<String, dynamic>>[];
    try {
      final r = await Future.wait<Object?>([
        SupabaseService.getRoleCxcItems(c.id),
        SupabaseService.getRoleCxcAbonos(c.id),
        SupabaseService.getRoleCxcDevoluciones(c.id).catchError((_) => <Map<String, dynamic>>[]),
      ]);
      items = r[0] as List<({String name, String sku, int quantity, double unitPrice, int unitsPerBox, String? notes})>;
      abonos = r[1] as List<({double amount, DateTime? date, String? notes})>;
      devs = r[2] as List<Map<String, dynamic>>;
    } catch (e) {
      err = '$e';
    }
    if (!mounted) return;
    await showDraggableSheet(
      context,
      (ctrl) => SingleChildScrollView(
        controller: ctrl,
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Pedido #${c.saleNumber ?? c.id} · ${c.clientName}',
                style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: () async {
                  final ok = await openPedidoDocumentForCuenta(context, c.id);
                  if (!ok && mounted) showDialog<void>(context: context, builder: (d) => AlertDialog(title: const Text('No se pudo abrir el pedido'), content: const Text('Revisa tu conexión e intenta de nuevo.'), actions: [TextButton(onPressed: () => Navigator.pop(d), child: const Text('Entendido'))]));
                },
                icon: const Icon(Icons.description_outlined, size: 18),
                label: const Text('Ver pedido · estado y artículos'),
              ),
            ),
            const SizedBox(height: 6),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: () => pushRoleScreen(context, CobranzaScreen(office: false, initialQuery: '${c.saleNumber ?? c.id}', initialView: 1)),
                icon: const Icon(Icons.payments_outlined, size: 18),
                label: const Text('Ver sus cobros'),
              ),
            ),
            const SizedBox(height: 10),
            _kv('Total facturado', '\$${_money.format(c.total)}'),
            _kv('Abonado', '\$${_money.format(c.collected)}'),
            if (c.returned > 0.004) _kv('Devuelto o pagado en el otro sistema (no cobrado aquí)', '\$${_money.format(c.returned)}'),
            if (_transitUsd(c) > 0.004)
              _kvNote('   · En tránsito (efectivo, ya descontado)', '\$${_money.format(_transitUsd(c))}'),
            if (_pendingUsd(c) > 0.004)
              _kvNote('Saldo por confirmar (Zelle, Bs, Bancolombia; aún no descontado)', '\$${_money.format(_pendingUsd(c))}'),
            _kv('Saldo pendiente', '\$${_money.format(c.balance)}', bold: !(_transitUsd(c) > 0.004 || _pendingUsd(c) > 0.004)),
            if (_transitUsd(c) > 0.004 || _pendingUsd(c) > 0.004)
              Container(
                margin: const EdgeInsets.only(top: 6),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(color: Theme.of(context).colorScheme.primaryContainer.withAlpha(110), borderRadius: BorderRadius.circular(10)),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  _kv('Resta por pagar', '\$${_money.format(_restaUsd(c))}', bold: true),
                  const SizedBox(height: 2),
                  Text('Ya descuenta lo que el cliente entregó aunque esté en tránsito o por confirmar.',
                      style: TextStyle(fontSize: 11.5, color: Theme.of(context).colorScheme.onSurfaceVariant)),
                ]),
              ),
            const Divider(height: 24),
            const Text('Detalle del pedido', style: TextStyle(fontWeight: FontWeight.w700)),
            const SizedBox(height: 6),
            if (items.isEmpty)
              const Text('Esta factura no tiene el detalle de artículos cargado (viene del otro sistema o es una cuenta sin pedido).',
                  style: TextStyle(fontSize: 12.5))
            else ...[
              for (final it in items) _itemRow(it),
              const Divider(height: 18),
              _kv('Total', '\$${_money.format(c.total)}', bold: true),
            ],
            if (devs.isNotEmpty) ...[
              const Divider(height: 24),
              const Text('Devoluciones', style: TextStyle(fontWeight: FontWeight.w700)),
              const SizedBox(height: 6),
              for (final d in devs) _devBlock(d),
            ],
            const Divider(height: 24),
            const Text('Cobranzas', style: TextStyle(fontWeight: FontWeight.w700)),
            const SizedBox(height: 6),
            if (_cobrosDe(c).isEmpty)
              const Text('Todavía no se ha registrado ninguna cobranza de este pedido.', style: TextStyle(fontSize: 12.5))
            else
              for (final x in _cobrosDe(c)) _pagoDetail(x),
            const Divider(height: 24),
            const Text('Abonos', style: TextStyle(fontWeight: FontWeight.w700)),
            const SizedBox(height: 6),
            if (err != null)
              Text('No se pudieron cargar los abonos.', style: TextStyle(color: Theme.of(context).colorScheme.error))
            else if (abonos.isEmpty)
              const Text('Todavía no hay abonos registrados.')
            else
              ...abonos.map((a) => _kv(a.date == null ? '—' : _date.format(a.date!.toLocal()),
                  '\$${_money.format(a.amount)}${(a.notes ?? '').isEmpty ? '' : '  ·  ${a.notes}'}')),
          ],
        ),
      ),
    );
  }

  Widget _devBlock(Map<String, dynamic> d) {
    final cs = Theme.of(context).colorScheme;
    final fecha = d['fecha'] == null ? null : DateTime.tryParse('${d['fecha']}')?.toLocal();
    final items = [for (final i in (d['items'] as List? ?? const [])) Map<String, dynamic>.from(i as Map)];
    double n(Object? v) => (v as num?)?.toDouble() ?? 0;
    final ncN = d['nc_number'];
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(color: cs.surfaceContainerHighest.withAlpha(90), borderRadius: BorderRadius.circular(10)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text('Devolución N° ${d['numero']}${fecha == null ? '' : ' · ${_date.format(fecha)}'}', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13))),
          Text('-\$${_money.format(n(d['total']))}', style: TextStyle(fontWeight: FontWeight.w800, color: cs.error)),
        ]),
        for (final i in items)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Row(children: [
              Expanded(child: Text('${((i['qty'] as num?) ?? 0).toInt()} × ${i['name']}', style: const TextStyle(fontSize: 12.5))),
              Text('\$${_money.format(n(i['subtotal']))}', style: const TextStyle(fontSize: 12.5)),
            ]),
          ),
        if ((d['notas'] ?? '').toString().isNotEmpty) Padding(padding: const EdgeInsets.only(top: 2), child: Text('Nota: ${d['notas']}', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant))),
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Row(children: [
            Expanded(
              child: Text(
                ncN == null
                    ? 'Sin nota de crédito emitida todavía.'
                    : 'Nota de crédito N° $ncN · aplicada a la deuda \$${_money.format(n(d['nc_aplicado']))}${n(d['nc_credito']) > 0.004 ? ' · saldo a favor \$${_money.format(n(d['nc_credito']))}' : ''}',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: ncN == null ? cs.onSurfaceVariant : const Color(0xFF16A34A)),
              ),
            ),
            if (d['nc_id'] != null)
              TextButton.icon(
                onPressed: () => _openNotaCredito((d['nc_id'] as num).toInt()),
                icon: const Icon(Icons.print_outlined, size: 16),
                label: const Text('Ver / imprimir'),
                style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 8), minimumSize: Size.zero, tapTargetSize: MaterialTapTargetSize.shrinkWrap),
              ),
          ]),
        ),
      ]),
    );
  }

  Future<void> _openNotaCredito(int ncId) async {
    try {
      final nc = await SupabaseService.getRoleNotaCreditoDetail(ncId);
      if (!mounted) return;
      if (nc == null) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No se pudo abrir la nota de crédito.')));
        return;
      }
      final items = [for (final i in (nc['items'] as List? ?? const [])) Map<String, dynamic>.from(i as Map)];
      Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => NotaCreditoScreen(nota: nc, items: items, devolucionNumber: (nc['devolucion_number'] as num?)?.toInt()),
      ));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No se pudo abrir la nota de crédito.')));
    }
  }

  Widget _itemRow(({String name, String sku, int quantity, double unitPrice, int unitsPerBox, String? notes}) it) {
    final byBox = it.unitsPerBox > 1 && (it.notes ?? '').contains('mode:caja') && it.quantity % it.unitsPerBox == 0;
    final qty = byBox ? it.quantity ~/ it.unitsPerBox : it.quantity;
    final unitLabel = byBox ? (qty == 1 ? 'caja' : 'cajas') : (qty == 1 ? 'unidad' : 'unidades');
    final price = byBox ? it.unitPrice * it.unitsPerBox : it.unitPrice;
    final lineTotal = it.unitPrice * it.quantity;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(it.name, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                Text('$qty $unitLabel × \$${_money.format(price)}',
                    style: const TextStyle(fontSize: 11.5, color: Colors.grey)),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Text('\$${_money.format(lineTotal)}', style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
        ],
      ),
    );
  }

  Widget _kvNote(String k, String v) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 1),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Flexible(child: Text(k, style: const TextStyle(fontSize: 12, color: Color(0xFFB45309)))),
            Text(v, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Color(0xFFB45309))),
          ],
        ),
      );

  Widget _kv(String k, String v, {bool bold = false}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(k, style: const TextStyle(fontSize: 13)),
            Flexible(
              child: Text(v,
                  textAlign: TextAlign.right,
                  style: TextStyle(fontSize: 13, fontWeight: bold ? FontWeight.w800 : FontWeight.w600)),
            ),
          ],
        ),
      );

  Widget _typeBadge(RoleCxc c) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
        decoration: BoxDecoration(
          color: (c.isContado ? const Color(0xFF185FA5) : const Color(0xFF854F0B)).withAlpha(30),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Text(c.isContado ? (c.isPaid ? 'CONTADO' : 'CONTADO · PAGO NO RECIBIDO') : 'CRÉDITO',
            style: TextStyle(fontSize: 9.5, fontWeight: FontWeight.w800, color: c.isContado ? const Color(0xFF185FA5) : const Color(0xFF854F0B))),
      );

  /// Cuentas que pasan el estado, el periodo y el buscador elegidos.
  List<RoleCxc> _shownNow({bool ignoreStatus = false}) {
    final q = _search.text.trim().toLowerCase();
    return _all.where((c) {
      final confirmedPaid = c.isPaid && (_transitUsd(c) + _pendingUsd(c)) <= 0.004; // con dinero en tránsito todavía no es "pagada"
      if (!ignoreStatus) {
        if (_filter == 'porcobrar' && confirmedPaid) return false;
        if (_filter == 'pagadas' && !confirmedPaid) return false;
        if (_filter == 'parciales' && !(c.paid > 0.004 && !c.isPaid)) return false; // con abonos pero todavía con saldo
        if (_filter == 'vencidas' && !c.isOverdue) return false;
        if (_filter == 'contado' && !c.isContado) return false;
        if (_filter == 'credito' && c.isContado) return false;
      }
      if (!_inRange(c.issueDate)) return false;
      if (_method != null && !_cobrosDe(c).any((x) => x.pago.method == _method)) return false;
      if (!ignoreStatus && _filter == 'rechazados' && !_cobrosDe(c).any((x) => x.pago.status == 'rechazado')) return false;
      if (q.isEmpty) return true;
      final qDigits = q.replaceAll(RegExp(r'[^0-9]'), '');
      return textMatches(c.clientName, q) || rifMatches(c.clientRif, q) || (c.saleNumber != null && qDigits.isNotEmpty && '${c.saleNumber}'.contains(qDigits));
    }).toList();
  }

  /// Filas de lo que se ve en pantalla (con los filtros puestos) para imprimir o exportar.
  List<CxcExportRow> _exportRows() {
    final now = DateTime.now();
    return [
      for (final c in _shownNow())
        CxcExportRow(
          groupName: c.clientName,
          contactRif: c.clientRif,
          saleNumber: c.saleNumber != null ? '#${c.saleNumber}' : '—',
          total: c.total,
          paid: c.paid,
          balance: c.balance,
          issueDate: c.issueDate ?? c.dueDate ?? now,
          dueDate: c.dueDate ?? c.issueDate ?? now,
          status: c.isPaid ? 'Pagada' : (c.isOverdue ? 'Vencida' : (c.isContado ? 'Contado' : 'Por cobrar')),
          seller: '',
          pays: [
            for (final x in _cobrosDe(c))
              if (x.pago.status != 'rechazado') CxcPayLine(pagoId: x.pago.id, client: x.pago.clientName, method: x.pago.methodLabel, date: x.pago.createdAt, thisUsd: x.usd, totalUsd: x.pago.amountUsd),
          ],
        ),
    ];
  }

  /// Imprimir, descargar o enviar la lista de cuentas tal como se ve con los filtros.
  Future<void> _output(String kind) async {
    final rows = _exportRows();
    if (rows.isEmpty) {
      NotificationHelper.showInfo(context, message: 'No hay cuentas para mostrar');
      return;
    }
    const title = 'Cuentas por cobrar';
    const g = CxcGroupBy.cliente;
    final stamp = DateFormat('yyyyMMdd_HHmm').format(DateTime.now());
    try {
      switch (kind) {
        case 'print':
          await CxcExportService.printPdf(title: title, rows: rows, groupBy: g);
        case 'pdf':
          await CxcExportService.sharePdf(title: title, rows: rows, groupBy: g, filename: 'cuentas_por_cobrar_$stamp.pdf');
        case 'xlsx':
          final book = xl.Excel.createExcel();
          final sheet = book['Cuentas por cobrar'];
          book.delete('Sheet1');
          sheet.appendRow([xl.TextCellValue(title)]);
          sheet.appendRow([]);
          final head = ['Cliente', 'RIF', 'Factura', 'Emisión', 'Vence', 'Total', 'Cobrado', 'Saldo', 'Estado', 'Métodos de pago'];
          sheet.appendRow([for (final h in head) xl.TextCellValue(h)]);
          for (var c = 0; c < head.length; c++) {
            sheet.cell(xl.CellIndex.indexByColumnRow(columnIndex: c, rowIndex: sheet.maxRows - 1)).cellStyle = xl.CellStyle(bold: true, backgroundColorHex: xl.ExcelColor.fromHexString('#FCEBDD'));
          }
          for (final r in rows) {
            sheet.appendRow([
              xl.TextCellValue(r.groupName), xl.TextCellValue(r.contactRif ?? ''), xl.TextCellValue(r.saleNumber),
              xl.TextCellValue(_date.format(r.issueDate)), xl.TextCellValue(_date.format(r.dueDate)),
              xl.DoubleCellValue(r.total), xl.DoubleCellValue(r.paid), xl.DoubleCellValue(r.balance),
              xl.TextCellValue(r.status), xl.TextCellValue(r.methods),
            ]);
          }
          for (var i = 0; i < head.length; i++) {
            sheet.setColumnWidth(i, i == 0 ? 38 : 16);
          }
          final out = book.encode();
          if (out != null) await saveBytes(Uint8List.fromList(out), 'cuentas_por_cobrar_$stamp.xlsx', 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet');
        case 'csv':
          await CxcExportService.exportCsv(rows: rows, groupBy: g, filename: 'cuentas_por_cobrar_$stamp.csv');
        case 'email':
          final pdf = CxcExportService.pdfBytes(title: title, rows: rows, groupBy: g)..ignore();
          if (!mounted) return;
          await showEmailPdf(context, docTitle: title, pdf: pdf, filename: 'cuentas_por_cobrar.pdf', summary: [['Cuentas', '${rows.length}']]);
        case 'wa':
          await CxcExportService.shareWhatsApp(context: context, title: title, rows: rows, groupBy: g);
      }
    } catch (e) {
      if (mounted) NotificationHelper.showInfo(context, message: 'No se pudo completar la acción: $e');
    }
  }

  /// Métodos de pago que aparecen en los cobros cargados (clave -> nombre).
  Map<String, String> _methodOptions() {
    final m = <String, String>{};
    for (final p in _pagos) {
      m.putIfAbsent(p.method, () => p.methodLabel);
    }
    return m;
  }

  static const _filterLabels = {'todas': 'Todas', 'pagadas': 'Pagadas', 'porcobrar': 'Por cobrar', 'parciales': 'Parciales', 'vencidas': 'Vencidas', 'contado': 'De contado', 'credito': 'A crédito', 'rechazados': 'Pagos rechazados'};

  String _periodLabel() {
    final r = _range;
    if (r == null) return '';
    return switch (_periodKey) {
      'hoy' => 'Hoy',
      'semana' => 'Esta semana',
      'mes' => 'Este mes',
      _ => _sameDay(r.start, r.end) ? _date.format(r.start) : '${_date.format(r.start)} – ${_date.format(r.end)}',
    };
  }

  /// Total de una tarjeta pequeña: se recalcula con lo que está filtrado.
  Widget _miniTotal(String label, double v, Color color, Color bg, {VoidCallback? onTap, bool selected = false}) => Expanded(
        child: Material(
          color: bg,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10), side: BorderSide(color: selected ? color : Colors.transparent, width: 1.6)),
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                Text(label, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: Color(0xFF6B625A))),
                // el monto se ve completo: si no cabe, la letra se achica en vez de cortarse con «…»
                FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text('\$${_money.format(v)}', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: color), maxLines: 1)),
              ]),
            ),
          ),
        ),
      );

  /// Panel inferior con los filtros: estado y periodo. Se aplican al elegirlos y el botón dice cuántas cuentas quedan.
  Future<void> _openFilters() async {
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

        final list = _shownNow();
        final owed = list.fold<double>(0, (sum, c) => sum + c.balance);
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  const Expanded(child: Text('Filtros', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800))),
                  TextButton(onPressed: () => apply(() { _filter = 'todas'; _range = null; _method = null; _sortBy = 'deuda'; _sortAsc = false; }), child: const Text('Limpiar')),
                ]),
                const Padding(padding: EdgeInsets.only(top: 6, bottom: 8), child: Text('Estado', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700))),
                Wrap(spacing: 8, runSpacing: 4, children: [
                  for (final f in _filterLabels.entries)
                    ChoiceChip(label: Text(f.value), selected: _filter == f.key, onSelected: (_) => apply(() => _filter = f.key)),
                ]),
                const Padding(padding: EdgeInsets.only(top: 14, bottom: 8), child: Text('Periodo (fecha de la factura)', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700))),
                Wrap(spacing: 8, runSpacing: 4, children: [
                  for (final p in const [('hoy', 'Hoy'), ('semana', 'Esta semana'), ('mes', 'Este mes')])
                    ChoiceChip(label: Text(p.$2), selected: _periodKey == p.$1, onSelected: (_) => apply(() => _range = _periodKey == p.$1 ? null : _rangeFor(p.$1))),
                  ActionChip(
                    avatar: const Icon(Icons.date_range_rounded, size: 16),
                    label: Text(_range != null && _periodKey == null ? _periodLabel() : 'Elegir fechas…'),
                    onPressed: () async {
                      await _pickRange();
                      setSheet(() {});
                    },
                  ),
                ]),
                const Padding(padding: EdgeInsets.only(top: 14, bottom: 8), child: Text('Ordenar por', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700))),
                Wrap(spacing: 8, runSpacing: 4, children: [
                  for (final o in const [('deuda', 'Deuda'), ('cliente', 'Cliente (A–Z)')])
                    ChoiceChip(label: Text(o.$2), selected: _sortBy == o.$1, onSelected: (_) => apply(() => _sortBy = o.$1)),
                ]),
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: SegmentedButton<bool>(
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(value: true, icon: Icon(Icons.arrow_upward_rounded, size: 18), label: Text('Ascendente')),
                      ButtonSegment(value: false, icon: Icon(Icons.arrow_downward_rounded, size: 18), label: Text('Descendente')),
                    ],
                    selected: {_sortAsc},
                    onSelectionChanged: (v) => apply(() => _sortAsc = v.first),
                  ),
                ),
                if (_methodOptions().isNotEmpty) ...[
                  const Padding(padding: EdgeInsets.only(top: 14, bottom: 8), child: Text('Método de pago', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700))),
                  Wrap(spacing: 8, runSpacing: 4, children: [
                    ChoiceChip(label: const Text('Todos'), selected: _method == null, onSelected: (_) => apply(() => _method = null)),
                    for (final m in _methodOptions().entries)
                      ChoiceChip(label: Text(m.value), selected: _method == m.key, onSelected: (_) => apply(() => _method = _method == m.key ? null : m.key)),
                  ]),
                ],
                const SizedBox(height: 18),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: Text('Ver ${list.length} cuenta${list.length == 1 ? '' : 's'} · \$${_money.format(owed)}'),
                  ),
                ),
              ]),
            ),
          ),
        );
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final shown = _shownNow();

    // Agrupa por cliente: primero el que más debe.
    final byClient = <String, List<RoleCxc>>{};
    for (final c in shown) {
      byClient.putIfAbsent(c.clientName, () => []).add(c);
    }
    final groups = byClient.entries.toList()
      ..sort((a, b) {
        final c = _sortBy == 'cliente'
            ? a.key.toLowerCase().compareTo(b.key.toLowerCase())
            : a.value.fold<double>(0, (s, x) => s + x.balance).compareTo(b.value.fold<double>(0, (s, x) => s + x.balance));
        return _sortAsc ? c : -c;
      });

    final page = PagerBar.clampPage(_page, groups.length, _pageSize);
    final pagedGroups = groups.skip(page * _pageSize).take(_pageSize).toList();
    final totalOwed = shown.fold<double>(0, (s, c) => s + c.balance);
    final totalOverdue = shown.where((c) => c.isOverdue).fold<double>(0, (s, c) => s + c.balance);
    // tarjetas: se calculan sobre lo que tiene saldo (periodo y buscador incluidos), para que no cambien al tocarlas
    final cardBase = _shownNow(ignoreStatus: true).where((c) => !c.isPaid).toList();
    final cardOwed = cardBase.fold<double>(0, (s, c) => s + c.balance);
    final cardOverdue = cardBase.where((c) => c.isOverdue).fold<double>(0, (s, c) => s + c.balance);
    final cardPaid = cardBase.fold<double>(0, (s, c) => s + c.collected);
    void toggleCard(String f) => setState(() {
          _filter = _filter == f ? 'porcobrar' : f;
          _page = 0;
        });

    final activeFilters = (_filter != 'todas' ? 1 : 0) + (_range != null ? 1 : 0) + (_method != null ? 1 : 0) + ((_sortBy != 'deuda' || _sortAsc) ? 1 : 0);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Cuentas por cobrar'),
        actions: [
          appBarAction(context, icon: Icons.savings_outlined, label: 'Pago adelantado', tooltip: 'Recibir un pago de un cliente que aún no tiene factura', onPressed: _advancePayment),
          appBarMenu<String>(
            context,
            tooltip: 'Imprimir, exportar o enviar',
            icon: Icons.ios_share_outlined,
            label: 'Exportar',
            onSelected: _output,
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'print', child: ListTile(leading: Icon(Icons.print_rounded), title: Text('Imprimir'), dense: true, contentPadding: EdgeInsets.zero)),
              PopupMenuItem(value: 'pdf', child: ListTile(leading: Icon(Icons.picture_as_pdf_outlined), title: Text('Descargar PDF'), dense: true, contentPadding: EdgeInsets.zero)),
              PopupMenuItem(value: 'xlsx', child: ListTile(leading: Icon(Icons.table_chart_outlined), title: Text('Exportar a Excel'), dense: true, contentPadding: EdgeInsets.zero)),
              PopupMenuItem(value: 'csv', child: ListTile(leading: Icon(Icons.description_outlined), title: Text('Exportar a CSV'), dense: true, contentPadding: EdgeInsets.zero)),
              PopupMenuItem(value: 'email', child: ListTile(leading: Icon(Icons.mail_outline_rounded), title: Text('Enviar por correo'), dense: true, contentPadding: EdgeInsets.zero)),
              PopupMenuItem(value: 'wa', child: ListTile(leading: Icon(Icons.chat_outlined), title: Text('Enviar por WhatsApp'), dense: true, contentPadding: EdgeInsets.zero)),
            ],
          ),
          const SizedBox(width: 6),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 800),
          child: Column(
            children: [
              // en celular se puede recoger a una sola línea (toca la flecha) para ver más facturas
              CollapsibleHeader(
                summary: 'Por cobrar \$${_money.format(totalOwed)} · Vencido \$${_money.format(totalOverdue)} · ${shown.length} cuenta${shown.length == 1 ? '' : 's'}',
                child: Column(mainAxisSize: MainAxisSize.min, children: [
              // buscador y botón de filtros en la misma fila (ya no flota sobre la lista y no tapa los montos)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
                child: Row(children: [
                  Expanded(
                    child: TextField(
                      controller: _search,
                      onChanged: (_) => setState(() => _page = 0),
                      decoration: InputDecoration(
                        hintText: 'Buscar cliente, RIF o # de pedido...',
                        prefixIcon: const Icon(Icons.search_rounded),
                        isDense: true,
                        suffixIcon: _search.text.isEmpty ? null : IconButton(icon: const Icon(Icons.close_rounded, size: 18), onPressed: () => setState(() { _search.clear(); _page = 0; })),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Badge(
                    isLabelVisible: activeFilters > 0,
                    label: Text('$activeFilters'),
                    child: IconButton.outlined(tooltip: 'Filtrar', onPressed: _openFilters, icon: const Icon(Icons.tune_rounded)),
                  ),
                ]),
              ),
              // totales de lo que está filtrado (tarjetas bajitas)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 2, 16, 4),
                child: Row(children: [
                  _miniTotal('Por cobrar', cardOwed, const Color(0xFFC2410C), cs.primaryContainer.withAlpha(120), selected: _filter == 'porcobrar', onTap: () => setState(() {
                        _filter = 'porcobrar';
                        _page = 0;
                      })),
                  const SizedBox(width: 8),
                  _miniTotal('Vencido', cardOverdue, cardOverdue > 0 ? cs.error : cs.onSurfaceVariant, const Color(0xFFFDE8E6), selected: _filter == 'vencidas', onTap: () => toggleCard('vencidas')),
                  const SizedBox(width: 8),
                  _miniTotal('Abonado', cardPaid, const Color(0xFF16A34A), const Color(0xFFE8F5E9), selected: _filter == 'parciales', onTap: () => toggleCard('parciales')),
                ]),
              ),
                ]),
              ),
              Expanded(
                child: _loading
                    ? const Center(child: CircularProgressIndicator())
                    : _error != null
                        ? Center(
                            child: Column(mainAxisSize: MainAxisSize.min, children: [
                              Text('No se pudieron cargar las cuentas.\n$_error', textAlign: TextAlign.center),
                              const SizedBox(height: 8),
                              OutlinedButton(onPressed: _load, child: const Text('Reintentar')),
                            ]),
                          )
                        : Column(children: [
                            Expanded(child: RefreshIndicator(
                            onRefresh: _load,
                            child: groups.isEmpty
                                ? ListView(children: const [
                                    SizedBox(height: 100),
                                    Center(child: Text('No hay cuentas por cobrar de tus clientes.')),
                                  ])
                                : ListView(
                                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                                    children: [for (final g in pagedGroups) _clientCard(g.key, g.value, cs)],
                                  ),
                          )),
                            PagerBar(
                              total: groups.length,
                              pageSize: _pageSize,
                              page: page,
                              itemsLabel: 'Clientes',
                              sizes: const [5, 10, 20, 50],
                              onPageSizeChanged: (v) => setState(() {
                                _pageSize = v;
                                _page = 0;
                              }),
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

  Widget _total(String label, double v, Color color, {bool money = true}) => Column(
        children: [
          Text(label, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
          Text(money ? '\$${_money.format(v)}' : '${v.toInt()}', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: color)),
        ],
      );

  Widget _clientCard(String name, List<RoleCxc> items, ColorScheme cs) {
    final owed = items.fold<double>(0, (sum, c) => sum + _restaUsd(c)); // lo que de verdad resta por pagar
    final transit = items.fold<double>(0, (sum, c) => sum + _transitUsd(c));
    final porConfirmar = items.fold<double>(0, (sum, c) => sum + _pendingUsd(c));
    final cid = items.first.clientId;
    final credit = cid == null ? 0.0 : (_credits[cid] ?? 0);
    // facturas a las que todavía se les puede registrar un cobro
    bool open(RoleCxc c) => !c.isPaid && c.balance - _pendingUsd(c) > 0.005;
    final eligible = items.where(open).toList();
    final inMulti = _multiKey == name;
    final selectedItems = items.where((c) => _selected.contains(c.id)).toList();
    final selectedSum = selectedItems.fold<double>(0, (sum, c) => sum + c.balance - _pendingUsd(c));
    return Container(
      margin: const EdgeInsets.only(top: 10),
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: inMulti ? cs.primary : cs.outlineVariant.withAlpha(100), width: inMulti ? 1.6 : 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 4),
            child: Row(
              children: [
                Expanded(child: Text(name, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14))),
                if (owed > 0.004)
                  SizedBox(
                    width: 34,
                    height: 30,
                    child: IconButton(
                      padding: EdgeInsets.zero,
                      tooltip: 'Compartir resumen por WhatsApp (imagen)',
                      icon: const Icon(Icons.share_rounded, size: 19, color: Color(0xFF25D366)),
                      onPressed: () => showClientStatementShare(
                        context,
                        company: RoleSession.companyName,
                        clientName: name,
                        rows: [
                          for (final c in items)
                            if (_restaUsd(c) > 0.004) StatementRow(number: c.saleNumber ?? c.id, issued: c.issueDate, due: c.dueDate, balance: _restaUsd(c)),
                        ],
                      ),
                    ),
                  ),
                Text('\$${_money.format(owed)}',
                    style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15, color: owed > 0 ? cs.primary : Colors.green)),
              ],
            ),
          ),
          if (transit > 0.004 || porConfirmar > 0.004)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 4),
              child: Text(
                [
                  if (transit > 0.004) 'En tránsito: \$${_money.format(transit)}',
                  if (porConfirmar > 0.004) 'Saldo por confirmar: \$${_money.format(porConfirmar)}',
                ].join('  ·  '),
                style: const TextStyle(fontSize: 11.5, color: Color(0xFFB45309), fontWeight: FontWeight.w600),
              ),
            ),
          if (credit > 0.004 || (eligible.length > 1 && !inMulti))
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 4),
              child: Wrap(
                spacing: 8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (credit > 0.004)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(color: Colors.green.withAlpha(30), borderRadius: BorderRadius.circular(8)),
                      child: Text('Saldo a favor \$${_money.format(credit)}',
                          style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: Color(0xFF16A34A))),
                    ),
                  if (eligible.length > 1 && !inMulti)
                    TextButton.icon(
                      style: TextButton.styleFrom(visualDensity: VisualDensity.compact, padding: const EdgeInsets.symmetric(horizontal: 8)),
                      onPressed: () => setState(() {
                        _multiKey = name;
                        _selected
                          ..clear()
                          ..addAll(eligible.map((c) => c.id));
                      }),
                      icon: const Icon(Icons.checklist_rounded, size: 18),
                      label: const Text('Cobrar varias'),
                    ),
                ],
              ),
            ),
          for (final c in items)
            InkWell(
              onTap: () => _showAbonos(c),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (inMulti && open(c))
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: SizedBox(
                          width: 24,
                          height: 24,
                          child: Checkbox(
                            value: _selected.contains(c.id),
                            onChanged: (v) => setState(() => v == true ? _selected.add(c.id) : _selected.remove(c.id)),
                          ),
                        ),
                      ),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // pedido y tipo a la izquierda; lo que falta por pagar (o su estado) a la derecha
                          Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
                            Expanded(
                              child: Wrap(spacing: 6, runSpacing: 2, crossAxisAlignment: WrapCrossAlignment.center, children: [
                                Text('Pedido #${c.saleNumber ?? c.id}', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
                                _typeBadge(c),
                              ]),
                            ),
                            const SizedBox(width: 10),
                            Text(c.isPaid ? ((_offline[c.id] ?? 0) > 0.004 ? 'Sin enviar' : ((_transitUsd(c) + _pendingUsd(c)) > 0.004 ? 'Pago en tránsito' : 'Pagada')) : '\$${_money.format(_restaUsd(c))}',
                                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15, color: c.isPaid ? ((_transitUsd(c) + _pendingUsd(c)) > 0.004 ? const Color(0xFFF57C00) : Colors.green) : null)),
                          ]),
                          const SizedBox(height: 2),
                          Text(
                            'Emitida ${c.issueDate == null ? '—' : _date.format(c.issueDate!)}'
                            '${c.isContado ? '' : ' · Vence ${c.dueDate == null ? '—' : _date.format(c.dueDate!)}'}',
                            style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                          ),
                          // avisos de estado, cada uno con su propio renglón de ser necesario
                          if (c.isOverdue || (!c.isPaid && c.paid > 0.004) || (!c.isPaid && !c.isContado && !c.isOverdue && c.daysRemaining != null))
                            Padding(
                              padding: const EdgeInsets.only(top: 6),
                              child: Wrap(spacing: 6, runSpacing: 4, children: [
                                if (c.isOverdue)
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                    decoration: BoxDecoration(color: cs.error.withAlpha(30), borderRadius: BorderRadius.circular(8)),
                                    child: Text('VENCIDA hace ${DateTime.now().difference(c.dueDate!).inDays} días',
                                        style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: cs.error)),
                                  ),
                                if (!c.isPaid && !c.isContado && !c.isOverdue && c.daysRemaining != null)
                                  Builder(builder: (_) {
                                    // semáforo: verde con tiempo de sobra, amarillo cuando está cerca de vencer (10 días o menos)
                                    final soon = c.daysRemaining! <= 10;
                                    final color = soon ? const Color(0xFFF9A825) : const Color(0xFF2E7D32);
                                    return Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                      decoration: BoxDecoration(color: color.withAlpha(30), borderRadius: BorderRadius.circular(8)),
                                      child: Text(c.daysRemaining! <= 0 ? 'VENCE HOY' : 'VENCE EN ${c.daysRemaining} DÍA${c.daysRemaining == 1 ? '' : 'S'}',
                                          style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: color)),
                                    );
                                  }),
                                if (!c.isPaid && c.paid > 0.004)
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                    decoration: BoxDecoration(color: const Color(0xFFD97706).withAlpha(30), borderRadius: BorderRadius.circular(8)),
                                    child: Text(c.collected > 0.004 ? 'PARCIAL · abonado \$${_money.format(c.collected)}${c.returned > 0.004 ? ' · otro sistema/devolución \$${_money.format(c.returned)}' : ''}' : 'OTRO SISTEMA/DEVOLUCIÓN · \$${_money.format(c.returned)}', style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: Color(0xFFB45309))),
                                  ),
                              ]),
                            ),
                          // cobro hecho sin internet: ya está descontado del saldo, falta enviarlo
                          if ((_offline[c.id] ?? 0) > 0.004)
                            Padding(
                              padding: const EdgeInsets.only(top: 6),
                              child: Container(
                                width: double.infinity,
                                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
                                decoration: BoxDecoration(color: const Color(0xFFFFF4DC), borderRadius: BorderRadius.circular(8), border: Border.all(color: const Color(0xFFD97706).withAlpha(120))),
                                child: Row(children: [
                                  const Icon(Icons.cloud_off_rounded, size: 16, color: Color(0xFFD97706)),
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: Text('Sin internet: cobro de \$${_money.format(_offline[c.id]!)} guardado en tu teléfono. El saldo ya está descontado; se sincronizará al volver la señal.',
                                        style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: Color(0xFF92400E))),
                                  ),
                                ]),
                              ),
                            ),
                          // cobros de este pedido, a todo el ancho
                          if (_cobrosDe(c).isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 6),
                              child: Wrap(spacing: 6, runSpacing: 6, children: [for (final x in _cobrosDe(c).take(3)) _cobroChip(x)]),
                            ),
                          // acción, abajo y a la derecha: ya no se monta sobre el texto
                          if (!c.isPaid && !inMulti)
                            Align(
                              alignment: Alignment.centerRight,
                              child: Padding(
                                padding: const EdgeInsets.only(top: 6),
                                child: FilledButton.tonal(
                                  onPressed: open(c) ? () => _openCobro(name, [c]) : null,
                                  style: FilledButton.styleFrom(visualDensity: VisualDensity.compact, padding: const EdgeInsets.symmetric(horizontal: 16)),
                                  child: Text(open(c) ? 'Cobrar' : 'En revisión'),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          if (inMulti)
            Container(
              margin: const EdgeInsets.fromLTRB(10, 4, 10, 10),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(color: cs.primaryContainer.withAlpha(110), borderRadius: BorderRadius.circular(10)),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      selectedItems.isEmpty
                          ? 'Marca los pedidos que paga el cliente.'
                          : '${selectedItems.length} pedido${selectedItems.length == 1 ? '' : 's'} · \$${_money.format(selectedSum)}',
                      style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13),
                    ),
                  ),
                  TextButton(
                    onPressed: () => setState(() {
                      _multiKey = null;
                      _selected.clear();
                    }),
                    child: const Text('Cancelar'),
                  ),
                  FilledButton(
                    onPressed: selectedItems.isEmpty ? null : () => _openCobro(name, selectedItems),
                    child: const Text('Cobrar'),
                  ),
                ],
              ),
            )
          else
            const SizedBox(height: 6),
        ],
      ),
    );
  }
}
