import 'package:flutter/foundation.dart';
import 'supabase_service.dart';

/// Un administrador con ficha de vendedor puede pasar a "modo vendedor" (ve solo lo del vendedor, a nombre de su ficha)
/// y volver a "modo administrador" sin cerrar sesión. El servidor trata la cuenta como vendedor mientras esté en ese modo.
class AdminMode {
  AdminMode._();

  /// En modo administrador y con ficha de vendedor asociada: puede pasar a modo vendedor.
  static final canVendor = ValueNotifier<bool>(false);

  /// En modo vendedor: puede volver a modo administrador.
  static final canAdmin = ValueNotifier<bool>(false);

  /// Lo pone la puerta de entrada de la app: vuelve a decidir qué pantalla corresponde.
  static Future<void> Function()? reroute;

  static Future<void> refresh() async {
    try {
      final m = await SupabaseService.getMyAdminMode();
      final delegated = m['delegated'] == true;
      final vendorMode = m['vendor_mode'] == true;
      canVendor.value = delegated && !vendorMode && m['seller_id'] != null;
      canAdmin.value = delegated && vendorMode;
    } catch (_) {
      // sin conexión o sin permiso: no se ofrece el cambio
    }
  }

  static void reset() {
    canVendor.value = false;
    canAdmin.value = false;
  }

  static Future<void> switchTo({required bool vendor}) async {
    await SupabaseService.setMyVendorMode(vendor);
    await reroute?.call();
  }
}
