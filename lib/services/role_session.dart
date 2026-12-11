import 'offline_store.dart';
import 'offline_actions.dart';
import 'live_location.dart';
import 'catalog_url_web.dart' if (dart.library.io) 'catalog_url_stub.dart' as catalog_url;
import 'package:supabase_flutter/supabase_flutter.dart';

/// Sesión de una cuenta de rol (Vendedor/Oficina/Almacén/Despachador):
/// staff de la empresa que solo ve el tablero de pedidos correspondiente
/// a su rol, no el panel completo. Análogo a ViewerSession pero para
/// staff operativo en vez de acceso de solo lectura.
class RoleSession {
  RoleSession._();

  static bool active = false;
  static String role = ''; // vendedor | oficina | almacen | despachador
  static String displayName = '';
  static int? sellerId;
  static String companyName = '';

  // Primera consulta de la pantalla del rol: sale junto con la configuración de la empresa
  // (en paralelo) para no esperar dos viajes seguidos a la base de datos.
  static Future<dynamic>? _prefetch;
  static void prefetch(Future<dynamic> f) {
    f.ignore(); // si falla, el error llega a quien la use; aquí no debe quedar sin atender
    _prefetch = f;
  }

  static Future<dynamic>? takePrefetch() {
    final f = _prefetch;
    _prefetch = null;
    return f;
  }

  static void reset() {
    _prefetch = null;
    active = false;
    role = '';
    displayName = '';
    sellerId = null;
    companyName = '';
  }

  static Future<void> logout() async {
    LiveLocation.instance.stop();
    PendingPedidos.instance.stop();
    PendingActions.instance.stop();
    OfflineStore.stopWarming();
    reset();
    catalog_url.clearModuleHash(); // al volver a entrar se empieza por el inicio, no por la última pantalla
    await Supabase.instance.client.auth.signOut();
  }
}
