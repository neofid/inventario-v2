import '../utils/safe_pick.dart';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:url_launcher/url_launcher.dart';
import '../services/supabase_service.dart';
import 'product_gallery.dart';

bool _isPdf(String url) => url.toLowerCase().split('?').first.endsWith('.pdf');

/// Comprobantes de un movimiento (screenshots, fotos o PDF): se ven, se pueden agregar más y quitar.
/// [kind]: 'bank' (Bancos) o 'caja' (Caja).
class MovementReceipts extends StatefulWidget {
  final String kind;
  final int movementId;
  final List<String> initial;
  /// Botones adicionales que se muestran en la misma línea que "Comprobante" / "Tomar foto".
  final List<Widget> extraActions;
  const MovementReceipts({super.key, required this.kind, required this.movementId, required this.initial, this.extraActions = const []});

  @override
  State<MovementReceipts> createState() => _MovementReceiptsState();
}

class _MovementReceiptsState extends State<MovementReceipts> {
  late List<String> _urls = [...widget.initial];
  bool _busy = false;
  String? _error;

  Future<void> _save(List<String> next) async {
    await SupabaseService.setMovementReceipts(widget.kind, widget.movementId, next);
    if (mounted) setState(() => _urls = next);
  }

  Future<void> _add(Future<({List<int> bytes, String ext})?> Function() pick) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final f = await pick();
      if (f == null) {
        if (mounted) setState(() => _busy = false);
        return;
      }
      final url = await SupabaseService.uploadReceiptFile(Uint8List.fromList(f.bytes), f.ext);
      if (url == null) throw Exception('No se pudo subir el archivo');
      await _save([..._urls, url]);
    } catch (e) {
      if (mounted) setState(() => _error = '$e'.replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<({List<int> bytes, String ext})?> _pickFile() async {
    final r = await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: const ['jpg', 'jpeg', 'png', 'webp', 'pdf'], withData: true);
    if (r == null || r.files.isEmpty || r.files.first.bytes == null) return null;
    final f = r.files.first;
    return (bytes: f.bytes!, ext: (f.extension ?? 'jpg').toLowerCase());
  }

  Future<({List<int> bytes, String ext})?> _pickPhoto() async {
    final x = await pickImageSafe(source: ImageSource.camera, imageQuality: 85, maxWidth: 2000);
    if (x == null) return null;
    final ext = x.name.contains('.') ? x.name.split('.').last.toLowerCase() : 'jpg';
    return (bytes: await x.readAsBytes(), ext: ext);
  }

  Future<void> _remove(String url) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('¿Quitar este comprobante?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('No')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Quitar')),
        ],
      ),
    );
    if (ok != true) return;
    setState(() => _busy = true);
    try {
      await _save([for (final u in _urls) if (u != url) u]);
    } catch (e) {
      if (mounted) setState(() => _error = '$e'.replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _open(String url) {
    if (_isPdf(url)) {
      launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
      return;
    }
    final images = [for (final u in _urls) if (!_isPdf(u)) u];
    showProductGallery(context, name: 'Comprobante', urls: images, initialIndex: images.indexOf(url).clamp(0, images.length - 1));
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('Comprobantes del pago (${_urls.length})', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5)),
      const SizedBox(height: 8),
      if (_urls.isEmpty)
        Text('Todavía no hay screenshots ni comprobantes adjuntos.', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant))
      else
        Wrap(spacing: 10, runSpacing: 10, children: [
          for (final u in _urls)
            Stack(clipBehavior: Clip.none, children: [
              InkWell(
                onTap: () => _open(u),
                borderRadius: BorderRadius.circular(10),
                child: Container(
                  width: 96,
                  height: 96,
                  clipBehavior: Clip.antiAlias,
                  decoration: BoxDecoration(borderRadius: BorderRadius.circular(10), border: Border.all(color: cs.outlineVariant), color: cs.surfaceContainerHighest.withAlpha(90)),
                  child: _isPdf(u)
                      ? Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                          Icon(Icons.picture_as_pdf_rounded, size: 34, color: cs.error),
                          const SizedBox(height: 4),
                          const Text('PDF', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700)),
                        ])
                      : Image.network(u, fit: BoxFit.cover, errorBuilder: (_, __, ___) => const Icon(Icons.broken_image_outlined)),
                ),
              ),
              Positioned(
                right: -6,
                top: -6,
                child: InkWell(
                  onTap: _busy ? null : () => _remove(u),
                  child: CircleAvatar(radius: 11, backgroundColor: cs.error, child: const Icon(Icons.close_rounded, size: 14, color: Colors.white)),
                ),
              ),
            ]),
        ]),
      const SizedBox(height: 10),
      Wrap(spacing: 8, runSpacing: 6, children: [
        OutlinedButton.icon(onPressed: _busy ? null : () => _add(_pickFile), icon: const Icon(Icons.attach_file_rounded, size: 18), label: const Text('Comprobante')),
        OutlinedButton.icon(onPressed: _busy ? null : () => _add(_pickPhoto), icon: const Icon(Icons.photo_camera_outlined, size: 18), label: const Text('Tomar foto')),
        ...widget.extraActions,
        if (_busy) const Padding(padding: EdgeInsets.all(8), child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))),
      ]),
      if (_error != null) Padding(padding: const EdgeInsets.only(top: 6), child: Text(_error!, style: TextStyle(fontSize: 12.5, color: cs.error, fontWeight: FontWeight.w600))),
    ]);
  }
}
