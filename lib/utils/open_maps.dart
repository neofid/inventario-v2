import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/widgets.dart' show WidgetsBinding;
import 'package:url_launcher/url_launcher.dart';

/// Abre un enlace externo (Maps, llamada, WhatsApp, catálogo).
/// - En celular (web): en la MISMA pestaña. Con una pestaña nueva, el celular entrega el enlace a la aplicación
///   correspondiente y deja una pestaña en blanco ("Untitled") abierta.
/// - En computador (web): en una pestaña nueva, para no sacar a la persona de la aplicación.
/// - En la aplicación instalada: la aplicación externa de siempre.
Future<bool> openLinkSameTab(Uri uri) {
  if (!kIsWeb) return launchUrl(uri, mode: LaunchMode.externalApplication);
  final views = WidgetsBinding.instance.platformDispatcher.views;
  final narrow = views.isNotEmpty && views.first.physicalSize.width / views.first.devicePixelRatio < 700;
  return narrow
      ? launchUrl(uri, mode: LaunchMode.platformDefault, webOnlyWindowName: '_self')
      : launchUrl(uri, mode: LaunchMode.externalApplication);
}

/// Abre un enlace de Google Maps (ver [openLinkSameTab]).
Future<bool> openMapsUrl(Uri uri) => openLinkSameTab(uri);
