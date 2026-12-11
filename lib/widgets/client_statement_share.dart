import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:intl/intl.dart';
import 'package:share_plus/share_plus.dart';
import '../models/cobranza.dart' show CobranzaRates, methodByKey;
import '../models/payment_setup.dart';
import '../services/supabase_service.dart';
import '../utils/file_download.dart';
import '../utils/open_maps.dart';

/// Una factura pendiente del cliente, tal como sale en el resumen que se comparte.
class StatementRow {
  final int number;
  final DateTime? issued;
  final DateTime? due;
  final double balance;
  const StatementRow({required this.number, this.issued, this.due, required this.balance});

  int get daysOverdue {
    if (due == null) return 0;
    final t = DateTime.now();
    final d = DateTime(t.year, t.month, t.day).difference(DateTime(due!.year, due!.month, due!.day)).inDays;
    return d > 0 ? d : 0;
  }
}

final _m = NumberFormat('#,##0.00', 'es');
final _mCop = NumberFormat('#,##0', 'es');
final _d = DateFormat('dd/MM/yyyy');

/// Monto convertido a la moneda de un método de pago.
typedef _Converted = ({double amount, String currency});

/// Resumen de cuenta de un cliente como imagen lista para compartir por WhatsApp, con el
/// monto y los datos de la cuenta según el método de pago que el vendedor elija (Bs, Efectivo,
/// Zelle, USDT/Binance, pesos colombianos…). Muestra una vista previa; al tocar «Compartir» se
/// genera la imagen (PNG) y se abre el menú de compartir del teléfono/navegador (ahí se elige
/// WhatsApp y el contacto). Si el navegador no deja compartir archivos, se descarga la imagen y
/// se abre WhatsApp para adjuntarla.
Future<void> showClientStatementShare(BuildContext context, {required String company, required String clientName, String? phone, required List<StatementRow> rows}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
    builder: (_) => _StatementSheet(company: company, clientName: clientName, phone: phone, rows: rows),
  );
}

class _StatementSheet extends StatefulWidget {
  final String company;
  final String clientName;
  final String? phone;
  final List<StatementRow> rows;
  const _StatementSheet({required this.company, required this.clientName, this.phone, required this.rows});

  @override
  State<_StatementSheet> createState() => _StatementSheetState();
}

class _StatementSheetState extends State<_StatementSheet> {
  final _key = GlobalKey();
  bool _busy = false;
  List<PaymentMethodCfg>? _methods;
  PaymentMethodCfg? _selected;
  PaymentAccountCfg? _account; // cuenta elegida, cuando el método tiene más de una activa (ej. dos cuentas en Bs)
  String? _currency; // moneda elegida para el método actual, cuando admite más de una (ej. Efectivo: USD o COP)
  double? _vesRate;
  double? _copRate;

  @override
  void initState() {
    super.initState();
    SupabaseService.getPaymentSetup().then((s) {
      if (!mounted) return;
      final ms = [for (final m in s.methods) if (m.active) m];
      PaymentMethodCfg? pick;
      for (final m in ms) {
        if (!m.cash && m.activeAccounts.isNotEmpty) {
          pick = m;
          break;
        }
      }
      setState(() {
        _methods = ms;
        _select(pick ?? (ms.isNotEmpty ? ms.first : null));
      });
    }).catchError((_) {
      if (mounted) setState(() => _methods = const []);
    });
    SupabaseService.getCobranzaRates().then((CobranzaRates r) {
      if (mounted) setState(() {
        _vesRate = r.ves;
        _copRate = r.cop;
      });
    }).catchError((_) {});
  }

  double get _totalUsd => widget.rows.fold<double>(0, (s, r) => s + r.balance);

  /// Monedas que de verdad se pueden mostrar/convertir para un método (USD, Bs o pesos colombianos),
  /// según lo que admite ese método -- ej. Efectivo admite USD y COP, Zelle solo USD.
  List<String> _currenciesFor(PaymentMethodCfg m) {
    final l = [for (final c in m.currencies) if (c == 'USD' || c == 'VES' || c == 'COP') c];
    return l.isEmpty ? const ['USD'] : l;
  }

  void _select(PaymentMethodCfg? m) {
    _selected = m;
    _currency = m == null ? null : _currenciesFor(m).first;
    _account = (m != null && m.activeAccounts.isNotEmpty) ? m.activeAccounts.first : null;
  }

