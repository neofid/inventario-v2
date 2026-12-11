import 'package:flutter_test/flutter_test.dart';
import 'package:inventario/widgets/warehouses_manager.dart';

void main() {
  test('parseLatLng acepta lo que copia Google Maps', () {
    expect(parseLatLng('7.735077,-72.236832'), (7.735077, -72.236832));
    expect(parseLatLng(' 7.735077, -72.236832 '), (7.735077, -72.236832));
    expect(parseLatLng('7.735077 -72.236832'), (7.735077, -72.236832));
    expect(parseLatLng('7,735077; -72,236832'), (7.735077, -72.236832));
  });
  test('parseLatLng rechaza datos inválidos', () {
    expect(parseLatLng(''), isNull);
    expect(parseLatLng('abc'), isNull);
    expect(parseLatLng('91, 0'), isNull);
    expect(parseLatLng('0, 181'), isNull);
    expect(parseLatLng('7.7'), isNull);
  });
}
