import 'package:inventario/utils/pdf_doc.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;
import '../models/payment_setup.dart';
import '../services/role_session.dart';
import '../services/supabase_service.dart';
import '../widgets/esc_dialog.dart';
import '../widgets/method_icon.dart';
import '../utils/thousands_formatter.dart';
import '../widgets/pager_bar.dart';
import 'cobranza_register_screen.dart' show fmtMoney;

String _err(Object e) => (e is PostgrestException ? e.message : '$e').replaceFirst(RegExp(r'^Exception: '), '');

/// Un lado posible de un cambio: la Caja en una moneda, o una cuenta de Bancos.
class _Side {
  final String kind; // caja (chica, la principal) | caja_mayor | bank
  final int? accountId;
  final String currency;
  final String label;
  final bool usdt; // Binance: se maneja en USDT, que cuenta como dólares
  const _Side(this.kind, this.accountId, this.currency, this.label, [this.usdt = false]);
  String get currencyName => usdt ? 'USDT' : (currency == 'VES' ? 'Bs' : currency);
  bool same(_Side o) => kind == o.kind && accountId == o.accountId && currency == o.currency;
}

/// Cambio entre cuentas: sale dinero de una (efectivo o banco) y entra a otra, con tasa y comisión.
/// Ejemplos: dólares en efectivo a USDT en Binance, Bs de Bancamiga a dólares de Bancamiga, pesos a Zelle.
class CambiosScreen extends StatefulWidget {
  /// Dentro de otra pantalla (sin su propia barra superior).
  final bool embedded;
  const CambiosScreen({super.key, this.embedded = false});

  @override
  State<CambiosScreen> createState() => _CambiosScreenState();
}

