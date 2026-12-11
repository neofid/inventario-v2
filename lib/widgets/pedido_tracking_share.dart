import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

/// Enlace público de seguimiento del pedido (línea de tiempo con el camión). Solo lo abre quien tiene el enlace.
Future<String?> pedidoTrackingUrl(int pedidoId) async {
  try {
    final r = await Supabase.instance.client.rpc('get_pedido_email_data', params: {'p_pedido_id': pedidoId});
    final ped = r is Map ? r['pedido'] : null;
    final token = ped is Map ? ped['tracking_token'] as String? : null;
    if (token == null || token.isEmpty) return null;
    return 'https://app.diservenca.com/seguimiento/$token';
  } catch (_) {
    return null;
  }
}

/// Muestra el enlace de seguimiento del pedido para copiarlo o enviarlo por WhatsApp / otras apps.
Future<void> showPedidoTrackingShare(BuildContext context, {required int pedidoId, String? clientName}) async {
  final messenger = ScaffoldMessenger.of(context);
  final url = await pedidoTrackingUrl(pedidoId);
  if (!context.mounted) return;
  if (url == null) {
    messenger.showSnackBar(const SnackBar(content: Text('No se pudo obtener el enlace. Revisa tu conexión e intenta de nuevo.')));
    return;
  }
  final num = pedidoId.toString().padLeft(4, '0');
  final text = 'Hola${clientName != null && clientName.isNotEmpty ? ' $clientName' : ''}, puedes ver el estatus de tu pedido #$num aquí: $url';
  await showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (ctx) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Seguimiento del pedido #$num', style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
          const SizedBox(height: 6),
          Text('El cliente verá la línea de tiempo del pedido (enviado, aprobado, preparando, preparado, en camino y entregado).',
              style: TextStyle(fontSize: 12.5, color: Theme.of(ctx).colorScheme.onSurfaceVariant)),
          const SizedBox(height: 12),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(color: Theme.of(ctx).colorScheme.surfaceContainerHighest, borderRadius: BorderRadius.circular(10)),
            child: SelectableText(url, style: const TextStyle(fontSize: 12.5)),
          ),
          const SizedBox(height: 14),
          Wrap(spacing: 10, runSpacing: 8, children: [
            FilledButton.icon(
              onPressed: () async {
                await launchUrl(Uri.parse('https://wa.me/?text=${Uri.encodeComponent(text)}'), mode: LaunchMode.externalApplication);
                if (ctx.mounted) Navigator.pop(ctx);
              },
              icon: const Icon(Icons.chat_rounded, size: 18),
              label: const Text('WhatsApp'),
            ),
            OutlinedButton.icon(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: url));
                if (ctx.mounted) Navigator.pop(ctx);
                messenger.showSnackBar(const SnackBar(content: Text('Enlace copiado')));
              },
              icon: const Icon(Icons.copy_rounded, size: 18),
              label: const Text('Copiar enlace'),
            ),
            OutlinedButton.icon(
              onPressed: () async {
                try {
                  await Share.share(text);
                } catch (_) {
                  await Clipboard.setData(ClipboardData(text: text));
                  messenger.showSnackBar(const SnackBar(content: Text('Mensaje copiado')));
                }
                if (ctx.mounted) Navigator.pop(ctx);
              },
              icon: const Icon(Icons.share_rounded, size: 18),
              label: const Text('Compartir'),
            ),
            OutlinedButton.icon(
              onPressed: () => launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication),
              icon: const Icon(Icons.open_in_new_rounded, size: 18),
              label: const Text('Ver'),
            ),
          ]),
        ]),
      ),
    ),
  );
}
