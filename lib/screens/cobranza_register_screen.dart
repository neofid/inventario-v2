import '../utils/clipboard_safe.dart';
import '../widgets/method_icon.dart';
import '../utils/safe_pick.dart';
import '../utils/upper_case_formatter.dart';
import '../services/role_session.dart';
import '../services/dashboard_access.dart';
import '../models/payment_setup.dart';
import 'dart:async';
import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:typed_data';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import '../models/cobranza.dart';
import '../models/cuenta_por_cobrar.dart';
import '../services/supabase_service.dart';
import '../services/offline_store.dart';
import '../services/offline_actions.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../utils/receipt_reader.dart';
import '../widgets/product_gallery.dart';

final _usd = NumberFormat('#,##0.00', 'es');
final _cop = NumberFormat('#,##0', 'es');

String fmtMoney(double v, String currency) => switch (currency) {
      'USD' => '\$${_usd.format(v)}',
      'COP' => '${_cop.format(v)} COP',
      _ => 'Bs ${_usd.format(v)}',
    };

/// Registrar la cobranza de una factura: el vendedor (u Oficina) agrega uno o varios
/// pagos (efectivo en dólares o pesos, Zelle, Binance Pay, transferencia en Bs…),
/// cada uno con su foto o comprobante, y ve cuánto falta por cobrar.
class CobranzaRegisterScreen extends StatefulWidget {
  final String clientName;
  final List<CobranzaInvoice> invoices; // una o varias del mismo cliente
  final double credit; // saldo a favor del cliente (USD)
  final bool immediate; // lo registra Oficina/administrador: se acredita de inmediato
  final int? advanceClientId; // pago adelantado: sin facturas, el dinero queda como saldo a favor de este cliente
  const CobranzaRegisterScreen({
    super.key,
    required this.clientName,
    required this.invoices,
    this.credit = 0,
    this.immediate = false,
    this.advanceClientId,
  });

  @override
  State<CobranzaRegisterScreen> createState() => _CobranzaRegisterScreenState();
}

class _CobranzaRegisterScreenState extends State<CobranzaRegisterScreen> {
  CobranzaRates _rates = const CobranzaRates();
  bool _loadingRates = true;
  final List<CobranzaDraftLine> _lines = [];
  final _noteCtrl = TextEditingController();
  bool _saving = false;
  bool _canConfirm = false; // puede marcar un cobro como ya confirmado (lo decide el servidor)
  bool _restored = false; // se recuperó lo que se había cargado antes de recargar la página
  bool _addingOther = false;

  // copia editable: Oficina/administrador puede agregar aquí facturas de OTROS clientes (sedes del mismo
  // dueño, por ejemplo) para cobrarlas todas en un solo pago combinado.
  late final List<CobranzaInvoice> _invoices = List.of(widget.invoices);
  bool get _canAddOtherClient => !RoleSession.active || RoleSession.role == 'oficina' || RoleSession.role == 'admin';

  /// Lo cargado a medias se guarda en este equipo por factura, para no perderlo si la página se recarga (por ejemplo, al actualizarse la app).
  bool get _advance => _invoices.isEmpty;
  String get _draftKey => _advance ? 'cobranza_draft_adv_${widget.advanceClientId}' : 'cobranza_draft_${([for (final i in _invoices) i.id]..sort()).join('-')}';

