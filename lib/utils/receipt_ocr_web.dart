import 'dart:js_interop';
import 'dart:typed_data';
import 'package:web/web.dart' as web;

@JS('readReceiptText')
external JSPromise<JSString> _readReceiptText(JSString url);

/// Lee el texto de una imagen con Tesseract (OCR gratuito que corre en el propio navegador).
Future<String?> ocrImageText(Uint8List bytes) async {
  String? url;
  try {
    final blob = web.Blob(<JSAny>[bytes.toJS].toJS, web.BlobPropertyBag(type: 'image/jpeg'));
    url = web.URL.createObjectURL(blob);
    final text = await _readReceiptText(url.toJS).toDart.timeout(const Duration(seconds: 90));
    return text.toDart;
  } catch (_) {
    return null;
  } finally {
    if (url != null) web.URL.revokeObjectURL(url);
  }
}
