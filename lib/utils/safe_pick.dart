import 'package:flutter/widgets.dart';
import 'package:image_picker/image_picker.dart';
import '../services/supabase_service.dart';
import 'viewport_fix_stub.dart' if (dart.library.js_interop) 'viewport_fix_web.dart';

/// Toma o elige una foto sin romper la pantalla. Con el teclado abierto (por ejemplo, justo después de escribir un monto), abrir la cámara
/// en un navegador de celular dejaba la ventana con el tamaño del teclado y media pantalla en blanco: se cierra el teclado antes de abrirla
/// y, al volver, se reacomoda la ventana.
Future<XFile?> pickImageSafe({required ImageSource source, int? imageQuality, double? maxWidth, double? maxHeight}) async {
  FocusManager.instance.primaryFocus?.unfocus();
  await Future<void>.delayed(const Duration(milliseconds: 250));
  try {
    return await ImagePicker().pickImage(source: source, imageQuality: imageQuality, maxWidth: maxWidth, maxHeight: maxHeight);
  } finally {
    FocusManager.instance.primaryFocus?.unfocus();
    await Future<void>.delayed(const Duration(milliseconds: 250));
    nudgeViewport();
    // diagnóstico: medidas de la ventana un momento después de volver (ayuda a encontrar por qué queda la franja blanca en algunos celulares)
    Future<void>.delayed(const Duration(milliseconds: 1500), () {
      final rep = viewportReport();
      if (rep.isNotEmpty && rep.contains('inner=') ) SupabaseService.logClientError('viewport', 'tras foto: $rep');
    });
  }
}
