import 'dart:async';
import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

/// Lo que el despachador hizo sin señal y todavía no llegó al servidor: queda guardado en el teléfono para que
/// la pantalla lo siga mostrando igual (artículos escaneados/confirmados, pedido que salió a ruta o que ya se
/// entregó) aunque se recargue o se cierre la app antes de que [PendingActions] termine de sincronizarlo solo.
/// Se borra en cuanto esa acción se envía con éxito.
class DeliveryOverrides {
  DeliveryOverrides._();
  static const _key = 'delivery_overrides_v1';
  static Map<String, dynamic> _cache = {};
  static bool _loaded = false;

  static Future<void> _load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final raw = (await SharedPreferences.getInstance()).getString(_key);
      if (raw != null) _cache = Map<String, dynamic>.from(jsonDecode(raw) as Map);
    } catch (_) {}
  }

  static Future<void> _persist() async {
    try {
      (await SharedPreferences.getInstance()).setString(_key, jsonEncode(_cache));
    } catch (_) {}
  }

  static Future<Map<String, dynamic>> _entryOf(int pedidoId) async {
    await _load();
    return Map<String, dynamic>.from(_cache['$pedidoId'] as Map? ?? {});
  }

  /// El pedido salió a ruta o quedó entregado sin señal.
  static Future<void> setStatus(int pedidoId, String status) async {
    final e = await _entryOf(pedidoId);
    e['status'] = status;
    _cache['$pedidoId'] = e;
    await _persist();
  }

  /// Un artículo se escaneó o se confirmó (con o sin motivo) sin señal.
  static Future<void> setItem(int pedidoId, int itemId, {required int qty, String? reason, required bool confirmed}) async {
    final e = await _entryOf(pedidoId);
    final items = Map<String, dynamic>.from(e['items'] as Map? ?? {});
    items['$itemId'] = {'qty': qty, 'reason': reason, 'confirmed': confirmed};
    e['items'] = items;
    _cache['$pedidoId'] = e;
    await _persist();
  }

  /// El pedido se marcó entregado sin señal: la foto y la firma quedan como "local:ID" (ver [OfflinePhotos]) hasta subirse.
  static Future<void> setDelivered(int pedidoId, {String? reference, String? receivedBy, required String localPhoto, required String localSignature}) async {
    final e = await _entryOf(pedidoId);
    e['status'] = 'entregado';
    e['delivered'] = {'reference': reference, 'receivedBy': receivedBy, 'photo': localPhoto, 'signature': localSignature};
    _cache['$pedidoId'] = e;
    await _persist();
  }

  static Future<Map<String, dynamic>?> get(int pedidoId) async {
    await _load();
    final raw = _cache['$pedidoId'];
    return raw == null ? null : Map<String, dynamic>.from(raw as Map);
  }

  /// Se llama cuando esa acción ya se sincronizó: la pantalla pasa a confiar de nuevo en lo que diga el servidor.
  static Future<void> clearItem(int pedidoId, int itemId) async {
    await _load();
    final e = Map<String, dynamic>.from(_cache['$pedidoId'] as Map? ?? {});
    final items = Map<String, dynamic>.from(e['items'] as Map? ?? {});
    items.remove('$itemId');
    if (items.isEmpty) {
      e.remove('items');
    } else {
      e['items'] = items;
    }
    if (e.isEmpty) {
      _cache.remove('$pedidoId');
    } else {
      _cache['$pedidoId'] = e;
    }
    await _persist();
  }

  static Future<void> clearStatus(int pedidoId) async {
    await _load();
    final e = Map<String, dynamic>.from(_cache['$pedidoId'] as Map? ?? {});
    e.remove('status');
    if (e.isEmpty) {
      _cache.remove('$pedidoId');
    } else {
      _cache['$pedidoId'] = e;
    }
    await _persist();
  }

  static Future<void> clear(int pedidoId) async {
    await _load();
    _cache.remove('$pedidoId');
    await _persist();
  }
}
