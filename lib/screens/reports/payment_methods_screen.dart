import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../../providers/currency_provider.dart';
import '../../providers/inventory_provider.dart';
import '../../services/supabase_service.dart';
import 'sales_report_screen.dart' show buildSaleDocs;

class PaymentMethodsScreen extends StatefulWidget {
  const PaymentMethodsScreen({super.key});

  @override
  State<PaymentMethodsScreen> createState() => _PaymentMethodsScreenState();
}

class _PaymentMethodsScreenState extends State<PaymentMethodsScreen> {
  bool _sortAscending = false;
  DateTime? _fromDate;
  DateTime? _toDate;
  String? _activeShortcut;
  Set<String> _creditIds = {};
  Map<String, String> _paymentMethods = {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final provider = Provider.of<InventoryProvider>(context, listen: false);
      if (provider.movements.isEmpty) provider.loadStockMovements();
    });
    _loadPaymentInfo();
  }

  Future<void> _loadPaymentInfo() async {
    try {
      final results = await Future.wait([
        SupabaseService.getCxcPurchaseIds().catchError((_) => <String>{}),
        SupabaseService.getSalePaymentMethods().catchError((_) => <String, String>{}),
      ]);
      if (mounted) {
        setState(() {
          _creditIds = results[0] as Set<String>;
          _paymentMethods = results[1] as Map<String, String>;
        });
      }
    } catch (_) {}
  }

  Future<void> _pickDateRange() async {
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: DateTime.now(),
      initialDateRange: _fromDate != null && _toDate != null
          ? DateTimeRange(start: _fromDate!, end: _toDate!)
          : null,
    );
    if (picked != null) {
      setState(() {
        _fromDate = picked.start;
        _toDate = picked.end;
        _activeShortcut = null;
      });
    }
  }

  void _applyShortcut(String shortcut) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    DateTime from;
    switch (shortcut) {
      case 'Hoy':
        from = today;
        break;
      case 'Esta semana':
        from = today.subtract(Duration(days: today.weekday - 1));
        break;
      case 'Este mes':
        from = DateTime(today.year, today.month, 1);
        break;
      default:
        from = today;
    }
    setState(() {
      _fromDate = from;
      _toDate = today;
      _activeShortcut = shortcut;
    });
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<InventoryProvider>();
    final cp = Provider.of<CurrencyProvider>(context, listen: true);
    final colorScheme = Theme.of(context).colorScheme;

    var docs = buildSaleDocs(provider.movements, _creditIds, _paymentMethods);
    if (_fromDate != null) {
      docs = docs.where((d) => !d.ts.isBefore(_fromDate!)).toList();
    }
    if (_toDate != null) {
      docs = docs.where((d) => d.ts.isBefore(_toDate!.add(const Duration(days: 1)))).toList();
    }

    final Map<String, double> byMethod = {};
    for (final d in docs) {
      byMethod[d.payment] = (byMethod[d.payment] ?? 0) + d.total;
    }
    final total = byMethod.values.fold(0.0, (a, b) => a + b);
    final entries = byMethod.entries.toList()
      ..sort((a, b) => _sortAscending ? a.value.compareTo(b.value) : b.value.compareTo(a.value));

    final colors = [
      const Color(0xFF185FA5),
      const Color(0xFF3B6D11),
      const Color(0xFF854F0B),
      const Color(0xFF993556),
      const Color(0xFF534AB7),
    ];
    final dateFmt = DateFormat('dd/MM/yyyy');
    final hasDateFilter = _fromDate != null && _toDate != null;

    return Scaffold(
      appBar: AppBar(title: const Text('Métodos de pago')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 800),
          child: RefreshIndicator(
            onRefresh: () => provider.loadStockMovements(),
            child: ListView(
            padding: const EdgeInsets.all(20),
            children: [
              // Atajos de fecha
              SizedBox(
                height: 36,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  children: [
                    ...['Hoy', 'Esta semana', 'Este mes'].map((shortcut) {
                      final selected = _activeShortcut == shortcut;
                      return Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: ChoiceChip(
                          label: Text(shortcut),
                          selected: selected,
                          onSelected: (_) => _applyShortcut(shortcut),
                          selectedColor: colorScheme.primaryContainer,
                          labelStyle: TextStyle(
                            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                            color: selected ? colorScheme.primary : colorScheme.onSurfaceVariant,
                            fontSize: 13,
                          ),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
                        ),
                      );
                    }),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              // Filtros
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _pickDateRange,
                      icon: const Icon(Icons.date_range_rounded, size: 16),
                      label: Text(
                        hasDateFilter
                            ? '${dateFmt.format(_fromDate!)} – ${dateFmt.format(_toDate!)}'
                            : 'Filtrar por fecha',
                        style: const TextStyle(fontSize: 12),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                  if (hasDateFilter)
                    IconButton(
                      icon: const Icon(Icons.close_rounded),
                      tooltip: 'Quitar filtro',
                      onPressed: () => setState(() {
                        _fromDate = null;
                        _toDate = null;
                        _activeShortcut = null;
                      }),
                    ),
                  const SizedBox(width: 8),
                  Tooltip(
                    message: _sortAscending ? 'Menor a mayor' : 'Mayor a menor',
                    child: IconButton(
                      icon: Icon(_sortAscending ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded, size: 18),
                      onPressed: () => setState(() => _sortAscending = !_sortAscending),
                      style: IconButton.styleFrom(
                        backgroundColor: colorScheme.surfaceContainerHighest,
                        padding: const EdgeInsets.all(10),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              if (entries.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 40),
                  child: Center(
                    child: Text('Sin ventas en este período',
                        style: TextStyle(color: colorScheme.onSurfaceVariant)),
                  ),
                )
              else ...[
                Container(
                  padding: const EdgeInsets.all(18),
                  decoration: BoxDecoration(
                    color: colorScheme.primary.withAlpha(20),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Total vendido', style: TextStyle(fontSize: 12, color: colorScheme.onSurfaceVariant)),
                      const SizedBox(height: 4),
                      Text(
                        cp.formatFixed(total, decimals: 2),
                        style: TextStyle(fontSize: 26, fontWeight: FontWeight.w800, color: colorScheme.primary),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                // Barra apilada
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: Row(
                      children: entries.asMap().entries.map((e) {
                        final pct = total > 0 ? e.value.value / total : 0.0;
                        return Expanded(
                          flex: (pct * 1000).round().clamp(1, 1000),
                          child: Container(height: 14, color: colors[e.key % colors.length]),
                        );
                      }).toList(),
                    ),
                  ),
                ),
                ...entries.asMap().entries.map((e) {
                  final index = e.key;
                  final method = e.value.key;
                  final amount = e.value.value;
                  final pct = total > 0 ? (amount / total) * 100 : 0.0;
                  return Container(
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: colorScheme.outlineVariant.withAlpha(100)),
                    ),
                    child: Row(
                      children: [
                        Container(
                          width: 10, height: 10,
                          decoration: BoxDecoration(color: colors[index % colors.length], shape: BoxShape.circle),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(method, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
                        ),
                        Text('${pct.toStringAsFixed(1)}%',
                            style: TextStyle(fontSize: 12, color: colorScheme.onSurfaceVariant)),
                        const SizedBox(width: 10),
                        Text(
                          cp.formatFixed(amount, decimals: 2),
                          style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
                        ),
                      ],
                    ),
                  );
                }),
              ],
            ],
            ),
          ),
        ),
      ),
    );
  }
}
