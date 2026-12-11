import 'package:flutter_test/flutter_test.dart';
import 'package:inventario/services/offline_store.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  test('newId genera UUID v4 distintos', () {
    final a = OfflineStore.newId(), b = OfflineStore.newId();
    expect(a, isNot(b));
    expect(RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$').hasMatch(a), isTrue);
  });

  test('error de red vs respuesta del servidor', () {
    expect(OfflineStore.isNetworkError(Exception('Failed to fetch')), isTrue);
    expect(OfflineStore.isNetworkError(const PostgrestException(message: 'No autorizado')), isFalse);
    expect(OfflineStore.isNetworkError(const AuthException('x')), isFalse);
  });

  test('pedido pendiente se guarda y se recupera igual', () {
    final p = PendingPedido(
      ref: OfflineStore.newId(),
      userId: 'u1',
      createdAt: DateTime(2026, 10, 8, 10, 30),
      clientId: 5,
      clientName: 'CLIENTE',
      items: [
        {'product_id': 60, 'product_name': 'X', 'product_sku': 'S', 'quantity': 2, 'unit_price': 10.5}
      ],
      paymentType: 'contado',
    );
    final q = PendingPedido.fromJson(p.toJson());
    expect(q.ref, p.ref);
    expect(q.total, 21.0);
    expect(q.paymentType, 'contado');
    expect(q.items.first['quantity'], 2);
  });
}
