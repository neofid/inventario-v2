import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inventario/widgets/rif_dup_notice.dart';

void main() {
  testWidgets('avisa apenas se completa el RIF si ya es de otro vendedor', (tester) async {
    final c = TextEditingController();
    final calls = <String>[];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: RifDupNotice(
          controller: c,
          checker: (rif, ex) async {
            calls.add(rif);
            return {'exists': true, 'mine': false, 'client_name': '"RECONSTRUFIL", C.A.', 'seller_name': 'Oficina'};
          },
        ),
      ),
    ));
    c.text = 'J-29.351.29';
    await tester.pump(const Duration(milliseconds: 500));
    expect(calls, isEmpty); // incompleto: no consulta
    c.text = 'J-29.351.290-5';
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    expect(calls, ['J-29.351.290-5']);
    expect(find.textContaining('ya pertenece a otro vendedor (Oficina)'), findsOneWidget);
    c.text = 'J-29.351.290-';
    await tester.pump();
    expect(find.textContaining('ya pertenece'), findsNothing);
  });
}