  Future<void> _saveDraft() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (_lines.isEmpty && _noteCtrl.text.trim().isEmpty) {
        await prefs.remove(_draftKey);
      } else {
        await prefs.setString(_draftKey, jsonEncode({'lines': [for (final l in _lines) l.toDraft()], 'note': _noteCtrl.text}));
      }
    } catch (_) {}
  }

  Future<void> _loadDraft() async {
    try {
      final raw = (await SharedPreferences.getInstance()).getString(_draftKey);
      if (raw == null) return;
      final j = jsonDecode(raw) as Map<String, dynamic>;
      final lines = [for (final x in (j['lines'] as List? ?? const [])) CobranzaDraftLine.fromDraft(Map<String, dynamic>.from(x as Map))];
      if (!mounted || (lines.isEmpty && '${j['note'] ?? ''}'.trim().isEmpty) || _lines.isNotEmpty) return;
      setState(() {
        _lines.addAll(lines);
        _noteCtrl.text = '${j['note'] ?? ''}';
        _restored = true;
      });
    } catch (_) {}
  }

  Future<void> _clearDraftNow() async {
    try {
      await (await SharedPreferences.getInstance()).remove(_draftKey);
    } catch (_) {}
  }

  Future<void> _discardDraft() async {
    setState(() {
      _lines.clear();
      _noteCtrl.clear();
      _restored = false;
    });
    await _saveDraft();
  }

  /// Agrega al cobro una o varias facturas de OTRO cliente (sedes del mismo dueño, por ejemplo): se buscan
  /// y se eligen en un diálogo aparte, y quedan sumadas al mismo pago (cada una sigue cobrándose contra su
  /// propio cliente al guardar). Solo Oficina/administrador ve esta opción (_canAddOtherClient).
  Future<void> _addOtherClientInvoice() async {
    setState(() => _addingOther = true);
    List<CobranzaInvoice>? picked;
    try {
      picked = await showDialog<List<CobranzaInvoice>>(
        context: context,
        builder: (_) => _OtherClientInvoicePicker(already: _invoices.map((i) => i.id).toSet()),
      );
    } finally {
      if (mounted) setState(() => _addingOther = false);
    }
    if (picked == null || picked.isEmpty || !mounted) return;
    setState(() {
      for (final inv in picked!) {
        if (!_invoices.any((e) => e.id == inv.id)) _invoices.add(inv);
      }
    });
    _saveDraft();
  }

  /// Pago digital (Zelle, Binance, transferencia…): quien puede, indica si ya está confirmado o si queda por confirmar.
  Future<CobranzaDraftLine> _askConfirmed(CobranzaDraftLine line) async {
    if (!widget.immediate || !_canConfirm || line.method == 'efectivo' || line.method == 'saldo_favor' || line.confirmed != null) return line;
    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('¿Este pago ya está confirmado?'),
        content: Text('${(line.methodName ?? '').isNotEmpty ? line.methodName : methodByKey(line.method).label} · ${fmtMoney(line.amount, line.currency)}'
            '${(line.reference ?? '').isNotEmpty ? ' · Ref. ${line.reference}' : ''}\n\n'
            'Si ya te lo confirmaron, queda acreditado al registrarlo. Si no, queda por confirmar y lo confirmas tú (u Oficina) después.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Por confirmar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Ya confirmado')),
        ],
      ),
    );
    return line.withConfirmed(ok ?? false);
  }

  bool get _multi => _invoices.length > 1;
  double get _balance => _invoices.fold(0.0, (s, i) => s + i.balance);
  double get _creditUsed => _lines.where((l) => l.method == 'saldo_favor').fold(0.0, (s, l) => s + l.amount);
  double _usdOf(CobranzaDraftLine l) => (l.amount / ((l.currency == 'USD' ? 1.0 : (l.rate ?? _rates.rateFor(l.currency))) ?? 1) * 100).round() / 100;
  double get _collected => _lines.fold(0, (s, l) => s + _usdOf(l));
  double get _remaining => _balance - _collected;

  /// Facturas de la más antigua a la más nueva (el mismo orden con que el servidor reparte un pago).
  List<CobranzaInvoice> get _ordered {
    final l = [..._invoices];
    l.sort((a, b) {
      final c = (a.issueDate ?? DateTime(9999)).compareTo(b.issueDate ?? DateTime(9999));
      return c != 0 ? c : a.id.compareTo(b.id);
    });
    return l;
  }

  /// Pago corto: cuánto se aplica a cada factura (desde la más antigua) y cuáles quedan pendientes.
  ({List<({CobranzaInvoice inv, double usd})> applied, List<CobranzaInvoice> pending}) _shortSplit() {
    var left = _collected;
    final applied = <({CobranzaInvoice inv, double usd})>[];
    final pending = <CobranzaInvoice>[];
    for (final inv in _ordered) {
      final take = left >= inv.balance ? inv.balance : (left > 0.004 ? left : 0.0);
      if (take > 0.004) applied.add((inv: inv, usd: take));
      if (inv.balance - take > 0.05) pending.add(inv);
      left -= take;
    }
    return (applied: applied, pending: pending);
  }

  String _shortSummary() {
    final s = _shortSplit();
    final done = s.applied.map((a) => 'pedido ${a.inv.label} (${fmtMoney(a.usd, 'USD')})').join(' y ');
    final rest = s.pending.map((i) => i.label).join(', ');
    return 'Solo se registró un pago parcial de ${fmtMoney(_collected, 'USD')}: se aplicó como abono a la $done. Siguen pendientes: $rest.';
  }

  List<PaymentMethodCfg> _cfgMethods = []; // métodos y cuentas configurados en Bancos
  String? _submitRef;

  @override
  void initState() {
    super.initState();
    _loadRates();
    _loadDraft();
    _noteCtrl.addListener(_saveDraft);
    SupabaseService.canConfirmCobros().then((v) {
      if (mounted) setState(() => _canConfirm = v);
    }).catchError((_) {});
    SupabaseService.getPaymentSetup().then((st) {
      if (mounted) setState(() => _cfgMethods = [for (final m in st.methods) if (m.active) m]);
    }).catchError((_) {});
  }

  @override
  void dispose() {
    _noteCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadRates() async {
    try {
      final r = await SupabaseService.getCobranzaRates();
      if (mounted) setState(() => _rates = r);
    } catch (_) {}
    if (mounted) setState(() => _loadingRates = false);
  }

  String _remainingText() {
    final rem = _remaining;
    final parts = <String>[fmtMoney(rem.abs(), 'USD')];
    if (_rates.cop != null) parts.add(fmtMoney(rem.abs() * _rates.cop!, 'COP'));
    if (_rates.ves != null) parts.add(fmtMoney(rem.abs() * _rates.ves!, 'VES'));
    return parts.join('  ≈  ');
  }

  Future<void> _addLine() async {
    final line = await showDialog<CobranzaDraftLine>(
      context: context,
      builder: (_) => _AddPaymentDialog(rates: _rates, balance: _balance, maxUsd: _remaining > 0 ? _remaining : 0, credit: _advance ? 0 : (widget.credit - _creditUsed).clamp(0, double.infinity), multi: _multi, cfgMethods: _cfgMethods),
    );
    if (line == null || !mounted) return;
    final asked = await _askConfirmed(line);
    if (!mounted) return;
    setState(() => _lines.add(asked));
    _saveDraft();
  }

  /// Cambiar el monto o las fotos de un pago ya agregado (sin quitarlo y volver a cargarlo).
  Future<void> _editLine(int i) async {
    final cur = _lines[i];
    final line = await showDialog<CobranzaDraftLine>(
      context: context,
      builder: (_) => _AddPaymentDialog(
        rates: _rates,
        balance: _balance,
        // al editar, el tope incluye lo que ya aportaba este pago
        maxUsd: (_remaining + _usdOf(cur)).clamp(0, double.infinity),
        credit: _advance ? 0 : (widget.credit - (_creditUsed - (cur.method == 'saldo_favor' ? cur.amount : 0))).clamp(0, double.infinity),
        multi: _multi,
        initial: cur,
        cfgMethods: _cfgMethods,
      ),
    );
    if (line == null || !mounted) return;
    // al editar se conserva lo que ya se había marcado (confirmado o por confirmar); si no se había marcado, se pregunta
    final asked = await _askConfirmed(cur.confirmed == null ? line : line.withConfirmed(cur.confirmed));
    if (!mounted) return;
    setState(() => _lines[i] = asked);
    _saveDraft();
  }

  Future<void> _submit() async {
    if (_lines.isEmpty) return;
    final short = _multi && _remaining > 0.05; // pago menor al total: abono a la más antigua
    final shortText = short ? _shortSummary() : null;
    setState(() => _saving = true);
    final ref = _submitRef ??= OfflineStore.newId(); // el mismo id en cada reintento: el cobro nunca se duplica
    final note = _noteCtrl.text.trim().isEmpty ? null : _noteCtrl.text.trim();
    try {
      try {
        await SupabaseService.registerCobranzaMulti([for (final i in _invoices) i.id], _lines, note: note, immediate: widget.immediate, clientId: _advance ? widget.advanceClientId : null, ref: ref);
      } catch (e) {
        if (!OfflineStore.isNetworkError(e)) rethrow;
        // Sin internet: el cobro (con sus comprobantes) queda guardado en el teléfono y se envía solo al volver la señal.
        final who = _invoices.isNotEmpty ? 'pedido ${_invoices.map((i) => i.label).join(', ')}' : 'pago adelantado';
        final total = _lines.fold<double>(0, (s, l) => s + l.amount);
        await PendingActions.instance.add(PendingAction(
          ref: ref,
          userId: Supabase.instance.client.auth.currentUser?.id ?? '',
          kind: 'cobro',
          label: 'cobro del $who (${_lines.map((l) => '${l.amount.toStringAsFixed(2)} ${l.currency}').join(' + ')})',
          createdAt: DateTime.now(),
          payload: {
            'cuentaIds': [for (final i in _invoices) i.id],
            'lines': [for (final l in _lines) l.toDraft()],
            'note': note,
            'immediate': widget.immediate,
            'clientId': _advance ? widget.advanceClientId : null,
            'total': total,
            'usd': _collected, // lo cobrado en dólares: así se descuenta del saldo mientras no hay internet
          },
        ));
        await _clearDraftNow();
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Sin internet: el cobro quedó guardado en tu teléfono y se enviará solo al volver la señal.'), duration: Duration(seconds: 6)));
        Navigator.of(context).pop(true);
        return;
      }
      await _clearDraftNow();
      if (!mounted) return;
      if (shortText != null) {
        await showDialog<void>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Pago parcial registrado'),
            content: Text(shortText),
            actions: [FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('Entendido'))],
          ),
        );
        if (!mounted) return;
      }
      Navigator.of(context).pop(true);
    } catch (e) {
      _submitRef = null; // el servidor lo rechazó: si lo corrige y reintenta, es un envío nuevo
      if (!mounted) return;
      setState(() => _saving = false);
      final msg = '$e'.replaceFirst(RegExp(r'^.*?message: '), '').replaceAll(RegExp(r', code:.*$'), '');
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final hasCash = _lines.any((l) => l.method == 'efectivo');
    final hasOther = _lines.any((l) => l.method != 'efectivo' && l.method != 'saldo_favor');
    return Scaffold(
      appBar: AppBar(title: Text(_advance ? 'Pago adelantado' : (_multi ? 'Cobrar ${_invoices.length} pedidos' : 'Cobrar pedido ${_invoices.first.label}'))),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              if (_restored)
                Container(
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(color: const Color(0xFFFFF3E6), borderRadius: BorderRadius.circular(12), border: Border.all(color: const Color(0xFFFFD2A8))),
                  child: Row(children: [
                    const Icon(Icons.history_rounded, size: 18, color: Color(0xFFB34A00)),
                    const SizedBox(width: 8),
                    const Expanded(child: Text('Se recuperó lo que habías cargado en este cobro.', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600))),
                    TextButton(onPressed: _saving ? null : _discardDraft, child: const Text('Descartar')),
                  ]),
                ),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: cs.primaryContainer.withAlpha(90),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(_invoices.any((i) => i.clientName != null) ? 'Varios clientes' : widget.clientName, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                    const SizedBox(height: 6),
                    if (_advance)
                      const Text('Este cliente no tiene que pagar nada todavía: el dinero queda como saldo a favor y se descuenta solo de su próximo pedido a crédito.', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600))
                    else if (_multi) ...[
                      for (final i in _invoices)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 2),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Expanded(
                                child: Text(
                                  i.clientName != null ? 'Pedido ${i.label} · ${i.clientName}' : 'Pedido ${i.label}',
                                  style: const TextStyle(fontSize: 13),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              Text(fmtMoney(i.balance, 'USD'), style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
                              if (_canAddOtherClient)
                                IconButton(
                                  visualDensity: VisualDensity.compact,
                                  constraints: const BoxConstraints(),
                                  padding: const EdgeInsets.only(left: 6),
                                  icon: const Icon(Icons.close_rounded, size: 16),
                                  tooltip: 'Quitar este pedido del cobro',
                                  onPressed: _saving ? null : () => setState(() => _invoices.remove(i)),
                                ),
                            ],
                          ),
                        ),
                      const Divider(height: 14),
                      _kv('Total a cubrir', fmtMoney(_balance, 'USD'), bold: true),
                    ] else
                      Wrap(
                        spacing: 22,
                        runSpacing: 4,
                        children: [
                          _kv('Total', fmtMoney(_invoices.first.total, 'USD')),
                          _kv('Abonado', fmtMoney(_invoices.first.paid, 'USD')),
                          _kv('Saldo', fmtMoney(_balance, 'USD'), bold: true),
                        ],
                      ),
                    if (_canAddOtherClient && !_advance)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: OutlinedButton.icon(
                          onPressed: _saving || _addingOther ? null : _addOtherClientInvoice,
                          icon: _addingOther ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.search_rounded, size: 16),
                          label: const Text('Agregar factura de otro cliente', style: TextStyle(fontSize: 12.5)),
                        ),
                      ),
                    if (widget.credit > 0.004 && !_advance)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text('Saldo a favor del cliente: ${fmtMoney(widget.credit, 'USD')} (se puede usar como pago)',
                            style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: Color(0xFF16A34A))),
                      ),
                    const SizedBox(height: 8),
                    Text(
                      _loadingRates
                          ? 'Cargando tasas…'
                          : 'Tasas: ${_rates.cop == null ? 'COP sin definir' : '${_cop.format(_rates.cop)} COP por \$'}'
                              ' · ${_rates.ves == null ? 'Bs sin tasa' : 'Bs ${_usd.format(_rates.ves)} por USDT'}'
                              '${_rates.vesFetchedAt == null ? '' : ' (${_rates.vesSource}, ${_ago(_rates.vesFetchedAt!)})'}',
                      style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  const Expanded(child: Text('Pagos recibidos', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15))),
                  FilledButton.icon(
                    onPressed: _saving || _loadingRates ? null : _addLine,
                    icon: const Icon(Icons.add_rounded, size: 18),
                    label: const Text('Agregar pago'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (_lines.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 22),
                  child: Text(
                    _advance
                        ? 'Agrega el pago que recibió el cliente por adelantado (efectivo, Zelle, Binance Pay o transferencia). Cuando se confirme, queda como saldo a favor suyo.'
                        : _multi
                        ? 'Agrega el pago que recibió el cliente. Si cubre todos los pedidos, quedan pagados y lo que sobre queda como saldo a favor. '
                            'Si es menor, se toma como abono empezando por el pedido más antiguo.'
                        : 'Agrega cada pago que recibiste: efectivo en dólares o pesos, Zelle, Binance Pay o transferencia en bolívares. '
                            'Un mismo pedido puede tener varios.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: cs.onSurfaceVariant, fontSize: 13),
                  ),
                )
              else
                for (var i = 0; i < _lines.length; i++) _lineCard(i, cs),
              if (_lines.isNotEmpty) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: ((_multi && _remaining > 0.05) ? const Color(0xFFD97706) : const Color(0xFF16A34A)).withAlpha(22),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Text('Cobrado ahora', style: TextStyle(fontWeight: FontWeight.w700)),
                          Text(fmtMoney(_collected, 'USD'), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                        ],
                      ),
                      const SizedBox(height: 4),
                      if (_advance)
                        const Text('Todo queda como saldo a favor del cliente cuando se confirme (o cuando se reciba el efectivo).', style: TextStyle(fontWeight: FontWeight.w700, color: Color(0xFF16A34A)))
                      else if (_remaining < -0.05)
                        Text('Sobran ${_remainingText()}: quedan como saldo a favor del cliente y se pueden usar en otro pedido.',
                            style: const TextStyle(fontWeight: FontWeight.w700, color: Color(0xFF16A34A)))
                      else if (_remaining < 0.05)
                        Text(_multi ? 'Con esto quedan pagados los ${widget.invoices.length} pedidos.' : 'Con esto el pedido queda pagado completo.',
                            style: const TextStyle(fontWeight: FontWeight.w700, color: Color(0xFF16A34A)))
                      else if (_multi)
                        Text('Este pago no cubre todos los pedidos (faltan ${_remainingText()}). Se registra como abono, empezando por el más antiguo: ${_shortSplit().applied.map((a) => '${a.inv.label} ${fmtMoney(a.usd, 'USD')}').join(', ')}. Quedan pendientes: ${_shortSplit().pending.map((i) => i.label).join(', ')}.',
                            style: const TextStyle(color: Color(0xFFB45309), fontWeight: FontWeight.w700))
                      else
                        Text('Queda por cobrar: ${_remainingText()}', style: const TextStyle(fontWeight: FontWeight.w700)),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _noteCtrl,
                  decoration: const InputDecoration(labelText: 'Nota (opcional)', isDense: true),
                  maxLines: 2,
                ),
                const SizedBox(height: 8),
                if (hasCash)
                  Text('• El efectivo se descuenta de la deuda ahora y queda en tránsito contigo hasta que lo entregues en la oficina.',
                      style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                if (hasOther)
                  Text('• Zelle, Binance Pay y transferencias quedan por confirmar: Oficina verifica el ingreso en la cuenta y recién ahí se descuentan.',
                      style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                if (_multi)
                  Text('• Cada pedido recibe su abono, indicando que fue un pago que cubre varios pedidos.',
                      style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
              ],
              const SizedBox(height: 18),
              SizedBox(
                height: 50,
                child: FilledButton.icon(
                  onPressed: _saving || _lines.isEmpty ? null : _submit,
                  icon: _saving
                      ? const SizedBox(height: 18, width: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                      : const Icon(Icons.check_rounded),
                  label: const Text('Registrar cobranza'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _kv(String k, String v, {bool bold = false}) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(k, style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600)),
          Text(v, style: TextStyle(fontSize: 15, fontWeight: bold ? FontWeight.w900 : FontWeight.w700)),
        ],
      );

  String _ago(DateTime d) {
    final m = DateTime.now().difference(d).inMinutes;
    return m < 1 ? 'ahora' : (m < 60 ? 'hace $m min' : 'hace ${m ~/ 60} h');
  }

  Widget _lineCard(int i, ColorScheme cs) {
    final l = _lines[i];
    final m = methodByKey(l.method);
    // toda la tarjeta es tocable: abre la edición del pago (monto, fotos, cuenta)
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: cs.outlineVariant.withAlpha(120)),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: _saving ? null : () => _editLine(i),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
        children: [
          MethodIcon(m.key, m.icon, size: 24, color: cs.primary),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${(l.methodName ?? '').isNotEmpty ? l.methodName : m.label} · ${l.currency}', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                if ((l.accountLabel ?? '').isNotEmpty)
                  Text('Cuenta: ${l.accountLabel}', style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
                Text(
                  l.currency == 'USD'
                      ? fmtMoney(l.amount, 'USD')
                      : '${fmtMoney(l.amount, l.currency)}  =  ${fmtMoney(_usdOf(l), 'USD')}  (tasa ${_usd.format(l.rate ?? _rates.rateFor(l.currency))}${l.rate != null ? ', distinta a la del día' : ''})',
                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800),
                ),
                if ((l.commission ?? 0) > 0)
                  Text('Comisión del banco: ${fmtMoney(l.commission!, l.currency)} · a la cuenta llegan ${fmtMoney(l.amount - l.commission!, l.currency)}', style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
                if ((l.senderName ?? '').isNotEmpty || (l.reference ?? '').isNotEmpty)
                  Text(
                    [if ((l.senderName ?? '').isNotEmpty) 'Envía: ${l.senderName}', if ((l.reference ?? '').isNotEmpty) 'Ref. ${l.reference}'].join(' · '),
                    style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
                  ),
                if (l.confirmed != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(l.confirmed! ? 'Ya confirmado: se acredita al registrar' : 'Por confirmar: lo confirmas después',
                        style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: l.confirmed! ? const Color(0xFF16A34A) : const Color(0xFFB45309))),
                  ),
                if (l.method == 'saldo_favor')
                  Text('Se descuenta al instante del saldo a favor del cliente.', style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
                const SizedBox(height: 6),
                if (l.photos.isNotEmpty)
                Row(
                  children: [
                    for (final u in l.photos)
                      InkWell(
                        onTap: () => showProductGallery(context, name: m.label, urls: l.photos, initialIndex: l.photos.indexOf(u)),
                        child: Container(
                          margin: const EdgeInsets.only(right: 6),
                          width: 46,
                          height: 46,
                          decoration: BoxDecoration(borderRadius: BorderRadius.circular(8), border: Border.all(color: cs.outlineVariant)),
                          clipBehavior: Clip.antiAlias,
                          child: Image.network(u, fit: BoxFit.cover, errorBuilder: (_, __, ___) => const Icon(Icons.image_outlined)),
                        ),
                      ),
                    Text('${l.photos.length} foto${l.photos.length == 1 ? '' : 's'}', style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
                  ],
                ),
                if (l.hasDifference)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text('Con diferencia: el comprobante dice ${fmtMoney(l.detectedAmount!, l.currency)}. Oficina deberá autorizarlo.',
                        style: TextStyle(fontSize: 12, color: cs.error, fontWeight: FontWeight.w700)),
                  ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Editar monto o fotos',
            icon: Icon(Icons.edit_outlined, color: cs.primary),
            onPressed: _saving ? null : () => _editLine(i),
          ),
          IconButton(
            tooltip: 'Quitar este pago',
            icon: Icon(Icons.delete_outline_rounded, color: cs.error),
            onPressed: _saving ? null : () {
              setState(() => _lines.removeAt(i));
              _saveDraft();
            },
          ),
        ],
      ),
          ),
        ),
      ),
    );
  }
}

