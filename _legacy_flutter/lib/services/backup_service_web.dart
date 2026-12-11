import 'dart:async';
import 'dart:convert';
import 'dart:html' as html;
import 'dart:typed_data';

void downloadFile(String filename, String content) {
  final bytes = const Utf8Encoder().convert(content);
  final blob = html.Blob([bytes], 'application/json');
  final url = html.Url.createObjectUrlFromBlob(blob);
  final anchor = html.AnchorElement(href: url)
    ..setAttribute('download', filename)
    ..click();
  html.Url.revokeObjectUrl(url);
}

Future<Uint8List?> pickJsonFile() async {
  final completer = Completer<Uint8List?>();
  final input = html.FileUploadInputElement()..accept = '.json';
  input.onChange.listen((e) {
    final file = input.files?.first;
    if (file == null) {
      completer.complete(null);
      return;
    }
    final reader = html.FileReader();
    reader.readAsArrayBuffer(file);
    reader.onLoad.listen((_) {
      completer.complete(reader.result as Uint8List);
    });
    reader.onError.listen((_) => completer.complete(null));
  });
  input.click();
  // Si el usuario cancela sin seleccionar, retornamos null tras 5 min
  return completer.future.timeout(
    const Duration(minutes: 5),
    onTimeout: () => null,
  );
}
