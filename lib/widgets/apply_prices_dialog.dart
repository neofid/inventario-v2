import 'package:flutter/material.dart';
import '../services/import_cost_analysis.dart';

double _r2(double v) => (v * 100).roundToDouble() / 100;

/// Vista previa para aplicar a los productos los precios calculados en el análisis de costos.
/// Devuelve las filas a aplicar (product_id, price, mayor2, gran, pdv) o null si se cancela.
Future<List<Map<String, dynamic>>?> showApplyPricesDialog(
  BuildContext context, {
  required CostAnalysis analysis,
  required Map<int, double> currentPrices,
  required AnalysisParams params,
}) {
  return showDialog<List<Map<String, dynamic>>>(
    context: context,
    builder: (_) => _ApplyPricesDialog(analysis: analysis, currentPrices: currentPrices, params: params),
  );
}

class _Line {
  final CostRow row;
  final double current;
  bool include = true;
  final TextEditingController m1;
  _Line(this.row, this.current) : m1 = TextEditingController(text: _r2(row.price1 * row.box).toStringAsFixed(2));
  double get mayor1 => double.tryParse(m1.text.replaceAll(',', '.')) ?? 0;
}

class _ApplyPricesDialog extends StatefulWidget {
  final CostAnalysis analysis;
  final Map<int, double> currentPrices;
  final AnalysisParams params;
  const _ApplyPricesDialog({required this.analysis, required this.currentPrices, required this.params});

  @override
  State<_ApplyPricesDialog> createState() => _ApplyPricesDialogState();
}

class _ApplyPricesDialogState extends State<_ApplyPricesDialog> {
  late final List<_Line> _lines = [
    for (final r in widget.analysis.rows)
      if (r.productId != null) _Line(r, widget.currentPrices[r.productId] ?? r.price1 * r.box),
  ];

  double _m2(_Line l) => _r2(l.mayor1 * (1 - widget.params.pct2 / 100));
  double _gran(_Line l) => widget.params.pct3 <= 0 ? 0 : _r2(l.mayor1 / widget.params.pct3);
  double _pdv(_Line l) => widget.params.pdv <= 0 ? 0 : _r2(l.row.newCost * l.row.box / widget.params.pdv);

  String _m(double v) => '\$${v.toStringAsFixed(2)}';

  /// El precio nuevo (Mayor 1) no puede ser menor al actual del producto.
  bool _low(_Line l) => l.include && l.mayor1 < l.current - 0.005;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final chosen = _lines.where((l) => l.include && l.mayor1 > 0).toList();
    Widget num(String label, String v, {Color? color, bool bold = false}) => SizedBox(
          width: 84,
          child: Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Text(label, style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
            Text(v, style: TextStyle(fontSize: 13, fontWeight: bold ? FontWeight.w800 : FontWeight.w500, color: color)),
          ]),
        );
    return Dialog(
      insetPadding: const EdgeInsets.all(12),
      constraints: const BoxConstraints(minWidth: 280, maxWidth: 1240), // el tema limita los diálogos a 480; este necesita todo el ancho
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1240, maxHeight: 760),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 22, 24, 16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Aplicar precios a los productos', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 10),
            Text('Nada cambia hasta que confirmes. Costo nuevo = costo + gastos repartidos, por unidad; entra al inventario al marcar la importación como Recibida. Los precios son por caja (como en el producto). Mayor 1 se puede editar; Mayor 2, Gran mayor y PDV se recalculan con los mismos porcentajes del análisis.',
                style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
            const SizedBox(height: 10),
            Flexible(
              child: LayoutBuilder(builder: (context, box) {
                final w = box.maxWidth < 820 ? 820.0 : box.maxWidth;
                return SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: SizedBox(
                    width: w,
                    child: ListView(shrinkWrap: true, children: [
                      for (final l in _lines)
                        Container(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          decoration: BoxDecoration(border: Border(bottom: BorderSide(color: cs.outlineVariant.withAlpha(120)))),
                          child: Row(children: [
                            Checkbox(value: l.include, onChanged: (v) => setState(() => l.include = v ?? false)),
                            Expanded(
                              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                Text(l.row.sku, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5)),
                                Text(l.row.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
                              ]),
                            ),
                            num('Costo nuevo', _m(l.row.newCost), color: Colors.green.shade700, bold: true),
                            num('Actual', _m(l.current)),
                            const SizedBox(width: 8),
                            SizedBox(
                              width: 104,
                              child: TextField(
                                controller: l.m1,
                                enabled: l.include,
                                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                decoration: InputDecoration(
                                  labelText: 'Mayor 1',
                                  isDense: true,
                                  prefixText: '\$',
                                  errorText: _low(l) ? 'No puede bajar' : null,
                                  errorStyle: const TextStyle(fontSize: 10, fontWeight: FontWeight.w800),
                                ),
                                onChanged: (_) => setState(() {}),
                              ),
                            ),
                            num('Mayor 2', _m(_m2(l))),
                            num('Gran mayor', _m(_gran(l))),
                            num('PDV', _m(_pdv(l))),
                          ]),
                        ),
                    ]),
                  ),
                );
              }),
            ),
            const SizedBox(height: 8),
            Row(mainAxisAlignment: MainAxisAlignment.end, children: [
              TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancelar')),
              const SizedBox(width: 8),
              FilledButton(
                onPressed: chosen.isEmpty || chosen.any(_low)
                    ? null
                    : () => Navigator.pop(context, [
                          for (final l in chosen) {'product_id': l.row.productId, 'price': l.mayor1, 'mayor2': _m2(l), 'gran': _gran(l), 'pdv': _pdv(l)},
                        ]),
                child: Text(chosen.any(_low) ? 'Hay precios menores al actual' : 'Aplicar a ${chosen.length} producto${chosen.length == 1 ? '' : 's'}'),
              ),
            ]),
          ]),
        ),
      ),
    );
  }
}
