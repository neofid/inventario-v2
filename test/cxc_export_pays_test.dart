import 'package:flutter_test/flutter_test.dart';
import 'package:inventario/services/cxc_export_service.dart';
import 'package:intl/date_symbol_data_local.dart';

void main() {
  test('pago de efectivo que cubre dos facturas: se ve junto, con total y monto por factura', () async {
    await initializeDateFormatting('es');
    final pay = CxcPayLine(
      pagoId: 6, method: 'Efectivo', date: DateTime(2026, 10, 19), thisUsd: 252.47, totalUsd: 420,
      invoices: const [(sale: '#12172', usd: 252.47, balance: 0.0, cuentaId: 409), (sale: '#12251', usd: 167.53, balance: 587.47, cuentaId: 410)],
    );
    expect(pay.summary, 'Efectivo · 19/10/2026 · Total \$420,00: #12172 \$252,47 (pagada) + #12251 \$167,53 (debe \$587,47)');
    final rows = [
      CxcExportRow(groupName: 'NEIDA', contactRif: 'V-1', saleNumber: '#12172', total: 252.47, paid: 252.47, balance: 0, issueDate: DateTime(2026, 9, 24), dueDate: DateTime(2026, 10, 15), status: 'Pagado', seller: 'Yohaliz', pays: [pay]),
      CxcExportRow(groupName: 'NEIDA', contactRif: 'V-1', saleNumber: '#12251', total: 755, paid: 167.53, balance: 587.47, issueDate: DateTime(2026, 9, 24), dueDate: DateTime(2026, 10, 15), status: 'Pendiente', seller: 'Yohaliz', pays: [pay]),
    ];
    expect(rows.first.methods, 'Efectivo');
    final bytes = await CxcExportService.pdfBytes(title: 'Cuentas por Cobrar', rows: rows, groupBy: CxcGroupBy.cliente);
    expect(bytes.length, greaterThan(1000));
  });

  test('reporte largo: muchos clientes y un cliente con 60 facturas se pagina sin error', () async {
    await initializeDateFormatting('es');
    CxcExportRow row(String c, int n) => CxcExportRow(groupName: c, contactRif: 'V-1', saleNumber: '#\$n', total: 100, paid: 40, balance: 60, issueDate: DateTime(2026, 9, 24), dueDate: DateTime(2026, 10, 15), status: 'Pendiente', seller: 'Yohaliz Zambrano');
    final rows = [
      for (var c = 0; c < 80; c++) for (var i = 0; i < 3; i++) row('CLIENTE \$c', c * 10 + i),
      for (var i = 0; i < 60; i++) row('CLIENTE GRANDE', 9000 + i),
    ];
    final bytes = await CxcExportService.pdfBytes(title: 'Cuentas por Cobrar', rows: rows, groupBy: CxcGroupBy.cliente);
    expect(bytes.length, greaterThan(5000));
  });
}
