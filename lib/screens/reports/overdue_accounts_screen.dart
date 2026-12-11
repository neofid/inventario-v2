import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../../models/cuenta_por_cobrar.dart';
import '../../models/cuenta_por_pagar.dart';
import '../../providers/currency_provider.dart';
import '../../services/supabase_service.dart';

class OverdueAccountsScreen extends StatefulWidget {
  const OverdueAccountsScreen({super.key});

  @override
  State<OverdueAccountsScreen> createState() => _OverdueAccountsScreenState();
}

class _OverdueAccountsScreenState extends State<OverdueAccountsScreen> {
  bool _loading = true;
  List<CuentaPorCobrar> _overdueCobrar = [];
  List<CuentaPorPagar> _overduePagar = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final cobrar = await SupabaseService.getCuentasPorCobrar();
    final pagar = await SupabaseService.getCuentasPorPagar();
    if (!mounted) return;
    setState(() {
      _overdueCobrar = cobrar.where((c) => c.isOverdue).toList()
        ..sort((a, b) => a.dueDate.compareTo(b.dueDate));
      _overduePagar = pagar.where((c) => c.isOverdue).toList()
        ..sort((a, b) => a.dueDate!.compareTo(b.dueDate!));
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final cp = Provider.of<CurrencyProvider>(context, listen: true);
    final colorScheme = Theme.of(context).colorScheme;
    final dateFmt = DateFormat('dd/MM/yyyy');
    final totalPorCobrar = _overdueCobrar.fold(0.0, (s, c) => s + c.balance);
    final totalPorPagar = _overduePagar.fold(0.0, (s, c) => s + c.balance);

    return Scaffold(
      appBar: AppBar(title: const Text('Cuentas vencidas')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 800),
                child: RefreshIndicator(
                  onRefresh: _load,
                  child: ListView(
                    padding: const EdgeInsets.all(20),
                    children: [
                      Row(children: [
                        Expanded(
                          child: _SummaryBox(
                            label: 'Por cobrar vencido',
                            value: cp.formatFixed(totalPorCobrar, decimals: 2),
                            count: _overdueCobrar.length,
                            color: const Color(0xFF993C1D),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: _SummaryBox(
                            label: 'Por pagar vencido',
                            value: cp.formatFixed(totalPorPagar, decimals: 2),
                            count: _overduePagar.length,
                            color: const Color(0xFF854F0B),
                          ),
                        ),
                      ]),
                      const SizedBox(height: 24),
                      if (_overdueCobrar.isEmpty && _overduePagar.isEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 40),
                          child: Center(
                            child: Column(children: [
                              Icon(Icons.check_circle_outline_rounded, size: 48, color: colorScheme.outlineVariant),
                              const SizedBox(height: 12),
                              Text('No hay cuentas vencidas', style: TextStyle(color: colorScheme.onSurfaceVariant)),
                            ]),
                          ),
                        ),
                      if (_overdueCobrar.isNotEmpty) ...[
                        Text('Clientes que te deben',
                            style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14, color: colorScheme.onSurface)),
                        const SizedBox(height: 10),
                        ..._overdueCobrar.map((c) => _OverdueTile(
                              name: c.clientName ?? 'Cliente',
                              amount: cp.formatFixed(c.balance, decimals: 2),
                              daysOverdue: -c.daysRemaining,
                              dueDate: dateFmt.format(c.dueDate),
                            )),
                        const SizedBox(height: 20),
                      ],
                      if (_overduePagar.isNotEmpty) ...[
                        Text('Proveedores que debes',
                            style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14, color: colorScheme.onSurface)),
                        const SizedBox(height: 10),
                        ..._overduePagar.map((c) => _OverdueTile(
                              name: c.supplierName ?? 'Proveedor',
                              amount: cp.formatFixed(c.balance, decimals: 2),
                              daysOverdue: DateTime.now().difference(c.dueDate!).inDays,
                              dueDate: dateFmt.format(c.dueDate!),
                            )),
                      ],
                    ],
                  ),
                ),
              ),
            ),
    );
  }
}

class _SummaryBox extends StatelessWidget {
  final String label;
  final String value;
  final int count;
  final Color color;
  const _SummaryBox({required this.label, required this.value, required this.count, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: color.withAlpha(20), borderRadius: BorderRadius.circular(12)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: TextStyle(fontSize: 11, color: Theme.of(context).colorScheme.onSurfaceVariant)),
          const SizedBox(height: 4),
          Text(value, style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: color)),
          const SizedBox(height: 2),
          Text('$count cuenta${count != 1 ? 's' : ''}',
              style: TextStyle(fontSize: 11, color: Theme.of(context).colorScheme.onSurfaceVariant)),
        ],
      ),
    );
  }
}

class _OverdueTile extends StatelessWidget {
  final String name;
  final String amount;
  final int daysOverdue;
  final String dueDate;
  const _OverdueTile({required this.name, required this.amount, required this.daysOverdue, required this.dueDate});

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: const Color(0xFFFCEBEB),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFF7C1C1)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(name, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
                Text('Venció el $dueDate · $daysOverdue día${daysOverdue != 1 ? 's' : ''} de atraso',
                    style: const TextStyle(fontSize: 11, color: Color(0xFF993C1D))),
              ],
            ),
          ),
          Text(
            amount,
            style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14, color: Color(0xFF791F1F)),
          ),
        ],
      ),
    );
  }
}
