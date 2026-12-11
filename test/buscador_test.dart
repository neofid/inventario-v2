import 'package:flutter_test/flutter_test.dart';
import 'package:inventario/utils/rif_search.dart';

void main() {
  test('el buscador encuentra por palabras en cualquier orden', () {
    expect(textMatches('WENDY CAROLINA DELGADILLO PAEZ', 'wendy delgadillo'), isTrue);
    expect(textMatches('WENDY CAROLINA DELGADILLO PAEZ', 'Delgadillo  Wendy'), isTrue);
    expect(textMatches('JOSÉ PÉREZ', 'jose perez'), isTrue);
    expect(textMatches('WENDY CAROLINA DELGADILLO PAEZ', 'wendy gomez'), isFalse);
    expect(textMatches('ABC', ''), isFalse);
  });
  test('el RIF se encuentra solo con los números', () {
    expect(rifMatches('V-23.596.349-0', '23596349'), isTrue);
    expect(rifMatches('V-23.596.349-0', 'v-23'), isTrue);
    expect(rifMatches('V-23.596.349-0', '99'), isFalse);
  });
}
