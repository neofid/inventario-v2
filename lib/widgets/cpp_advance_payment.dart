import 'package:flutter/material.dart';
import '../models/payment_setup.dart';
import '../models/supplier.dart';
import '../services/supabase_service.dart';

/// Un pago a un proveedor que todavía no tiene factura (p. ej. para que arranque a producir o a comprar materia
/// prima): se busca el proveedor y se registra el pago; queda como saldo a favor suyo, igual que cuando se paga de
/// más una factura real. Devuelve true si se registró.
Future<bool> startCppAdvancePayment(BuildContext context) async {
  final picked = await showDialog<Supplier>(context: context, builder: (_) => const _SupplierPickDialog());
  if (picked == null || picked.id == null || !context.mounted) return false;
  return _showAdvanceDialog(context, picked);
}

class _SupplierPickDialog extends StatefulWidget {
  const _SupplierPickDialog();
  @override
  State<_SupplierPickDialog> createState() => _SupplierPickDialogState();
}

class _SupplierPickDialogState extends State<_SupplierPickDialog> {
  final _q = TextEditingController();
  List<Supplier> _all = [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final r = await SupabaseService.getSuppliers();
      if (!mounted) return;
      setState(() {
        _all = r;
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

  @override
  Widget build(BuildContext context) {
    final q = _q.text.trim().toLowerCase();
    final list = q.isEmpty ? _all : _all.where((s) => s.name.toLowerCase().contains(q) || (s.rif ?? '').toLowerCase().contains(q)).toList();
    return AlertDialog(
      title: const Text('¿A qué proveedor se le adelanta?'),
      content: SizedBox(
        width: 420,
        height: 400,
        child: Column(children: [
          TextField(
            controller: _q,
            autofocus: true,
            decoration: const InputDecoration(prefixIcon: Icon(Icons.search_rounded), hintText: 'Escribe el nombre o el RIF del proveedor', isDense: true),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                    ? Center(child: Text('No se pudieron cargar los proveedores: $_error'))
                    : list.isEmpty
                        ? const Center(child: Text('Ningún proveedor coincide.'))
                        : ListView.builder(
                            itemCount: list.length,
                            itemBuilder: (_, i) => ListTile(
                              dense: true,
                              title: Text(list[i].name),
                              subtitle: (list[i].rif ?? '').isEmpty ? null : Text(list[i].rif!),
                              onTap: () => Navigator.pop(context, list[i]),
                            ),
                          ),
          ),
        ]),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancelar'))],
    );
  }
}

Future<bool> _showAdvanceDialog(BuildContext context, Supplier supplier) async {
  List<({String kind, int? accountId, String currency, String label, double available})> sources;
  try {
    final r = await Future.wait([SupabaseService.getPaymentSetup(), SupabaseService.getCambioAvailable()]);
    final setup = r[0] as PaymentSetup;
    final av = r[1] as List<({String kind, int? accountId, String currency, double available})>;
    double availOf(String kind, int? id, String cur) => av.where((x) => x.kind == kind && x.accountId == id && x.currency == cur).firstOrNull?.available ?? 0;
    sources = [
      ('caja', null, 'USD', 'Caja (efectivo) · Dólares', availOf('caja', null, 'USD')),
      ('caja', null, 'COP', 'Caja (efectivo) · Pesos', availOf('caja', null, 'COP')),
      for (final m in setup.methods)
        if (m.base != 'efectivo')
          for (final acc in m.accounts)
            for (final cur in m.currencies)
              if ((m.active && acc.active) || acc.keepRegistrable || availOf('bank', acc.id, cur) > 0.004) ('bank', acc.id, cur, '${m.label} · ${acc.label}', availOf('bank', acc.id, cur)),
    ].map((t) => (kind: t.$1, accountId: t.$2, currency: t.$3, label: t.$4, available: t.$5)).toList();
  } catch (e) {
    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('No se pudieron cargar las cuentas: $e')));
    return false;
  }
  if (!context.mounted) return false;

  final amountCtrl = TextEditingController();
  final rateCtrl = TextEditingController();
  final notesCtrl = TextEditingController();
  ({String kind, int? accountId, String currency, String label, double available})? src;

  double num_(String t) => double.tryParse(t.replaceAll(',', '.')) ?? 0.0;
  String money(double v, String cur) => cur == 'VES' ? 'Bs ${v.toStringAsFixed(2)}' : (cur == 'COP' ? 'COP \$${v.toStringAsFixed(2)}' : '\$${v.toStringAsFixed(2)}');

  final result = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(builder: (ctx, setState) {
      final cs = Theme.of(ctx).colorScheme;
      final entered = num_(amountCtrl.text);
      final rate = num_(rateCtrl.text);
      final noFunds = src != null && entered > src!.available + 0.005;
      final needsRate = src != null && src!.currency != 'USD';
      final canPay = src != null && entered > 0 && !noFunds && (!needsRate || rate > 0);
      return AlertDialog(
        title: Text('Anticipo a ${supplier.name}'),
        content: SizedBox(
          width: (MediaQuery.of(context).size.width - 96).clamp(300.0, 620.0),
          child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Este monto queda como saldo a favor del proveedor: todavía no hay factura que cubrir.', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
            const SizedBox(height: 14),
            DropdownButtonFormField<({String kind, int? accountId, String currency, String label, double available})>(
              initialValue: src,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Sale de'),
              items: [
                for (final x in sources)
                  DropdownMenuItem(
                    value: x,
                    child: Row(children: [
                      Expanded(child: Text(x.label, overflow: TextOverflow.ellipsis)),
                      const SizedBox(width: 10),
                      Text(money(x.available, x.currency), style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: x.available > 0.004 ? cs.primary : cs.onSurfaceVariant)),
                    ]),
                  ),
              ],
              onChanged: (v) => setState(() => src = v),
            ),
            if (src != null)
              Padding(
                padding: const EdgeInsets.only(top: 6, left: 2),
                child: Text('Disponible: ${money(src!.available, src!.currency)}', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: noFunds ? cs.error : cs.onSurfaceVariant)),
              ),
            const SizedBox(height: 12),
            TextField(
              controller: amountCtrl,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              autofocus: true,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                labelText: 'Monto a adelantar',
                suffixText: src == null ? null : (src!.currency == 'VES' ? 'Bs' : src!.currency),
                errorText: noFunds ? 'Supera lo disponible en esa cuenta' : null,
              ),
            ),
            if (needsRate) ...[
              const SizedBox(height: 12),
              TextField(
                controller: rateCtrl,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(labelText: src!.currency == 'VES' ? 'Tasa (Bs por \$1)' : 'Tasa (pesos por \$1)'),
              ),
            ],
            const SizedBox(height: 12),
            TextField(controller: notesCtrl, decoration: const InputDecoration(labelText: 'Nota (opcional)')),
          ])),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          ElevatedButton(onPressed: canPay ? () => Navigator.pop(ctx, true) : null, child: const Text('Registrar')),
        ],
      );
    }),
  );
  if (result != true || src == null) return false;
  final amount = num_(amountCtrl.text);
  if (amount <= 0) return false;
  try {
    await SupabaseService.registerCppAdvance(
      supplierId: supplier.id!,
      kind: src!.kind,
      accountId: src!.accountId,
      currency: src!.currency,
      amount: amount,
      rate: src!.currency == 'USD' ? null : num_(rateCtrl.text),
      note: notesCtrl.text.trim().isEmpty ? null : notesCtrl.text.trim(),
    );
    return true;
  } catch (e) {
    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('${e is Exception ? e.toString().replaceFirst('Exception: ', '') : e}')));
    return false;
  }
}