class _CambiosScreenState extends State<CambiosScreen> {
  bool _loading = true;
  String? _error;
  List<_Side> _sides = const [];
  List<({String kind, int? accountId, String currency, double available})> _avail = const [];
  List<Map<String, dynamic>> _cambios = const [];
  _Side? _from;
  _Side? _to;
  final _fromCtrl = TextEditingController();
  final _toCtrl = TextEditingController();
  final _rateCtrl = TextEditingController();
  final _commCtrl = TextEditingController();
  final _noteCtrl = TextEditingController();
  final _deliveredCtrl = TextEditingController();
  final _receivedCtrl = TextEditingController();
  String _commSide = 'origen';
  DateTime _date = DateTime.now();
  bool _saving = false;
  // si no es null, al guardar el nuevo cambio se anula este (se está corrigiendo un dato, p. ej. la tasa)
  int? _editingId;
  // el cambio tal cual estaba antes de editarlo: mientras no se guarde la corrección, el dinero que movió
  // sigue "afuera" (el cambio original no se anula hasta que la corrección se guarda con éxito), así que hay
  // que sumarlo de vuelta a lo disponible de esa cuenta para no bloquear el botón de guardar por algo que la
  // propia corrección va a liberar.
  Map<String, dynamic>? _editOriginal;
  // autorización por correo: quienes pueden autorizar (sin quien pide) y, si es administrador, la lista completa para configurarla
  List<Map<String, dynamic>> _approvers = const [];
  List<Map<String, dynamic>>? _adminApprovers;
  bool _requireCode = true;
  bool _requireVoid = true;
  bool get _isAdmin => _adminApprovers != null;
  String _me = '';
  // pestañas: nuevo cambio / historial
  int _tab = 0;
  String? _fMethod; // método (o Caja) del historial
  String _fRole = 'any'; // any | from | to: cómo participa ese método
  DateTimeRange? _fRange;
  String _fRangeLabel = 'Fechas';
  int _page = 0;
  int _pageSize = 5;
  final _searchCtrl = TextEditingController();
  String _search = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _fromCtrl.dispose();
    _toCtrl.dispose();
    _rateCtrl.dispose();
    _commCtrl.dispose();
    _noteCtrl.dispose();
    _deliveredCtrl.dispose();
    _receivedCtrl.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final r = await Future.wait([
        SupabaseService.getPaymentSetup(),
        SupabaseService.getCambios(),
        SupabaseService.getCambioAvailable(),
        SupabaseService.getCambioApprovers().catchError((_) => <Map<String, dynamic>>[]),
        SupabaseService.adminGetCambioApprovers(),
        SupabaseService.adminGetCambioRequired().catchError((_) => true),
        SupabaseService.adminGetVoidRequired().catchError((_) => true),
        RoleSession.displayName.isNotEmpty ? Future.value(RoleSession.displayName) : SupabaseService.currentUserLabel(),
      ]);
      final setup = r[0] as PaymentSetup;
      final sides = <_Side>[
        const _Side('caja', null, 'USD', 'Caja chica (principal) · Dólares'),
        const _Side('caja', null, 'COP', 'Caja chica (principal) · Pesos'),
        const _Side('caja_mayor', null, 'USD', 'Caja mayor · Dólares'),
        const _Side('caja_mayor', null, 'COP', 'Caja mayor · Pesos'),
        for (final m in setup.methods)
          // desactivar una cuenta solo la oculta a vendedores y clientes: aquí se ve toda cuenta activa, marcada «seguir cobrando» o con saldo
          if (m.base != 'efectivo')
            for (final a in m.accounts)
              for (final cur in m.currencies)
                if ((m.active && a.active) || a.keepRegistrable || ((r[2] as List<({String kind, int? accountId, String currency, double available})>).where((x) => x.kind == 'bank' && x.accountId == a.id && x.currency == cur).firstOrNull?.available ?? 0) > 0.004)
                  _Side('bank', a.id, cur, '${m.label} · ${a.label}', m.base == 'binance_pay'),
      ];
      if (!mounted) return;
      setState(() {
        _sides = sides;
        _cambios = r[1] as List<Map<String, dynamic>>;
        _avail = r[2] as List<({String kind, int? accountId, String currency, double available})>;
        _approvers = r[3] as List<Map<String, dynamic>>;
        _adminApprovers = r[4] as List<Map<String, dynamic>>?;
        _requireCode = r[5] as bool;
        _requireVoid = r[6] as bool;
        _me = (r[7] as String).trim();
        if (_deliveredCtrl.text.trim().isEmpty) _deliveredCtrl.text = _me; // quien entrega es quien tiene la sesión abierta
        _from = _from == null ? null : sides.where((s) => s.same(_from!)).firstOrNull;
        _to = _to == null ? null : sides.where((s) => s.same(_to!)).firstOrNull;
        _loading = false;
        _error = null;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = _err(e);
        });
      }
    }
  }

  double _availOf(_Side s) => (_avail.where((a) => a.kind == s.kind && a.accountId == s.accountId && a.currency == s.currency).firstOrNull?.available ?? 0) + _editCredit(s);

  /// Cuánto hay que sumarle a lo disponible de [s] porque el cambio que se está corrigiendo todavía no se
  /// anuló: si [s] es la cuenta de origen del cambio original, ese dinero vuelve al anularlo; si es la de
  /// destino, ese dinero se va.
  double _editCredit(_Side s) {
    final o = _editOriginal;
    if (o == null) return 0;
    double d(Object? v) => (v as num?)?.toDouble() ?? 0;
    final matchesFrom = '${o['from_kind']}' == s.kind && (s.kind != 'bank' || (o['from_account_id'] as num?)?.toInt() == s.accountId) && '${o['from_currency']}' == s.currency;
    final matchesTo = '${o['to_kind']}' == s.kind && (s.kind != 'bank' || (o['to_account_id'] as num?)?.toInt() == s.accountId) && '${o['to_currency']}' == s.currency;
    double credit = 0;
    if (matchesFrom) {
      credit += d(o['from_amount']);
      if (d(o['commission']) > 0 && '${o['commission_side'] ?? 'origen'}' == 'origen') credit += d(o['commission']);
    }
    if (matchesTo) {
      credit -= d(o['to_amount']);
      if (d(o['commission']) > 0 && '${o['commission_side'] ?? 'origen'}' == 'destino') credit -= d(o['commission']);
    }
    return credit;
  }

  /// Solo se puede sacar lo que hay disponible: el monto del origen (más la comisión si sale de ahí).
  String? get _limitError {
    final f = _fromAmt, t = _toAmt;
    if (_from == null || f == null) return null;
    final need = f + (_commSide == 'origen' ? _comm : 0);
    final have = _availOf(_from!);
    if (need > have + 0.005) return 'Solo hay ${fmtMoney(have, _from!.currency)} disponibles en el origen';
    if (_to != null && t != null && _comm > 0 && _commSide == 'destino' && _comm > _availOf(_to!) + t + 0.005) {
      return 'La comisión es mayor que lo disponible en el destino';
    }
    return null;
  }

  bool get _differ => _from != null && _to != null && _from!.currency != _to!.currency;
  String get _foreign => (_from?.currency == 'USD' ? _to?.currency : _from?.currency) ?? '';
  String get _rateLabel => switch (_foreign) {
        'VES' => 'Tasa (Bs por \$1)',
        'COP' => 'Tasa (pesos por \$1)',
        _ => 'Tasa',
      };

  double? get _fromAmt => parseFormattedNumber(_fromCtrl.text);
  double? get _toAmt => parseFormattedNumber(_toCtrl.text);
  double? get _rate => parseFormattedNumber(_rateCtrl.text);
  double get _comm => parseFormattedNumber(_commCtrl.text) ?? 0;

  /// Lo que entra, a partir de lo que sale y la tasa (o igual si es la misma moneda).
  void _recalcTo() {
    final f = _fromAmt;
    if (f == null) return;
    if (!_differ) {
      _toCtrl.text = formatNumberForInput(f);
      return;
    }
    final r = _rate;
    if (r == null || r <= 0) return;
    final v = _from!.currency == 'USD' ? f * r : f / r;
    _toCtrl.text = formatNumberForInput((v * 100).round() / 100);
  }

  /// La tasa, a partir de lo que sale y lo que entra.
  void _recalcRate() {
    final f = _fromAmt, t = _toAmt;
    if (!_differ || f == null || t == null || f <= 0 || t <= 0) return;
    final r = _from!.currency == 'USD' ? t / f : f / t;
    _rateCtrl.text = formatNumberForInput((r * 100).round() / 100);
  }

  Future<void> _save() async {
    final f = _fromAmt, t = _toAmt;
    if (_from == null || _to == null) return _msg('Elige de dónde sale y a dónde entra el dinero');
    if (f == null || f <= 0 || t == null || t <= 0) return _msg('Escribe cuánto sale y cuánto entra');
    if (_differ && (_rate == null || _rate! <= 0)) return _msg('Escribe la tasa de cambio');
    final lim = _limitError;
    if (lim != null) return _msg(lim);
    if (_deliveredCtrl.text.trim().isEmpty) return _msg('Escribe quién entrega');
    if (_receivedCtrl.text.trim().isEmpty) return _msg('Escribe quién recibe');
    // con autorizadores configurados, el cambio solo se hace con el código que ellos dan
    String? codeId;
    if (_approvers.isNotEmpty) {
      codeId = await showEscDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _ApproveDialog(
          approvers: _approvers,
          payload: {
            'from_kind': _from!.kind,
            'from_account': _from!.accountId,
            'from_currency': _from!.currency,
            'from_amount': f,
            'to_kind': _to!.kind,
            'to_account': _to!.accountId,
            'to_currency': _to!.currency,
            'to_amount': t,
          },
          summary: {
            'from': '${_from!.label} · ${fmtMoney(f, _from!.currency)}',
            'to': '${_to!.label} · ${fmtMoney(t, _to!.currency)}',
            'delivered': _deliveredCtrl.text.trim(),
            'received': _receivedCtrl.text.trim(),
          },
        ),
      );
      if (codeId == null) return;
    }
    setState(() => _saving = true);
    final viejo = _editingId;
    final original = _editOriginal;
    try {
      // al corregir, primero se anula el original: así libera el dinero que necesita el corregido (si no,
      // el servidor lo rechaza por "no disponible", porque ese dinero sigue afuera hasta que se anule).
      if (viejo != null) await SupabaseService.voidCambio(viejo);
      int id;
      try {
        id = await SupabaseService.createCambio(
          fromKind: _from!.kind,
          fromAccount: _from!.accountId,
          fromCurrency: _from!.currency,
          fromAmount: f,
          toKind: _to!.kind,
          toAccount: _to!.accountId,
          toCurrency: _to!.currency,
          toAmount: t,
          rate: _differ ? _rate : null,
          commission: _comm,
          commissionSide: _comm > 0 ? _commSide : null,
          date: _date,
          note: _noteCtrl.text.trim().isEmpty ? null : _noteCtrl.text.trim(),
          deliveredBy: _deliveredCtrl.text.trim().isEmpty ? null : _deliveredCtrl.text.trim(),
          receivedBy: _receivedCtrl.text.trim().isEmpty ? null : _receivedCtrl.text.trim(),
          codeId: codeId,
        );
      } catch (e) {
        // no se pudo registrar el corregido: si ya se había anulado el original, se repone tal cual estaba
        // para no quedarse sin ninguno de los dos.
        if (viejo != null && original != null) {
          try {
            await SupabaseService.createCambio(
              fromKind: '${original['from_kind']}',
              fromAccount: (original['from_account_id'] as num?)?.toInt(),
              fromCurrency: '${original['from_currency']}',
              fromAmount: (original['from_amount'] as num).toDouble(),
              toKind: '${original['to_kind']}',
              toAccount: (original['to_account_id'] as num?)?.toInt(),
              toCurrency: '${original['to_currency']}',
              toAmount: (original['to_amount'] as num).toDouble(),
              rate: (original['rate'] as num?)?.toDouble(),
              commission: (original['commission'] as num?)?.toDouble() ?? 0,
              commissionSide: original['commission_side'] as String?,
              date: DateTime.tryParse('${original['movement_date']}') ?? _date,
              note: original['note'] as String?,
              deliveredBy: original['delivered_by'] as String?,
              receivedBy: original['received_by'] as String?,
            );
            _msg('No se pudo guardar la corrección (${_err(e)}). El cambio N°$viejo quedó repuesto tal como estaba (con un número nuevo).');
          } catch (e2) {
            _msg('¡Atención! Se anuló el cambio N°$viejo y no se pudo registrar la corrección ni reponerlo (${_err(e2)}). Avisa para corregirlo a mano.');
          }
          await _load();
        } else {
          _msg(_err(e));
        }
        return;
      }
      String msg = 'Cambio N°$id registrado';
      if (viejo != null) {
        msg = 'Cambio N°$viejo corregido: quedó anulado y se registró como N°$id';
        _editingId = null;
        _editOriginal = null;
      }
      _fromCtrl.clear();
      _toCtrl.clear();
      _rateCtrl.clear();
      _commCtrl.clear();
      _noteCtrl.clear();
      _deliveredCtrl.text = _me;
      _receivedCtrl.clear();
      _msg(msg);
      await _load();
    } catch (e) {
      _msg(_err(e));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// Corregir un cambio ya registrado (p. ej. la tasa quedó mal escrita): se parte del cambio N° tal cual
  /// quedó, en la pestaña de "Nuevo cambio", para arreglar el dato que haga falta. Al guardar, se anula el
  /// original y se registra el corregido (igual que corregir un pago en Compras/Importaciones).
  void _editar(Map<String, dynamic> k) {
    _Side? side(String kind, int? accountId, String currency) =>
        _sides.where((s) => s.kind == kind && s.currency == currency && (kind != 'bank' || s.accountId == accountId)).firstOrNull;
    final from = side('${k['from_kind']}', (k['from_account_id'] as num?)?.toInt(), '${k['from_currency']}');
    final to = side('${k['to_kind']}', (k['to_account_id'] as num?)?.toInt(), '${k['to_currency']}');
    if (from == null || to == null) {
      _msg('Esa cuenta ya no está disponible para editar este cambio.');
      return;
    }
    setState(() {
      _editingId = (k['id'] as num).toInt();
      _editOriginal = k;
      _from = from;
      _to = to;
      _fromCtrl.text = formatNumberForInput((k['from_amount'] as num).toDouble());
      _toCtrl.text = formatNumberForInput((k['to_amount'] as num).toDouble());
      _rateCtrl.text = k['rate'] == null ? '' : formatNumberForInput((k['rate'] as num).toDouble());
      _commCtrl.text = (k['commission'] == null || (k['commission'] as num) == 0) ? '' : formatNumberForInput((k['commission'] as num).toDouble());
      _commSide = '${k['commission_side'] ?? 'origen'}';
      _noteCtrl.text = '${k['note'] ?? ''}';
      _deliveredCtrl.text = '${k['delivered_by'] ?? _me}';
      _receivedCtrl.text = '${k['received_by'] ?? ''}';
      final d = DateTime.tryParse('${k['movement_date']}');
      if (d != null) _date = d;
      _tab = 0;
    });
  }

  void _cancelarEdicion() {
    setState(() {
      _editingId = null;
      _editOriginal = null;
      _from = null;
      _to = null;
      _fromCtrl.clear();
      _toCtrl.clear();
      _rateCtrl.clear();
      _commCtrl.clear();
      _noteCtrl.clear();
      _deliveredCtrl.text = _me;
      _receivedCtrl.clear();
      _date = DateTime.now();
    });
  }

  void _msg(String t) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t)));
  }

  Future<void> _void(Map<String, dynamic> k) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('¿Anular el cambio N°${k['id']}?'),
        content: const Text('Se quitan los movimientos que creó en Caja y en Bancos, y los saldos vuelven a como estaban.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('No')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Anular cambio')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await SupabaseService.voidCambio((k['id'] as num).toInt());
      _msg('Cambio anulado');
      await _load();
    } catch (e) {
      _msg(_err(e));
    }
  }

  /// Icono y color de cada cuenta (los mismos de las tarjetas de Bancos) para reconocerla de un vistazo.
  (IconData, Color) _sideStyle(_Side s) {
    final l = s.label.toLowerCase();
    if (s.kind == 'caja') return (Icons.payments_outlined, const Color(0xFF2E7D32));
    if (s.kind == 'caja_mayor') return (Icons.account_balance_wallet_outlined, const Color(0xFF5D4037));
    if (l.contains('zelle')) return (Icons.account_balance_outlined, const Color(0xFF6D1ED4));
    if (l.contains('binance')) return (Icons.currency_bitcoin_rounded, const Color(0xFFC99A00));
    if (l.contains('bancolombia')) return (Icons.account_balance_rounded, const Color(0xFF1E4DA1));
    if (l.contains('bancamiga usd') || l.contains('bancamiga dólar')) return (Icons.savings_outlined, const Color(0xFF0F766E));
    return (Icons.swap_horiz_rounded, const Color(0xFFD32F2F)); // Bs
  }

  Widget _sideRow(_Side s) {
    final st = _sideStyle(s);
    final cur = s.currencyName;
    return Row(children: [
      MethodIcon(s.label, st.$1, size: 20, color: st.$2),
      const SizedBox(width: 10),
      Expanded(child: Text(s.label, overflow: TextOverflow.ellipsis)),
      const SizedBox(width: 8),
      Text(fmtMoney(_availOf(s), s.currency), style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: Theme.of(context).colorScheme.onSurfaceVariant)),
      const SizedBox(width: 8),
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(color: st.$2.withAlpha(30), borderRadius: BorderRadius.circular(8), border: Border.all(color: st.$2.withAlpha(110))),
        child: Text(cur, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: st.$2)),
      ),
    ]);
  }

  /// [exclude]: el otro lado del cambio; no se puede sacar y meter dinero en la misma cuenta.
  Widget _sideField(String label, _Side? value, void Function(_Side?) onChanged, {_Side? exclude}) {
    return DropdownButtonFormField<_Side>(
      key: ValueKey('$label-${value?.kind}-${value?.accountId}-${value?.currency}-${exclude?.label}'),
      initialValue: value,
      isExpanded: true,
      decoration: InputDecoration(labelText: label, isDense: true, border: const OutlineInputBorder()),
      items: [
        for (final s in _sides)
          // entre cajas (principal y mayor) en la misma moneda no es un cambio: se hace con Retiro o Ingreso
          if (exclude == null || (!s.same(exclude) && !(s.kind != 'bank' && exclude.kind != 'bank' && s.currency == exclude.currency)))
            DropdownMenuItem(
              value: s,
              child: _sideRow(s),
            ),
      ],
      onChanged: (v) => setState(() {
        onChanged(v);
        _recalcTo();
      }),
    );
  }

  Widget _amountField(TextEditingController c, String label, String? currency, {void Function(String)? onChanged}) {
    return TextField(
      controller: c,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')), ThousandsInputFormatter()],
      decoration: InputDecoration(labelText: label, isDense: true, border: const OutlineInputBorder(), suffixText: currency == null ? null : (currency == 'VES' ? 'Bs' : currency)),
      onChanged: onChanged,
    );
  }

  Widget _form(ColorScheme cs) {
    final f = _fromAmt, t = _toAmt;
    String? summary;
    if (_from != null && _to != null && f != null && t != null) {
      final parts = <String>['Sale ${fmtMoney(f, _from!.currency)}', 'entra ${fmtMoney(t, _to!.currency)}'];
      if (_comm > 0) parts.add('comisión ${fmtMoney(_comm, _commSide == 'origen' ? _from!.currency : _to!.currency)} (${_commSide == 'origen' ? 'del origen' : 'del destino'})');
      summary = parts.join(' · ');
    }
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(_editingId == null ? 'Nuevo cambio' : 'Corrigiendo el cambio N°$_editingId', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
          if (_editingId != null) ...[
            const SizedBox(height: 6),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(color: cs.primaryContainer.withAlpha(120), borderRadius: BorderRadius.circular(8)),
              child: Row(children: [
                Expanded(child: Text('Al guardar, el cambio N°$_editingId quedará anulado y este quedará registrado en su lugar.', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant))),
                TextButton(onPressed: _cancelarEdicion, child: const Text('Cancelar')),
              ]),
            ),
          ],
          const SizedBox(height: 12),
          _sideField('Sale de', _from, (v) {
            _from = v;
            if (v != null && _to != null && _to!.same(v)) _to = null;
          }, exclude: _to),
          const SizedBox(height: 10),
          if (_from != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 8, left: 2),
              child: Text('Disponible: ${fmtMoney(_availOf(_from!), _from!.currency)}', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant, fontWeight: FontWeight.w600)),
            ),
          _amountField(_fromCtrl, 'Monto que sale', _from?.currencyName, onChanged: (_) => setState(_recalcTo)),
          if (_limitError != null)
            Padding(
              padding: const EdgeInsets.only(top: 6, left: 2),
              child: Text(_limitError!, style: TextStyle(fontSize: 12.5, color: cs.error, fontWeight: FontWeight.w700)),
            ),
          const SizedBox(height: 14),
          Center(child: Icon(Icons.south_rounded, color: cs.primary)),
          const SizedBox(height: 6),
          _sideField('Entra a', _to, (v) {
            _to = v;
            if (v != null && _from != null && _from!.same(v)) _from = null;
          }, exclude: _from),
          const SizedBox(height: 10),
          if (_differ) ...[
            _amountField(_rateCtrl, _rateLabel, null, onChanged: (_) => setState(_recalcTo)),
            const SizedBox(height: 10),
          ],
          _amountField(_toCtrl, 'Monto que entra', _to?.currencyName, onChanged: (_) => setState(_recalcRate)),
          const SizedBox(height: 14),
          _amountField(_commCtrl, 'Comisión (si hubo)', (_commSide == 'origen' ? _from : _to)?.currencyName, onChanged: (_) => setState(() {})),
          if (_comm > 0) ...[
            const SizedBox(height: 8),
            SegmentedButton<String>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: 'origen', label: Text('Sale del origen')),
                ButtonSegment(value: 'destino', label: Text('Sale del destino')),
              ],
              selected: {_commSide},
              onSelectionChanged: (s) => setState(() => _commSide = s.first),
            ),
          ],
          const SizedBox(height: 10),
          Row(children: [
            OutlinedButton.icon(
              onPressed: () async {
                final d = await showDatePicker(context: context, initialDate: _date, firstDate: DateTime(2020), lastDate: DateTime.now());
                if (d != null) setState(() => _date = d);
              },
              icon: const Icon(Icons.calendar_today_rounded, size: 15),
              label: Text('${_date.day.toString().padLeft(2, '0')}/${_date.month.toString().padLeft(2, '0')}/${_date.year}'),
            ),
            const SizedBox(width: 10),
            Expanded(child: TextField(controller: _noteCtrl, decoration: const InputDecoration(labelText: 'Nota (opcional)', isDense: true, border: OutlineInputBorder()))),
          ]),
          const SizedBox(height: 10),
          Row(children: [
            Expanded(child: TextField(controller: _deliveredCtrl, textCapitalization: TextCapitalization.words, decoration: const InputDecoration(labelText: 'Entrega (quién da) *', isDense: true, border: OutlineInputBorder()))),
            const SizedBox(width: 10),
            Expanded(child: TextField(controller: _receivedCtrl, textCapitalization: TextCapitalization.words, decoration: const InputDecoration(labelText: 'Recibe (quién recibe) *', isDense: true, border: OutlineInputBorder()))),
          ]),
          if (summary != null) ...[
            const SizedBox(height: 10),
            Text(summary, style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant, fontWeight: FontWeight.w600)),
          ],
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: _saving || _limitError != null ? null : _save,
              icon: _saving ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.swap_horiz_rounded),
              label: const Text('Registrar cambio'),
            ),
          ),
        ]),
      ),
    );
  }

  static String _curName(String label, String cur) => label.startsWith('Binance') && cur == 'USD' ? 'USDT (dólares)' : (cur == 'USD' ? 'Dólares' : (cur == 'COP' ? 'Pesos' : 'Bolívares'));

  /// Comprobante del cambio, con todo el detalle y quién entrega y quién recibe.
  Future<void> _printComprobante(Map<String, dynamic> k) async {
    final fromCur = k['from_currency'] as String, toCur = k['to_currency'] as String;
    final fromLabel = '${k['from_label']}', toLabel = '${k['to_label']}';
    final rate = (k['rate'] as num?)?.toDouble();
    final comm = (k['commission'] as num?)?.toDouble() ?? 0;
    final side = k['commission_side'] as String?;
    final date = DateTime.tryParse('${k['movement_date']}');
    final created = DateTime.tryParse('${k['created_at']}')?.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    final dateTxt = date == null ? '' : '${two(date.day)}/${two(date.month)}/${date.year}';
    final timeTxt = created == null ? '' : '${two(created.hour)}:${two(created.minute)}';
    final voided = k['voided'] == true;
    final delivered = (k['delivered_by'] as String?)?.trim();
    final received = (k['received_by'] as String?)?.trim();
    final by = (k['by'] as String?) ?? '';
    final approved = (k['approved_by'] as String?)?.trim() ?? '';
    final note = (k['note'] as String?) ?? '';
    pw.Widget line(String a, String b) => pw.Padding(
          padding: const pw.EdgeInsets.only(bottom: 6),
          child: pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
            pw.SizedBox(width: 90, child: pw.Text(a, style: const pw.TextStyle(fontSize: 10))),
            pw.Expanded(child: pw.Text(b, style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold))),
          ]),
        );
    final doc = newPdfDoc();
    doc.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.a5,
        build: (_) => pw.Padding(
          padding: const pw.EdgeInsets.all(28),
          child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
            pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, children: [
              pw.Text('COMPROBANTE DE CAMBIO', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 14)),
              pw.Text('N° ${(k['id'] as num).toInt().toString().padLeft(4, '0')}', style: pw.TextStyle(fontWeight: pw.FontWeight.bold)),
            ]),
            pw.SizedBox(height: 2),
            pw.Text('$dateTxt${timeTxt.isEmpty ? '' : '  $timeTxt'}${voided ? '   -   ANULADO' : ''}', style: const pw.TextStyle(fontSize: 10)),
            pw.Divider(),
            pw.SizedBox(height: 6),
            pw.Text('Sale de', style: const pw.TextStyle(fontSize: 10)),
            pw.Text(fromLabel, style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold)),
            pw.Text('${fmtMoney((k['from_amount'] as num).toDouble(), fromCur)}  (${_curName(fromLabel, fromCur)})', style: pw.TextStyle(fontSize: 18, fontWeight: pw.FontWeight.bold)),
            pw.SizedBox(height: 10),
            pw.Text('Entra a', style: const pw.TextStyle(fontSize: 10)),
            pw.Text(toLabel, style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold)),
            pw.Text('${fmtMoney((k['to_amount'] as num).toDouble(), toCur)}  (${_curName(toLabel, toCur)})', style: pw.TextStyle(fontSize: 18, fontWeight: pw.FontWeight.bold)),
            pw.SizedBox(height: 12),
            if (rate != null) line('Tasa de cambio', '${formatNumberForInput(rate)} ${fromCur == 'USD' ? toCur : fromCur} por \$1'),
            if (comm > 0) line('Comisión', '${fmtMoney(comm, side == 'destino' ? toCur : fromCur)} (sale del ${side == 'destino' ? 'destino' : 'origen'})'),
            if (note.isNotEmpty) line('Nota', note),
            pw.SizedBox(height: 6),
            line('Entrega', (delivered ?? '').isEmpty ? '________________________' : delivered!),
            line('Recibe', (received ?? '').isEmpty ? '________________________' : received!),
            if (by.isNotEmpty) line('Registrado por', by),
            if (approved.isNotEmpty) line('Autorizado por', approved),
            pw.Spacer(),
            pw.Row(children: [
              pw.Expanded(child: pw.Column(children: [pw.Divider(), pw.Text('Firma de quien entrega', style: const pw.TextStyle(fontSize: 9)), pw.SizedBox(height: 3), pw.Text((delivered ?? '').isEmpty ? ' ' : delivered!, textAlign: pw.TextAlign.center, style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold))])),
              pw.SizedBox(width: 24),
              pw.Expanded(child: pw.Column(children: [pw.Divider(), pw.Text('Firma de quien recibe', style: const pw.TextStyle(fontSize: 9)), pw.SizedBox(height: 3), pw.Text((received ?? '').isEmpty ? ' ' : received!, textAlign: pw.TextAlign.center, style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold))])),
            ]),
          ]),
        ),
      ),
    );
    await Printing.layoutPdf(onLayout: (_) => doc.save());
  }

  /// Icono representativo de una cuenta, a partir de su nombre (igual criterio que [_sideStyle], pero sin
  /// necesitar un [_Side] -- en el historial solo se tiene el texto que quedó guardado con el traspaso).
  static (IconData, Color) _iconForLabel(String label) {
    final l = label.toLowerCase();
    if (l.startsWith('caja mayor')) return (Icons.account_balance_wallet_outlined, const Color(0xFF5D4037));
    if (l.startsWith('caja')) return (Icons.payments_outlined, const Color(0xFF2E7D32));
    if (l.contains('zelle')) return (Icons.account_balance_outlined, const Color(0xFF6D1ED4));
    if (l.contains('binance')) return (Icons.currency_bitcoin_rounded, const Color(0xFFC99A00));
    if (l.contains('bancolombia')) return (Icons.account_balance_rounded, const Color(0xFF1E4DA1));
    if (l.contains('bancamiga usd') || l.contains('bancamiga dólar')) return (Icons.savings_outlined, const Color(0xFF0F766E));
    return (Icons.swap_horiz_rounded, const Color(0xFFD32F2F));
  }

  /// Una tarjeta por traspaso con todo el detalle a la vista (cuentas, montos, tasa, comisión en su propio
  /// chip, quién entregó/recibió y la nota) -- nada se queda escondido detrás de un comprobante u otro modal.
  Widget _tile(Map<String, dynamic> k, ColorScheme cs) {
    final voided = k['voided'] == true;
    final fromCur = k['from_currency'] as String, toCur = k['to_currency'] as String;
    final rate = (k['rate'] as num?)?.toDouble();
    final comm = (k['commission'] as num?)?.toDouble() ?? 0;
    final side = k['commission_side'] as String?;
    final date = DateTime.tryParse('${k['movement_date']}');
    final note = (k['note'] as String?)?.trim() ?? '';
    final delivered = (k['delivered_by'] as String?)?.trim() ?? '';
    final received = (k['received_by'] as String?)?.trim() ?? '';
    final style = TextStyle(decoration: voided ? TextDecoration.lineThrough : null, color: voided ? cs.onSurfaceVariant : null);
    final icon = _iconForLabel('${k['to_label']}');

    Widget chip(String texto, Color color) => Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
          decoration: BoxDecoration(color: color.withAlpha(30), borderRadius: BorderRadius.circular(8)),
          child: Text(texto, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: color)),
        );

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(border: Border.all(color: cs.outlineVariant), borderRadius: BorderRadius.circular(10)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
            width: 32,
            height: 32,
            alignment: Alignment.center,
            decoration: BoxDecoration(shape: BoxShape.circle, color: icon.$2.withAlpha(30)),
            child: Icon(icon.$1, size: 16, color: icon.$2),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Wrap(spacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
                Text('N°${k['id']}', style: style.copyWith(fontWeight: FontWeight.w800, fontSize: 13.5)),
                if (date != null) Text('  ·  ${date.day.toString().padLeft(2, '0')}/${date.month.toString().padLeft(2, '0')}/${date.year}', style: style.copyWith(fontSize: 12.5, color: cs.onSurfaceVariant)),
                if (voided) chip('ANULADO', cs.error),
              ]),
              const SizedBox(height: 2),
              Text('${k['from_label']}  →  ${k['to_label']}', style: style.copyWith(fontSize: 13, fontWeight: FontWeight.w600)),
            ]),
          ),
          PopupMenuButton<String>(
            icon: Icon(Icons.more_vert_rounded, size: 20, color: cs.onSurfaceVariant),
            onSelected: (v) => switch (v) {
              'imprimir' => _printComprobante(k),
              'editar' => _editar(k),
              'anular' => _void(k),
              _ => null,
            },
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'imprimir', child: Text('Imprimir comprobante')),
              if (!voided) const PopupMenuItem(value: 'editar', child: Text('Editar')),
              if (!voided) const PopupMenuItem(value: 'anular', child: Text('Anular cambio')),
            ],
          ),
        ]),
        const SizedBox(height: 8),
        Wrap(spacing: 6, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
          chip('Sale ${fmtMoney((k['from_amount'] as num).toDouble(), fromCur)}', Colors.red.shade700),
          chip('Entra ${fmtMoney((k['to_amount'] as num).toDouble(), toCur)}', Colors.green.shade700),
          if (rate != null) chip('Tasa ${formatNumberForInput(rate)}', cs.onSurfaceVariant),
          if (comm > 0) chip('Comisión ${fmtMoney(comm, side == 'destino' ? toCur : fromCur)} (${side == 'destino' ? 'destino' : 'origen'})', Colors.orange.shade800),
        ]),
        if (delivered.isNotEmpty || received.isNotEmpty || note.isNotEmpty) ...[
          const SizedBox(height: 8),
          Wrap(spacing: 14, runSpacing: 4, children: [
            if (delivered.isNotEmpty) Text('Entrega: $delivered', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
            if (received.isNotEmpty) Text('Recibe: $received', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
            if (note.isNotEmpty) Text('Nota: $note', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
          ]),
        ],
      ]),
    );
  }

  // ---------- historial ----------

  static String _methodOf(String label) => label.startsWith('Caja mayor') ? 'Caja mayor' : (label.startsWith('Caja (efectivo)') || label.startsWith('Caja chica')) ? 'Caja chica (principal)' : label.split(' · ').first;

  List<String> get _methodNames {
    final out = <String>{'Caja chica (principal)', 'Caja mayor'};
    for (final x in _sides) {
      out.add(_methodOf(x.label));
    }
    for (final k in _cambios) {
      out..add(_methodOf('${k['from_label']}'))..add(_methodOf('${k['to_label']}'));
    }
    return out.toList();
  }

  List<Map<String, dynamic>> get _filtered {
    return [
      for (final k in _cambios)
        if (_matches(k)) k,
    ];
  }

  bool _matches(Map<String, dynamic> k) {
    if (_fMethod != null) {
      final fm = _methodOf('${k['from_label']}'), tm = _methodOf('${k['to_label']}');
      final ok = switch (_fRole) {
        'from' => fm == _fMethod,
        'to' => tm == _fMethod,
        _ => fm == _fMethod || tm == _fMethod,
      };
      if (!ok) return false;
    }
    if (_fRange != null) {
      final d = DateTime.tryParse('${k['movement_date']}');
      if (d == null) return false;
      final day = DateTime(d.year, d.month, d.day);
      if (day.isBefore(_fRange!.start) || day.isAfter(_fRange!.end)) return false;
    }
    if (_search.trim().isNotEmpty) {
      final q = _search.trim().toLowerCase();
      final texto = [
        '${k['id']}',
        '${k['from_label']}',
        '${k['to_label']}',
        '${k['note'] ?? ''}',
        '${k['delivered_by'] ?? ''}',
        '${k['received_by'] ?? ''}',
      ].join(' ').toLowerCase();
      if (!texto.contains(q)) return false;
    }
    return true;
  }

  bool get _filtering => _fMethod != null || _fRange != null || _search.trim().isNotEmpty;

  void _setRange(String label) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    setState(() {
      _page = 0;
      _fRangeLabel = label;
      switch (label) {
        case 'Hoy':
          _fRange = DateTimeRange(start: today, end: today);
        case 'Ayer':
          final y = today.subtract(const Duration(days: 1));
          _fRange = DateTimeRange(start: y, end: y);
        case 'Esta semana':
          _fRange = DateTimeRange(start: today.subtract(Duration(days: today.weekday - 1)), end: today);
        case 'Este mes':
          _fRange = DateTimeRange(start: DateTime(today.year, today.month, 1), end: today);
        default:
          _fRange = null;
          _fRangeLabel = 'Fechas';
      }
    });
  }

  Future<void> _pickRange() async {
    final now = DateTime.now();
    final r = await showDateRangePicker(context: context, firstDate: DateTime(now.year - 3), lastDate: DateTime(now.year + 1), initialDateRange: _fRange);
    if (r == null || !mounted) return;
    String f(DateTime x) => '${x.day.toString().padLeft(2, '0')}/${x.month.toString().padLeft(2, '0')}';
    setState(() {
      _page = 0;
      _fRange = DateTimeRange(start: DateTime(r.start.year, r.start.month, r.start.day), end: DateTime(r.end.year, r.end.month, r.end.day));
      _fRangeLabel = r.start == r.end ? f(r.start) : '${f(r.start)} – ${f(r.end)}';
    });
  }

  Widget _filterChip({required IconData icon, required String text, required bool active, required List<PopupMenuEntry<String>> items, required void Function(String) onSelected}) {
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

  static const _meses = ['enero', 'febrero', 'marzo', 'abril', 'mayo', 'junio', 'julio', 'agosto', 'septiembre', 'octubre', 'noviembre', 'diciembre'];

  /// "Noviembre 2026" para agrupar el historial debajo de un encabezado por mes.
  static String _mesLabel(DateTime d) => '${_meses[d.month - 1][0].toUpperCase()}${_meses[d.month - 1].substring(1)} ${d.year}';

  /// La página de traspasos a mostrar, con un encabezado cada vez que cambia el mes (un traspaso sin fecha
  /// válida queda sin agrupar, bajo "Sin fecha").
  List<Widget> _historyChildren(List<Map<String, dynamic>> items, ColorScheme cs) {
    final out = <Widget>[];
    String? mesActual;
    for (final k in items) {
      final d = DateTime.tryParse('${k['movement_date']}');
      final mes = d == null ? 'Sin fecha' : _mesLabel(d);
      if (mes != mesActual) {
        if (out.isNotEmpty) out.add(const SizedBox(height: 10));
        out.add(Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: Text(mes.toUpperCase(), style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: cs.primary, letterSpacing: 0.4)),
        ));
        mesActual = mes;
      }
      out.add(_tile(k, cs));
    }
    return out;
  }

  Widget _history(ColorScheme cs) {
    final all = _filtered;
    final page = PagerBar.clampPage(_page, all.length, _pageSize);
    final items = all.skip(page * _pageSize).take(_pageSize).toList();
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
        child: TextField(
          controller: _searchCtrl,
          decoration: InputDecoration(
            isDense: true,
            hintText: 'Buscar por N°, cuenta, nota, quién entregó o recibió…',
            prefixIcon: const Icon(Icons.search_rounded, size: 20),
            suffixIcon: _search.isEmpty
                ? null
                : IconButton(icon: const Icon(Icons.close_rounded, size: 18), onPressed: () => setState(() { _page = 0; _search = ''; _searchCtrl.clear(); })),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
          ),
          onChanged: (v) => setState(() {
            _page = 0;
            _search = v;
          }),
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
        child: Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          _filterChip(
            icon: Icons.account_balance_wallet_outlined,
            text: _fMethod ?? 'Método',
            active: _fMethod != null,
            items: [
              const PopupMenuItem(value: '__todos__', child: Text('Todos los métodos')),
              for (final m in _methodNames) PopupMenuItem(value: m, child: Text(m)),
            ],
            onSelected: (v) => setState(() {
              _page = 0;
              _fMethod = v == '__todos__' ? null : v;
              if (_fMethod == null) _fRole = 'any';
            }),
          ),
          if (_fMethod != null)
            _filterChip(
              icon: Icons.swap_vert_rounded,
              text: switch (_fRole) { 'from' => 'Sale de ahí', 'to' => 'Entra ahí', _ => 'Sale o entra' },
              active: _fRole != 'any',
              items: const [
                PopupMenuItem(value: 'any', child: Text('Sale o entra')),
                PopupMenuItem(value: 'from', child: Text('Sale de ahí')),
                PopupMenuItem(value: 'to', child: Text('Entra ahí')),
              ],
              onSelected: (v) => setState(() {
                _page = 0;
                _fRole = v;
              }),
            ),
          _filterChip(
            icon: Icons.date_range_rounded,
            text: _fRangeLabel,
            active: _fRange != null,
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
          if (_filtering)
            TextButton.icon(
              onPressed: () => setState(() {
                _page = 0;
                _fMethod = null;
                _fRole = 'any';
                _fRange = null;
                _fRangeLabel = 'Fechas';
                _search = '';
                _searchCtrl.clear();
              }),
              icon: const Icon(Icons.close_rounded, size: 16),
              label: const Text('Limpiar'),
            ),
        ]),
      ),
      Expanded(
        child: all.isEmpty
            ? Center(child: Text(_cambios.isEmpty ? 'Todavía no hay cambios.' : 'Sin cambios que coincidan.', style: TextStyle(color: cs.onSurfaceVariant)))
            : ListView(padding: const EdgeInsets.fromLTRB(16, 0, 16, 12), children: _historyChildren(items, cs)),
      ),
      if (all.isNotEmpty)
        Container(
          width: double.infinity,
          decoration: BoxDecoration(color: cs.surface, border: Border(top: BorderSide(color: cs.outlineVariant))),
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
          child: PagerBar(
            total: all.length,
            pageSize: _pageSize,
            page: page,
            itemsLabel: 'Traspasos',
            sizes: const [5, 10, 20, 50],
            onPageSizeChanged: (v) => setState(() {
              _pageSize = v;
              _page = 0;
            }),
            onPageChanged: (pg) => setState(() => _page = pg),
          ),
        ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final body = _loading
        ? const Center(child: CircularProgressIndicator())
        : _error != null
            ? Center(child: Text(_error!, style: TextStyle(color: cs.error)))
            : Center(
                child: ConstrainedBox(
                  // el historial va con tarjetas más anchas (todo el detalle a la vista, sin abrir nada
                  // aparte) -- el formulario de "Nuevo cambio" se queda angosto, como un formulario normal.
                  constraints: BoxConstraints(maxWidth: _tab == 1 ? 1100 : 640),
                  child: Column(children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
                      child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                        SegmentedButton<int>(
                          showSelectedIcon: false,
                          style: SegmentedButton.styleFrom(visualDensity: VisualDensity.compact),
                          segments: const [
                            ButtonSegment(value: 0, icon: Icon(Icons.swap_horiz_rounded, size: 18), label: Text('Nuevo cambio')),
                            ButtonSegment(value: 1, icon: Icon(Icons.history_rounded, size: 18), label: Text('Historial')),
                          ],
                          selected: {_tab},
                          onSelectionChanged: (v) => setState(() => _tab = v.first),
                        ),
                      ]),
                    ),
                    Expanded(child: _tab == 0 ? ListView(padding: const EdgeInsets.all(16), children: [_form(cs)]) : _history(cs)),
                  ]),
                ),
              );
    if (widget.embedded) return body;
    return Scaffold(
      appBar: AppBar(toolbarHeight: 44, title: const Text('Traspaso entre cuentas', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700))),
      body: body,
    );
  }
}

