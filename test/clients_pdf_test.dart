import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:inventario/models/client.dart';
import 'package:inventario/utils/clients_pdf.dart';

void main() {
  setUpAll(() => initializeDateFormatting('es'));

  test('el listado de clientes se genera como PDF con muchas filas', () async {
    final clients = [
      for (var i = 0; i < 60; i++)
        Client(
          id: i,
          name: 'CLIENTE NÚMERO $i',
          rif: 'V-1000000$i-0',
          phone: '0414-000000$i',
          address: 'Calle $i, barrio El Centro, San Cristóbal, Táchira',
          zoneId: i % 2 == 0 ? 4 : 1,
          sellerId: 5,
          active: i % 7 != 0,
        ),
    ];
    final bytes = await buildClientsPdf(
      clients: clients,
      zoneNames: {1: 'Ureña', 4: 'San Cristóbal'},
      sellerNames: {5: 'Lisbeth Martinez'},
      company: 'Diservenca',
      rif: 'J-1325478-6',
      filtersSummary: 'estado activos · zona San Cristóbal',
    );
    expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
    expect(bytes.length, greaterThan(3000));
  });

  test('con la lista vacía también arma el documento', () async {
    final bytes = await buildClientsPdf(clients: const [], zoneNames: const {}, sellerNames: const {}, company: 'Diservenca');
    expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
  });
}
