import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inventario/utils/upper_case_formatter.dart';

void main() {
  testWidgets('la referencia se escribe y se pega en mayúsculas', (tester) async {
    final c = TextEditingController();
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: TextField(controller: c, inputFormatters: const [UpperCaseTextFormatter()]))));
    await tester.tap(find.byType(TextField));
    await tester.pump();
    tester.testTextInput.enterText('usb5dxvsnrkm');
    await tester.pump();
    expect(c.text, 'USB5DXVSNRKM');
    tester.testTextInput.enterText('Jpm99d0cqp0h');
    await tester.pump();
    expect(c.text, 'JPM99D0CQP0H');
  });
}