// ───────────────────────── autorización con código por correo ─────────────────────────

/// Paso previo a registrar un cambio: se elige quién autoriza, le llega un código por correo (vence a los minutos configurados),
/// quien autoriza se lo da a quien pide el cambio y aquí se escribe. Devuelve el código ya verificado.
class _ApproveDialog extends StatefulWidget {
  final List<Map<String, dynamic>> approvers;
  final Map<String, dynamic> payload;
  final Map<String, String> summary;
  const _ApproveDialog({required this.approvers, required this.payload, required this.summary});

  @override
  State<_ApproveDialog> createState() => _ApproveDialogState();
}

class _ApproveDialogState extends State<_ApproveDialog> {
  String? _approver;
  String? _codeId;
  String _approverName = '';
  DateTime? _expires;
  Timer? _timer;
  final _code = TextEditingController();
  bool _busy = false;
  String? _error;

  int get _left => _expires == null ? 0 : _expires!.difference(DateTime.now()).inSeconds.clamp(0, 1800);
  bool get _expired => _codeId != null && _left <= 0;

  @override
  void dispose() {
    _timer?.cancel();
    _code.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    if (_approver == null) return setState(() => _error = 'Elige quién va a autorizar');
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final r = await SupabaseService.requestCambioCode(approverId: _approver!, payload: widget.payload, summary: widget.summary, companyName: RoleSession.companyName);
      _timer?.cancel();
      _timer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
      setState(() {
        _codeId = r.codeId;
        _expires = r.expiresAt;
        _approverName = r.approverName;
        _code.clear();
        _busy = false;
      });
    } catch (e) {
      setState(() {
        _busy = false;
        _error = _err(e);
      });
    }
  }

  Future<void> _confirm() async {
    final c = _code.text.trim();
    if (c.length != 6) return setState(() => _error = 'El código tiene 6 dígitos');
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final r = await SupabaseService.verifyCambioCode(_codeId!, c);
      if (!mounted) return;
      if (r.ok) {
        Navigator.pop(context, _codeId);
        return;
      }
      setState(() {
        _busy = false;
        _error = switch (r.reason) {
          'wrong' => 'Código incorrecto. Te quedan ${r.left} intento${r.left == 1 ? '' : 's'}.',
          'expired' => 'El código venció. Envía uno nuevo.',
          'locked' => 'Demasiados intentos. Envía un código nuevo.',
          _ => 'Ese código ya no sirve. Envía uno nuevo.',
        };
        if (r.reason != 'wrong') _expires = DateTime.now();
      });
    } catch (e) {
      setState(() {
        _busy = false;
        _error = _err(e);
      });
    }
  }

  String _mmss(int s) => '${(s ~/ 60).toString().padLeft(1, '0')}:${(s % 60).toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final waiting = _codeId != null && !_expired;
    return AlertDialog(
      title: const Text('Autorizar el cambio'),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(color: cs.surfaceContainerHighest.withAlpha(90), borderRadius: BorderRadius.circular(10)),
              child: Text('${widget.summary['from']}\n→ ${widget.summary['to']}', style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
            ),
            const SizedBox(height: 12),
            if (!waiting) ...[
              Text(_expired ? 'El código venció. Elige a quien va a autorizar y envía uno nuevo.' : 'Elige quién va a autorizar este cambio. Confirma antes que esté disponible: recibirá un código por correo con tiempo limitado (verás cuánto le queda).',
                  style: TextStyle(fontSize: 13, color: _expired ? cs.error : cs.onSurfaceVariant)),
              const SizedBox(height: 6),
              for (final a in widget.approvers)
                RadioListTile<String>(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  value: '${a['account_id']}',
                  groupValue: _approver,
                  title: Text('${a['name']}'),
                  onChanged: _busy ? null : (v) => setState(() => _approver = v),
                ),
            ] else ...[
              Text('Le enviamos un código al correo de $_approverName. Pídeselo y escríbelo aquí.', style: const TextStyle(fontSize: 13)),
              const SizedBox(height: 10),
              TextField(
                controller: _code,
                autofocus: true,
                keyboardType: TextInputType.number,
                maxLength: 6,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 26, letterSpacing: 8, fontWeight: FontWeight.w800),
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                decoration: const InputDecoration(counterText: '', border: OutlineInputBorder(), isDense: true),
                onSubmitted: (_) => _confirm(),
              ),
              const SizedBox(height: 6),
              Center(child: Text('Vence en ${_mmss(_left)}', style: TextStyle(fontWeight: FontWeight.w700, color: _left <= 30 ? cs.error : cs.onSurfaceVariant))),
            ],
            if (_error != null)
              Padding(padding: const EdgeInsets.only(top: 8), child: Text(_error!, style: TextStyle(fontSize: 12.5, color: cs.error, fontWeight: FontWeight.w700))),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Cancelar')),
        if (waiting) TextButton(onPressed: _busy ? null : () => setState(() { _timer?.cancel(); _codeId = null; _expires = null; _error = null; }), child: const Text('Elegir a otra persona')),
        FilledButton(
          onPressed: _busy ? null : (waiting ? _confirm : _send),
          child: _busy ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : Text(waiting ? 'Confirmar' : (_expired ? 'Enviar otro código' : 'Enviar código')),
        ),
      ],
    );
  }
}