/// Diálogo para agregar un pago: método, moneda, monto y fotos (de 1 a 3).
class _AddPaymentDialog extends StatefulWidget {
  final CobranzaRates rates;
  final double maxUsd;
  final double balance; // saldo de la factura (o de las facturas) que se está cobrando
  final double credit;
  final bool multi;
  final CobranzaDraftLine? initial; // si viene, se edita ese pago (monto, fotos, referencia)
  final List<PaymentMethodCfg> cfgMethods; // métodos activos configurados en Bancos (vacío = los de siempre)
  const _AddPaymentDialog({required this.rates, required this.maxUsd, this.balance = 0, this.credit = 0, this.multi = false, this.initial, this.cfgMethods = const []});

  @override
  State<_AddPaymentDialog> createState() => _AddPaymentDialogState();
}

class _AddPaymentDialogState extends State<_AddPaymentDialog> {
  CobranzaMethod _method = kCobranzaMethods.first;
  late String _currency = _method.currencies.first;
  final _amountCtrl = TextEditingController();
  final _rateCtrl = TextEditingController(); // tasa a la que se recibió (vacío = la del día)
  final _commCtrl = TextEditingController(); // comisión que cobra el banco al recibir un Pago móvil (Bs)
  CobranzaDraftLine? _kept; // datos del comprobante ya leído del pago que se edita (mientras no se cambien sus fotos)
  int? _accountId; // cuenta destino elegida (Zelle – Cuenta 1, etc.)

