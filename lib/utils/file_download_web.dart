import 'dart:js_interop';
import 'dart:typed_data';
import 'package:web/web.dart' as web;

/// En el navegador: descarga el archivo directamente (no lo comparte como texto).
Future<void> saveBytes(Uint8List bytes, String filename, String mime) async {
  final blob = web.Blob(<JSAny>[bytes.toJS].toJS, web.BlobPropertyBag(type: mime));
  final url = web.URL.createObjectURL(blob);
  final a = web.document.createElement('a') as web.HTMLAnchorElement;
  a.href = url;
  a.download = filename;
  a.style.display = 'none';
  web.document.body!.append(a);
  a.click();
  a.remove();
  web.URL.revokeObjectURL(url);
}
