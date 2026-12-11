import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inventario/widgets/password_fields.dart';

void main() {
  testWidgets('se puede escribir en la contraseña y en la confirmación', (tester) async {
    final p = TextEditingController(), c = TextEditingController();
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Padding(padding: const EdgeInsets.all(16), child: PasswordPairFields(pass: p, confirm: c)))));
    await tester.tap(find.byType(TextField).first);
    await tester.pump();
    tester.testTextInput.enterText('Clave1234');
    await tester.pump();
    expect(p.text, 'Clave1234');
    await tester.tap(find.byType(TextField).last);
    await tester.pump();
    tester.testTextInput.enterText('Clave1234');
    await tester.pump();
    expect(c.text, 'Clave1234');
    expect(find.text('Las contraseñas coinciden'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 500)); // la espera de 250 ms tras perder el foco
  });
}
