import '../utils/safe_pick.dart';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import '../utils/image_compress.dart';
import 'rif_scan_card.dart' show RifFile, openRifDocument;

/// Documento del cliente que solo se adjunta o se fotografía (p. ej. la referencia comercial).
/// El archivo se sube al guardar el cliente; si ya hay uno guardado se puede ver y reemplazar.
class ClientDocField extends StatefulWidget {
  final String? url;
  final void Function(RifFile file) onFile;
  const ClientDocField({super.key, required this.url, required this.onFile});

  @override
  State<ClientDocField> createState() => _ClientDocFieldState();
}

class _ClientDocFieldState extends State<ClientDocField> {
  String? _attached;
  String? _error;

  void _set(Uint8List bytes, String ext, String name) {
    if (ext == 'pdf') {
      if (bytes.length > 5 * 1024 * 1024) {
        setState(() => _error = 'El PDF pesa más de 5 MB. Prueba con una foto.');
        return;
      }
      widget.onFile((bytes: bytes, ext: 'pdf'));
    } else {
      final up = compressForUpload(bytes, ext, maxSide: 1800, quality: 80, minBytes: 150 * 1024);
      widget.onFile((bytes: up.bytes, ext: up.ext));
    }
    setState(() {
      _attached = name;
      _error = null;
    });
  }

  Future<void> _file() async {
    final r = await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: const ['pdf', 'jpg', 'jpeg', 'png', 'webp'], withData: true);
    if (r == null || r.files.isEmpty || r.files.first.bytes == null) return;
    final f = r.files.first;
    _set(f.bytes!, (f.extension ?? '').toLowerCase(), f.name);
  }

  Future<void> _photo() async {
    final x = await pickImageSafe(source: ImageSource.camera, imageQuality: 85, maxWidth: 2000);
    if (x == null) return;
    final ext = x.name.contains('.') ? x.name.split('.').last.toLowerCase() : 'jpg';
    _set(await x.readAsBytes(), ext, 'Foto');
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final saved = widget.url;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(border: Border.all(color: cs.outlineVariant), borderRadius: BorderRadius.circular(14)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Adjunta el documento (PDF o imagen) o tómale una foto.', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 8, children: [
          OutlinedButton.icon(onPressed: _file, icon: const Icon(Icons.attach_file_rounded, size: 18), label: Text(_attached != null || (saved ?? '').isNotEmpty ? 'Cambiar archivo' : 'Adjuntar archivo')),
          OutlinedButton.icon(onPressed: _photo, icon: const Icon(Icons.photo_camera_outlined, size: 18), label: const Text('Tomar foto')),
        ]),
        if (_attached != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Row(children: [
              const Icon(Icons.check_circle_outline_rounded, size: 17, color: Color(0xFF16A34A)),
              const SizedBox(width: 6),
              Expanded(child: Text('Adjunto: $_attached (se guarda al guardar el cliente)', style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600))),
            ]),
          )
        else if (saved != null && saved.isNotEmpty)
          Row(children: [
            const Icon(Icons.attach_file_rounded, size: 17),
            const SizedBox(width: 6),
            const Expanded(child: Text('Documento guardado', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600))),
            TextButton.icon(onPressed: () => openRifDocument(context, saved), icon: const Icon(Icons.visibility_outlined, size: 17), label: const Text('Ver')),
          ]),
        if (_error != null) Padding(padding: const EdgeInsets.only(top: 6), child: Text(_error!, style: TextStyle(fontSize: 12.5, color: cs.error, fontWeight: FontWeight.w600))),
      ]),
    );
  }
}
