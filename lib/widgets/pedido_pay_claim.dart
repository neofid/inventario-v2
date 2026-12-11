import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';
import '../providers/currency_provider.dart';
import '../services/role_session.dart';
import '../services/supabase_service.dart';
import '../utils/safe_pick.dart';

/// Comprobante de pago de un pedido de contado sin facturar.
/// El vendedor lo adjunta (método + foto) y queda «por aprobar»; Oficina lo aprueba o lo rechaza con una nota.
/// Al aprobarse, el método y el comprobante pasan al pedido y al facturar la venta sale pagada.
class PedidoPayClaimBar extends StatelessWidget {
  final int pedidoId;
  final Map<String, dynamic> claim;
  final Future<void> Function() onChanged;
  const PedidoPayClaimBar({super.key, required this.pedidoId, required this.claim, required this.onChanged});

  String? get _status => claim['status'] as String?;
  bool get _hasReceipt => claim['has_receipt'] == true;
  bool get _office => RoleSession.role == 'admin' || !RoleSession.active; // solo el administrador revisa y aprueba comprobantes
  bool get _isOficina => RoleSession.role == 'oficina';

  void _snack(BuildContext context, String m) {
    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
  }

  String _err(Object e) {
    final m = '$e';
    return m.contains('message:') ? m.split('message:').last.split(',').first.trim() : 'No se pudo completar la acción';
  }

  Future<void> _view(BuildContext context) async {
    final url = claim['url'] as String?;
    if ((url ?? '').isEmpty) return;
    await showDialog<void>(context: context, builder: (_) => Dialog(child: InteractiveViewer(child: Image.network(url!))));
  }

  Future<void> _attach(BuildContext context) async {
    final methods = context.read<CurrencyProvider>().paymentMethods;
    final res = await showDialog<({String method, String url})>(context: context, barrierDismissible: false, builder: (_) => _AttachDialog(methods: methods, initialMethod: claim['method'] as String?));
    if (res == null) return;
    try {
      await SupabaseService.submitPedidoPayClaim(pedidoId, method: res.method, url: res.url);
      _snack(context, 'Comprobante enviado: Oficina lo revisará');
      await onChanged();
    } catch (e) {
      _snack(context, _err(e));
    }
  }

  Future<void> _review(BuildContext context, bool approve) async {
    String? note;
    if (!approve) {
      final c = TextEditingController();
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Rechazar comprobante'),
          content: TextField(controller: c, autofocus: true, maxLines: 2, decoration: const InputDecoration(labelText: 'Motivo para el vendedor', border: OutlineInputBorder())),
          actions: [TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')), FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Rechazar'))],
        ),
      );
      if (ok != true) return;
      note = c.text.trim();
    }
    try {
      await SupabaseService.reviewPedidoPayClaim(pedidoId, approve: approve, note: note);
      _snack(context, approve ? 'Pago aprobado: ya está en el pedido' : 'Comprobante rechazado');
      await onChanged();
    } catch (e) {
      _snack(context, _err(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    const green = Color(0xFF2E7D32), amber = Color(0xFFB45309);
    final st = _status;
    final method = (claim['method'] ?? '') as String;
    final by = (claim['by_name'] ?? '') as String;
    final note = (claim['note'] ?? '') as String;
    final type = claim['payment_type'] as String?;
    final contado = type == 'contado';

    // Oficina y administrador: en la tarjeta solo se ve si el pedido es de contado o de crédito; el comprobante por aprobar se ve y se aprueba en la condición de pago al editar el pedido
    if (_isOficina || _office) {
      return Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Align(
          alignment: Alignment.centerLeft,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(color: (contado ? green : amber).withAlpha(24), borderRadius: BorderRadius.circular(8)),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(contado ? Icons.payments_outlined : Icons.schedule_rounded, size: 15, color: contado ? green : amber),
              const SizedBox(width: 6),
              Text(contado ? 'Pago de contado' : 'Crédito', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: contado ? green : amber)),
            ]),
          ),
        ),
      );
    }
    // el comprobante solo aplica a pedidos de contado que aún no se facturan
    if (!contado || claim['invoiced'] == true) return const SizedBox.shrink();

    Widget box(Color c, List<Widget> children) => Container(
          margin: const EdgeInsets.only(top: 8),
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(color: c.withAlpha(22), borderRadius: BorderRadius.circular(10), border: Border.all(color: c.withAlpha(90))),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: children),
        );
    Widget thumb() => InkWell(
          onTap: () => _view(context),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: Image.network(claim['url'] as String, height: 44, width: 44, fit: BoxFit.cover, errorBuilder: (_, __, ___) => const Icon(Icons.receipt_long_outlined)),
          ),
        );

    // Oficina: hay un comprobante por revisar
    if (_office && st == 'pendiente') {
      return box(amber, [
        Row(children: [
          thumb(),
          const SizedBox(width: 10),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Comprobante por aprobar', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13, color: amber)),
            Text('$method${by.isEmpty ? '' : ' · enviado por $by'}', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
          ])),
        ]),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerRight,
          child: Wrap(spacing: 8, children: [
            OutlinedButton(onPressed: () => _review(context, false), child: const Text('Rechazar')),
            FilledButton(onPressed: () => _review(context, true), child: const Text('Aprobar pago')),
          ]),
        ),
      ]);
    }
    if (_office) {
      if (st == 'aprobado' || _hasReceipt) {
        return box(green, [Row(children: [const Icon(Icons.check_circle_rounded, size: 16, color: green), const SizedBox(width: 6), Text('Pago con comprobante registrado${method.isEmpty ? '' : ' · $method'}', style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: green))])]);
      }
      return const SizedBox.shrink(); // sin comprobante todavía: Oficina no necesita verlo
    }

    // Vendedor
    if (st == 'aprobado' || _hasReceipt) {
      return box(green, [Row(children: [const Icon(Icons.check_circle_rounded, size: 16, color: green), const SizedBox(width: 6), Text('Pago registrado${method.isEmpty ? '' : ' · $method'}', style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: green))])]);
    }
    if (st == 'pendiente') {
      return box(amber, [
        Row(children: [
          thumb(),
          const SizedBox(width: 10),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Comprobante enviado · por aprobar', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13, color: amber)),
            Text(method, style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
          ])),
          TextButton(onPressed: () => _attach(context), child: const Text('Cambiar')),
        ]),
      ]);
    }
    return box(st == 'rechazado' ? cs.error : cs.primary, [
      if (st == 'rechazado')
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Text('Oficina rechazó el comprobante${note.isEmpty ? '' : ': $note'}', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: cs.error)),
        ),
      Row(children: [
        const Expanded(child: Text('Pedido de contado sin comprobante de pago', style: TextStyle(fontSize: 12.5))),
        FilledButton.icon(onPressed: () => _attach(context), icon: const Icon(Icons.attach_file_rounded, size: 18), label: Text(st == 'rechazado' ? 'Enviar otro' : 'Adjuntar comprobante')),
      ]),
    ]);
  }
}

