/// Usuarios sin correo: entran con un nombre de usuario y contraseña. El sistema de acceso exige un correo, así que por dentro se usa
/// uno interno (usuario@usuario.diservenca.com) que nunca recibe mensajes; la app solo muestra y pide el nombre de usuario.
const kNoEmailDomain = 'usuario.diservenca.com';

/// Lo que se escribe en el acceso: si no tiene @, es un nombre de usuario.
String loginToEmail(String input) {
  final t = input.trim();
  return t.contains('@') ? t : '${t.toLowerCase()}@$kNoEmailDomain';
}

bool isNoEmail(String? email) => (email ?? '').toLowerCase().endsWith('@$kNoEmailDomain');

/// Para mostrar: el nombre de usuario si es una cuenta sin correo; si no, el correo.
String loginLabel(String? email) {
  final e = email ?? '';
  return isNoEmail(e) ? e.substring(0, e.indexOf('@')) : e;
}
