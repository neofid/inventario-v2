import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;
import '../models/payment_setup.dart';
import '../services/supabase_service.dart';
import '../utils/ve_banks.dart';
import '../widgets/binance_accounts_sheet.dart';

/// Flujo de caja · Bancos: métodos de pago y sus cuentas. Se pueden agregar métodos, activarlos o desactivarlos, y
/// agregar cuentas a cada método (p. ej. dos cuentas de Zelle) y activarlas o desactivarlas. Lo que esté activo es lo que
/// se ofrece al cobrar.
class PaymentMethodsScreen extends StatefulWidget {
  final VoidCallback onClose;
  const PaymentMethodsScreen({super.key, required this.onClose});

  @override
  State<PaymentMethodsScreen> createState() => _PaymentMethodsScreenState();
}

class _PaymentMethodsScreenState extends State<PaymentMethodsScreen> {
  bool _loading = true;
  String? _error;
  PaymentSetup? _setup;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final st = await SupabaseService.getPaymentSetup();
      if (!mounted) return;
      setState(() {
        _setup = st;
        _loading = false;
        _error = null;
      });
    } catch (e) {
      if (mounted) setState(() {
            _loading = false;
            _error = _msg(e);
          });
    }
  }

  String _msg(Object e) => e is PostgrestException ? e.message : '$e';

  Future<void> _run(Future<void> Function() f) async {
    try {
      await f();
      await _load();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_msg(e))));
    }
  }

  Future<void> _methodDialog([PaymentMethodCfg? m]) async {
    final name = TextEditingController(text: m?.label ?? '');
    final cur = <String>{...(m?.currencies ?? const ['USD'])};
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: Text(m == null ? 'Agregar método de pago' : 'Editar método'),
          content: SizedBox(
            width: 380,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              TextField(controller: name, autofocus: true, decoration: const InputDecoration(labelText: 'Nombre (p. ej. PayPal)', border: OutlineInputBorder())),
              if (m == null || !m.builtin) ...[
                const SizedBox(height: 14),
                const Text('Moneda en la que se recibe', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                const SizedBox(height: 6),
                Wrap(spacing: 8, children: [
                  for (final c in const {'USD': 'Dólares', 'COP': 'Pesos', 'VES': 'Bolívares'}.entries)
                    FilterChip(
                      label: Text(c.value),
                      selected: cur.contains(c.key),
                      onSelected: (v) => setD(() => v ? cur.add(c.key) : cur.remove(c.key)),
                    ),
                ]),
              ],
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
            FilledButton(onPressed: name.text.trim().isEmpty || cur.isEmpty ? null : () => Navigator.pop(ctx, true), child: const Text('Guardar')),
          ],
        ),
      ),
    );
    if (ok != true) return;
    await _run(() => SupabaseService.savePaymentMethod(id: m?.id, label: name.text.trim(), currencies: cur.toList()));
  }

  Future<void> _accountDialog(PaymentMethodCfg m, [PaymentAccountCfg? a]) async {
    final name = TextEditingController(text: a?.label ?? '');
    final detail = TextEditingController(text: a?.detail ?? '');
    final notes = TextEditingController(text: a?.notes ?? '');
    final doc = TextEditingController(text: a?.docNumber ?? '');
    final holder = TextEditingController(text: a?.holder ?? '');
    var docType = a?.docType ?? 'V';
    String? bank = a?.bank; // banco (cuentas en bolívares)
    var kind = a == null ? 'cuenta' : (a.isAccountNumber ? 'cuenta' : 'pago_movil'); // número de cuenta o pago móvil
    final bs = m.base == 'transferencia_ves' || m.currencies.contains('VES'); // cuentas en bolívares: cédula o RIF
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: Text(a == null ? 'Agregar cuenta a ${m.label}' : 'Editar cuenta'),
          content: SizedBox(
            width: 380,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(controller: name, autofocus: true, onChanged: (_) => setD(() {}), decoration: const InputDecoration(labelText: 'Nombre de la cuenta (p. ej. Cuenta 1)', border: OutlineInputBorder())),
              const SizedBox(height: 12),
              if (bs) ...[
                DropdownButtonFormField<String>(
                  initialValue: bank,
                  isExpanded: true,
                  menuMaxHeight: 320,
                  decoration: const InputDecoration(labelText: 'Banco', border: OutlineInputBorder()),
                  items: [
                    for (final b in kVeBanks) DropdownMenuItem(value: veBankLabel(b), child: Text(veBankLabel(b), overflow: TextOverflow.ellipsis)),
                    if (bank != null && !kVeBanks.any((b) => veBankLabel(b) == bank)) DropdownMenuItem(value: bank, child: Text(bank!, overflow: TextOverflow.ellipsis)),
                  ],
                  onChanged: (v) => setD(() => bank = v),
                ),
                const SizedBox(height: 12),
              ],
              if (bs) ...[
                SegmentedButton<String>(
                  segments: const [ButtonSegment(value: 'cuenta', label: Text('Cuenta')), ButtonSegment(value: 'pago_movil', label: Text('Pago móvil'))],
                  selected: {kind},
                  onSelectionChanged: (v) => setD(() => kind = v.first),
                ),
                const SizedBox(height: 12),
              ],
              TextField(
                controller: detail,
                keyboardType: bs ? TextInputType.phone : null,
                decoration: InputDecoration(
                    labelText: bs ? (kind == 'cuenta' ? 'Número de cuenta (20 dígitos)' : 'Teléfono del pago móvil') : 'Correo, teléfono o número de cuenta',
                    border: const OutlineInputBorder()),
              ),
              if (bs) ...[
                const SizedBox(height: 12),
                Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  SizedBox(
                    width: 84,
                    child: DropdownButtonFormField<String>(
                      initialValue: docType,
                      isExpanded: true,
                      decoration: const InputDecoration(labelText: 'Tipo', border: OutlineInputBorder(), isDense: true),
                      items: const [
                        DropdownMenuItem(value: 'V', child: Text('V')),
                        DropdownMenuItem(value: 'E', child: Text('E')),
                        DropdownMenuItem(value: 'J', child: Text('J')),
                        DropdownMenuItem(value: 'G', child: Text('G')),
                        DropdownMenuItem(value: 'P', child: Text('P')),
                        DropdownMenuItem(value: 'C', child: Text('C')),
                      ],
                      onChanged: (v) => setD(() => docType = v ?? docType),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: doc,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: 'Cédula o RIF', helperText: 'V, E: cédula · J, G, C: RIF · P: pasaporte', border: OutlineInputBorder(), isDense: true),
                    ),
                  ),
                ]),
                const SizedBox(height: 12),
                TextField(controller: holder, textCapitalization: TextCapitalization.characters, decoration: const InputDecoration(labelText: 'Titular (opcional)', helperText: 'Ej.: DISTRIBUCIONES & SERVICIOS DE VENEZUELA, C.A.', border: OutlineInputBorder(), isDense: true)),
              ],
              const SizedBox(height: 12),
              TextField(
                controller: notes,
                minLines: 1,
                maxLines: 3,
                decoration: const InputDecoration(labelText: 'Condiciones (opcional)', helperText: 'Ej.: Monto mínimo \$300 · Concepto: dejar en blanco', border: OutlineInputBorder()),
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
            FilledButton(onPressed: name.text.trim().isEmpty ? null : () => Navigator.pop(ctx, true), child: const Text('Guardar')),
          ],
        ),
      ),
    );
    if (ok != true) return;
    await _run(() => SupabaseService.savePaymentAccount(id: a?.id, methodId: m.id, label: name.text.trim(), detail: detail.text.trim(), bank: bs ? bank : null, docType: bs ? docType : null, docNumber: bs ? doc.text.trim() : null, holder: bs ? holder.text.trim() : null, kind: bs ? kind : null, notes: notes.text.trim()));
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(8, 4, 16, 0),
        child: Row(children: [
          // el camino (Flujo de caja › Bancos › Métodos de pago) y la flecha de volver están en la barra superior
          const Spacer(),
          FilledButton.icon(onPressed: _loading ? null : () => _methodDialog(), icon: const Icon(Icons.add_rounded, size: 18), label: const Text('Método')),
        ]),
      ),
      Expanded(
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : _error != null
                ? Center(child: Text(_error!, style: TextStyle(color: cs.error)))
                : LayoutBuilder(builder: (context, box) {
                    // 3 métodos por columna en pantalla ancha, 2 en mediana y 1 en celular
                    final cols = box.maxWidth >= 1000 ? 3 : (box.maxWidth >= 640 ? 2 : 1);
                    final w = (box.maxWidth.clamp(0, 1300) - 32 - 10 * (cols - 1)) / cols;
                    return Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 1300),
                        child: ListView(padding: const EdgeInsets.all(16), children: [
                          Text('Lo que esté activo es lo que se ofrece al cobrar. Si un método tiene más de una cuenta, al cobrar se elige a cuál se transfirió.',
                              style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant)),
                          const SizedBox(height: 10),
                          Wrap(spacing: 10, children: [
                            for (final m in _setup!.methods) SizedBox(width: w, child: _methodCard(m, cs)),
                          ]),
                        ]),
                      ),
                    );
                  }),
      ),
    ]);
  }

  Widget _methodCard(PaymentMethodCfg m, ColorScheme cs) {
    final cashLike = m.cash; // el efectivo no tiene cuentas
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      color: m.active ? null : cs.surfaceContainerHighest.withAlpha(120),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(m.label, style: TextStyle(fontWeight: FontWeight.w800, fontSize: 14.5, color: m.active ? null : cs.onSurfaceVariant)),
                Text(
                  '${m.builtin ? 'Predeterminado' : 'Agregado'} · ${m.base == 'binance_pay' ? 'USDT (cuenta como dólares)' : m.currencies.map((c) => c == 'USD' ? 'Dólares' : (c == 'COP' ? 'Pesos' : 'Bolívares')).join(', ')}',
                  style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
                ),
              ]),
            ),
            IconButton(tooltip: 'Editar método', onPressed: () => _methodDialog(m), icon: const Icon(Icons.edit_outlined, size: 19)),
            Switch(value: m.active, onChanged: (v) => _run(() => SupabaseService.setPaymentMethodActive(m.id, v))),
          ]),
          if (cashLike)
            Padding(padding: const EdgeInsets.only(top: 4, right: 8), child: Text('El efectivo no usa cuentas: queda en tránsito con quien cobra.', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)))
          else ...[
            const Divider(height: 18),
            if (m.accounts.isEmpty)
              Padding(padding: const EdgeInsets.only(bottom: 4, right: 8), child: Text('Sin cuentas: al cobrar no se pregunta la cuenta.', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)))
            else
              for (final a in m.accounts)
                Row(children: [
                  Icon(Icons.account_balance_wallet_outlined, size: 18, color: a.active ? cs.primary : cs.outline),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(a.label, style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13, color: a.active ? null : cs.onSurfaceVariant)),
                      if ((a.detail ?? '').isNotEmpty || a.docLabel != null || (a.bank ?? '').isNotEmpty)
                        Text([if ((a.bank ?? '').isNotEmpty) a.bank!, if ((a.detail ?? '').isNotEmpty) a.detail!, if (a.docLabel != null) a.docLabel!].join(' · '), style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                      if ((a.notes ?? '').trim().isNotEmpty)
                        Text(a.notes!.trim(), style: const TextStyle(fontSize: 11.5, color: Color(0xFFB45309), fontWeight: FontWeight.w600)),
                      // cuenta desactivada: se puede dejar que Cobranza y los vendedores sigan registrando pagos con ella
                      if (!a.active)
                        InkWell(
                          onTap: () => _run(() => SupabaseService.setPaymentAccountKeep(a.id, !a.keepRegistrable)),
                          child: Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Row(mainAxisSize: MainAxisSize.min, children: [
                              SizedBox(height: 24, width: 24, child: Checkbox(value: a.keepRegistrable, visualDensity: VisualDensity.compact, onChanged: (v) => _run(() => SupabaseService.setPaymentAccountKeep(a.id, v ?? false)))),
                              const SizedBox(width: 6),
                              Flexible(child: Text('Seguir aceptando cobros en esta cuenta (no se muestra a los clientes)', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: cs.primary))),
                            ]),
                          ),
                        ),
                    ]),
                  ),
                  IconButton(tooltip: 'Editar cuenta', visualDensity: VisualDensity.compact, onPressed: () => _accountDialog(m, a), icon: const Icon(Icons.edit_outlined, size: 18)),
                  Switch(value: a.active, onChanged: (v) => _run(() => SupabaseService.setPaymentAccountActive(a.id, v))),
                ]),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(onPressed: () => _accountDialog(m), icon: const Icon(Icons.add_rounded, size: 18), label: const Text('Agregar cuenta')),
            ),
            if (m.base == 'binance_pay' && _setup?.manage == true)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(onPressed: () => showBinanceAccounts(context), icon: const Icon(Icons.sync_alt_rounded, size: 18), label: const Text('Conexión automática con Binance')),
              ),
          ],
        ]),
      ),
    );
  }
}
