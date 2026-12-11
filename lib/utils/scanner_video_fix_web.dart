import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'package:web/web.dart' as web;

/// `mobile_scanner` crea el `<video>` de la cámara sin los atributos
/// `playsinline`/`muted`, que iOS Safari/Chrome necesitan para mostrar
/// el video embebido en la página — sin ellos, el stream de la cámara
/// queda activo pero la pantalla se ve negra (WebKit no llega a pintar
/// el frame). Esto se los agrega a mano justo después de que el widget
/// del escáner se monta.
///
/// Flutter Web mete su contenido dentro de un "shadow DOM" (la caja
/// `<flutter-view>`/`flt-glass-pane`), que `document.querySelectorAll`
/// no atraviesa — por eso hace falta un recorrido manual que sí entre a
/// cada shadow root.
List<web.HTMLVideoElement> _findVideos() {
  final found = <web.HTMLVideoElement>[];
  void walk(web.Node node) {
    if (node.nodeType == web.Node.ELEMENT_NODE) {
      final el = node as web.Element;
      if (el.tagName.toUpperCase() == 'VIDEO') {
        found.add(el as web.HTMLVideoElement);
      }
      final shadow = el.shadowRoot;
      if (shadow != null) {
        for (var i = 0; i < shadow.childNodes.length; i++) {
          walk(shadow.childNodes.item(i)!);
        }
      }
    }
    for (var i = 0; i < node.childNodes.length; i++) {
      walk(node.childNodes.item(i)!);
    }
  }

  walk(web.document.documentElement!);
  return found;
}

void patchScannerVideoElement() {
  void apply() {
    for (final video in _findVideos()) {
      video.setAttribute('playsinline', 'true');
      video.setAttribute('webkit-playsinline', 'true');
      video.muted = true;
      video.autoplay = true;
      video.play().toDart.catchError((_) => null);
    }
  }

  // El <video> de la cámara puede tardar en aparecer (depende de cuánto
  // demore el navegador en conceder el permiso), así que se reintenta
  // varias veces en el primer segundo y medio.
  for (final delayMs in [150, 400, 800, 1500, 2500]) {
    Timer(Duration(milliseconds: delayMs), apply);
  }
}

/// Reporte legible del estado real del/los <video> encontrados en la
/// página, para saber con certeza dónde falla (sin esto solo se puede
/// adivinar qué pasa en el celular de otra persona).
String diagnoseScannerVideo() {
  final videos = _findVideos();
  if (videos.isEmpty) return 'No se encontró ningún <video> en la página.';
  final lines = <String>[];
  for (var i = 0; i < videos.length; i++) {
    final v = videos[i];
    lines.add(
      'video[$i]: readyState=${v.readyState} paused=${v.paused} '
      'w=${v.videoWidth} h=${v.videoHeight} muted=${v.muted} '
      'autoplay=${v.autoplay} hasStream=${v.srcObject != null}',
    );
  }
  return lines.join('\n');
}

/// Linterna de la cámara en la web: `mobile_scanner` no la maneja en web, así que se aplica directo al
/// track de video (`torch`). Solo existe en Chrome/Android; en iPhone/Safari el navegador no la ofrece.
/// Devuelve true si se pudo cambiar.
Future<bool> setCameraTorch(bool on) async {
  try {
    for (final v in _findVideos()) {
      final stream = v.srcObject;
      if (stream == null) continue;
      final tracks = (stream as web.MediaStream).getVideoTracks().toDart;
      if (tracks.isEmpty) continue;
      final track = tracks.first;
      final caps = track.getCapabilities() as JSObject;
      if (!caps.has('torch')) return false;
      final constraints = {
        'advanced': [
          {'torch': on}
        ]
      }.jsify() as web.MediaTrackConstraints;
      await track.applyConstraints(constraints).toDart;
      return true;
    }
  } catch (_) {}
  return false;
}
