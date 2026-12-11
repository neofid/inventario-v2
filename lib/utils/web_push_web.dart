import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';
import 'package:web/web.dart' as web;

typedef PushSub = ({String endpoint, String p256dh, String auth});

/// ¿Este navegador puede recibir notificaciones push? (en iPhone solo si la app está instalada en la pantalla de inicio)
bool pushSupported() {
  try {
    final w = web.window as JSObject;
    return (web.window.navigator as JSObject).has('serviceWorker') && w.has('PushManager') && w.has('Notification');
  } catch (_) {
    return false;
  }
}

/// granted | denied | default | unsupported
String pushPermission() {
  try {
    return pushSupported() ? web.Notification.permission : 'unsupported';
  } catch (_) {
    return 'unsupported';
  }
}

String userAgent() => web.window.navigator.userAgent;

bool isIos() {
  final ua = userAgent();
  return ua.contains('iPhone') || ua.contains('iPad') || (ua.contains('Macintosh') && web.window.navigator.maxTouchPoints > 1);
}

/// La app abierta desde el icono de la pantalla de inicio (no desde una pestaña del navegador).
bool isStandalone() {
  try {
    if (web.window.matchMedia('(display-mode: standalone)').matches) return true;
    final s = (web.window.navigator as JSObject).getProperty('standalone'.toJS);
    return s.isA<JSBoolean>() && (s as JSBoolean).toDart;
  } catch (_) {
    return false;
  }
}

Uint8List _b64urlDecode(String s) {
  var t = s.replaceAll('-', '+').replaceAll('_', '/');
  while (t.length % 4 != 0) {
    t += '=';
  }
  return base64.decode(t);
}

String _b64url(ByteBuffer? b) => b == null ? '' : base64Url.encode(b.asUint8List()).replaceAll('=', '');

Future<web.ServiceWorkerRegistration> _register() async {
  final reg = await web.window.navigator.serviceWorker.register('/push/sw.js'.toJS, web.RegistrationOptions(scope: '/push/')).toDart;
  // espera a que el service worker esté activo (la primera vez tarda un instante)
  for (var i = 0; i < 40 && reg.active == null; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 150));
  }
  return reg;
}

/// Suscribe este navegador. Con [ask] = true pide el permiso (debe llamarse desde un toque del usuario); con false solo renueva si ya hay permiso.
Future<PushSub?> pushSubscribe(String vapidPublicKey, {required bool ask}) async {
  if (!pushSupported()) return null;
  var perm = web.Notification.permission;
  if (perm == 'default' && ask) perm = (await web.Notification.requestPermission().toDart).toDart;
  if (perm != 'granted') return null;
  final reg = await _register();
  var sub = await reg.pushManager.getSubscription().toDart;
  sub ??= await reg.pushManager.subscribe(web.PushSubscriptionOptionsInit(userVisibleOnly: true, applicationServerKey: _b64urlDecode(vapidPublicKey).toJS)).toDart;
  final p256 = _b64url(sub.getKey('p256dh')?.toDart);
  final auth = _b64url(sub.getKey('auth')?.toDart);
  if (p256.isEmpty || auth.isEmpty) return null;
  return (endpoint: sub.endpoint, p256dh: p256, auth: auth);
}

/// Quita la suscripción de este navegador; devuelve su endpoint (para borrarla también en el servidor).
Future<String?> pushUnsubscribe() async {
  try {
    final reg = await web.window.navigator.serviceWorker.getRegistration('/push/').toDart;
    final sub = await reg?.pushManager.getSubscription().toDart;
    if (sub == null) return null;
    final ep = sub.endpoint;
    await sub.unsubscribe().toDart;
    return ep;
  } catch (_) {
    return null;
  }
}
