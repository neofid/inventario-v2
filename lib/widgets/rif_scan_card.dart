import '../utils/safe_pick.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';
import '../utils/image_compress.dart';

/// Datos leídos del RIF (cualquiera puede venir vacío si no se leyó bien).
typedef RifScanResult = ({String rif, String name, String address});

/// Archivo del RIF listo para guardar con el cliente (imagen reducida o PDF).
typedef RifFile = ({Uint8List bytes, String ext});

/// Abre el documento del RIF guardado: la imagen en un visor y el PDF en el navegador.
Future<void> openRifDocument(BuildContext context, String url) async {
  final isPdf = url.split('?').first.toLowerCase().endsWith('.pdf');
  if (isPdf) {
    await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
    return;
  }
  await showDialog(
    context: context,
    builder: (ctx) {
      final size = MediaQuery.of(ctx).size;
      return Dialog(
        insetPadding: const EdgeInsets.all(16),
        child: SizedBox(
          width: size.width * 0.92,
          height: size.height * 0.88,
          child: Stack(children: [
            Positioned.fill(
              child: InteractiveViewer(
                minScale: 0.5,
                maxScale: 5,
                child: Image.network(url,
                    fit: BoxFit.contain,
                    errorBuilder: (_, __, ___) => const Padding(padding: EdgeInsets.all(24), child: Text('No se pudo abrir la imagen.'))),
              ),
            ),
            Positioned(top: 4, right: 4, child: IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(ctx))),
          ]),
        ),
      );
    },
  );
}

/// Tarjeta "RIF del cliente": se adjunta el archivo (PDF o imagen) o se toma una foto; queda guardado con el cliente
/// y la función `extract-rif` devuelve solo el número de RIF, la razón social y el domicilio fiscal para no transcribirlos.
class RifScanCard extends StatefulWidget {
  final void Function(RifScanResult result) onResult;

  /// Se llama con el archivo que se acaba de adjuntar (para subirlo al guardar el cliente).
  final void Function(RifFile file)? onFile;

  /// Documento del RIF que el cliente ya tiene guardado.
  final String? docUrl;
  const RifScanCard({super.key, required this.onResult, this.onFile, this.docUrl});

  @override
  State<RifScanCard> createState() => _RifScanCardState();
}

class _RifScanCardState extends State<RifScanCard> {
  bool _busy = false;
  String? _msg;
  bool _ok = false;
  String? _attached; // nombre del archivo adjuntado en esta sesión

