/// Fuera del navegador no hay Face ID por esta vía.
Future<bool> faceIdSupported() async => false;

Future<String?> faceIdRegister(String name) async => null;

Future<bool> faceIdAuthenticate(String id) async => false;