  _Converted? get _converted {
    final cur = _currency;
    if (cur == null) return null;
    if (cur == 'VES') {
      final r = _vesRate;
      if (r == null || r <= 0) return null;
      return (amount: _totalUsd * r, currency: 'VES');
    }
    if (cur == 'COP') {
      final r = _copRate;
      if (r == null || r <= 0) return null;
      return (amount: _totalUsd * r, currency: 'COP');
    }
    return (amount: _totalUsd, currency: 'USD');
  }

  /// Los datos de la cuenta (banco, teléfono, cédula…) van como texto del mensaje, no dentro de la
  /// imagen -- así el cliente los puede copiar y pegar directo desde WhatsApp.
  String? get _paymentText {
    final m = _selected;
    if (m == null) return null;
    final acc = _account;
    if (acc == null) return null;
    final vesLine = (_currency == 'VES' && _vesRate != null && _vesRate! > 0) ? '*REF: Bs ${_m.format(_vesRate)}*\n*Tasa referencial, puede variar.*' : null;
    final copLine = (_currency == 'COP' && _copRate != null && _copRate! > 0) ? '*REF: \$${_mCop.format(_copRate)} COP*\n*Tasa referencial, puede variar.*' : null;
    return m.shareOne(acc, vesRateLine: vesLine, copRateLine: copLine);
  }

  Future<Uint8List> _capture() async {
    final boundary = _key.currentContext!.findRenderObject() as RenderRepaintBoundary;
    final img = await boundary.toImage(pixelRatio: 3);
    final data = await img.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List();
  }