  Future<void> _file() async {
    final r = await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: const ['pdf', 'jpg', 'jpeg', 'png', 'webp'], withData: true);
    if (r == null || r.files.isEmpty) return;
    final f = r.files.first;
    final bytes = f.bytes;
    if (bytes == null) return _fail('No se pudo abrir el archivo.');
    await _read(bytes, (f.extension ?? '').toLowerCase(), f.name);
  }

  Future<void> _photo() async {
    final x = await pickImageSafe(source: ImageSource.camera, imageQuality: 85, maxWidth: 2000);
    if (x == null) return;
    final ext = x.name.contains('.') ? x.name.split('.').last.toLowerCase() : 'jpg';
    await _read(await x.readAsBytes(), ext, 'Foto del RIF');
  }

  void _fail(String m) {
    if (mounted) {
      setState(() {
        _busy = false;
        _ok = false;
        _msg = m;
      });
    }
  }

  Future<void> _read(Uint8List bytes, String ext, String name) async {
    setState(() {
      _busy = true;
      _msg = null;
    });
    String media;
    Uint8List send;
    String saveExt;
    if (ext == 'pdf') {
      if (bytes.length > 5 * 1024 * 1024) return _fail('El PDF pesa más de 5 MB. Prueba con una foto del RIF.');
      media = 'application/pdf';
      send = bytes;
      saveExt = 'pdf';
    } else {
      // se reduce antes de enviarla y de guardarla: legible para leer el texto, pero liviana
      final up = compressForUpload(bytes, ext, maxSide: 1800, quality: 80, minBytes: 150 * 1024);
      media = up.contentType;
      send = up.bytes;
      saveExt = up.ext;
    }
    // el archivo queda adjunto aunque la lectura falle
    widget.onFile?.call((bytes: send, ext: saveExt));
    if (mounted) setState(() => _attached = name);
    try {
      final res = await Supabase.instance.client.functions
          .invoke('extract-rif', body: {'data': base64Encode(send), 'mediaType': media})
          .timeout(const Duration(seconds: 35));
      final d = res.data;
      if (d is! Map) return _fail('Archivo adjunto, pero no se pudo leer. Escribe los datos a mano.');
      final rif = '${d['rif'] ?? ''}'.trim();
      final nombre = '${d['razon_social'] ?? ''}'.trim();
      final address = '${d['domicilio_fiscal'] ?? ''}'.trim();
      if (d['es_rif'] != true || (rif.isEmpty && nombre.isEmpty && address.isEmpty)) {
        return _fail('Archivo adjunto, pero no parece un RIF o no se leyó con claridad. Prueba con otra foto o escribe los datos a mano.');
      }
      widget.onResult((rif: rif, name: nombre, address: address));
      if (mounted) {
        setState(() {
          _busy = false;
          _ok = true;
          _msg = 'Datos leídos del RIF. Revísalos antes de guardar.';
        });
      }
    } on TimeoutException {
      _fail('La lectura del RIF está tardando demasiado (conexión lenta o inestable). El archivo quedó adjunto; puedes reintentar o escribir los datos a mano.');
    } catch (_) {
      _fail('Archivo adjunto, pero no se pudo leer. Revisa tu conexión o escribe los datos a mano.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final saved = widget.docUrl;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: cs.primaryContainer.withAlpha(70), borderRadius: BorderRadius.circular(14), border: Border.all(color: cs.primary.withAlpha(90))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(Icons.document_scanner_outlined, color: cs.primary, size: 22),
          const SizedBox(width: 8),
          const Expanded(child: Text('RIF del cliente: adjuntar y autocompletar', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 14))),
        ]),
        const SizedBox(height: 4),
        Text('Adjunta el RIF (PDF o imagen) o tómale una foto. Se guarda con el cliente y se llenan el RIF, la razón social y el domicilio fiscal.', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
        const SizedBox(height: 10),
        if (_busy)
          const Row(children: [
            SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
            SizedBox(width: 10),
            Text('Leyendo el RIF…', style: TextStyle(fontWeight: FontWeight.w600)),
          ])
        else
          Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
            FilledButton.tonalIcon(onPressed: _file, icon: const Icon(Icons.attach_file_rounded, size: 18), label: Text(_attached != null || saved != null ? 'Cambiar archivo' : 'Adjuntar archivo')),
            FilledButton.tonalIcon(onPressed: _photo, icon: const Icon(Icons.photo_camera_outlined, size: 18), label: const Text('Tomar foto')),
          ]),
        if (_attached != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Row(children: [
              const Icon(Icons.check_circle_outline_rounded, size: 17, color: Color(0xFF16A34A)),
              const SizedBox(width: 6),
              Expanded(child: Text('RIF adjunto: $_attached (se guarda al guardar el cliente)', style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600))),
            ]),
          )
        else if (saved != null && saved.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Row(children: [
              const Icon(Icons.attach_file_rounded, size: 17),
              const SizedBox(width: 6),
              const Expanded(child: Text('Documento del RIF guardado', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600))),
              TextButton.icon(onPressed: () => openRifDocument(context, saved), icon: const Icon(Icons.visibility_outlined, size: 17), label: const Text('Ver RIF')),
            ]),
          ),
        if (_msg != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(_msg!, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: _ok ? const Color(0xFF16A34A) : cs.error)),
          ),
      ]),
    );
  }
}
