import 'package:flutter_test/flutter_test.dart';
import 'package:inventario/screens/delivery_scan_screen.dart';

void main() {
  canonicalTests();
  const spray = ScanLine(id: 1, productName: 'SPRAY G', productSku: 'SPRAY G', barcode: 'DSV1483937581', quantity: 2, doneQty: 0);
  const an338 = ScanLine(id: 2, productName: 'A', productSku: 'AN-338', quantity: 1, doneQty: 0);

  test('coincide con el código de barras o el SKU (sin importar mayúsculas)', () {
    expect(spray.matches('DSV1483937581'), isTrue);
    expect(spray.matches('dsv1483937581 '), isTrue);
    expect(spray.matches('SPRAY G'), isTrue);
  });

  test('un QR con enlace que trae el código como palabra completa sí coincide', () {
    expect(spray.matches('https://x.com/p/DSV1483937581'), isTrue);
    expect(spray.matches('https://x.com/p?code=DSV1483937581&a=1'), isTrue);
  });

  test('un código distinto o parecido NO coincide (no hay coincidencias parciales)', () {
    expect(spray.matches('DSV1483937582'), isFalse);
    expect(spray.matches('XDSV1483937581'), isFalse);
    expect(an338.matches('AN-3387'), isFalse);
    expect(an338.matches('AN-338'), isTrue);
    expect(spray.matches(''), isFalse);
  });
}

void canonicalTests() {
  const spray = ScanLine(id: 1, productName: 'SPRAY G', productSku: 'SPRAY G', barcode: 'DSV1483937581', quantity: 2, doneQty: 0);
  test('al servidor se manda el código limpio, no el enlace del QR', () {
    expect(spray.canonicalFor('https://x.com/p/DSV1483937581'), 'DSV1483937581');
    expect(spray.canonicalFor('SPRAY G'), 'SPRAY G');
  });
}