  Future<void> _share() async {
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final bytes = await _capture();
      final name = 'Resumen de cuenta - ${widget.clientName}.png'.replaceAll(RegExp(r'[\\/:*?"<>|]'), ' ');
      final text = _paymentText;
      try {
        await Share.shareXFiles([XFile.fromData(bytes, mimeType: 'image/png', name: name)], text: text, fileNameOverrides: [name]);
      } catch (_) {
        // el navegador no permite compartir archivos: se descarga la imagen y se abre WhatsApp (con los datos de pago ya escritos) para adjuntarla
        await saveBytes(bytes, name, 'image/png');
        final digits = (widget.phone ?? '').replaceAll(RegExp(r'[^0-9]'), '');
        final query = text == null ? '' : '?text=${Uri.encodeComponent(text)}';
        await openLinkSameTab(Uri.parse('https://wa.me/$digits$query'));
        messenger.showSnackBar(SnackBar(duration: const Duration(seconds: 8), content: Text('Se descargó la imagen. En WhatsApp adjúntala con el clip (Galería) y envíala.')));
      }
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('No se pudo generar la imagen: $e')));
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final ms = _methods;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.92),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Resumen para el cliente', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
            const SizedBox(height: 10),
            if (ms == null)
              const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()))
            else if (ms.isNotEmpty) ...[
              Text('Método de pago', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: cs.onSurfaceVariant)),
              const SizedBox(height: 6),
              SizedBox(
                height: 38,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: ms.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 8),
                  itemBuilder: (_, i) {
                    final m = ms[i];
                    final sel = identical(m, _selected);
                    return ChoiceChip(
                      visualDensity: VisualDensity.compact,
                      avatar: Icon(methodByKey(m.base).icon, size: 15),
                      label: Text(m.label, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                      selected: sel,
                      onSelected: (_) => setState(() => _select(m)),
                    );
                  },
                ),
              ),
              if (_selected != null && _currenciesFor(_selected!).length > 1) ...[
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  children: [
                    for (final cur in _currenciesFor(_selected!))
                      ChoiceChip(
                        visualDensity: VisualDensity.compact,
                        label: Text(cur == 'VES' ? 'Bs' : (cur == 'COP' ? 'COP' : 'USD'), style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                        selected: _currency == cur,
                        onSelected: (_) => setState(() => _currency = cur),
                      ),
                  ],
                ),
              ],
              if (_selected != null && _selected!.activeAccounts.length > 1) ...[
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final a in _selected!.activeAccounts)
                      ChoiceChip(
                        visualDensity: VisualDensity.compact,
                        label: Text(a.label, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                        selected: identical(_account, a),
                        onSelected: (_) => setState(() => _account = a),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 10),
            ],
            Flexible(
              child: SingleChildScrollView(
                child: RepaintBoundary(
                  key: _key,
                  child: _StatementCard(
                    company: widget.company,
                    clientName: widget.clientName,
                    rows: widget.rows,
                    method: _selected,
                    converted: _converted,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              height: 46,
              child: FilledButton.icon(
                style: FilledButton.styleFrom(backgroundColor: const Color(0xFF25D366)),
                onPressed: _busy ? null : _share,
                icon: _busy ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white)) : const Icon(Icons.send_rounded, size: 18),
                label: const Text('Compartir por WhatsApp'),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

/// La imagen en sí: fondo blanco y colores fijos (no cambia con el modo oscuro) para que se vea igual en el WhatsApp del cliente.
class _StatementCard extends StatelessWidget {
  final String company;
  final String clientName;
  final List<StatementRow> rows;
  final PaymentMethodCfg? method;
  final _Converted? converted;
  const _StatementCard({required this.company, required this.clientName, required this.rows, this.method, this.converted});

  String _fmtConverted(_Converted c) => switch (c.currency) {
        'VES' => 'Bs ${_m.format(c.amount)}',
        'COP' => '\$${_mCop.format(c.amount)} COP',
        _ => '\$${_m.format(c.amount)}',
      };

  @override
  Widget build(BuildContext context) {
    const ink = Color(0xFF222222), mute = Color(0xFF6B6560), orange = Color(0xFFF26A1B);
    final total = rows.fold<double>(0, (s, r) => s + r.balance);
    final overdue = rows.where((r) => r.daysOverdue > 0).fold<double>(0, (s, r) => s + r.balance);
    final m = method;
    final c = converted;
    return Container(
      color: Colors.white,
      padding: const EdgeInsets.all(16),
      child: DefaultTextStyle(
        style: const TextStyle(color: ink, fontSize: 13),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          Text(company.isEmpty ? 'Estado de cuenta' : company, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 15, color: orange)),
          const SizedBox(height: 2),
          Text('Resumen de cuenta · ${_d.format(DateTime.now())}', style: const TextStyle(fontSize: 11.5, color: mute)),
          const Divider(height: 18),
          Text(clientName, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
          const SizedBox(height: 8),
          for (final r in rows)
            Container(
              padding: const EdgeInsets.symmetric(vertical: 7),
              decoration: const BoxDecoration(border: Border(top: BorderSide(color: Color(0xFFE8E2DA)))),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('Pedido #${r.number}', style: const TextStyle(fontWeight: FontWeight.w700)),
                    Text('Emitida ${r.issued == null ? '—' : _d.format(r.issued!)} · Vence ${r.due == null ? '—' : _d.format(r.due!)}', style: const TextStyle(fontSize: 11.5, color: mute)),
                  ]),
                ),
                Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                  Text('\$${_m.format(r.balance)}', style: const TextStyle(fontWeight: FontWeight.w800)),
                  if (r.daysOverdue > 0)
                    Container(
                      margin: const EdgeInsets.only(top: 2),
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                      decoration: BoxDecoration(color: const Color(0xFFFDE3E1), borderRadius: BorderRadius.circular(6)),
                      child: Text('VENCIDA · ${r.daysOverdue} d', style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w800, color: Color(0xFFB91C1C))),
                    ),
                ]),
              ]),
            ),
          const Divider(height: 14),
          Row(children: [
            const Expanded(child: Text('Total por pagar', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 14))),
            Text('\$${_m.format(total)}', style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 17, color: orange)),
          ]),
          if (overdue > 0.004)
            Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Row(children: [
                const Expanded(child: Text('De los cuales vencido', style: TextStyle(fontSize: 12, color: mute))),
                Text('\$${_m.format(overdue)}', style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: Color(0xFFB91C1C))),
              ]),
            ),
          const SizedBox(height: 10),
          if (m != null && c != null)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(color: const Color(0xFFFFF3E8), borderRadius: BorderRadius.circular(10), border: Border.all(color: const Color(0xFFF7C99A))),
              child: Row(children: [
                Expanded(child: Text('Pagar con ${m.label}', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13))),
                Text(_fmtConverted(c), style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 15, color: orange)),
              ]),
            )
          else
            const Text('Gracias por su preferencia. Para pagar, solicite los datos de las cuentas autorizadas.', style: TextStyle(fontSize: 10.5, color: mute)),
        ]),
      ),
    );
  }
}
