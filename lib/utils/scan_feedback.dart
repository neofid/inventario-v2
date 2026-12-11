import 'scan_feedback_stub.dart' if (dart.library.js_interop) 'scan_feedback_web.dart' as impl;

/// Respuesta inmediata al escanear: pitido y vibración (agudo = bien, grave doble = error).
class ScanFeedback {
  static void ok() => impl.play(true);
  static void error() => impl.play(false);
}