  /// Métodos que se ofrecen: los configurados en Bancos (activos) + saldo a favor; si no hay configuración, los de siempre.
  List<CobranzaMethod> get _methods => widget.cfgMethods.isEmpty
      ? kCobranzaMethods
      : [for (final m in widget.cfgMethods) m.toCobranzaMethod(), kCobranzaMethods.firstWhere((m) => m.key == 'saldo_favor')];

  /// Método que corresponde a una clave base (cuando la lectura del comprobante propone cambiar de método).
  CobranzaMethod _methodForBase(String key) => _methods.firstWhere((m) => m.key == key, orElse: () => methodByKey(key));

  String _mid(CobranzaMethod m) => '${m.key}#${m.id ?? 0}';

  List<PaymentAccountCfg> get _accounts =>
      _method.id == null ? const [] : (widget.cfgMethods.where((m) => m.id == _method.id).firstOrNull?.registrableAccounts ?? const []);

  /// Con una sola cuenta activa se elige sola; con varias hay que elegir a cuál se pagó.
  void _autoAccount() => _accountId = _accounts.length == 1 ? _accounts.first.id : null;

  @override
  void initState() {
    super.initState();
    final c = widget.initial;
    if (c == null && widget.cfgMethods.isNotEmpty) {
      _method = _methods.first;
      _currency = _method.currencies.first;
      _autoAccount();
    }
    if (c != null) {
      _method = _methods.where((m) => c.methodId != null ? m.id == c.methodId : m.key == c.method).firstOrNull ?? methodByKey(c.method);
      _accountId = c.accountId;
      _currency = c.currency;
      _amountCtrl.text = c.amount == c.amount.roundToDouble() ? c.amount.toStringAsFixed(0) : c.amount.toString();
      _photos.addAll(c.photos);
      _hashes.addAll(c.photoHashes);
      _refCtrl.text = c.reference ?? '';
      _senderCtrl.text = c.senderName ?? '';
      _kept = c;
    }
  }
  final List<String> _photos = [];
  final List<Uint8List> _thumbs = []; // las fotos tal como se eligieron: se ven al instante, sin depender de la red
  final List<String> _hashes = [];
  String? _autoMethod; // método que se cambió solo al detectar el comprobante
  bool _flashMethod = false; // el selector de método parpadea en verde un par de segundos cuando cambia solo
  Timer? _flashTimer;
  final _refCtrl = TextEditingController();
  ReceiptReading? _reading;
  bool _readingBusy = false;
  String? _proofError; // comprobante repetido
  bool _acceptDiff = false;
  bool _uploading = false;
  bool _showRaw = false; // muestra el texto que leyó el OCR
  bool _checking = false;

  /// Lo que dice el comprobante (Bs, USDT, \$) no corresponde al método elegido.
  /// Devuelve el aviso y el método que correspondería, o null si todo coincide.
  ({String text, String suggest})? get _kindMismatch {
    final cur = _reading?.currency;
    if (!_digital || cur == null) return null;
    switch (_method.key) {
      case 'zelle':
        if (cur == 'VES') return (text: 'Este comprobante está en bolívares (Bs), pero elegiste Zelle.', suggest: 'transferencia_ves');
        if (cur == 'USDT') return (text: 'Este comprobante dice USDT, pero elegiste Zelle.', suggest: 'binance_pay');
        return null;
      case 'binance_pay':
        if (cur == 'VES') return (text: 'Este comprobante está en bolívares (Bs), pero elegiste Binance Pay.', suggest: 'transferencia_ves');
        return null;
      case 'bancolombia':
        if (cur == 'VES') return (text: 'Este comprobante está en bolívares (Bs), pero elegiste Bancolombia.', suggest: 'transferencia_ves');
        if (cur == 'USDT') return (text: 'Este comprobante dice USDT, pero elegiste Bancolombia.', suggest: 'binance_pay');
        return null;
      case 'transferencia_ves':
        if (cur == 'USDT') return (text: 'Este comprobante dice USDT, pero elegiste Transferencia en Bs.', suggest: 'binance_pay');
        if (cur == 'USD') return (text: 'Este comprobante está en dólares (\$), pero elegiste Transferencia en Bs.', suggest: 'zelle');
        return null;
      default:
        return null;
    }
  }

  /// Cambia al método que corresponde al comprobante y completa el monto leído si falta.
  void _switchMethod(String key) {
    final m = _methodForBase(key);
    setState(() {
      _method = m;
      _autoAccount();
      _currency = m.currencies.first;
      _acceptDiff = false;
      final r = _reading;
      if (r?.amount != null && _amountCtrl.text.trim().isEmpty && _currency != 'COP') {
        _amountCtrl.text = r!.amount!.toStringAsFixed(2);
      }
      if (_isZelle && r?.sender != null && _senderCtrl.text.trim().isEmpty) _senderCtrl.text = r!.sender!;
    });
  }

  /// Elige el método de pago. Las fotos ya cargadas se conservan.
  void _selectMethod(CobranzaMethod m, {bool auto = false}) => setState(() {
        _method = m;
        _autoAccount();
        _autoMethod = auto ? m.key : null;
        _acceptDiff = false;
        if (!m.currencies.contains(_currency) || auto) _currency = m.currencies.first;
        if (auto) _blinkMethod();
      });

  /// Parpadeo verde del selector de método (3 destellos): así se nota que el método cambió solo, sin textos de más.
  void _blinkMethod() {
    _flashTimer?.cancel();
    var ticks = 0;
    _flashMethod = true;
    _flashTimer = Timer.periodic(const Duration(milliseconds: 420), (t) {
      ticks++;
      if (!mounted || ticks >= 6) {
        t.cancel();
        if (mounted) setState(() => _flashMethod = false);
        return;
      }
      setState(() => _flashMethod = ticks.isEven);
    });
  }

  bool get _isCredit => _method.key == 'saldo_favor';
  bool get _digital => !_method.cash && !_isCredit;
  bool get _isZelle => _method.key == 'zelle';
  final _senderCtrl = TextEditingController();

  /// Monto leído del comprobante, si es comparable con la moneda del pago.
  double? get _detected {
    final r = _reading;
    if (r == null && _kept?.detectedAmount != null && _digital) return _kept!.detectedAmount; // lectura previa del pago que se edita
    if (r == null || r.amount == null) return null;
    if (_method.key == 'bancolombia') return r.currency == 'VES' || r.currency == 'USDT' ? null : r.amount; // el "$" son pesos
    if (_currency == 'COP') return null;
    final rc = r.currency == 'USDT' ? 'USD' : r.currency;
    if (rc != null && rc != _currency) return null;
    return r.amount;
  }

  bool _destAck = false; // la persona confirmó que el destino del comprobante es correcto

  /// A quién muestra el comprobante que se pagó, comparado con las cuentas de Diservenca de este método.
  DestinationCheck get _dest {
    final raw = _reading?.rawText ?? '';
    if (!_digital || raw.isEmpty || _accounts.isEmpty) return const DestinationCheck();
    return checkDestination(raw, [
      for (final a in _accounts) (id: a.id, keys: [if ((a.detail ?? '').isNotEmpty) a.detail!]),
    ]);
  }

  bool get _destBlocked => _dest.mismatch && !_destAck;

  /// El comprobante dice menos de lo cobrado: no se acepta.
  bool get _shortfall => _digital && _detected != null && _amount > 0 && _detected! < _amount - 0.009;

  /// El comprobante dice más de lo cobrado: se acepta solo si Oficina lo autoriza.
  bool get _excess => _digital && _detected != null && _amount > 0 && _detected! > _amount + 0.009;

  void _resetProof() {
    _kept = null;
    _photos.clear();
    _thumbs.clear();
    _autoMethod = null;
    _hashes.clear();
    _senderCtrl.clear();
    _reading = null;
    _readingBusy = false;
    _proofError = null;
    _acceptDiff = false;
    _destAck = false;
    _refCtrl.clear();
  }

