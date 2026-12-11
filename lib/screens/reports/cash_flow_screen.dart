import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../services/flujo_export_service.dart';
import '../../services/supabase_service.dart';

/// Etiqueta legible de cada moneda que puede traer un FlujoRow.
String _currencyLabel(String c) => switch (c) {
      'VES' => 'Bolívares (Bs)',
      'COP' => 'Pesos (COP)',
      'USDT' => 'Binance Pay (USDT)',
      _ => 'Dólares (USD)',
    };

class CashFlowScreen extends StatefulWidget {
  const CashFlowScreen({super.key});

  @override
  State<CashFlowScreen> createState() => _CashFlowScreenState();
}

class _CashFlowScreenState extends State<CashFlowScreen> {
  bool _loading = true;
  List<FlujoRow> _rows = [];
  String? _currencyFilter; // null = todas

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final (bankRaw, cash, mayorRaw) = await (
        SupabaseService.getBankMovements(),
        SupabaseService.getPettyCashMovements(),
        SupabaseService.getCajaMayor().catchError((_) => <String, dynamic>{}),
      ).wait;

      final rows = <FlujoRow>[
        // solo lo confirmado: es el movimiento de dinero real, no lo pendiente de confirmar ni lo rechazado.
        for (final m in bankRaw)
          if (m['status'] == 'confirmado') FlujoRow.fromBank(m),
        ...cash.map(FlujoRow.fromCash),
        for (final m in (mayorRaw['movements'] as List? ?? const []))
          FlujoRow.fromMayor(Map<String, dynamic>.from(m as Map)),
      ]..sort((a, b) => b.date.compareTo(a.date));

      if (!mounted) return;
      setState(() {
        _rows = rows;
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final dateFmt = DateFormat('dd/MM/yyyy');

    // una entrada por moneda presente, en el orden en que más importan al negocio
    final currencies = {for (final r in _rows) r.currency}.toList()
      ..sort((a, b) {
        const order = ['USD', 'VES', 'COP'];
        final ia = order.indexOf(a), ib = order.indexOf(b);
        return (ia < 0 ? 99 : ia).compareTo(ib < 0 ? 99 : ib);
      });

    final shown = _currencyFilter == null ? _rows : _rows.where((r) => r.currency == _currencyFilter).toList();

    return Scaffold(
      appBar: AppBar(title: const Text('Flujo de caja')),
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
                      Text('Por moneda', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14, color: colorScheme.onSurface)),
                      const SizedBox(height: 4),
                      Text('Caja principal, Caja mayor y Bancos (solo lo confirmado).',
                          style: TextStyle(fontSize: 12, color: colorScheme.onSurfaceVariant)),
                      const SizedBox(height: 12),
                      for (final c in currencies) ...[
                        _CurrencyCard(
                          currency: c,
                          rows: _rows.where((r) => r.currency == c).toList(),
                          selected: _currencyFilter == c,
                          onTap: () => setState(() => _currencyFilter = _currencyFilter == c ? null : c),
                        ),
                        const SizedBox(height: 10),
                      ],
                      const SizedBox(height: 14),
                      Row(
                        children: [
                          Text('Movimientos${_currencyFilter == null ? '' : ' · ${_currencyLabel(_currencyFilter!)}'}',
                              style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14, color: colorScheme.onSurface)),
                          const Spacer(),
                          if (_currencyFilter != null)
                            TextButton(onPressed: () => setState(() => _currencyFilter = null), child: const Text('Ver todas')),
                        ],
                      ),
                      const SizedBox(height: 8),
                      if (shown.isEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 32),
                          child: Center(
                            child: Text('Sin movimientos de caja registrados',
                                style: TextStyle(color: colorScheme.onSurfaceVariant)),
                          ),
                        )
                      else
                        ...shown.take(80).map((e) => Container(
                              margin: const EdgeInsets.only(bottom: 8),
                              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                              decoration: BoxDecoration(
                                color: Colors.white,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(color: colorScheme.outlineVariant.withAlpha(100)),
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    e.income ? Icons.arrow_downward_rounded : Icons.arrow_upward_rounded,
                                    size: 18,
                                    color: e.income ? const Color(0xFF3B6D11) : const Color(0xFF993C1D),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(e.concepto.isNotEmpty ? e.concepto : e.tipo,
                                            maxLines: 1, overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                                        const SizedBox(height: 2),
                                        Text('${e.cuenta}${e.persona.isEmpty ? '' : ' · ${e.persona}'} · ${dateFmt.format(e.date)}',
                                            maxLines: 1, overflow: TextOverflow.ellipsis,
                                            style: TextStyle(fontSize: 11, color: colorScheme.onSurfaceVariant)),
                                      ],
                                    ),
                                  ),
                                  Text(
                                    FlujoExport.money(e.currency, e.amount),
                                    style: TextStyle(
                                      fontWeight: FontWeight.w700,
                                      fontSize: 13,
                                      color: e.income ? const Color(0xFF3B6D11) : const Color(0xFF993C1D),
                                    ),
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

class _CurrencyCard extends StatelessWidget {
  final String currency;
  final List<FlujoRow> rows;
  final bool selected;
  final VoidCallback onTap;
  const _CurrencyCard({required this.currency, required this.rows, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final ingresos = rows.where((r) => r.income).fold(0.0, (s, r) => s + r.amount);
    final egresos = rows.where((r) => !r.income).fold(0.0, (s, r) => s + r.amount);
    final net = ingresos - egresos;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: net >= 0 ? const Color(0xFFEAF3DE) : const Color(0xFFFCEBEB),
          borderRadius: BorderRadius.circular(16),
          border: selected ? Border.all(color: colorScheme.primary, width: 2) : null,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              Expanded(
                child: Text(_currencyLabel(currency), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5)),
              ),
              Text(FlujoExport.money(currency, net),
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                    color: net >= 0 ? const Color(0xFF27500A) : const Color(0xFF791F1F),
                  )),
            ]),
            const SizedBox(height: 10),
            Row(children: [
              Expanded(
                child: _FlowMetric(
                  label: 'Ingresos',
                  value: FlujoExport.money(currency, ingresos),
                  icon: Icons.arrow_downward_rounded,
                  color: const Color(0xFF3B6D11),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _FlowMetric(
                  label: 'Egresos',
                  value: FlujoExport.money(currency, egresos),
                  icon: Icons.arrow_upward_rounded,
                  color: const Color(0xFF993C1D),
                ),
              ),
            ]),
          ],
        ),
      ),
    );
  }
}

class _FlowMetric extends StatelessWidget {
  final String label;
  final String value;
  final IconData icon;
  final Color color;
  const _FlowMetric({required this.label, required this.value, required this.icon, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: Colors.white.withAlpha(150), borderRadius: BorderRadius.circular(12)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Icon(icon, size: 13, color: color),
            const SizedBox(width: 4),
            Text(label, style: TextStyle(fontSize: 11, color: Theme.of(context).colorScheme.onSurfaceVariant)),
          ]),
          const SizedBox(height: 4),
          Text(value, style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w800, color: color), overflow: TextOverflow.ellipsis),
        ],
      ),
    );
  }
}
