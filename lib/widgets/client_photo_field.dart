import '../utils/safe_pick.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import '../services/supabase_service.dart';
import '../services/offline_actions.dart';

/// Foto del cliente: de internet, o la guardada en el teléfono mientras no hay señal ("local:ID").
Widget clientPhotoImage(String url, {BoxFit fit = BoxFit.cover}) {
  const broken = Center(child: Icon(Icons.broken_image_outlined));
  if (!OfflinePhotos.isLocal(url)) return Image.network(url, fit: fit, errorBuilder: (_, __, ___) => broken);
  return FutureBuilder(
    future: OfflinePhotos.read(url),
    builder: (_, s) => s.data == null ? broken : Image.memory(s.data!.bytes, fit: fit),
  );
}

/// Abre la foto en grande.
void showClientPhoto(BuildContext context, String url) {
  showDialog(
    context: context,
    builder: (_) => Dialog(
      child: InteractiveViewer(
        child: clientPhotoImage(url, fit: BoxFit.contain),
      ),
    ),
  );
}

/// Foto de la fachada del local: la toma el vendedor y Despacho la usa de
/// referencia para llegar al sitio correcto.
class ClientPhotoField extends StatefulWidget {
  final String? url;
  final ValueChanged<String?> onChanged;
  const ClientPhotoField({super.key, required this.url, required this.onChanged});

  @override
  State<ClientPhotoField> createState() => _ClientPhotoFieldState();
}

class _ClientPhotoFieldState extends State<ClientPhotoField> {
  bool _uploading = false;

  Future<void> _pick(ImageSource source) async {
    final file = await pickImageSafe(source: source, imageQuality: 70, maxWidth: 1600);
    if (file == null) return;
    setState(() => _uploading = true);
    final url = await SupabaseService.uploadClientPhoto(file, offlineOk: true); // sin internet queda en el teléfono
    if (!mounted) return;
    setState(() => _uploading = false);
    if (url == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No se pudo subir la foto. Intenta de nuevo.')));
      return;
    }
    widget.onChanged(url);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final has = (widget.url ?? '').isNotEmpty;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: has ? () => showClientPhoto(context, widget.url!) : null,
          child: Container(
            width: 120,
            height: 90,
            decoration: BoxDecoration(
              color: cs.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: cs.outlineVariant),
            ),
            clipBehavior: Clip.antiAlias,
            child: _uploading
                ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
                : has
                    ? clientPhotoImage(widget.url!)
                    : Icon(Icons.storefront_outlined, size: 36, color: cs.onSurfaceVariant),
          ),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              OutlinedButton.icon(
                onPressed: _uploading ? null : () => _pick(ImageSource.camera),
                icon: const Icon(Icons.photo_camera_outlined, size: 18),
                label: Text(has ? 'Tomar otra' : 'Tomar foto'),
              ),
              OutlinedButton.icon(
                onPressed: _uploading ? null : () => _pick(ImageSource.gallery),
                icon: const Icon(Icons.photo_library_outlined, size: 18),
                label: const Text('Galería'),
              ),
              if (!has)
                Text('Foto de la fachada, para que Despacho ubique el local.',
                    style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
            ],
          ),
        ),
      ],
    );
  }
}
