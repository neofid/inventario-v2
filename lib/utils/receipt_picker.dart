import 'safe_pick.dart';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'image_compress.dart';

/// Widget reutilizable para adjuntar un comprobante de pago (imagen).
/// Sube la imagen a Supabase Storage y devuelve la URL pública via [onUploaded].
class ReceiptPickerWidget extends StatefulWidget {
  final void Function(String url) onUploaded;
  final void Function() onRemoved;
  final String? currentUrl;

  const ReceiptPickerWidget({
    super.key,
    required this.onUploaded,
    required this.onRemoved,
    this.currentUrl,
  });

  @override
  State<ReceiptPickerWidget> createState() => _ReceiptPickerWidgetState();
}

class _ReceiptPickerWidgetState extends State<ReceiptPickerWidget> {
  bool _uploading = false;
  String? _url;

  @override
  void initState() {
    super.initState();
    _url = widget.currentUrl;
  }

  Future<void> _pick(ImageSource source) async {
    final file = await pickImageSafe(source: source, imageQuality: 80, maxWidth: 1600);
    if (file == null) return;
    setState(() => _uploading = true);
    try {
      final up = compressForUpload(await file.readAsBytes(), file.name.contains('.') ? file.name.split('.').last : 'jpg');
      final path = 'receipts/${DateTime.now().millisecondsSinceEpoch}.${up.ext}';
      await Supabase.instance.client.storage
          .from('payment-receipts')
          .uploadBinary(path, up.bytes, fileOptions: FileOptions(contentType: up.contentType, upsert: true));
      final url = Supabase.instance.client.storage
          .from('payment-receipts')
          .getPublicUrl(path);
      setState(() => _url = url);
      widget.onUploaded(url);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error al subir comprobante: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  void _showSourcePicker() {
    showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('Galería / Archivo'),
              onTap: () { Navigator.pop(ctx); _pick(ImageSource.gallery); },
            ),
            ListTile(
              leading: const Icon(Icons.camera_alt_outlined),
              title: const Text('Cámara'),
              onTap: () { Navigator.pop(ctx); _pick(ImageSource.camera); },
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    if (_uploading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 8),
        child: Row(children: [
          SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
          SizedBox(width: 10),
          Text('Subiendo comprobante...', style: TextStyle(fontSize: 13)),
        ]),
      );
    }
    if (_url != null) {
      return Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Row(
          children: [
            GestureDetector(
              onTap: () => _showFullImage(_url!),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Image.network(_url!, width: 72, height: 72, fit: BoxFit.cover),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Comprobante adjunto', style: TextStyle(fontSize: 12, color: cs.secondary, fontWeight: FontWeight.w600)),
                  TextButton.icon(
                    onPressed: () { setState(() => _url = null); widget.onRemoved(); },
                    icon: const Icon(Icons.delete_outline, size: 14),
                    label: const Text('Quitar', style: TextStyle(fontSize: 12)),
                    style: TextButton.styleFrom(foregroundColor: cs.error, padding: EdgeInsets.zero),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: OutlinedButton.icon(
        onPressed: _showSourcePicker,
        icon: const Icon(Icons.attach_file_rounded, size: 16),
        label: const Text('Adjuntar comprobante (opcional)', style: TextStyle(fontSize: 13)),
        style: OutlinedButton.styleFrom(
          foregroundColor: cs.onSurfaceVariant,
          side: BorderSide(color: cs.outlineVariant),
        ),
      ),
    );
  }

  void _showFullImage(String url) {
    showDialog(
      context: context,
      builder: (ctx) => Dialog(
        child: Stack(
          children: [
            InteractiveViewer(child: Image.network(url)),
            Positioned(
              top: 4, right: 4,
              child: IconButton(
                icon: const Icon(Icons.close),
                onPressed: () => Navigator.pop(ctx),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
