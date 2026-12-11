import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../models/role_product.dart';
import '../services/supabase_service.dart';

final _fmt = NumberFormat('#,##0.00', 'es');

/// Dinero que el cliente ya pagó pero aún no está en Oficina (en tránsito y por confirmar): una sola línea, solo si hay.
List<Widget> unremittedMoneyLines(BuildContext context, RoleClientCredit c, {required bool isCredit, double? orderTotal}) {
  final held = c.inTransit + c.porConfirmar;
  if (held <= 0.004) return const [];
  return [
    Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Text(
        'Pagado sin llegar a Oficina: \$${_fmt.format(held)} (tránsito \$${_fmt.format(c.inTransit)} · por confirmar \$${_fmt.format(c.porConfirmar)})',
        style: const TextStyle(fontSize: 12.5),
      ),
    ),
  ];
}

/// Resumen del crédito: lo pendiente por cobrar en rojo y lo disponible en verde.
Widget creditSummaryText(BuildContext context, RoleClientCredit c) {
  final cs = Theme.of(context).colorScheme;
  const green = Color(0xFF16A34A);
  final limit = c.creditLimit;
  final available = limit == null ? null : limit - c.pending;
  final pendingStyle = TextStyle(fontWeight: FontWeight.w800, color: c.pending > 0.004 ? cs.error : null);
  return Text.rich(
    TextSpan(children: [
      TextSpan(text: limit == null ? 'Sin límite de crédito definido · ${c.creditDays} días · ' : 'Límite \$${_fmt.format(limit)} · ${c.creditDays} días · '),
      TextSpan(text: limit == null ? 'Pendiente por cobrar: \$${_fmt.format(c.pending)}' : 'Pendiente \$${_fmt.format(c.pending)}', style: pendingStyle),
      if (available != null) ...[
        const TextSpan(text: ' · '),
        // el disponible nunca se muestra en negativo: si ya pasó el límite, es $0,00
        TextSpan(text: 'Disponible \$${_fmt.format(available < 0 ? 0 : available)}', style: const TextStyle(fontWeight: FontWeight.w800, color: green)),
      ],
    ]),
    style: const TextStyle(fontSize: 12.5),
  );
}

/// Aviso cuando el cliente tiene restricción de crédito. A crédito no se factura; de contado sí, pero con la autorización por código OTP.
/// (El cliente se consulta siempre como si fuera a crédito: así se sabe si tiene restricción aunque la venta sea de contado.)
List<Widget> creditBlockedLines(BuildContext context, RoleClientCredit c, {required bool isCredit}) {
  if (!c.blocked) return const [];
  final cs = Theme.of(context).colorScheme;
  final reasons = c.reasons.join(' · ');
  return [
    Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Text('Cliente con restricción de crédito: $reasons.', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: cs.error)),
    ),
    Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Text(
        'Se puede facturar a crédito o de contado, con la autorización por código OTP de un autorizador.',
        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Color(0xFFB45309)),
      ),
    ),
  ];
}

/// "Crédito del cliente": límite, días, pendiente por cobrar y facturas abiertas (igual que en la revisión de pedidos).
class ClientCreditCard extends StatelessWidget {
  final RoleClientCredit credit;
  final bool isCredit;
  final VoidCallback? onEdit;
  final double? orderTotal; // monto del pedido o venta, para ver si el dinero en tránsito lo cubre
  const ClientCreditCard({super.key, required this.credit, required this.isCredit, this.onEdit, this.orderTotal});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final c = credit;
    final limit = c.creditLimit;
    final available = limit == null ? null : limit - c.pending;
    final warn = c.blocked;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: (warn ? cs.error : cs.primary).withAlpha(18),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: (warn ? cs.error : cs.outlineVariant).withAlpha(120)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Expanded(child: Text('Crédito del cliente', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13))),
          if (onEdit != null)
            TextButton.icon(
              onPressed: onEdit,
              icon: const Icon(Icons.edit_outlined, size: 16),
              label: const Text('Editar crédito'),
              style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
            ),
        ]),
        const SizedBox(height: 4),
        creditSummaryText(context, c),
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Text(
            'Facturas pendientes: ${c.openInvoices}${c.maxOpenInvoices == null ? '' : ' (máximo ${c.maxOpenInvoices})'}'
            '${c.overdueCount > 0 ? ' · vencidas: ${c.overdueCount} por \$${_fmt.format(c.overdueAmount)}' : ''}',
            style: const TextStyle(fontSize: 12.5),
          ),
        ),
        ...unremittedMoneyLines(context, c, isCredit: isCredit, orderTotal: orderTotal),
        ...creditBlockedLines(context, c, isCredit: isCredit),
      ]),
    );
  }
}

/// Cambia el límite y los días de crédito de un cliente. Devuelve true si se guardó.
Future<bool> editClientCredit(BuildContext context, int clientId, {double? limit, int? days}) async {
  RoleClient? c;
  try {
    c = (await SupabaseService.getRoleClients()).where((x) => x.id == clientId).firstOrNull;
  } catch (_) {}
  if (c == null) {
    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No se pudo cargar el cliente.')));
    return false;
  }
  final client = c;
  if (!context.mounted) return false;
  final ctrl = TextEditingController(text: limit?.toStringAsFixed(2) ?? '');
  final daysCtrl = TextEditingController(text: '${days ?? client.creditDays}');
  final value = await showDialog<({double? limit, int? days})>(
    context: context,
    builder: (ctx) {
      void done() => Navigator.pop(ctx, (limit: double.tryParse(ctrl.text.trim().replaceAll(',', '.')), days: int.tryParse(daysCtrl.text.trim())));
      return AlertDialog(
        title: Text('Crédito de ${client.name}'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(
            controller: ctrl,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'Límite de crédito', prefixText: '\$ ', border: OutlineInputBorder()),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: daysCtrl,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: 'Días de crédito', border: OutlineInputBorder()),
            onSubmitted: (_) => done(),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
          FilledButton(onPressed: done, child: const Text('Guardar')),
        ],
      );
    },
  );
  if (value == null) return false;
  try {
    await SupabaseService.updateRoleClient(
      id: client.id, name: client.name, rif: client.rif, phone: client.phone, email: client.email, contact: client.contactName,
      address: client.address, lat: client.lat, lng: client.lng, creditLimit: value.limit, creditDays: value.days,
      sellerId: client.sellerId, zoneId: client.zoneId,
    );
    return true;
  } catch (e) {
    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('No se pudo guardar el crédito: $e')));
    return false;
  }
}
