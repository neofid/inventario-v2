import 'package:supabase_flutter/supabase_flutter.dart';
import 'role_session.dart';

/// Correo al cliente con el pedido: [kind] = 'orden' (ORDEN DE PEDIDO, al tomarlo el vendedor) o
/// 'aprobado' (el pedido tal como quedó realmente aprobado). Va en segundo plano y nunca interrumpe el flujo:
/// si el cliente no tiene correo o ya se envió ese tipo, simplemente no se envía.
Future<void> sendPedidoEmail(int pedidoId, String kind) async {
  try {
    await Supabase.instance.client.functions.invoke('send-pedido-email', body: {
      'pedidoId': pedidoId,
      'kind': kind,
      'companyName': RoleSession.active ? RoleSession.companyName : '',
    });
  } catch (_) {}
}
