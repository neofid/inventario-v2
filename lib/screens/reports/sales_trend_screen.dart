import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../../providers/currency_provider.dart';
import '../../providers/inventory_provider.dart';

class SalesTrendScreen extends StatefulWidget {
  const SalesTrendScreen({super.key});

  @override
  State<SalesTrendScreen> createState() => _SalesTrendScreenState();
}

class _SalesTrendScreenState extends State<SalesTrendScreen> {
  int _days = 7;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final provider = Provider.of<InventoryProvider>(context, listen: false);
      if (provider.movements.isEmpty) provider.loadStockMovements();
    });
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<InventoryProvider>();
    final cp = Provider.of<CurrencyProvider>(context, listen: true);
    final colorScheme = Theme.of(context).colorScheme;
    final now = DateTime.now();
    final startDate = DateTime(now.year, now.month, now.day).subtract(Duration(days: _days - 1));

    final sales = provider.movements.where((m) =>
        m.type == 'Salida' && !m.timestamp.isBefore(startDate));

    final Map<DateTime, double> revenueByDay = {};
    final Map<DateTime, double> profitByDay = {};
    for (int i = 0; i < _days; i++) {
      final day = DateTime(startDate.year, startDate.month, startDate.day).add(Duration(days: i));
      revenueByDay[day] = 0;
      profitByDay[day] = 0;
    }
    for (final m in sales) {
      final day = DateTime(m.timestamp.year, m.timestamp.month, m.timestamp.day);
      if (!revenueByDay.containsKey(day)) continue;
      final rev = (m.unitPrice ?? 0) * m.quantityChange.abs();
      final cost = (m.costAtSale ?? 0) * m.quantityChange.abs();
      revenueByDay[day] = (revenueByDay[day] ?? 0) + rev;
      profitByDay[day] = (profitByDay[day] ?? 0) + (rev - cost);
    }

    final days = revenueByDay.keys.toList()..sort();
    final totalRevenue = revenueByDay.values.fold(0.0, (a, b) => a + b);
    final totalProfit = profitByDay.values.fold(0.0, (a, b) => a + b);
    final maxVal = revenueByDay.values.fold(0.0, (a, b) => a > b ? a : b);

    return Scaffold(
      appBar: AppBar(title: const Text('Tendencia de ventas')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 800),
          child: RefreshIndicator(
            onRefresh: () => provider.loadStockMovements(),
            child: ListView(
            padding: const EdgeInsets.all(20),
            children: [
              Wrap(
                spacing: 8,
                children: [7, 14, 30].map((d) {
                  final selected = _days == d;
                  return ChoiceChip(
                    label: Text('$d días'),
                    selected: selected,
                    onSelected: (_) => setState(() => _days = d),
                    selectedColor: colorScheme.primaryContainer,
                    labelStyle: TextStyle(
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                      color: selected ? colorScheme.primary : colorScheme.onSurfaceVariant,
                    ),
                  );
                }).toList(),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: _MetricMini(
                      label: 'Ingresos ($_days días)',
                      value: cp.formatFixed(totalRevenue, decimals: 2),
                      color: colorScheme.primary,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: _MetricMini(
                      label: 'Ganancia ($_days días)',
                      value: cp.formatFixed(totalProfit, decimals: 2),
                      color: const Color(0xFF3B6D11),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 20),
              Card(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(8, 20, 20, 12),
                  child: SizedBox(
                    height: 220,
                    child: maxVal <= 0
                        ? Center(
                            child: Text('Sin ventas en este período',
                                style: TextStyle(color: colorScheme.onSurfaceVariant)),
                          )
                        : BarChart(
                            BarChartData(
                              alignment: BarChartAlignment.spaceAround,
                              maxY: maxVal * 1.2,
                              borderData: FlBorderData(show: false),
                              gridData: FlGridData(
                                show: true,
                                drawVerticalLine: false,
                                getDrawingHorizontalLine: (v) => FlLine(
                                    color: colorScheme.outlineVariant.withAlpha(60), strokeWidth: 1),
                              ),
                              titlesData: FlTitlesData(
                                topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                                rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                                leftTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                                bottomTitles: AxisTitles(
                                  sideTitles: SideTitles(
                                    showTitles: true,
                                    reservedSize: 28,
                                    getTitlesWidget: (value, meta) {
                                      final i = value.toInt();
                                      if (i < 0 || i >= days.length) return const SizedBox.shrink();
                                      final skip = _days > 14 ? (i % (_days ~/ 7) != 0) : false;
                                      if (skip) return const SizedBox.shrink();
                                      return Padding(
                                        padding: const EdgeInsets.only(top: 6),
                                        child: Text(
                                          DateFormat('d/M').format(days[i]),
                                          style: TextStyle(fontSize: 10, color: colorScheme.onSurfaceVariant),
                                        ),
                                      );
                                    },
                                  ),
                                ),
                              ),
                              barGroups: List.generate(days.length, (i) {
                                final day = days[i];
                                return BarChartGroupData(x: i, barRods: [
                                  BarChartRodData(
                                    toY: revenueByDay[day] ?? 0,
                                    color: colorScheme.primary,
                                    width: _days > 14 ? 6 : 14,
                                    borderRadius: const BorderRadius.only(
                                      topLeft: Radius.circular(4),
                                      topRight: Radius.circular(4),
                                    ),
                                  ),
                                ]);
                              }),
                            ),
                          ),
                  ),
                ),
              ),
            ],
            ),
          ),
        ),
      ),
    );
  }
}

class _MetricMini extends StatelessWidget {
  final String label;
  final String value;
  final Color color;
  const _MetricMini({required this.label, required this.value, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: color.withAlpha(20),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: TextStyle(fontSize: 11, color: Theme.of(context).colorScheme.onSurfaceVariant)),
          const SizedBox(height: 4),
          Text(value, style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: color)),
        ],
      ),
    );
  }
}
