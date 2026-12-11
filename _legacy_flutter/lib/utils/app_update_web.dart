import 'dart:js_interop';
import 'package:web/web.dart' as web;

final _buildRe = RegExp(r'main\.([a-f0-9]+)\.js');

/// Versión (nombre del programa) con la que se cargó esta página: viene del index.html que recibió el navegador.
String? runningBuild() {
  try {
    final link = web.document.querySelector('link[rel="preload"][href^="main."]');
    final href = link?.getAttribute('href');
    return href == null ? null : _buildRe.firstMatch(href)?.group(1);
  } catch (_) {
    return null;
  }
}

/// Versión más reciente publicada (se pide el index.html sin usar copias guardadas).
Future<String?> latestBuild() async {
  try {
    final r = await web.window.fetch('/?_=${DateTime.now().millisecondsSinceEpoch}'.toJS, web.RequestInit(cache: 'no-store')).toDart;
    final text = (await r.text().toDart).toDart;
    return _buildRe.firstMatch(text)?.group(1);
  } catch (_) {
    return null;
  }
}

void reloadApp() => web.window.location.reload();
