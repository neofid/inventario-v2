import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inventario/screens/price_adjust_screen.dart';

void main() {
  final prods = [
    {'id': 1, 'name': 'FILTRO ACEITE', 'sku': 'FIL-1', 'marca': 'RASCH', 'price': 14.0, 'price_mayor2': null, 'price_gran_mayor': null, 'price_pdv': null, 'average_cost': 10.0, 'units_per_box': 1, 'active': true},
    {'id': 2, 'name': 'FILTRO AIRE', 'sku': 'FIL-2', 'marca': 'OTRA', 'price': 30.0, 'price_mayor2': null, 'price_gran_mayor': null, 'price_pdv': null, 'average_cost': 2.0, 'units_per_box': 12, 'active': true},
  ];

  testWidgets('el ajuste de precios muestra las listas y cuenta los cambios', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(home: PriceAdjustScreen(debugProducts: prods)));
    await tester.pumpAndSettle();
    expect(find.textContaining('FIL-1'), findsOneWidget);
    expect(find.text('\$13.37'), findsOneWidget); // mayor 2 de 14,00
    expect(find.text('\$12.73'), findsOneWidget); // gran mayor de 14,00
    expect(find.text('\$14.29'), findsOneWidget); // PDV de 10,00 / 0,7
    expect(find.textContaining('Aplicar 2 cambios'), findsOneWidget); // las listas vacias cuentan como cambio
    await tester.enterText(find.byType(TextField).at(2), '10');
    await tester.tap(find.textContaining('Aplicar a 2 visibles'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
