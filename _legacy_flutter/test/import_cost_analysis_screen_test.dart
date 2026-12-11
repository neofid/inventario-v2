import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inventario/screens/import_cost_analysis_screen.dart';

Map<String, dynamic> _data() => {
      'import': {
        'id': 2,
        'status': 'prefactura',
        'invoice_number': 'ORH260000244',
        'supplier_name': 'PARKIM',
        'created_at': '2026-10-28T19:33:00Z',
        'invoice_date': null,
        'pdv_factor': 0.7,
        'pct_mayor2': 4.5,
        'pct_gran': 1.1,
        'reparto': 'igual',
        'cop_rate': 3200,
        'tracking_carrier': 'Maersk',
        'tracking_number': 'MSKU123',
      },
      'items': [
        for (var i = 0; i < 4; i++)
          {
            'product_name': 'ACEITE 2T TC MARCA RASCH CAJA 1X12',
            'sku': 'R-2T',
            'marca': 'RASCH',
            'quantity': 4200,
            'unit_cost': 2.51,
            'units_per_box': 12,
            'price': 60,
          },
      ],
      'expenses': [
        {'type_name': 'Flete', 'usd_value': 5000},
        {'type_name': 'Tesoro Nacional', 'usd_value': 2000},
      ],
      'payments': [],
      'analysis_versions': [],
      'prev_cop': {'id': 1, 'rate': 3100, 'invoice_number': 'X'},
    };

void main() {
  tablaSinDesplazamiento();
  for (final size in const [Size(1900, 1000), Size(700, 900)]) {
    testWidgets('el cálculo de costos se dibuja sin errores (${size.width.toInt()} px)', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(home: ImportCostAnalysisScreen(importId: 2, debugData: _data())));
      await tester.pump();
      expect(tester.takeException(), isNull);
      await tester.scrollUntilVisible(find.text('Resumen de la importación'), 500, scrollable: find.byType(Scrollable).first);
      expect(find.text('Resumen de la importación'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('Dólares (USD)'), -500, scrollable: find.byType(Scrollable).first);
      expect(find.text('Cómo se calcula'), findsOneWidget);
      expect(find.text('Dólares (USD)'), findsOneWidget);
      // despliega el análisis del primer producto
      await tester.ensureVisible(find.text('R-2T').first);
      await tester.tap(find.text('R-2T').first);
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('CÓMO SE ARMA EL COSTO'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('Pesos colombianos (COP)'), -500, scrollable: find.byType(Scrollable).first);
      await tester.tap(find.text('Pesos colombianos (COP)'));
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  }
}

void tablaSinDesplazamiento() {
  for (final size in const [Size(1900, 1000), Size(1500, 1000)]) {
    testWidgets('la tabla cabe sin desplazamiento lateral (${size.width.toInt()} px)', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(home: ImportCostAnalysisScreen(importId: 2, debugData: _data())));
      await tester.pump();
      final horizontal = find.descendant(
        of: find.byType(ImportCostAnalysisScreen),
        matching: find.byWidgetPredicate((w) => w is SingleChildScrollView && w.scrollDirection == Axis.horizontal),
      );
      expect(horizontal, findsWidgets);
      final state = tester.state<ScrollableState>(find.descendant(of: horizontal.first, matching: find.byType(Scrollable)).first);
      expect(state.position.maxScrollExtent, lessThan(1.0));
    });
  }
}
