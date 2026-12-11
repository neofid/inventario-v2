import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;
import '../providers/currency_provider.dart';
import '../services/supabase_service.dart';

final _fmt = NumberFormat('#,##0.00', 'es');
String _fmtMoney(double v, String currency) => currency == 'USD' ? '\$${_fmt.format(v)}' : '${_fmt.format(v)} $currency';

/// Conceptos predeterminados para un ingreso directo a una cuenta de Bancos (fuera de Caja/Cambios/Cobranza).
const kBankIngresoConcepts = ['Interés bancario', 'Comisión devuelta', 'Error bancario corregido', 'Reverso de cargo', 'Depósito no identificado', 'Otro'];

/// Conceptos predeterminados para un egreso directo de una cuenta de Bancos (fuera de Caja/Cambios/Cobranza).
const kBankEgresoConcepts = ['Comisión bancaria', 'Comisión por mantenimiento', 'Impuesto bancario', 'Error bancario corregido', 'Otro'];

/// Un ajuste manual a una cuenta de Bancos (p. ej. interés que pagó el banco): se registra como un ingreso más
/// de esa cuenta, así que entra al saldo de Bancos y a Resumen Financiero bajo su propio concepto.
class BankAdjustmentScreen extends StatefulWidget {
  /// Si viene, se muestra dentro de otra pantalla (Bancos) y esto la cierra; si no, es una página propia.
  final VoidCallback? onClose;
  const BankAdjustmentScreen({super.key, this.onClose});

  @override
  State<BankAdjustmentScreen> createState() => _BankAdjustmentScreenState();
}

