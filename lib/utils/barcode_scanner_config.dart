import 'package:flutter/foundation.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

bool _barcodeLibraryUrlConfigured = false;

/// Hace que el escáner cargue su librería desde nuestra propia app
/// (web/zxing-library.min.js) en vez de unpkg.com. Se llama aquí, justo
/// antes del primer uso de la cámara — NO en main(), porque acceder a
/// MobileScannerPlatform.instance muy temprano (antes de que Flutter
/// Web termine de registrar los plugins) hace que use el canal nativo
/// en vez del de web, rompiendo la cámara por completo.
void configureBarcodeLibraryUrlOnce() {
  if (_barcodeLibraryUrlConfigured || !kIsWeb) return;
  _barcodeLibraryUrlConfigured = true;
  MobileScannerPlatform.instance.setBarcodeLibraryScriptUrl('/zxing-library.min.js');
}
