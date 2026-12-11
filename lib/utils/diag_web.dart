import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'package:web/web.dart' as web;

/// Informes del monitor de congelamientos de index.html (cada uno ya viene como texto JSON); se leen y se vacía la cola.
List<String> takeDiagReports() {
  try {
    final q = (web.window as JSObject).getProperty<JSAny?>('__dsvDiagQueue'.toJS);
    if (q == null || q.isUndefinedOrNull) return const [];
    final arr = (q as JSArray<JSString>).toDart.map((e) => e.toDart).toList();
    (web.window as JSObject).setProperty('__dsvDiagQueue'.toJS, <JSString>[].toJS);
    return arr;
  } catch (_) {
    return const [];
  }
}