class _AttachDialog extends StatefulWidget {
  final List<String> methods;
  final String? initialMethod;
  const _AttachDialog({required this.methods, this.initialMethod});

  @override
  State<_AttachDialog> createState() => _AttachDialogState();
}

class _AttachDialogState extends State<_AttachDialog> {
  String? _method;
  String? _url;
  bool _uploading = false;

  @override
  void initState() {
    super.initState();
    _method = widget.methods.contains(widget.initialMethod) ? widget.initialMethod : null;
  }

  Future<void> _pick(ImageSource source) async {
    final file = await pickImageSafe(source: source, imageQuality: 70, maxWidth: 1600);
    if (file == null) return;
    setState(() => _uploading = true);
    final url = await SupabaseService.uploadPedidoReceipt(file);
    if (!mounted) return;
    setState(() {
      _uploading = false;
      if (url != null) _url = url;
    });
    if (url == null) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No se pudo subir el comprobante.')));
  }

  @override
  Widget build(BuildContext context) {
    final ready = _method != null && (_url ?? '').isNotEmpty;
    return AlertDialog(
      title: const Text('Comprobante de pago'),
      content: SizedBox(
        width: 380,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Elige cómo pagó el cliente y adjunta el comprobante. Oficina lo revisa antes de dar el pago por registrado.', style: TextStyle(fontSize: 12.5)),
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            value: _method,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Método de pago', isDense: true, border: OutlineInputBorder()),
            items: [for (final m in widget.methods) DropdownMenuItem(value: m, child: Text(m))],
            onChanged: (v) => setState(() => _method = v),
          ),
          const SizedBox(height: 12),
          Row(children: [
            if ((_url ?? '').isNotEmpty) ...[
              ClipRRect(borderRadius: BorderRadius.circular(8), child: Image.network(_url!, height: 48, width: 48, fit: BoxFit.cover, errorBuilder: (_, __, ___) => const Icon(Icons.receipt_long_outlined))),
              const SizedBox(width: 10),
            ],
            Expanded(
              child: Wrap(spacing: 8, runSpacing: 6, children: [
                OutlinedButton.icon(
                  onPressed: _uploading ? null : () => _pick(ImageSource.gallery),
                  icon: _uploading ? const SizedBox(height: 16, width: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.attach_file_rounded, size: 18),
                  label: Text((_url ?? '').isEmpty ? 'Comprobante' : 'Cambiar'),
                ),
                OutlinedButton.icon(onPressed: _uploading ? null : () => _pick(ImageSource.camera), icon: const Icon(Icons.photo_camera_outlined, size: 18), label: const Text('Foto')),
              ]),
            ),
          ]),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancelar')),
        FilledButton(onPressed: ready && !_uploading ? () => Navigator.pop(context, (method: _method!, url: _url!)) : null, child: const Text('Enviar a Oficina')),
      ],
    );
  }
}
