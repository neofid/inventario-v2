import 'dart:js_interop';

@JS('faceIdSupported')
external JSPromise<JSBoolean> _supported();

@JS('faceIdRegister')
external JSPromise<JSString> _register(JSString name);

@JS('faceIdAuthenticate')
external JSPromise<JSBoolean> _authenticate(JSString id);

/// ¿Este teléfono o computador tiene Face ID, huella o similar disponible en el navegador?
Future<bool> faceIdSupported() async {
  try {
    return (await _supported().toDart.timeout(const Duration(seconds: 5))).toDart;
  } catch (_) {
    return false;
  }
}

/// Crea la llave de acceso del teléfono (pide Face ID). Devuelve su identificador, o null si se canceló.
Future<String?> faceIdRegister(String name) async {
  try {
    final id = (await _register(name.toJS).toDart).toDart;
    return id.isEmpty ? null : id;
  } catch (_) {
    return null;
  }
}

/// Pide Face ID con la llave guardada. True si la persona se verificó.
Future<bool> faceIdAuthenticate(String id) async {
  try {
    return (await _authenticate(id.toJS).toDart).toDart;
  } catch (_) {
    return false;
  }
}
