import 'dart:typed_data';

/// Fuera del navegador la lectura de PDF no está disponible todavía (se puede importar un CSV o TXT).
Future<List<String>?> pdfTextLines(Uint8List bytes) async => null;