  @override
  void dispose() {
    _flashTimer?.cancel();
    _refCtrl.dispose();
    _senderCtrl.dispose();
    _amountCtrl.dispose();
    _rateCtrl.dispose();
    _commCtrl.dispose();
    super.dispose();
  }

  double get _amount => double.tryParse(_amountCtrl.text.trim().replaceAll(',', '.')) ?? 0;
  /// Solo administradores y quien tenga el permiso «cobranza_tasa» pueden registrar el pago con otra tasa (el servidor también lo exige).
  bool get _canEditRate => !RoleSession.active || RoleSession.role == 'admin' || (DashboardAccess.allowed?.contains('cobranza_tasa') ?? false);
  double? get _dayRate => widget.rates.rateFor(_currency);
  double? get _customRate {
    if (!_canEditRate || _currency == 'USD') return null;
    final v = double.tryParse(_rateCtrl.text.trim().replaceAll(',', '.'));
    return (v == null || v <= 0) ? null : v;
  }

  PaymentAccountCfg? get _selAccount => _accounts.where((a) => a.id == _accountId).firstOrNull;

  /// La comisión del banco aplica a cualquier pago en bolívares por transferencia o Pago móvil (p. ej. transferencias de otros bancos).
  // El vendedor no debe ver ni escribir la comisión del banco (solo Cobranza/administrador).
  bool get _showCommission => _currency == 'VES' && _method.key == 'transferencia_ves' && RoleSession.role != 'vendedor';
  double get _commission => !_showCommission ? 0 : (double.tryParse(_commCtrl.text.trim().replaceAll(',', '.')) ?? 0).clamp(0, double.infinity).toDouble();

  /// Hay una tasa escrita que no es la del día.
  bool get _isCustomRate => _customRate != null && (_dayRate == null || (_customRate! - _dayRate!).abs() > 0.0001);
  double? get _rate => _isCustomRate ? _customRate : _dayRate;
  double get _usdValue => _rate == null || _rate! <= 0 ? 0 : (_amount / _rate! * 100).round() / 100;

