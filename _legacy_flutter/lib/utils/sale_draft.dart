import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import '../providers/cart_provider.dart';
import '../services/supabase_service.dart';

/// Borrador de la venta nueva: se guarda en el navegador (o en el teléfono) para que, al recargar la pantalla,
/// sigan los artículos, el cliente, el vendedor, el crédito, el descuento y el almacén elegido. Es por usuario.
class SaleDraft {
  SaleDraft._();

  static String get _key => 'venta_borrador_v1_${SupabaseService.currentUserId ?? 'anon'}';

  /// Guarda el borrador; si la venta está vacía (sin artículos ni cliente), lo borra.
  static Future<void> save(CartProvider cart, {required bool mostrario, required String priceList}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!cart.hasItems && cart.selectedClientId == null) {
        await prefs.remove(_key);
        return;
      }
      await prefs.setString(
        _key,
        jsonEncode({
          'v': 1,
          'mostrario': mostrario,
          'priceList': priceList,
          'clientId': cart.selectedClientId,
          'clientName': cart.selectedClientName,
          'clientRif': cart.selectedClientRif,
          'sellerId': cart.sellerId,
          'sellerName': cart.sellerName,
          'isCredit': cart.isCredit,
          'creditDays': cart.creditDays,
          'discount': cart.globalDiscountPct,
          'paymentMethod': cart.paymentMethod,
          'items': [
            for (final i in cart.items)
              {'productId': i.product.id, 'quantity': i.quantity, 'unitPrice': i.unitPrice, 'itemDiscount': i.itemDiscount, 'saleMode': i.saleMode},
          ],
        }),
      );
    } catch (_) {}
  }

  static Future<Map<String, dynamic>?> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key);
      if (raw == null) return null;
      final d = jsonDecode(raw);
      return d is Map<String, dynamic> && d['v'] == 1 ? d : null;
    } catch (_) {
      return null;
    }
  }

  static Future<void> clear() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_key);
    } catch (_) {}
  }
}
