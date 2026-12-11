import 'package:flutter/material.dart';

/// Nivel de existencia sin mostrar cifras (para el vendedor): barra que se
/// llena según la existencia respecto al mínimo del producto.
///   ≤ mínimo  → rojo ("Por terminarse")
///   ≤ 2×      → naranja ("Poco")
///   ≤ 3×      → amarillo ("Moderado")
///   > 3×      → verde ("Bastante")
/// La barra llena equivale a 4× el mínimo. Sin mínimo definido no hay
/// referencia: con existencia se muestra verde, sin existencia "Agotado".
class StockLevel {
  final double fraction; // 0..1
  final Color color;
  final String label;
  const StockLevel(this.fraction, this.color, this.label);

  static StockLevel of(int quantity, int minStock) {
    if (quantity <= 0) return const StockLevel(0, Color(0xFFDC2626), 'Agotado');
    if (minStock <= 0) return const StockLevel(1, Color(0xFF16A34A), 'Disponible');
    final f = (quantity / (minStock * 4)).clamp(0.06, 1.0).toDouble();
    if (quantity <= minStock) return StockLevel(f, const Color(0xFFDC2626), 'Por terminarse');
    if (quantity <= minStock * 2) return StockLevel(f, const Color(0xFFF97316), 'Poco');
    if (quantity <= minStock * 3) return StockLevel(f, const Color(0xFFEAB308), 'Moderado');
    return StockLevel(f, const Color(0xFF16A34A), 'Bastante');
  }
}

class StockLevelBar extends StatelessWidget {
  final int quantity;
  final int minStock;
  const StockLevelBar({super.key, required this.quantity, required this.minStock});

  @override
  Widget build(BuildContext context) {
    final level = StockLevel.of(quantity, minStock);
    final track = Theme.of(context).colorScheme.surfaceContainerHighest;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: SizedBox(
            width: 90,
            height: 8,
            child: Stack(
              children: [
                Container(color: track),
                FractionallySizedBox(
                  widthFactor: level.fraction,
                  child: Container(color: level.color),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(width: 8),
        Text(level.label, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: level.color)),
      ],
    );
  }
}
