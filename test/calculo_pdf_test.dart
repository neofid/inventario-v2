import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:inventario/services/import_cost_analysis.dart';

void main() {
  test('genera el PDF del cálculo de costos', () async {
    final items = [
      for (var i = 0; i < 14; i++)
        {'product_id': i + 1, 'product_name': 'ACEITE SEMI SINTETICO SN/CF 20W50 SN MARCA RASCH CAJA 1X12', 'sku': 'RS-20W50', 'marca': 'RASCH', 'quantity': 2400, 'unit_cost': 2.63, 'units_per_box': 12, 'price': 65, 'prev_price': 65},
    ];
    final d = {
      'import': {'id': 2, 'status': 'prefactura', 'invoice_number': 'ORH260000244', 'supplier_name': 'PARKIM GRES ENDUSTRIYEL', 'created_at': '2026-10-28T19:33:00Z', 'invoice_date': null, 'pdv_factor': 0.7, 'pct_mayor2': 4.5, 'pct_gran': 1.1, 'reparto': 'igual'},
      'items': items,
      'expenses': [{'type_name': 'Flete', 'usd_value': 5000}, {'type_name': 'Tesoro Nacional', 'usd_value': 2000}],
    };
    const p = AnalysisParams();
    final bytes = await analysisPdf(d, analyzeImport(d, p), p, perBox: true);
    File('${Directory.systemTemp.path}/calculo_prueba.pdf').writeAsBytesSync(bytes);
    expect(bytes.length, greaterThan(1000));
  });
}
