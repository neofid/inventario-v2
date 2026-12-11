import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../../models/pedido.dart';
import '../../providers/currency_provider.dart';
import '../../services/supabase_service.dart';

/// Reporte "Ventas por Vendedor": suma el total de los pedidos con
/// vendedor asignado (automático al completarlos vía "Cargar en Ventas", o
/// manual desde el listado de Pedidos), igual que "Vendedores Top" del
/// panel principal — con filtro de fecha y orden.
class SalesBySellerScreen extends StatefulWidget {
  const SalesBySellerScreen({super.key});

  @override
  State<SalesBySellerScreen> createState() => _SalesBySellerScreenState();
}

class _SalesBySellerScreenState extends State<SalesBySellerScreen> {
  bool _loading = true;
  List<Pedido> _pedidos = [];
  bool _sortAscending = false;
  DateTime? _fromDate;
  DateTime? _toDate;
  String? _activeShortcut;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final pedidos = await SupabaseService.getPedidos();
      if (mounted) setState(() { _pedidos = pedidos; _loading = false; });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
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
    final cp = Provider.of<CurrencyProvider>(context, listen: true);
    final colorScheme = Theme.of(context).colorScheme;

    var pedidos = _pedidos.where((p) => p.sellerName != null && p.sellerName!.isNotEmpty);
    if (_fromDate != null) {
      pedidos = pedidos.where((p) => !p.createdAt.isBefore(_fromDate!));
    }
    if (_toDate != null) {
      pedidos = pedidos.where((p) => p.createdAt.isBefore(_toDate!.add(const Duration(days: 1))));
    }

    final Map<String, double> bySeller = {};
    final Map<String, int> countBySeller = {};
    for (final p in pedidos) {
      final name = p.sellerName!;
      bySeller[name] = (bySeller[name] ?? 0) + p.total;
      countBySeller[name] = (countBySeller[name] ?? 0) + 1;
    }
    final total = bySeller.values.fold(0.0, (a, b) => a + b);
    final entries = bySeller.entries.toList()
      ..sort((a, b) => _sortAscending ? a.value.compareTo(b.value) : b.value.compareTo(a.value));

    final colors = [
      const Color(0xFFC4560A),
      const Color(0xFF185FA5),
      const Color(0xFF3B6D11),
      const Color(0xFF854F0B),
      const Color(0xFF993556),
      const Color(0xFF534AB7),
    ];
    final dateFmt = DateFormat('dd/MM/yyyy');
    final hasDateFilter = _fromDate != null && _toDate != null;

    return Scaffold(
      appBar: AppBar(title: const Text('Ventas por Vendedor')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 800),
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : RefreshIndicator(
                  onRefresh: _load,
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
                            child: Text('Sin pedidos con vendedor asignado en este período',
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
                          final seller = e.value.key;
                          final amount = e.value.value;
                          final count = countBySeller[seller] ?? 0;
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
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(seller, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
                                      Text('$count pedido${count != 1 ? 's' : ''}',
                                          style: TextStyle(fontSize: 11.5, color: colorScheme.onSurfaceVariant)),
                                    ],
                                  ),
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
