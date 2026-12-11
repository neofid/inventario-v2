/// No-op en plataformas nativas (Android/iOS app): el parche solo hace
/// falta en la versión web, donde `mobile_scanner` crea el `<video>` de
/// la cámara sin los atributos que necesita Safari/Chrome en iOS.
void patchScannerVideoElement() {}

String diagnoseScannerVideo() => 'No aplica (app nativa).';

/// En la app nativa la linterna la maneja `mobile_scanner` directamente.
Future<bool> setCameraTorch(bool on) async => false;
