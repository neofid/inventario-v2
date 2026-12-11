import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';
import '../models/cobranza.dart' show CobranzaRates;
import '../models/payment_setup.dart';
import '../services/role_session.dart';
import '../services/supabase_service.dart';

/// Cuentas autorizadas para pagar: el vendedor las ve y las manda al cliente por WhatsApp o correo.
Future<void> showPaymentAccounts(BuildContext context) {
  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
    builder: (ctx) => const _PaymentAccountsSheet(),
  );
}

class _PaymentAccountsSheet extends StatefulWidget {
  const _PaymentAccountsSheet();

  @override
  State<_PaymentAccountsSheet> createState() => _PaymentAccountsSheetState();
}

class _PaymentAccountsSheetState extends State<_PaymentAccountsSheet> {
  List<PaymentMethodCfg>? _methods;
  String? _error;
  double? _vesRate; // tasa del día (Bs por dólar)
  double? _copRate; // tasa del día (pesos colombianos por dólar)
  String _rateNote = 'REF válida según el horario de actualización.';

  @override
  void initState() {
    super.initState();
    SupabaseService.getPaymentSetup().then((s) {
      if (mounted) setState(() => _methods = [for (final m in s.methods) if (m.active && !m.cash && m.activeAccounts.isNotEmpty) m]);
    }).catchError((Object e) {
      if (mounted) setState(() => _error = '$e');
    });
    // tasa del día y la nota de que varía entre los horarios de actualización configurados
    SupabaseService.getCobranzaRates().then((CobranzaRates r) {
      if (mounted) setState(() {
        _vesRate = r.ves;
        _copRate = r.cop;
      });
    }).catchError((_) {});
    SupabaseService.getVesRateSettings().then((c) {
      if (c.mode == 'franjas' && c.windows.isNotEmpty) {
        String h12(String v) {
          final p = v.length >= 5 ? v.substring(0, 5).split(':') : v.split(':');
          final h = int.tryParse(p[0]) ?? 0;
          return '${h % 12 == 0 ? 12 : h % 12}:${p.length > 1 ? p[1] : '00'} ${h < 12 ? 'a. m.' : 'p. m.'}';
        }
        final starts = [for (final w in c.windows) h12(w.start)];
        final txt = starts.length == 2 ? 'los dos horarios de actualización: ${starts[0]} y ${starts[1]}' : 'los horarios de actualización: ${starts.join(', ')}';
        if (mounted) setState(() => _rateNote = 'REF válida según $txt');
      }
    }).catchError((_) {});
  }

  /// Tasa del día y su nota, en el formato de los mensajes (se envía debajo de las cuentas en bolívares).
  String? get _rateLine {
    final r = _vesRate;
    if (r == null || r <= 0) return null;
    return '*REF: Bs ${NumberFormat('#,##0.00', 'es').format(r)}*\n*$_rateNote*';
  }

  /// Igual que [_rateLine], pero para las cuentas en pesos colombianos (Bancolombia).
  String? get _copRateLine {
    final r = _copRate;
    if (r == null || r <= 0) return null;
    return '*REF: \$${NumberFormat('#,##0', 'es').format(r)} COP*\n*$_rateNote*';
  }

