import 'dart:js_interop';
import 'package:web/web.dart' as web;

/// Intercepta el clic derecho del navegador ANTES de que salga su menú nativo. Si [handler] reconoce el punto
/// (devuelve true) se cancela el menú del navegador y la app muestra el suyo. Se instala una sola vez.
/// Hace falta porque en algunos navegadores/extensiones el clic derecho sobre el texto del menú lateral abre
/// el menú nativo (copiar, buscar en Google…) en vez del de Flutter.
void installContextMenuHook(bool Function(double x, double y) handler) {
  web.document.addEventListener(
    'contextmenu',
    ((web.MouseEvent e) {
      if (handler(e.clientX.toDouble(), e.clientY.toDouble())) {
        e.preventDefault();
        e.stopImmediatePropagation();
        // el clic derecho también selecciona la palabra que está debajo (resaltado naranja): se quita
        try {
          web.window.getSelection()?.removeAllRanges();
        } catch (_) {}
      }
    }).toJS,
    true.toJS,
  );
}
