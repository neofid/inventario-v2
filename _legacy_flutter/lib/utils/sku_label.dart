import 'package:flutter/material.dart';
import '../models/product.dart';

/// Nombre del producto con su código al inicio (para ubicarlo y despacharlo más rápido).
String skuName(String? sku, String name) => (sku ?? '').trim().isEmpty ? name : '${sku!.trim()} · $name';

/// Código del producto (en su propia línea, más pequeño y de color) y debajo el nombre, para distinguirlos de un vistazo.
class SkuNameText extends StatelessWidget {
  final String? sku;
  final String name;
  final double fontSize;
  const SkuNameText({super.key, required this.sku, required this.name, this.fontSize = 13});

  @override
  Widget build(BuildContext context) {
    final code = (sku ?? '').trim();
    final nameText = Text(name, style: TextStyle(fontSize: fontSize, fontWeight: FontWeight.w600));
    if (code.isEmpty) return nameText;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(code, style: TextStyle(fontSize: fontSize - 2, fontWeight: FontWeight.w700, letterSpacing: 0.3, color: Theme.of(context).colorScheme.primary)),
        nameText,
      ],
    );
  }
}

/// Productos cargados en la app: para buscar el código de un renglón que solo guardó el id del producto (cotizaciones, devoluciones).
List<Product> Function()? loadedProducts;

String? skuOfProduct(int? productId) {
  if (productId == null) return null;
  for (final p in loadedProducts?.call() ?? const <Product>[]) {
    if (p.id == productId) return p.sku;
  }
  return null;
}