  /// Muestra la foto adjunta en grande (se puede acercar con los dedos o la rueda del mouse).
  void _previewPhoto(int i) {
    if (i >= _thumbs.length) {
      // foto que ya estaba subida (pago que se edita): se abre desde su enlace
      if (i < _photos.length) showProductGallery(context, name: 'Comprobante', urls: _photos, initialIndex: i);
      return;
    }
    showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        clipBehavior: Clip.antiAlias,
        child: Stack(
          children: [
            InteractiveViewer(maxScale: 5, child: Image.memory(_thumbs[i], fit: BoxFit.contain)),
            Positioned(
              top: 6,
              right: 6,
              child: IconButton.filled(
                onPressed: () => Navigator.pop(ctx),
                icon: const Icon(Icons.close_rounded),
                style: IconButton.styleFrom(backgroundColor: Colors.black54, foregroundColor: Colors.white),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _addPhoto(ImageSource source) async {
    if (_photos.length >= 3) return;
    final file = await pickImageSafe(source: source, imageQuality: 70, maxWidth: 1600);
    if (file == null) return;
    final bytes = await file.readAsBytes();
    final hash = imageHash(bytes);
    if (_digital) {
      // la misma imagen no se puede usar dos veces
      String? dup = _hashes.contains(hash) ? 'Esa imagen ya está en este pago. Carga otro comprobante.' : null;
      if (dup == null) {
        try {
          dup = await SupabaseService.checkCobranzaProof(_method.key, null, [hash]);
        } catch (_) {}
      }
      if (!mounted) return;
      if (dup != null) {
        setState(() => _proofError = dup);
        return;
      }
    }
    setState(() {
      _uploading = true;
      _proofError = null;
    });
    final url = await SupabaseService.uploadCobranzaPhoto(file, offlineOk: true); // sin internet queda guardada en el teléfono
    if (!mounted) return;
    setState(() {
      _uploading = false;
      if (url != null) {
        _photos.add(url);
        _thumbs.add(bytes);
        _hashes.add(hash);
      }
    });
    if (url == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No se pudo subir la foto. Intenta de nuevo.')));
      return;
    }
    // se lee la primera foto aunque esté elegido "Efectivo": si es un comprobante, se detecta el método solo
    if (!_isCredit && _reading == null && !_readingBusy) _readProof(bytes);
  }

  /// Lee método, monto, fecha y referencia del comprobante y los pone en el formulario.
  Future<void> _readProof(Uint8List bytes) async {
    setState(() => _readingBusy = true);
    final r = await readReceiptImage(bytes);
    if (!mounted) return;
    var switched = false;
    setState(() {
      _reading = r;
      _readingBusy = false;
      // el comprobante dice de qué método es (Zelle, Binance, Bs o Bancolombia): se elige solo
      final det = r.method;
      if (det != null && det != _method.key && !_isCredit) {
        _selectMethod(_methodForBase(det), auto: true);
        switched = true;
      }
      final rcur = r.currency == 'USDT' ? 'USD' : r.currency;
      final okCurrency = rcur == null || rcur == _currency;
      if (r.amount != null && okCurrency && _currency != 'COP' && _amountCtrl.text.trim().isEmpty) {
        _amountCtrl.text = r.amount!.toStringAsFixed(2);
      }
      if (r.amount != null && _method.key == 'bancolombia' && r.currency != 'VES' && r.currency != 'USDT' && _amountCtrl.text.trim().isEmpty) {
        _amountCtrl.text = r.amount!.toStringAsFixed(0); // pesos, sin decimales
      }
      if (_digital && r.reference != null && _refCtrl.text.trim().isEmpty) _refCtrl.text = r.reference!;
      if (_isZelle && r.sender != null && _senderCtrl.text.trim().isEmpty) _senderCtrl.text = r.sender!;
      // cuenta destino: si el comprobante muestra a quién se pagó (correo o ID) y coincide EXACTO con una cuenta configurada, se elige sola
      _destAck = false;
      if (_digital && _accountId == null && _accounts.length > 1) {
        final d = _dest;
        _accountId = d.matchedId ??
            (d.mismatch
                ? null
                : inferDestinationByName(r.rawText ?? '', [for (final a in _accounts) (id: a.id, label: a.label, detail: a.detail ?? '')]));
      }
    });
    if (!_digital) return;
    try {
      // si el método cambió solo, la imagen aún no se había revisado contra comprobantes repetidos
      final ref = _refCtrl.text.trim();
      final dup = await SupabaseService.checkCobranzaProof(_method.key, ref.isEmpty ? null : ref, switched ? _hashes : const []);
      if (mounted && dup != null) setState(() => _proofError = dup);
    } catch (_) {}
  }

  Future<void> _submit() async {
    if (_digital) {
      final ref = _refCtrl.text.trim();
      if (ref.length < 4 || (_isZelle && _senderCtrl.text.trim().length < 3)) return;
      setState(() => _checking = true);
      String? dup;
      try {
        dup = await SupabaseService.checkCobranzaProof(_method.key, ref.isEmpty ? null : ref, _hashes);
      } catch (_) {}
      if (!mounted) return;
      setState(() => _checking = false);
      if (dup != null) {
        setState(() => _proofError = dup);
        return;
      }
    }
    if (!mounted) return;
    if (_commission > 0 && _commission >= _amount) {
      setState(() => _proofError = 'La comisión del banco no puede ser igual o mayor que el pago.');
      return;
    }
    Navigator.pop(
      context,
      CobranzaDraftLine(
        method: _method.key,
        currency: _currency,
        amount: _amount,
        photos: List.of(_photos),
        reference: _digital && _refCtrl.text.trim().isNotEmpty ? _refCtrl.text.trim() : null,
        proofDate: _digital ? (_reading?.date ?? _kept?.proofDate) : null,
        detectedAmount: _digital ? _detected : null,
        photoHashes: _digital ? List.of(_hashes) : const [],
        senderName: _isZelle ? _senderCtrl.text.trim() : null,
        detectedCurrency: _digital ? (_reading?.currency ?? _kept?.detectedCurrency) : null,
        methodId: _method.id,
        methodName: _method.id != null ? _method.label : null,
        accountId: _method.cash || _isCredit ? null : _accountId,
        accountLabel: _method.cash || _isCredit ? null : _accounts.where((a) => a.id == _accountId).firstOrNull?.label,
        rate: _isCustomRate ? _customRate : null,
        commission: _commission > 0 ? _commission : null,
      ),
    );
  }

  /// Quién envía (Zelle) y referencia: obligatorias en pagos digitales, con o sin foto del comprobante.
  /// Pega lo copiado en el portapapeles dentro del campo (en el celular el menú de pegar queda tapado por el teclado).
  Future<void> _pasteInto(TextEditingController c) async {
    final t = (await readClipboardOrAsk(context, maxLines: 2)).trim();
    if (!mounted) return;
    if (t.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No hay nada copiado para pegar.')));
      return;
    }
    setState(() {
      final shown = identical(c, _refCtrl) ? t.toUpperCase() : t; // la referencia siempre en mayúsculas
      c.text = shown;
      c.selection = TextSelection.collapsed(offset: shown.length);
      _proofError = null;
    });
  }

  List<Widget> _refFields(ColorScheme cs) {
    return [
        if (_isZelle) ...[
          const SizedBox(height: 10),
          TextField(
            controller: _senderCtrl,
            textCapitalization: TextCapitalization.words,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: 'Quién envía *',
              helperText: 'Nombre del titular que hizo el Zelle.',
              border: const OutlineInputBorder(),
              isDense: true,
              suffixIcon: TextButton.icon(onPressed: () => _pasteInto(_senderCtrl), icon: const Icon(Icons.content_paste_rounded, size: 18), label: const Text('Pegar'), style: TextButton.styleFrom(visualDensity: VisualDensity.compact, padding: const EdgeInsets.symmetric(horizontal: 8))),
            ),
          ),
        ],
        const SizedBox(height: 10),
        TextField(
          controller: _refCtrl,
          textCapitalization: TextCapitalization.characters,
          inputFormatters: const [UpperCaseTextFormatter()],
          onChanged: (_) => setState(() => _proofError = null),
          decoration: InputDecoration(
            labelText: 'Referencia *',
            helperText: _reading != null && _reading!.reference == null
                ? 'No se pudo leer. Escríbela (confirmación, memo, id o referencia). Si tu banco no da ninguna, escribe una que identifique el pago.'
                : null,
            helperMaxLines: 3,
            border: const OutlineInputBorder(),
            isDense: true,
            suffixIcon: TextButton.icon(onPressed: () => _pasteInto(_refCtrl), icon: const Icon(Icons.content_paste_rounded, size: 18), label: const Text('Pegar'), style: TextButton.styleFrom(visualDensity: VisualDensity.compact, padding: const EdgeInsets.symmetric(horizontal: 8))),
          ),
        ),
        // si no se encontró la referencia o quién envía, se puede ver el texto que sí leyó el OCR (sirve para entender qué falló)
        if (_reading != null && (_reading!.reference == null || (_isZelle && _reading!.sender == null)) && (_reading!.rawText ?? '').trim().isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              TextButton.icon(
                onPressed: () => setState(() => _showRaw = !_showRaw),
                icon: Icon(_showRaw ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: 18),
                label: Text(_showRaw ? 'Ocultar el texto leído' : 'Ver el texto que se leyó'),
              ),
              if (_showRaw)
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(color: cs.surfaceContainerHighest.withAlpha(120), borderRadius: BorderRadius.circular(8)),
                  child: SelectableText(_reading!.rawText!.trim(), style: const TextStyle(fontSize: 11.5, height: 1.35)),
                ),
            ]),
          ),
    ];
  }

  /// Lectura del comprobante y avisos (solo pagos digitales).
  List<Widget> _proofSection(ColorScheme cs) {
    if (_photos.isEmpty && _proofError == null) return const [];
    Widget box(Color color, IconData icon, String text, {Widget? extra}) => Container(
          width: double.infinity,
          margin: const EdgeInsets.only(top: 10),
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(color: color.withAlpha(28), borderRadius: BorderRadius.circular(10), border: Border.all(color: color.withAlpha(120))),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Icon(icon, size: 18, color: color),
                const SizedBox(width: 8),
                Expanded(child: Text(text, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600))),
              ]),
              if (extra != null) extra,
            ],
          ),
        );
    final r = _reading;
    final det = _detected;
    return [
      if (_readingBusy)
        Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Row(children: [
            const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
            const SizedBox(width: 10),
            Text('Leyendo el comprobante…', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
          ]),
        )
      else if (r != null && r.foundAnything)
        box(
          const Color(0xFF0E7C66),
          Icons.document_scanner_outlined,
          'Detectado en el comprobante: ${[
            if (r.method != null) methodByKey(r.method!).label,
            if (r.amount != null) fmtMoney(r.amount!, r.currency ?? _currency),
            if (r.date != null) DateFormat('dd/MM/yyyy').format(r.date!),
            if (r.reference != null) 'Ref. ${r.reference}',
          ].join(' · ')}',
        )
      else if (r != null)
        box(
          Colors.orange.shade800,
          Icons.info_outline_rounded,
          r.ocrRan
              ? 'No se encontró el monto en la imagen. Oficina revisará el comprobante a mano.'
              : 'No se pudo leer el comprobante automáticamente. Oficina lo revisará a mano.',
        ),
      if (_proofError != null) box(cs.error, Icons.block_rounded, _proofError!),
      if (_dest.mismatch)
        box(
          cs.error,
          Icons.report_gmailerrorred_rounded,
          'Posible cuenta equivocada: el comprobante muestra que el pago fue enviado a "${_dest.read}", y esa NO es ninguna de las cuentas de Diservenca. Si es así, el dinero no llegó.',
          extra: CheckboxListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: _destAck,
            onChanged: (v) => setState(() => _destAck = v ?? false),
            title: const Text('Lo revisé: el destino es correcto (el lector pudo equivocarse)', style: TextStyle(fontSize: 12)),
          ),
        ),
      if (_kindMismatch != null)
        box(
          cs.error,
          Icons.sync_problem_rounded,
          _kindMismatch!.text,
          extra: Padding(
            padding: const EdgeInsets.only(top: 6),
            child: FilledButton.tonal(
              onPressed: () => _switchMethod(_kindMismatch!.suggest),
              child: Text('Cambiar a ${methodByKey(_kindMismatch!.suggest).label}'),
            ),
          ),
        ),
      if (_shortfall && det != null)
        box(
          cs.error,
          Icons.warning_amber_rounded,
          'El comprobante dice ${fmtMoney(det, _currency)} y estás cobrando ${fmtMoney(_amount, _currency)}. '
          'Un comprobante por menos de lo cobrado no se acepta: carga otro comprobante o corrige el monto.',
        ),
      if (_excess && det != null)
        box(
          Colors.orange.shade800,
          Icons.info_outline_rounded,
          'El comprobante dice ${fmtMoney(det, _currency)}, más de lo que estás cobrando (${fmtMoney(_amount, _currency)}). '
          'Puedes registrarlo, pero Oficina deberá autorizar la diferencia.',
          extra: CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            controlAffinity: ListTileControlAffinity.leading,
            value: _acceptDiff,
            onChanged: (v) => setState(() => _acceptDiff = v ?? false),
            title: const Text('Registrarlo igual: Oficina autorizará la diferencia', style: TextStyle(fontSize: 12)),
          ),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final noRate = _rate == null || _rate! <= 0;
    final photoLabel = _method.cash ? 'Foto de los billetes' : 'Comprobante del pago';
    final refOk = !_digital || _refCtrl.text.trim().length >= 4;
    final senderOk = !_isZelle || _senderCtrl.text.trim().length >= 3;
    final creditOk = !_isCredit || (_amount <= widget.credit + 0.005);
    final accountOk = _method.cash || _isCredit || _accounts.isEmpty || _accountId != null;
    // comprobante obligatorio en pagos digitales (si no se puede leer, igual pasa) y foto de los billetes obligatoria en efectivo para el vendedor
    final photoOk = !_digital || _photos.isNotEmpty;
    final cashPhotoRequired = _method.cash && !_isCredit && RoleSession.role == 'vendedor';
    final photoOk2 = photoOk && (!cashPhotoRequired || _photos.isNotEmpty);
    final canAdd = _amount > 0 && !noRate && !_uploading && !_readingBusy && !_checking && photoOk2 &&
        _proofError == null && _kindMismatch == null && !_destBlocked && !_shortfall && (!_excess || _acceptDiff) && refOk && senderOk && creditOk && accountOk;
    final titleRow = Row(children: [
        Expanded(child: Text(widget.initial == null ? 'Agregar pago' : 'Editar pago')),
        // solo el saldo (lo que falta por cobrar), sin título
        if (widget.balance > 0.005)
          Text(fmtMoney(widget.maxUsd, 'USD'), style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: Theme.of(context).colorScheme.primary)),
      ]);
    final bodyColumn = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
              // celular: una sola lista desplegable (los botones se apilaban y quedaban desordenados)
              AnimatedContainer(
                duration: const Duration(milliseconds: 260),
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  color: _flashMethod ? const Color(0xFF10B981).withAlpha(45) : Colors.transparent,
                  border: Border.all(color: _flashMethod ? const Color(0xFF10B981) : Colors.transparent, width: 2.5),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: MediaQuery.of(context).size.width < 700
                    ? DropdownButtonFormField<String>(
                  key: ValueKey(_mid(_method)),
                  initialValue: _mid(_method),
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Método de pago', border: OutlineInputBorder(), isDense: true),
                  items: [
                    for (final m in _methods)
                      if (m.key != 'saldo_favor' || widget.credit > 0.004)
                        DropdownMenuItem(
                          value: _mid(m),
                          child: Row(children: [MethodIcon(m.key, m.icon, size: 18), const SizedBox(width: 10), Flexible(child: Text(m.label, overflow: TextOverflow.ellipsis))]),
                        ),
                  ],
                  onChanged: (k) {
                    final m = _methods.where((x) => _mid(x) == k).firstOrNull;
                    if (m != null) _selectMethod(m);
                  },
                )
                    : Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final m in _methods)
                      if (m.key != 'saldo_favor' || widget.credit > 0.004)
                        ChoiceChip(
                          avatar: MethodIcon(m.key, m.icon, size: 16),
                          label: Text(m.label),
                          selected: _mid(_method) == _mid(m),
                          onSelected: (_) => _selectMethod(m),
                        ),
                  ],
                ),
              ),
              if (!_method.cash && !_isCredit && _accounts.isNotEmpty) ...[
                const SizedBox(height: 12),
                DropdownButtonFormField<int>(
                  key: ValueKey('cta${_method.id}$_accountId'),
                  initialValue: _accountId,
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: _accounts.length > 1 ? 'Cuenta destino *' : 'Cuenta destino',
                    helperText: _accounts.length > 1 ? 'Elige a cuál cuenta se transfirió' : null,
                    border: const OutlineInputBorder(),
                    isDense: true,
                  ),
                  items: [
                    for (final a in _accounts)
                      DropdownMenuItem(
                        value: a.id,
                        child: Row(children: [
                          if ((a.bank ?? '').isNotEmpty) ...[
                            // icono distinto: teléfono para Pago móvil, banco para la cuenta
                            Icon(a.isPagoMovil ? Icons.phone_android_rounded : Icons.account_balance_rounded, size: 18, color: a.isPagoMovil ? const Color(0xFF7C3AED) : const Color(0xFF2563EB)),
                            const SizedBox(width: 8),
                          ],
                          Expanded(child: Text(a.cobroLabel, overflow: TextOverflow.ellipsis)),
                        ]),
                      ),
                  ],
                  onChanged: (v) => setState(() => _accountId = v),
                ),
                // datos de la cuenta, para copiar cada uno (a veces el cliente los pide para pagar)
                if (_accounts.where((a) => a.id == _accountId).firstOrNull case final acc? when acc.copyItems.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Wrap(spacing: 6, runSpacing: 2, crossAxisAlignment: WrapCrossAlignment.center, children: [
                      for (final it in acc.copyItems)
                        ActionChip(
                          visualDensity: VisualDensity.compact,
                          avatar: const Icon(Icons.copy_rounded, size: 14),
                          label: Text(it.show, style: const TextStyle(fontSize: 12)),
                          tooltip: 'Copiar ${it.label.toLowerCase()}',
                          onPressed: () {
                            Clipboard.setData(ClipboardData(text: it.copy));
                            ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('${it.label} copiado: ${it.copy}'), duration: const Duration(seconds: 2)));
                          },
                        ),
                      if (acc.copyItems.length > 1)
                        TextButton.icon(
                          style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                          onPressed: () {
                            Clipboard.setData(ClipboardData(text: acc.copyAll));
                            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Datos de la cuenta copiados'), duration: Duration(seconds: 2)));
                          },
                          icon: const Icon(Icons.copy_all_rounded, size: 16),
                          label: const Text('Copiar todo'),
                        ),
                    ]),
                  ),
              ],
              const SizedBox(height: 12),
              if (_method.currencies.length > 1)
                SegmentedButton<String>(
                  segments: [for (final c in _method.currencies) ButtonSegment(value: c, label: Text(c == 'USD' ? 'Dólares' : (c == 'COP' ? 'Pesos' : 'Bolívares')))],
                  selected: {_currency},
                  onSelectionChanged: (s) => setState(() {
                    _currency = s.first;
                    _rateCtrl.clear(); // la tasa de pesos y la de bolívares no se parecen
                  }),
                ),
              if (_method.currencies.length > 1) const SizedBox(height: 12),
              TextField(
                controller: _amountCtrl,
                autofocus: true,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  labelText: 'Monto recibido en ${_currency == 'USD' ? 'dólares' : (_currency == 'COP' ? 'pesos' : 'bolívares')}',
                  prefixText: _currency == 'USD' ? '\$ ' : (_currency == 'VES' ? 'Bs ' : ''),
                  suffixText: _currency == 'COP' ? 'COP' : null,
                  border: const OutlineInputBorder(),
                ),
              ),
              if (_showCommission) ...[
                const SizedBox(height: 10),
                TextField(
                  controller: _commCtrl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(
                    labelText: 'Comisión que cobra el banco (Bs, opcional)',
                    prefixText: 'Bs ',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                ),
                if (_commission > 0)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      _commission >= _amount
                          ? 'La comisión no puede ser igual o mayor que el pago.'
                          : 'El pago cuenta completo (Bs ${_usd.format(_amount)}); a la cuenta llegan Bs ${_usd.format(_amount - _commission)}.',
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: _commission >= _amount ? Theme.of(context).colorScheme.error : const Color(0xFFB45309)),
                    ),
                  ),
              ],
              if (_currency != 'USD' && _canEditRate) ...[
                const SizedBox(height: 10),
                Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Expanded(
                    child: TextField(
                      controller: _rateCtrl,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      onChanged: (_) => setState(() {}),
                      decoration: InputDecoration(
                        labelText: 'Tasa en que se recibió (${_currency == 'COP' ? 'pesos' : 'Bs'} por dólar)',
                        hintText: _dayRate == null ? 'Escribe la tasa' : 'Tasa del día: ${_usd.format(_dayRate)}',
                        isDense: true,
                        border: const OutlineInputBorder(),
                      ),
                    ),
                  ),
                  if (_rateCtrl.text.trim().isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(left: 6),
                      child: TextButton(onPressed: () => setState(_rateCtrl.clear), child: const Text('Usar la del día')),
                    ),
                ]),
                if (_isCustomRate)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      'Se registrará con la tasa ${_usd.format(_customRate)}${_dayRate == null ? '' : ' (la del día es ${_usd.format(_dayRate)})'}.',
                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Color(0xFFB45309)),
                    ),
                  ),
              ],
              const SizedBox(height: 6),
              if (noRate)
                Text('No hay tasa de cambio para ${_currency == 'COP' ? 'pesos' : 'bolívares'}. Avisa a Oficina.', style: TextStyle(color: cs.error, fontSize: 12.5))
              else if (_currency != 'USD' && _amount > 0)
                Text('Equivale a ${fmtMoney(_usdValue, 'USD')}  (tasa ${_usd.format(_rate)})',
                    style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800))
              else if (_currency != 'USD')
                Text('Tasa: ${_usd.format(_rate)} por dólar', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
              if (_isCredit)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    _amount > widget.credit + 0.005
                        ? 'El saldo a favor disponible es ${fmtMoney(widget.credit, 'USD')}.'
                        : 'Saldo a favor disponible: ${fmtMoney(widget.credit, 'USD')}. Se descuenta del pedido al instante, sin comprobante.',
                    style: TextStyle(color: _amount > widget.credit + 0.005 ? cs.error : cs.onSurfaceVariant, fontSize: 12.5, fontWeight: FontWeight.w700),
                  ),
                ),
              if (!_isCredit) ...[
              const SizedBox(height: 14),
              Text('$photoLabel (${_digital || cashPhotoRequired ? 'obligatoria' : 'opcional'}, hasta 3 fotos)', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (var i = 0; i < _photos.length; i++)
                    Stack(
                      children: [
                        Container(
                          width: 70,
                          height: 70,
                          decoration: BoxDecoration(borderRadius: BorderRadius.circular(10), border: Border.all(color: cs.outlineVariant)),
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                            onTap: () => _previewPhoto(i),
                            child: i < _thumbs.length
                                ? Image.memory(_thumbs[i], fit: BoxFit.cover)
                                : Image.network(_photos[i], fit: BoxFit.cover, errorBuilder: (_, __, ___) => const Icon(Icons.image_outlined)),
                          ),
                        ),
                        Positioned(
                          right: 0,
                          top: 0,
                          child: InkWell(
                            onTap: () => setState(() {
                              _photos.removeAt(i);
                              if (i < _thumbs.length) _thumbs.removeAt(i);
                              if (i < _hashes.length) _hashes.removeAt(i);
                              if (_photos.isEmpty) {
                                // sin foto ya no hay lectura; lo que se escribió (referencia, quién envía) se conserva
                                _kept = null;
                                _reading = null;
                                _readingBusy = false;
                                _proofError = null;
                                _autoMethod = null;
                                _acceptDiff = false;
                                _destAck = false;
                              }
                            }),
                            child: Container(
                              decoration: const BoxDecoration(color: Colors.black54, shape: BoxShape.circle),
                              child: const Icon(Icons.close_rounded, size: 16, color: Colors.white),
                            ),
                          ),
                        ),
                      ],
                    ),
                  if (_uploading)
                    const SizedBox(width: 70, height: 70, child: Center(child: CircularProgressIndicator(strokeWidth: 2))),
                ],
              ),
              // aviso claro de que ya hay comprobante adjunto
              if (_photos.isNotEmpty || _uploading)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Row(children: [
                    Icon(_uploading ? Icons.cloud_upload_outlined : Icons.check_circle_rounded, size: 18, color: const Color(0xFF16A34A)),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        _uploading ? 'Subiendo la foto…' : (_photos.length == 1 ? 'Comprobante adjunto' : '${_photos.length} fotos adjuntas'),
                        style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: Color(0xFF16A34A)),
                      ),
                    ),
                    if (_photos.isNotEmpty)
                      TextButton.icon(
                        onPressed: () => _previewPhoto(0),
                        icon: const Icon(Icons.visibility_outlined, size: 18),
                        label: const Text('Ver comprobante'),
                        style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                      ),
                  ]),
                ),
              if (_photos.length < 3) ...[
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  children: [
                    OutlinedButton.icon(
                      onPressed: _uploading ? null : () => _addPhoto(ImageSource.camera),
                      icon: const Icon(Icons.photo_camera_outlined, size: 18),
                      label: const Text('Tomar foto'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _uploading ? null : () => _addPhoto(ImageSource.gallery),
                      icon: const Icon(Icons.photo_library_outlined, size: 18),
                      label: const Text('Galería'),
                    ),
                  ],
                ),
              ],
              ],
              if (_digital) ...[
                ..._proofSection(cs),
                ..._refFields(cs),
              ],
      ],
    );
    final cancelBtn = TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancelar'));
    final addBtn = FilledButton(
          onPressed: canAdd ? _submit : null,
          child: _checking ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : Text(widget.initial == null ? 'Agregar' : 'Guardar'),
        );
    // Celular: pantalla completa. Con el teclado abierto un diálogo común se queda con muy poco alto y no deja ver ni escribir
    // la referencia o quién envía; en pantalla completa el formulario se desplaza y los botones quedan sobre el teclado.
    if (MediaQuery.of(context).size.width < 600) {
      return Dialog.fullscreen(
        child: Scaffold(
          appBar: AppBar(
            leading: IconButton(icon: const Icon(Icons.close_rounded), onPressed: () => Navigator.pop(context)),
            title: titleRow,
          ),
          body: SafeArea(
            child: Column(children: [
              Expanded(
                child: SingleChildScrollView(
                  keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                  child: bodyColumn,
                ),
              ),
              Container(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                decoration: const BoxDecoration(border: Border(top: BorderSide(color: Color(0xFFFFD2A8)))),
                child: Row(mainAxisAlignment: MainAxisAlignment.end, children: [cancelBtn, const SizedBox(width: 8), addBtn]),
              ),
            ]),
          ),
        ),
      );
    }
    return AlertDialog(
      alignment: Alignment.topCenter, // el contenido crece hacia abajo sin mover los campos que ya están
      title: titleRow,
      content: SizedBox(width: 460, child: SingleChildScrollView(child: bodyColumn)),
      actions: [cancelBtn, addBtn],
    );
  }
}

