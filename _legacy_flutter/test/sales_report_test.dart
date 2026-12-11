import 'package:flutter_test/flutter_test.dart';
import 'package:inventario/models/stock_movement_detail.dart';
import 'package:inventario/screens/reports/sales_report_screen.dart';

StockMovementDetail mv(int id, int qty, double price, DateTime t, {String? pid, String type = 'Salida'}) => StockMovementDetail(
    id: id, productId: id, productName: 'P$id', quantityChange: qty, type: type, timestamp: t, unitPrice: price, costAtSale: price / 2, purchaseId: pid, clientName: 'C');

void main() {
  test('agrupa ventas y totaliza por día', () {
    final today = DateTime.now();
    final y = today.subtract(const Duration(days: 1));
    final m = [mv(1, -2, 10, today, pid: 'a'), mv(2, -1, 5, today, pid: 'a'), mv(3, -3, 4, y, pid: 'b'), mv(4, 5, 9, today, type: 'Entrada')];
    final docs = buildSaleDocs(m, {'b'});
    expect(docs.length, 2);
    expect(docs.first.total, 25);
    expect(docs.firstWhere((d) => d.key == 'sid_b').credit, true);
    expect(salesTotalBetween(m, today, today), 25);
    expect(salesTotalBetween(m, y, y), 12);
  });
}
