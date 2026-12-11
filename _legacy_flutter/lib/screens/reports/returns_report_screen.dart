import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../models/devolucion.dart';
import '../../providers/currency_provider.dart';
import '../../services/supabase_service.dart';

class ReturnsReportScreen extends StatefulWidget {
  const ReturnsReportScreen({super.key});

  @override
  State<ReturnsReportScreen> createState() => _ReturnsReportScreenState();
}

class _ReturnsReportScreenState extends State<ReturnsReportScreen> {
  bool _loading = true;
  List<Devolucion> _devoluciones = [];
  bool _byProduct = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final data = await SupabaseService.getDevoluciones();
    if (!mounted) return;
    setState(() {
      _devoluciones = data;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final cp = Provider.of<CurrencyProvider>(context, listen: true);
    final colorScheme = Theme.of(context).colorScheme;
    final total = _devoluciones.fold(0.0, (s, d) => s + d.totalAmount);

    final Map<String, double> byProduct = {};
    for (final d in _devoluciones) {
      for (final item in d.items) {
        byProduct[item.productName] = (byProduct[item.productName] ?? 0) + item.subtotal;
      }
    }
    final Map<String, double> byClient = {};
    for (final d in _devoluciones) {
      final key = d.clientName ?? 'Sin cliente';
      byClient[key] = (byClient[key] ?? 0) + d.totalAmount;
    }

    final grouped = (_byProduct ? byProduct : byClient).entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    return Scaffold(
      appBar: AppBar(title: const Text('Devoluciones')),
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
                          child: Container(
                            padding: const EdgeInsets.all(14),
                            decoration: BoxDecoration(
                                color: const Color(0xFFEEEDFE), borderRadius: BorderRadius.circular(12)),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('Total devuelto',
                                    style: TextStyle(fontSize: 11, color: colorScheme.onSurfaceVariant)),
                                const SizedBox(height: 4),
                                Text(
                                  cp.formatFixed(total, decimals: 2),
                                  style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: Color(0xFF534AB7)),
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Container(
                            padding: const EdgeInsets.all(14),
                            decoration: BoxDecoration(
                                color: const Color(0xFFEEEDFE), borderRadius: BorderRadius.circular(12)),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('Cantidad de devoluciones',
                                    style: TextStyle(fontSize: 11, color: colorScheme.onSurfaceVariant)),
                                const SizedBox(height: 4),
                                Text('${_devoluciones.length}',
                                    style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: Color(0xFF534AB7))),
                              ],
                            ),
                          ),
                        ),
                      ]),
                      const SizedBox(height: 20),
                      Row(children: [
                        ChoiceChip(
                          label: const Text('Por producto'),
                          selected: _byProduct,
                          onSelected: (_) => setState(() => _byProduct = true),
                          selectedColor: colorScheme.primaryContainer,
                        ),
                        const SizedBox(width: 8),
                        ChoiceChip(
                          label: const Text('Por cliente'),
                          selected: !_byProduct,
                          onSelected: (_) => setState(() => _byProduct = false),
                          selectedColor: colorScheme.primaryContainer,
                        ),
                      ]),
                      const SizedBox(height: 16),
                      if (grouped.isEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 40),
                          child: Center(
                            child: Text('Sin devoluciones registradas',
                                style: TextStyle(color: colorScheme.onSurfaceVariant)),
                          ),
                        )
                      else
                        ...grouped.map((e) => Container(
                              margin: const EdgeInsets.only(bottom: 8),
                              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                              decoration: BoxDecoration(
                                color: Colors.white,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(color: colorScheme.outlineVariant.withAlpha(100)),
                              ),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Text(e.key, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
                                  ),
                                  Text(
                                    cp.formatFixed(e.value, decimals: 2),
                                    style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14, color: Color(0xFF534AB7)),
                                  ),
                                ],
                              ),
                            )),
                    ],
                  ),
                ),
              ),
            ),
    );
  }
}
