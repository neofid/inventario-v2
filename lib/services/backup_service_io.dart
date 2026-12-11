import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

void downloadFile(String filename, String content) async {
  final dir = await getApplicationDocumentsDirectory();
  final file = File(path.join(dir.path, filename));
  await file.writeAsString(content);
  await Share.shareXFiles(
    [XFile(file.path, mimeType: 'application/json')],
    subject: 'Backup Inventario',
  );
}

// Restaurar backup desde archivo no está disponible en móvil — usar la versión web
Future<Uint8List?> pickJsonFile() async => null;
