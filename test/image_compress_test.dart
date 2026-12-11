import 'dart:math';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:inventario/utils/image_compress.dart';

void main() {
  test('una foto grande se reduce de tamaño y de lado mayor', () {
    final r = Random(1);
    final big = img.Image(width: 3000, height: 2000);
    for (final p in big) {
      p.r = r.nextInt(256);
      p.g = r.nextInt(256);
      p.b = r.nextInt(256);
    }
    final png = Uint8List.fromList(img.encodePng(big));
    final out = compressForUpload(png, 'png');
    expect(out.bytes.length, lessThan(png.length ~/ 4));
    expect(out.ext, 'jpg');
    final back = img.decodeImage(out.bytes)!;
    expect(back.width, 1280);
    expect(back.height, lessThan(1280));
  });

  test('imagen pequeña o ilegible se sube sin tocar', () {
    final small = Uint8List.fromList(List.filled(1000, 7));
    final out = compressForUpload(small, 'png');
    expect(identical(out.bytes, small), isTrue);
    expect(out.contentType, 'image/png');
    final junk = Uint8List.fromList(List.filled(300 * 1024, 3));
    expect(identical(compressForUpload(junk, 'jpg').bytes, junk), isTrue);
  });
}