class _BankAdjustmentScreenState extends State<BankAdjustmentScreen> {
  bool _loading = true;
  String? _error;
  List<Map<String, dynamic>> _accounts = [];
  Map<String, dynamic>? _chosen;
  final _amountCtrl = TextEditingController();
  final _rateCtrl = TextEditingController();
  String _type = 'ingreso';
  List<String> get _commonConcepts => _type == 'egreso' ? kBankEgresoConcepts : kBankIngresoConcepts;
  String _concept = kBankIngresoConcepts.first;
  final _conceptCtrl = TextEditingController(text: 'Interés bancario');
  final _refCtrl = TextEditingController();
  final _notesCtrl = TextEditingController();
  DateTime _date = DateTime.now();
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _amountCtrl.dispose();
    _rateCtrl.dispose();
    _conceptCtrl.dispose();
    _refCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final rows = await SupabaseService.getBankBalancesByAccount();
      // una fila por cuenta + moneda, ordenadas por nombre (lo normal es que ya tenga movimientos: es donde cayó el interés)
      rows.sort((a, b) => '${a['label']}'.compareTo('${b['label']}'));
      if (!mounted) return;
      setState(() {
        _accounts = rows;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e is PostgrestException ? e.message : '$e';
        _loading = false;
      });
    }
  }

  String _err(Object e) => e is PostgrestException ? e.message : '$e';
  void _snack(String m) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  Future<void> _save() async {
    final c = _chosen;
    if (c == null) {
      _snack('Elige la cuenta destino.');
      return;
    }
    final amount = double.tryParse(_amountCtrl.text.replaceAll(',', '.'));
    if (amount == null || amount <= 0) {
      _snack('Pon un monto mayor que cero.');
      return;
    }
    final currency = c['currency'] as String? ?? 'USD';
    double? rate;
    if (currency != 'USD') {
      rate = double.tryParse(_rateCtrl.text.replaceAll(',', '.'));
      if (rate == null || rate <= 0) {
        _snack('Pon la tasa para convertir a dólares.');
        return;
      }
    }
    if (_conceptCtrl.text.trim().isEmpty) {
      _snack('Escribe un concepto.');
      return;
    }
    setState(() => _saving = true);
    try {
      await SupabaseService.registerBankAdjustment(
        account: c['account'] as String,
        paymentAccountId: (c['payment_account_id'] as num).toInt(),
        currency: currency,
        amount: amount,
        rate: rate,
        concept: _conceptCtrl.text.trim(),
        date: _date,
        reference: _refCtrl.text.trim().isEmpty ? null : _refCtrl.text.trim(),
        notes: _notesCtrl.text.trim().isEmpty ? null : _notesCtrl.text.trim(),
        type: _type,
      );
      if (!mounted) return;
      _snack('Registrado: ${_type == 'egreso' ? '-' : '+'}${_fmtMoney(amount, currency)} en ${c['label']}.');
      widget.onClose?.call();
    } catch (e) {
      if (!mounted) return;
      _snack(_err(e));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cp = context.watch<CurrencyProvider>();
    final body = _loading
        ? const Center(child: Padding(padding: EdgeInsets.all(32), child: CircularProgressIndicator()))
        : _error != null
            ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text('Error: $_error', textAlign: TextAlign.center)))
            : Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 560),
                  child: ListView(padding: const EdgeInsets.all(16), children: [
                    Text(
                      _type == 'egreso'
                          ? 'Registra dinero que salió directo de una cuenta sin pasar por un pago ni un gasto normal: por ejemplo, una comisión que cobró el banco. '
                              'Queda como un egreso más de esa cuenta: afecta su saldo y aparece en Resumen Financiero.'
                          : 'Registra dinero que entró directo a una cuenta sin pasar por cobranza ni importación: por ejemplo, un interés que pagó el banco. '
                              'Queda como un ingreso más de esa cuenta: afecta su saldo y aparece en Resumen Financiero.',
                      style: const TextStyle(fontSize: 13, color: Color(0xFF6B6B66)),
                    ),
                    const SizedBox(height: 16),
                    SegmentedButton<String>(
                      segments: const [
                        ButtonSegment(value: 'ingreso', label: Text('Ingreso'), icon: Icon(Icons.add_circle_outline_rounded)),
                        ButtonSegment(value: 'egreso', label: Text('Egreso'), icon: Icon(Icons.remove_circle_outline_rounded)),
                      ],
                      selected: {_type},
                      onSelectionChanged: (s) => setState(() {
                        _type = s.first;
                        _concept = _commonConcepts.first;
                        _conceptCtrl.text = _concept;
                      }),
                    ),
                    const SizedBox(height: 16),
                    DropdownButtonFormField<Map<String, dynamic>>(
                      initialValue: _chosen,
                      isExpanded: true,
                      decoration: const InputDecoration(labelText: 'Cuenta destino', border: OutlineInputBorder()),
                      items: [
                        for (final a in _accounts)
                          DropdownMenuItem(
                            value: a,
                            child: Text('${a['label']} · ${a['currency']} · saldo ${_fmtMoney(((a['balance'] as num?) ?? 0).toDouble(), a['currency'] as String? ?? 'USD')}'),
                          ),
                      ],
                      onChanged: (v) => setState(() {
                        _chosen = v;
                        if (v != null && v['currency'] == 'VES' && _rateCtrl.text.isEmpty) _rateCtrl.text = cp.vesRate.toStringAsFixed(2);
                        if (v != null && v['currency'] == 'COP' && _rateCtrl.text.isEmpty) _rateCtrl.text = cp.copRate.toStringAsFixed(2);
                      }),
                    ),
                    const SizedBox(height: 14),
                    TextField(
                      controller: _amountCtrl,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      decoration: InputDecoration(labelText: 'Monto${_chosen != null ? ' (${_chosen!['currency']})' : ''}', border: const OutlineInputBorder()),
                    ),
                    if (_chosen != null && _chosen!['currency'] != 'USD') ...[
                      const SizedBox(height: 14),
                      TextField(
                        controller: _rateCtrl,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: InputDecoration(labelText: 'Tasa (${_chosen!['currency']} por USD)', border: const OutlineInputBorder()),
                      ),
                    ],
                    const SizedBox(height: 14),
                    DropdownButtonFormField<String>(
                      initialValue: _concept,
                      decoration: const InputDecoration(labelText: 'Concepto', border: OutlineInputBorder(), helperText: 'Así se verá agrupado en Resumen Financiero'),
                      items: [for (final c in _commonConcepts) DropdownMenuItem(value: c, child: Text(c))],
                      onChanged: (v) => setState(() {
                        _concept = v ?? _concept;
                        _conceptCtrl.text = _concept == 'Otro' ? '' : _concept;
                      }),
                    ),
                    if (_concept == 'Otro') ...[
                      const SizedBox(height: 14),
                      TextField(controller: _conceptCtrl, decoration: const InputDecoration(labelText: 'Concepto (escríbelo)', border: OutlineInputBorder())),
                    ],
                    const SizedBox(height: 14),
                    InkWell(
                      onTap: () async {
                        final picked = await showDatePicker(context: context, initialDate: _date, firstDate: DateTime(2020), lastDate: DateTime.now());
                        if (picked != null) setState(() => _date = picked);
                      },
                      child: InputDecorator(
                        decoration: const InputDecoration(labelText: 'Fecha', border: OutlineInputBorder()),
                        child: Text(DateFormat('dd/MM/yyyy').format(_date)),
                      ),
                    ),
                    const SizedBox(height: 14),
                    TextField(controller: _refCtrl, decoration: const InputDecoration(labelText: 'Referencia (opcional)', border: OutlineInputBorder())),
                    const SizedBox(height: 14),
                    TextField(controller: _notesCtrl, maxLines: 2, decoration: const InputDecoration(labelText: 'Notas (opcional)', border: OutlineInputBorder())),
                    const SizedBox(height: 20),
                    FilledButton.icon(
                      onPressed: _saving ? null : _save,
                      icon: _saving ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.add_card_rounded),
                      label: Text(_saving ? 'Guardando…' : 'Registrar'),
                    ),
                  ]),
                ),
              );
    if (widget.onClose == null) return Scaffold(appBar: AppBar(title: const Text('Ajuste de banco')), body: body);
    return body;
  }
}
