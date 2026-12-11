import 'dart:io';
import 'dart:typed_data';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:path_provider/path_provider.dart';

/// Lee el texto de una imagen en Android/iOS con el lector de texto del propio teléfono (Google ML Kit):
/// gratis, sin internet y sin subir la foto a ningún lado.
Future<String?> ocrImageText(Uint8List bytes) async {
  File? tmp;
  final recognizer = TextRecognizer(script: TextRecognitionScript.latin);
  try {
    final dir = await getTemporaryDirectory();
    tmp = File('${dir.path}/ocr_${DateTime.now().microsecondsSinceEpoch}.jpg');
    await tmp.writeAsBytes(bytes, flush: true);
    final result = await recognizer.processImage(InputImage.fromFilePath(tmp.path)).timeout(const Duration(seconds: 60));
    // un renglón por línea (como en la web): el lector de referencias busca "etiqueta" y "valor" en líneas seguidas
    final lines = <String>[
      for (final b in result.blocks) for (final l in b.lines) l.text,
    ];
    return lines.isEmpty ? result.text : lines.join('\n');
  } catch (_) {
    return null;
  } finally {
    try {
      await recognizer.close();
    } catch (_) {}
    try {
      if (tmp != null && await tmp.exists()) await tmp.delete();
    } catch (_) {}
  }
}
