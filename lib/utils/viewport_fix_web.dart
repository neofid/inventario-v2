import 'dart:js_interop';
import 'package:web/web.dart' as web;

/// Safari y otros navegadores de iPhone/Android dejan la pantalla con el tamaño del teclado después de volver de la cámara
/// (se ve media pantalla en blanco). Volver arriba y avisar que cambió el tamaño de la ventana hace que Flutter se reacomode.
bool flutterEditingFocus = false;

void nudgeViewport() {
  void once() {
    try {
      // el input que quedó activo (sin teclado) se suelta para que el navegador devuelva su tamaño normal
      final act = web.document.activeElement;
      if (act != null && !flutterEditingFocus) (act as web.HTMLElement).blur();
      web.window.scrollTo(0.toJS, 0);
      web.window.dispatchEvent(web.Event('resize'));
    } catch (_) {}
  }

  // repintado forzado: ocultar y volver a mostrar el lienzo de la app en el mismo instante obliga al navegador a recalcular y dibujar todo
  // (en el iPhone, al volver de la cámara, a veces solo se repinta una parte y el resto queda en blanco)
  void repaint() {
    try {
      final pane = (web.document.querySelector('flutter-view') ?? web.document.querySelector('flt-glass-pane')) as web.HTMLElement?;
      if (pane == null) return;
      final old = pane.style.display;
      pane.style.display = 'none';
      pane.offsetHeight;
      pane.style.display = old;
      web.window.dispatchEvent(web.Event('resize'));
      web.window.visualViewport?.dispatchEvent(web.Event('resize'));
    } catch (_) {}
  }

  once();
  Future<void>.delayed(const Duration(milliseconds: 300), () {
    once();
    repaint();
  });
  Future<void>.delayed(const Duration(milliseconds: 900), () {
    once();
    repaint();
  });
}

/// Medidas de la ventana para diagnosticar problemas de pantalla en celulares (se guardan en el registro de errores).
String viewportReport() {
  try {
    final w = web.window;
    final vv = w.visualViewport;
    final pane = web.document.querySelector('flutter-view') ?? web.document.querySelector('flt-glass-pane');
    final r = pane?.getBoundingClientRect();
    return 'inner=${w.innerWidth}x${w.innerHeight} outer=${w.outerHeight} screen=${w.screen.height} vv=${vv?.width.round()}x${vv?.height.round()} vvTop=${vv?.offsetTop} '
        'client=${web.document.documentElement?.clientHeight} pane=${r?.width.round()}x${r?.height.round()} scrollY=${w.scrollY.round()} dpr=${w.devicePixelRatio} '
        'active=${web.document.activeElement?.tagName} ua=${w.navigator.userAgent.contains('CriOS') ? 'chrome-ios' : (w.navigator.userAgent.contains('iPhone') ? 'safari-ios' : 'otro')}';
  } catch (e) {
    return 'error $e';
  }
}

/// ¿Hay de verdad un campo de texto con el teclado abierto? (el campo activo de la página es un input/textarea).
/// Si no lo hay, cualquier "espacio de teclado" que quede en el tamaño de la ventana es un residuo (iPhone al volver de la cámara).
bool keyboardReallyOpen() {
  try {
    final a = web.document.activeElement;
    if (a == null) return false;
    final t = a.tagName.toUpperCase();
    return t == 'INPUT' || t == 'TEXTAREA' || a.getAttribute('contenteditable') == 'true';
  } catch (_) {
    return true;
  }
}
