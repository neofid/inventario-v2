import 'package:excel/excel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:inventario/services/flujo_export_service.dart';

void main() {
  setUpAll(() async => initializeDateFormatting('es', null)); // la app lo hace al abrir
  final rows = [
    FlujoRow(
      date: DateTime(2026, 10, 6),
      tipo: 'Ingreso',
      cuenta: 'Zelle',
      currency: 'USD',
      amount: 60,
      income: true,
      usd: 60,
      concepto: 'Cobranza factura #11672 · JUAN CARLOS YONEKURA ARGUELLO',
      persona: 'Vendedor: Lisbeth Martinez',
      referencia: 'I4EFE8GOK',
      envia: 'MARÍA PÉREZ',
    ),
    FlujoRow(
      date: DateTime(2026, 10, 5),
      tipo: 'Ingreso',
      cuenta: 'Bolívares (Bs)',
      currency: 'VES',
      amount: 45402,
      income: true,
      rate: 990,
      usd: 45.86,
      concepto: 'Cobranza facturas #11675, #12059',
      referencia: 'BDV-9876543210',
    ),
    FlujoRow(
      date: DateTime(2026, 9, 1),
      tipo: 'Retiro',
      cuenta: 'Caja COP',
      currency: 'COP',
      amount: 200000,
      income: false,
      rate: 3100,
      usd: 64.5,
      concepto: 'pago de gasolina',
      persona: 'De: Juan  A: Carlos',
      comprobante: '0001',
    ),
  ];

  test('PDF del flujo se genera con acentos y varias cuentas', () async {
    final bytes = await FlujoExport.pdfBytes(title: 'Flujo de caja · Bancos', company: 'Diservenca', filters: 'Sin filtros', rows: rows);
    expect(bytes.length, greaterThan(1500));
    expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
  });

  test('PDF sin movimientos no falla', () async {
    final bytes = await FlujoExport.pdfBytes(title: 'Flujo', company: '', filters: 'x', rows: const []);
    expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
  });

  test('Excel (.xlsx) trae las dos hojas con los datos', () {
    final bytes = FlujoExport.xlsxBytes(title: 'Flujo de caja · Bancos', filters: 'Sin filtros', rows: rows);
    expect(bytes, isNotNull);
    final book = Excel.decodeBytes(bytes!);
    expect(book.tables.keys, containsAll(['Movimientos', 'Resumen']));
    final mov = book['Movimientos'];
    expect(mov.maxRows, 4); // encabezado + 3 movimientos
    expect(double.parse(mov.rows[1][4]!.value.toString()), 60);
    expect(double.parse(mov.rows[3][4]!.value.toString()), -200000); // los retiros salen en negativo
  });

  test('El resumen suma ingresos y egresos por cuenta', () {
    final s = FlujoExport.summary(rows);
    expect(s.length, 3);
    final caja = s.firstWhere((x) => x.cuenta == 'Caja COP');
    expect(caja.egresos, 200000);
    expect(caja.ingresos, 0);
  });
}