  String get _text => paymentShareText(_methods ?? const [], RoleSession.companyName, vesRateLine: _rateLine, copRateLine: _copRateLine);

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final ms = _methods;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.85),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Métodos de pago', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
            const SizedBox(height: 4),
            Text('Solo estas cuentas están autorizadas para recibir pagos.', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
            const SizedBox(height: 8),
            if (_error != null) Text(_error!, style: TextStyle(color: cs.error)),
            if (ms == null && _error == null) const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator())),
            if (ms != null) ...[
              Flexible(
                child: ListView(shrinkWrap: true, children: [
                  for (final m in ms) ...[
                    Padding(padding: const EdgeInsets.only(top: 8, bottom: 4), child: Text(m.label, style: TextStyle(fontWeight: FontWeight.w800, color: cs.primary))),
                    for (final a in m.activeAccounts)
                      Container(
                        width: double.infinity,
                        margin: const EdgeInsets.only(bottom: 6),
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(color: cs.surfaceContainerHighest.withAlpha(120), borderRadius: BorderRadius.circular(10)),
                        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Expanded(
                            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Text(a.label, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                              for (final i in a.copyItems)
                                Padding(
                                  padding: const EdgeInsets.only(top: 2),
                                  child: Text.rich(TextSpan(style: const TextStyle(fontSize: 12.5), children: [TextSpan(text: '${i.label}:', style: const TextStyle(fontWeight: FontWeight.w800)), TextSpan(text: '   ${i.show}')])),
                                ),
                              if ((a.notes ?? '').trim().isNotEmpty) Text(a.notes!.trim(), style: const TextStyle(fontSize: 12, color: Color(0xFFB45309), fontWeight: FontWeight.w700)),
                            ]),
                          ),
                          IconButton(
                            tooltip: 'Enviar esta cuenta por WhatsApp',
                            visualDensity: VisualDensity.compact,
                            onPressed: () => launchUrl(Uri.parse('https://wa.me/?text=${Uri.encodeComponent(m.shareOne(a, vesRateLine: _rateLine, copRateLine: _copRateLine))}'), mode: LaunchMode.externalApplication),
                            icon: const Icon(Icons.send_rounded, size: 19, color: Color(0xFF25D366)),
                          ),
                          IconButton(
                            tooltip: 'Copiar esta cuenta',
                            visualDensity: VisualDensity.compact,
                            onPressed: () {
                              Clipboard.setData(ClipboardData(text: m.shareOne(a, vesRateLine: _rateLine, copRateLine: _copRateLine)));
                              ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('${a.label} copiada')));
                            },
                            icon: const Icon(Icons.copy_rounded, size: 18),
                          ),
                        ]),
                      ),
                    if (m.isVes && _vesRate != null && _vesRate! > 0)
                      Container(
                        width: double.infinity,
                        margin: const EdgeInsets.only(bottom: 6),
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(color: cs.primaryContainer.withAlpha(90), borderRadius: BorderRadius.circular(10)),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text('REF: Bs ${NumberFormat('#,##0.00', 'es').format(_vesRate)}', style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800)),
                          const SizedBox(height: 2),
                          Text(_rateNote, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: Color(0xFFB45309))),
                        ]),
                      ),
                    if (m.isCop && _copRate != null && _copRate! > 0)
                      Container(
                        width: double.infinity,
                        margin: const EdgeInsets.only(bottom: 6),
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(color: cs.primaryContainer.withAlpha(90), borderRadius: BorderRadius.circular(10)),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text('REF: \$${NumberFormat('#,##0', 'es').format(_copRate)} COP', style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800)),
                          const SizedBox(height: 2),
                          Text(_rateNote, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: Color(0xFFB45309))),
                        ]),
                      ),
                  ],
                ]),
              ),
              const SizedBox(height: 10),
              Row(children: [
                Expanded(
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(backgroundColor: const Color(0xFF25D366)),
                    onPressed: ms.isEmpty ? null : () => launchUrl(Uri.parse('https://wa.me/?text=${Uri.encodeComponent(_text)}'), mode: LaunchMode.externalApplication),
                    icon: const Icon(Icons.send_rounded, size: 18),
                    label: const Text('WhatsApp'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: ms.isEmpty
                        ? null
                        : () => launchUrl(Uri.parse('mailto:?subject=${Uri.encodeComponent('Cuentas para pagos - ${RoleSession.companyName}')}&body=${Uri.encodeComponent(_text.replaceAll('*', ''))}')),
                    icon: const Icon(Icons.email_outlined, size: 18),
                    label: const Text('Correo'),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton.outlined(
                  tooltip: 'Copiar',
                  onPressed: ms.isEmpty
                      ? null
                      : () {
                          Clipboard.setData(ClipboardData(text: _text));
                          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Cuentas copiadas')));
                        },
                  icon: const Icon(Icons.copy_rounded),
                ),
              ]),
            ],
          ]),
        ),
      ),
    );
  }
}
