import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:inventario/main.dart';

void main() {
  testWidgets('App starts without crashing', (WidgetTester tester) async {
    // La app usa Supabase desde el primer fotograma: se inicializa con datos de mentira
    // (sin red) y almacenamiento local simulado.
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://test.supabase.co',
      anonKey: 'test-anon-key',
      authOptions: const FlutterAuthClientOptions(autoRefreshToken: false), // sin temporizador de renovación
    );
    await tester.pumpWidget(const MyApp());
    await tester.pump();
    expect(find.byType(MaterialApp), findsOneWidget);
    // se desmonta todo y se deja pasar el tiempo para que no quede ningún temporizador pendiente
    await tester.pumpWidget(const SizedBox());
    await Supabase.instance.dispose();
    await tester.pump(const Duration(seconds: 5));
  });
}
