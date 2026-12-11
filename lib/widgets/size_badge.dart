import 'dart:math' as math;
import 'package:flutter/material.dart';

/// Tamaño de un producto que se vende en baldes (las grasas): texto para la etiqueta y escala relativa (0.45 a 1).
typedef ProductSize = ({String label, double scale});

String _fmt(double v) => (v == v.roundToDouble() ? v.toInt().toString() : v.toString().replaceAll('.', ','));

/// Lee el tamaño de una grasa a partir del nombre o del código ("300 GR", "2.8", "7 KG", "16"). Otros productos: null.
ProductSize? productSizeOf(String name, String sku) {
  if (!name.toUpperCase().contains('GRASA')) return null;
  double? kg;
  final withUnit = RegExp(r'(\d+(?:[.,]\d+)?)\s*(KG|GR|GM|G)\b', caseSensitive: false).firstMatch(name);
  if (withUnit != null) {
    final n = double.tryParse(withUnit.group(1)!.replaceAll(',', '.'));
    if (n != null) kg = withUnit.group(2)!.toUpperCase() == 'KG' ? n : n / 1000;
  } else {
    // sin unidad (p. ej. "...NANOLUB 16" o "2.8"): el número del final del nombre; si no, el del código
    final tail = RegExp(r'(\d+(?:[.,]\d+)?)\s*$').firstMatch(name.trim()) ?? RegExp(r'(\d+(?:[.,]\d+)?)\s*$').firstMatch(sku.trim());
    final n = tail == null ? null : double.tryParse(tail.group(1)!.replaceAll(',', '.'));
    if (n != null) kg = n >= 100 ? n / 1000 : n;
  }
  if (kg == null || kg <= 0) return null;
  final label = kg < 1 ? '${_fmt((kg * 1000).roundToDouble())} GR' : '${_fmt(kg)} KG';
  final scale = math.pow(kg / 16, 0.33).toDouble().clamp(0.45, 1.0);
  return (label: label, scale: scale);
}

/// Foto del producto: si es una grasa, se dibuja más pequeña mientras menos pesa y lleva un balde con su tamaño,
/// para distinguir de un vistazo el de 300 GR del de 16 KG. Con otros productos deja la foto tal cual.
class SizedProductImage extends StatelessWidget {
  final String name;
  final String sku;
  final Widget child;
  const SizedProductImage({super.key, required this.name, required this.sku, required this.child});

  @override
  Widget build(BuildContext context) {
    final s = productSizeOf(name, sku);
    if (s == null) return child;
    return Stack(children: [
      Positioned.fill(
        child: Align(
          alignment: Alignment.bottomCenter,
          child: FractionallySizedBox(heightFactor: s.scale, widthFactor: s.scale, child: child),
        ),
      ),
      Positioned(right: 4, top: 4, child: SizeBadge(label: s.label, scale: s.scale)),
    ]);
  }
}

/// Balde gris cuyo tamaño crece con el del producto, con la medida escrita (300 GR, 2,8 KG, 7 KG, 16 KG).
class SizeBadge extends StatelessWidget {
  final String label;
  final double scale;
  const SizeBadge({super.key, required this.label, required this.scale});

  @override
  Widget build(BuildContext context) {
    final w = 26 + 22 * scale;
    final h = 20 + 20 * scale;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 3),
      decoration: BoxDecoration(color: Colors.white.withAlpha(230), borderRadius: BorderRadius.circular(8), border: Border.all(color: Colors.black12)),
      child: SizedBox(
        width: w,
        height: h,
        child: CustomPaint(
          painter: _BucketPainter(),
          child: Center(
            child: Padding(
              padding: EdgeInsets.only(top: h * 0.22),
              child: Text(label, textAlign: TextAlign.center, style: const TextStyle(fontSize: 8.5, height: 1.05, fontWeight: FontWeight.w900, color: Colors.white)),
            ),
          ),
        ),
      ),
    );
  }
}

class _BucketPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final grey = Paint()..color = const Color(0xFF6B6B6B);
    final handle = Paint()
      ..color = const Color(0xFF6B6B6B)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6;
    final top = size.height * 0.2;
    // asa
    canvas.drawArc(Rect.fromLTWH(size.width * 0.18, 0, size.width * 0.64, size.height * 0.5), math.pi, math.pi, false, handle);
    // cuerpo del balde (más ancho arriba que abajo)
    final body = Path()
      ..moveTo(0, top)
      ..lineTo(size.width, top)
      ..lineTo(size.width * 0.9, size.height)
      ..lineTo(size.width * 0.1, size.height)
      ..close();
    canvas.drawPath(body, grey);
  }

  @override
  bool shouldRepaint(_BucketPainter old) => false;
}
