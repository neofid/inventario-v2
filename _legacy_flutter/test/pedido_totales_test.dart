import 'package:flutter_test/flutter_test.dart';
import 'package:inventario/models/pedido.dart';
import 'package:inventario/models/pedido_item.dart';

void main() {
  test('el pedido suma productos, unidades y peso', () {
    final items = [
      PedidoItem.fromJson({'product_id': 1, 'product_name': 'A', 'product_sku': 'A', 'quantity': 6, 'unit_price': 10}, weights: {1: 19.5}),
      PedidoItem.fromJson({'product_id': 2, 'product_name': 'B', 'product_sku': 'B', 'quantity': 1, 'unit_price': 5}, weights: {1: 19.5}),
    ];
    final p = Pedido.fromJson({'id': 1, 'status': 'nuevo', 'total': 65, 'created_at': '2026-10-29T10:00:00Z'}, items);
    expect(p.productCount, 2);
    expect(p.unitCount, 7);
    expect(p.totalWeightKg, 6 * 19.5);
    expect(p.itemsWithoutWeight, 1);
  });
}