/// Buscar un cliente y elegir una o varias de sus facturas pendientes, para agregarlas a un cobro que ya
/// está en marcha (de otro cliente). Paso 1: busca y elige el cliente. Paso 2: marca las facturas.
class _OtherClientInvoicePicker extends StatefulWidget {
  final Set<int> already; // ids de factura que ya están en el cobro (no se pueden volver a agregar)
  const _OtherClientInvoicePicker({required this.already});
  @override
  State<_OtherClientInvoicePicker> createState() => _OtherClientInvoicePickerState();
}

class _OtherClientInvoicePickerState extends State<_OtherClientInvoicePicker> {
  final _searchCtrl = TextEditingController();
  Timer? _debounce;
  bool _searching = false;
  List<({int id, String name, String? rif})> _clients = [];
  ({int id, String name, String? rif})? _client;
  bool _loadingInvoices = false;
  List<CuentaPorCobrar> _invoices = [];
  final Map<int, double> _pending = {};
  final Set<int> _checked = {};

  @override
  void dispose() {
    _debounce?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  void _onSearch(String q) {
    _debounce?.cancel();
    if (q.trim().length < 2) {
      setState(() => _clients = []);
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 350), () async {
      setState(() => _searching = true);
      try {
        final r = await SupabaseService.searchClientsCobranza(q.trim());
        if (mounted) setState(() => _clients = r);
      } catch (_) {}
      if (mounted) setState(() => _searching = false);
    });
  }

