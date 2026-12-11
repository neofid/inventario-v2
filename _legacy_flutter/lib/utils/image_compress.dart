import 'dart:math' as math;
import 'dart:typed_data';
import 'package:image/image.dart' as img;

/// Imagen lista para subir: bytes, extensión y tipo de contenido.
typedef UploadImage = ({Uint8List bytes, String ext, String contentType});

/// Reduce el peso de las fotos antes de subirlas (la app se usa con datos móviles):
/// lado mayor máx. [maxSide] px y JPEG a [quality]. Las imágenes que ya pesan poco (< [minBytes]) o que no se
/// pueden leer (HEIC, PDF…) se suben tal cual. Nunca falla: ante cualquier problema devuelve el original.
UploadImage compressForUpload(Uint8List bytes, String ext, {int maxSide = 1280, int quality = 72, int minBytes = 200 * 1024}) {
  final e = ext.toLowerCase();
  String ctype(String x) => switch (x) {
        'png' => 'image/png',
        'gif' => 'image/gif',
        'webp' => 'image/webp',
        _ => 'image/jpeg',
      };
  final original = (bytes: bytes, ext: e, contentType: ctype(e));
  if (e == 'gif') return original;
  try {
    final decoded = img.decodeImage(bytes);
    if (decoded == null) return original;
    // Una foto tomada con el teléfono de lado trae la rotación solo en una etiqueta EXIF: el
    // navegador la respeta sola, pero el visor de la app (Image.network) no, y se ve de lado.
    // Se endereza siempre, aunque la foto ya pese poco y no haga falta reducirla.
    final needsBake = decoded.exif.imageIfd.hasOrientation && decoded.exif.imageIfd.orientation != 1;
    var im = needsBake ? img.bakeOrientation(decoded) : decoded;
    if (bytes.length < minBytes && !needsBake) return original;
    final side = math.max(im.width, im.height);
    if (side > maxSide) {
      im = im.width >= im.height ? img.copyResize(im, width: maxSide) : img.copyResize(im, height: maxSide);
    }
    final out = Uint8List.fromList(img.encodeJpg(im, quality: quality));
    if (out.length >= bytes.length && !needsBake) return original; // si no se ahorra nada y ya venía derecha, no se toca
    return (bytes: out, ext: 'jpg', contentType: 'image/jpeg');
  } catch (_) {
    return original;
  }
}
