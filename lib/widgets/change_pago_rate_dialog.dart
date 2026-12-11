import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../models/cobranza.dart';
import '../screens/cobranza_register_screen.dart' show fmtMoney;
import '../services/supabase_service.dart';
import '../utils/thousands_formatter.dart';

/// Cobranza cambia la tasa de un pago en Bs o pesos (el cliente recibió o se cobró a destiempo y toma la tasa actual).
/// Se escribe la tasa o los dólares que se quieren recibir: el otro dato se calcula solo. Queda en el historial con el motivo.
/// Devuelve true si se guardó el cambio.
Future<bool> showChangePagoRateDialog(BuildContext context, CobranzaPago p) async {
  final amount = p.amount;
  final rateCtrl = TextEditingController(text: formatNumberForInput(p.rate));
  final usdCtrl = TextEditingController(text: formatNumberForInput(p.amountUsd));
  final reasonCtrl = TextEditingController();
  String? error;
  var busy = false;
  final done = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(builder: (ctx, setD) {
      final cs = Theme.of(ctx).colorScheme;
      final rate = parseFormattedNumber(rateCtrl.text) ?? 0;
      final usd = rate > 0 ? (amount / rate * 100).round() / 100 : 0.0;
      final cambia = (rate - p.rate).abs() > 0.0001;
      return AlertDialog(
        title: const Text('Cambiar la tasa del pago'),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(color: cs.surfaceContainerHighest.withAlpha(110), borderRadius: BorderRadius.circular(10)),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('${p.clientName}${p.saleNumber == null ? '' : ' · Pedido #${p.saleNumber}'}', style: const TextStyle(fontWeight: FontWeight.w800)),
                  const SizedBox(height: 4),
                  Text('Monto pagado: ${fmtMoney(amount, p.currency)}', style: const TextStyle(fontSize: 13)),
                  Text('Tasa actual: ${NumberFormat('#,##0.00##', 'es').format(p.rate)}  ·  equivale a ${fmtMoney(p.amountUsd, 'USD')}', style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant)),
                ]),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: rateCtrl,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: [ThousandsInputFormatter()],
                onChanged: (_) => setD(() {
                  error = null;
                  final r = parseFormattedNumber(rateCtrl.text) ?? 0;
                  if (r > 0) usdCtrl.text = formatNumberForInput((amount / r * 100).round() / 100);
                }),
                decoration: InputDecoration(labelText: 'Nueva tasa (${p.currency} por dólar)', border: const OutlineInputBorder(), isDense: true),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: usdCtrl,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: [ThousandsInputFormatter()],
                onChanged: (_) => setD(() {
                  error = null;
                  final u = parseFormattedNumber(usdCtrl.text) ?? 0;
                  if (u > 0) rateCtrl.text = formatNumberForInput((amount / u * 10000).round() / 10000);
                }),
                decoration: const InputDecoration(labelText: 'o: dólares que se quieren recibir', prefixText: '\$ ', border: OutlineInputBorder(), isDense: true, helperText: 'Escribe la tasa o los dólares: el otro dato se calcula solo'),
              ),
              const SizedBox(height: 12),
              TextField(controller: reasonCtrl, onChanged: (_) => setD(() => error = null), decoration: const InputDecoration(labelText: 'Motivo del cambio *', hintText: 'Ej: el cliente pagó a destiempo y toma la tasa actual', border: OutlineInputBorder(), isDense: true)),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(color: cambia ? cs.primaryContainer.withAlpha(120) : null, borderRadius: BorderRadius.circular(10), border: cambia ? null : Border.all(color: cs.outlineVariant)),
                child: Text(
                  cambia ? 'Se recibirá ${fmtMoney(usd, 'USD')} (antes ${fmtMoney(p.amountUsd, 'USD')}). Se actualizan la factura y el movimiento del banco.' : 'Cambia la tasa para ver cuánto se recibiría.',
                  style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
                ),
              ),
              if (error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(error!, style: TextStyle(color: cs.error, fontWeight: FontWeight.w700, fontSize: 12.5))),
            ]),
          ),
        ),
        actions: [
          TextButton(onPressed: busy ? null : () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(
            onPressed: busy
                ? null
                : () async {
                    if (rate <= 0) return setD(() => error = 'Escribe una tasa mayor que cero');
                    if (!cambia) return setD(() => error = 'La tasa es la misma: no hay nada que cambiar');
                    if (reasonCtrl.text.trim().length < 5) return setD(() => error = 'Escribe el motivo del cambio');
                    setD(() {
                      busy = true;
                      error = null;
                    });
                    try {
                      await SupabaseService.changeCobranzaPagoRate(pagoId: p.id, rate: rate, reason: reasonCtrl.text.trim());
                      if (ctx.mounted) Navigator.pop(ctx, true);
                    } catch (e) {
                      setD(() {
                        busy = false;
                        error = '$e'.replaceFirst(RegExp(r'^.*?message: '), '').replaceAll(RegExp(r', code:.*$'), '');
                      });
                    }
                  },
            child: const Text('Guardar tasa'),
          ),
        ],
      );
    }),
  );
  return done == true;
}