  Future<void> _pickClient(({int id, String name, String? rif}) c) async {
    setState(() {
      _client = c;
      _loadingInvoices = true;
      _invoices = [];
      _checked.clear();
      _pending.clear();
    });
    try {
      final all = await SupabaseService.getCuentasPorCobrar();
      final mine = all.where((x) => x.clientId == c.id && x.status != 'pagado' && !widget.already.contains(x.id)).toList()..sort((a, b) => a.issueDate.compareTo(b.issueDate));
      final pagos = await SupabaseService.getRoleCobranzas();
      for (final p in pagos) {
        if (p.status != 'por_confirmar') continue;
        if (p.invoices.isEmpty) {
          _pending[p.cuentaId] = (_pending[p.cuentaId] ?? 0) + p.amountUsd;
        } else {
          for (final i in p.invoices) {
            if (i.cuentaId != null) _pending[i.cuentaId!] = (_pending[i.cuentaId!] ?? 0) + i.usd;
          }
        }
      }
      if (mounted) setState(() => _invoices = mine);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('No se pudo cargar: $e')));
    }
    if (mounted) setState(() => _loadingInvoices = false);
  }

  double _balanceOf(CuentaPorCobrar c) => (c.totalAmount - c.paidAmount - (c.id == null ? 0 : (_pending[c.id!] ?? 0))).clamp(0, double.infinity);

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return AlertDialog(
      title: const Text('Agregar factura de otro cliente'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (_client == null) ...[
              TextField(
                controller: _searchCtrl,
                autofocus: true,
                decoration: InputDecoration(
                  labelText: 'Buscar cliente (nombre o RIF)',
                  border: const OutlineInputBorder(),
                  suffixIcon: _searching ? const Padding(padding: EdgeInsets.all(12), child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))) : const Icon(Icons.search),
                ),
                onChanged: _onSearch,
              ),
              const SizedBox(height: 8),
              if (_clients.isEmpty && _searchCtrl.text.trim().length >= 2 && !_searching) const Padding(padding: EdgeInsets.symmetric(vertical: 12), child: Text('Sin resultados')),
              for (final c in _clients)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(c.name, style: const TextStyle(fontWeight: FontWeight.w700)),
                  subtitle: c.rif == null ? null : Text(c.rif!),
                  onTap: () => _pickClient(c),
                ),
            ] else ...[
              Row(children: [
                Expanded(child: Text(_client!.name, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15))),
                TextButton(
                  onPressed: () => setState(() {
                    _client = null;
                    _invoices = [];
                    _checked.clear();
                  }),
                  child: const Text('Cambiar'),
                ),
              ]),
              const Divider(height: 10),
              if (_loadingInvoices)
                const Padding(padding: EdgeInsets.symmetric(vertical: 20), child: Center(child: CircularProgressIndicator()))
              else if (_invoices.isEmpty)
                const Padding(padding: EdgeInsets.symmetric(vertical: 16), child: Text('Este cliente no tiene facturas pendientes por cobrar'))
              else
                for (final inv in _invoices)
                  CheckboxListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    value: _checked.contains(inv.id),
                    onChanged: (v) => setState(() {
                      if (v == true) {
                        _checked.add(inv.id!);
                      } else {
                        _checked.remove(inv.id);
                      }
                    }),
                    title: Text('Pedido #${inv.saleNumber ?? inv.id}'),
                    subtitle: Text('Saldo ${fmtMoney(_balanceOf(inv), 'USD')}', style: TextStyle(color: cs.onSurfaceVariant)),
                  ),
            ],
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancelar')),
        FilledButton(
          onPressed: _checked.isEmpty
              ? null
              : () {
                  final picked = [
                    for (final inv in _invoices)
                      if (_checked.contains(inv.id))
                        CobranzaInvoice(id: inv.id!, saleNumber: inv.saleNumber, total: inv.totalAmount, paid: inv.paidAmount, pendingUsd: _pending[inv.id!] ?? 0, issueDate: inv.issueDate, clientName: _client!.name),
                  ];
                  Navigator.pop(context, picked);
                },
          child: Text(_checked.isEmpty ? 'Agregar' : 'Agregar (${_checked.length})'),
        ),
      ],
    );
  }
}
