import 'package:flutter_test/flutter_test.dart';
import 'package:inventario/models/client.dart';

void main() {
  test('número de llamada venezolano: sin el 0 inicial y con +58', () {
    expect(Client.callNumber('04147895411'), '+584147895411');
    expect(Client.callNumber('(0414)-7895411'), '+584147895411');
    expect(Client.callNumber('4147895411'), '+584147895411');
    expect(Client.callNumber('+584147895411'), '+584147895411');
    expect(Client.callNumber('584147895411'), '+584147895411');
    expect(Client.callNumber('0276-3456789'), '+582763456789');
  });
}
