import 'dart:html' as html;
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

/// Devuelve el hash completo tal cual está en la URL al arrancar la app
/// (ej: "#/catalog/abc123"). Se usa para poder restaurarlo si Flutter
/// lo sobrescribe con "/" al inicializar su Navigator.
String getRawHash() => html.window.location.hash;

/// Reimpone el hash original en la barra de direcciones sin recargar
/// la página ni añadir una entrada al historial. Necesario porque
/// MaterialApp reescribe la URL a "/" apenas monta su primer frame,
/// y eso rompe el enlace si el usuario recarga la página después.
void preserveHash(String hash) {
  if (hash.isEmpty) return;
  final url = Uri.base.replace(fragment: hash.replaceFirst('#', ''));
  html.window.history.replaceState(null, '', url.toString());
}

String? getCatalogUserId() {
  final hash = html.window.location.hash;
  final hashMatch = RegExp(r'^#/catalog/(.+)$').firstMatch(hash);
  if (hashMatch != null) return hashMatch.group(1);

  // Enlace "bonito" con vista previa (/c/<id>), servido por la función
  // serverless de Vercel. La app arranca directo ahí, sin redirigir, para
  // que la URL nunca cambie (así sigue funcionando si el cliente la guarda
  // en marcadores o la comparte desde la barra de direcciones).
  final path = html.window.location.pathname ?? '';
  final pathMatch = RegExp(r'^/c/([^/]+)/?$').firstMatch(path);
  return pathMatch?.group(1);
}

/// Token de un enlace de demostración temporal ("#/demo/<token>"), de solo
/// lectura y sin necesidad de iniciar sesión — se usa para mostrarle a un
/// cliente potencial datos reales de una cuenta (ej. Cuentas por Cobrar e
/// Inventario) sin darle acceso completo ni credenciales.
String? getDemoToken() {
  final hash = html.window.location.hash;
  final match = RegExp(r'^#/demo/([^/]+)$').firstMatch(hash);
  return match?.group(1);
}

bool getRegisterMode() {
  final hash = html.window.location.hash;
  return hash.startsWith('#/register');
}

String? getRegisterPhone() {
  final hash = html.window.location.hash;
  final match = RegExp(r'^#/register/(\d+)$').firstMatch(hash);
  return match?.group(1);
}

/// Clave del módulo interno actualmente abierto (ej: "pedidos"), leída de
/// la URL como "#/m/pedidos". Se usa para poder volver al mismo módulo
/// si el usuario recarga la página estando adentro.
String? getModuleKey() {
  final hash = html.window.location.hash;
  final match = RegExp(r'^#/m/([a-z_]+)$').firstMatch(hash);
  return match?.group(1);
}

/// Marca en la URL el módulo interno actualmente abierto, sin recargar
/// la página ni agregar una entrada al historial del navegador.
void setModuleHash(String key) {
  final url = Uri.base.replace(fragment: '/m/$key');
  html.window.history.replaceState(null, '', url.toString());
}

/// Clave de la pantalla de un rol (vendedor, oficina, almacén, despachador) abierta, leída de "#/r/mis-cobros".
String? getRoleRoute() {
  final match = RegExp(r'^#/r/([a-z0-9_-]+)$').firstMatch(html.window.location.hash);
  return match?.group(1);
}

/// Marca en la URL la pantalla de rol abierta (sin recargar ni agregar historial).
void setRoleRoute(String key) {
  final url = Uri.base.replace(fragment: '/r/$key');
  html.window.history.replaceState(null, '', url.toString());
}

/// Limpia la marca de módulo de la URL (ej: al volver al dashboard).
void clearModuleHash() {
  final url = Uri.base.replace(fragment: '');
  html.window.history.replaceState(null, '', url.toString());
}

/// Detecta si la app arrancó desde un enlace de recuperación de contraseña
/// (Supabase agrega "?code=..." a la URL). Se lee de forma síncrona al
/// inicio porque el evento `passwordRecovery` del stream de Supabase puede
/// dispararse antes de que la app alcance a suscribirse a escucharlo.
bool hasRecoveryCode() {
  final query = Uri.base.queryParameters;
  return (query['type'] ?? '') == 'recovery';
}

/// Cambia el ícono de la pestaña del navegador (favicon) en caliente.
/// Se usa para mostrar el logo de una empresa específica solo mientras
/// esa cuenta está activa; `url` vacío restaura el favicon por defecto.
void setFavicon(String url) {
  final href = url.trim().isEmpty ? 'favicon.png?v=2' : url;
  var link = html.document.querySelector("link[rel='icon']") as html.LinkElement?;
  if (link == null) {
    link = html.LinkElement()..rel = 'icon';
    html.document.head!.append(link);
  }
  link.href = href;
}

/// Cambia el título de la pestaña del navegador (ej: "Diservenca - Pedidos").
/// Solo afecta lo que ve la persona navegando en su navegador — los
/// crawlers de redes sociales (WhatsApp, Facebook) no ejecutan JavaScript,
/// así que esto no cambia la vista previa de un enlace compartido.
void setPageTitle(String title) {
  html.document.title = title;
}

/// Abre un módulo interno en una pestaña nueva del navegador (misma sesión). [key] null = el panel de inicio.
void openModuleInNewTab(String? key) {
  final url = Uri.base.replace(fragment: key == null ? '' : '/m/$key');
  html.window.open(url.toString(), '_blank');
}


/// Inicio de sesión nativo de la página (index.html): un formulario HTML con el teclado y el llavero del propio navegador.
/// Devuelve true si la página lo mostró; si no (otra pantalla, o no existe), la app usa su propia pantalla de acceso.
bool showNativeLogin() {
  try {
    if (!globalContext.has('dsvShowLogin')) return false;
    final r = globalContext.callMethod<JSAny?>('dsvShowLogin'.toJS);
    return (r as JSBoolean?)?.toDart ?? false;
  } catch (_) {
    return false;
  }
}

/// La app ya tiene sesión: se quita el formulario nativo si estaba a la vista.
void hideNativeLogin() {
  try {
    if (globalContext.has('dsvHideLogin')) globalContext.callMethod<JSAny?>('dsvHideLogin'.toJS);
  } catch (_) {}
}
