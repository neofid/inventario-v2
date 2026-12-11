import 'package:flutter/foundation.dart';
import '../utils/web_push_stub.dart' if (dart.library.js_interop) '../utils/web_push_web.dart';
import 'supabase_service.dart';

/// Notificaciones push en la web (Safari/iPhone instalado, Chrome, escritorio). En Android las manda Firebase.
class WebPushService {
  // Clave pública VAPID (la privada vive solo en el servidor)
  static const _vapid = 'BGKnNaqG7P7MRQ4kElp1S9H-5JN_xnLPvfLb2DduiwxMsHRLdOSkDarn1_RxJh9PvyYFnCp1TzsMo-p7WsQ45OY';

  static bool get available => kIsWeb && pushSupported();
  static String get permission => pushPermission();

  /// iPhone/iPad en una pestaña de Safari: las notificaciones solo funcionan con la app instalada en la pantalla de inicio.
  static bool get needsInstall => kIsWeb && isIos() && !isStandalone();

  /// Al iniciar sesión: si ya hay permiso, deja registrado este navegador a nombre de la cuenta actual (sin preguntar nada).
  static Future<void> refresh() async {
    if (!available || permission != 'granted' || SupabaseService.realUserId == null) return;
    try {
      final s = await pushSubscribe(_vapid, ask: false);
      if (s != null) await SupabaseService.saveWebPush(s.endpoint, s.p256dh, s.auth, userAgent());
    } catch (_) {}
  }

  /// Activa los avisos (se llama desde un toque del usuario porque pide el permiso). Devuelve null si quedó activo, o el motivo.
  static Future<String?> enable() async {
    if (!available) return 'Este navegador no permite notificaciones.';
    try {
      final s = await pushSubscribe(_vapid, ask: true);
      if (s == null) return permission == 'denied' ? 'Las notificaciones están bloqueadas para esta página en tu navegador.' : 'No se activaron las notificaciones.';
      await SupabaseService.saveWebPush(s.endpoint, s.p256dh, s.auth, userAgent());
      return null;
    } catch (e) {
      return 'No se pudo activar: $e';
    }
  }

  /// Al cerrar sesión: este navegador deja de recibir los avisos de esa cuenta.
  static Future<void> disable() async {
    try {
      final ep = await pushUnsubscribe();
      if (ep != null) await SupabaseService.deleteWebPush(ep);
    } catch (_) {}
  }
}
