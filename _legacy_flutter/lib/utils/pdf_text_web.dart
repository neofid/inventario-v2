import 'dart:js_interop';
import 'dart:typed_data';

@JS('extractPdfLines')
external JSPromise<JSString> _extractPdfLines(JSUint8Array data);

/// Líneas de texto de un PDF (lector pdf.js del navegador). Null si no se pudo leer o no es un PDF con texto.
Future<List<String>?> pdfTextLines(Uint8List bytes) async {
  try {
    final text = (await _extractPdfLines(bytes.toJS).toDart.timeout(const Duration(seconds: 60))).toDart;
    final lines = text.split('\n').map((l) => l.trim()).where((l) => l.isNotEmpty).toList();
    return lines.isEmpty ? null : lines;
  } catch (_) {
    return null;
  }
}
