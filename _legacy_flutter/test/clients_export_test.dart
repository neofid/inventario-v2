import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:inventario/models/client.dart';
import 'package:inventario/utils/clients_export.dart';

void main() {
  final clients = [
    Client(id: 1, name: 'ÁNGEL PÉREZ, C.A.', rif: 'J-123', phone: '0414-1', address: 'Calle 1, "El Centro"', zoneId: 4, sellerId: 5),
    Client(id: 2, name: 'MARÍA', active: false),
  ];

  test('el CSV lleva BOM, encabezados, comillas bien escapadas y el estado', () {
    final bytes = clientsCsvBytes(clients, {4: 'San Cristóbal'}, {5: 'Lisbeth'});
    expect(bytes.take(3).toList(), [0xEF, 0xBB, 0xBF]);
    final text = utf8.decode(bytes.skip(3).toList());
    expect(text.split('\n').first, contains('Cliente'));
    expect(text, contains('San Cristóbal'));
    expect(text, contains('"ÁNGEL PÉREZ, C.A."')); // la coma dentro del nombre va entre comillas
    expect(text, contains('Inactivo'));
  });

  test('el Excel se genera como archivo zip (xlsx)', () {
    final bytes = clientsXlsxBytes(clients, {4: 'San Cristóbal'}, {5: 'Lisbeth'}, filters: 'estado activos');
    expect(bytes, isNotNull);
    expect(String.fromCharCodes(bytes!.take(2)), 'PK');
  });
}
