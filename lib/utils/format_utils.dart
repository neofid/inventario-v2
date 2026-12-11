import 'package:intl/intl.dart';

final _qtyFmt = NumberFormat('#,##0', 'es');

/// Formatea un entero con separadores de miles usando punto (ej: 7302 → 7.302)
String fmtQty(int n) => _qtyFmt.format(n);

/// Existencia como la ve el almacén: "80 cajas", "6 cajas + 7 u", "7 u".
/// Sin factor de caja se muestra la cantidad tal cual.
String fmtStockBoxes(int qty, int unitsPerBox) {
  if (unitsPerBox <= 1) return fmtQty(qty);
  final cajas = qty ~/ unitsPerBox;
  final sueltas = qty % unitsPerBox;
  final cajasTxt = '${fmtQty(cajas)} caja${cajas == 1 ? '' : 's'}';
  if (sueltas == 0) return cajasTxt;
  return cajas == 0 ? '$sueltas u' : '$cajasTxt + $sueltas u';
}

extension PriceField on double {
  /// Precio para un campo editable: mínimo 2 decimales y hasta 4 (2.6059), sin redondear a 2 como antes: los filtros tienen precios con más decimales
  /// y redondearlos cambiaba el total de la venta (25 x 2.6059 = 65.15, no 65.25).
  String get priceField {
    var s = toStringAsFixed(4);
    while (s.endsWith('0') && s.length - s.indexOf('.') - 1 > 2) {
      s = s.substring(0, s.length - 1);
    }
    return s;
  }
}
