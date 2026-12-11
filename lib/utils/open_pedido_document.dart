import 'package:flutter/material.dart';
import '../models/pedido.dart';
import '../models/pedido_item.dart';
import '../models/role_pedido.dart';
import '../screens/pedido_invoice_screen.dart';
import '../screens/role_cxc_screen.dart' show RoleCxc;
import '../services/supabase_service.dart';
import '../widgets/pedido_status_sheet.dart';

/// El vendedor abre su pedido como documento (igual que lo ve Oficina): se puede descargar, imprimir o mandar en PDF por WhatsApp.
/// Mientras el pedido no se ha entregado el documento se llama "Orden de pedido"; entregado, "Pedido".
Future<void> openPedidoDocument(BuildContext context, RolePedido p) async {
  try {
    final items = await SupabaseService.getRolePedidoItems(p.id);
    String? address;
    String? email;
    int? clientId;
    try {
      final clients = await SupabaseService.getRoleClients();
      for (final c in clients) {
        if ((p.clientRif != null && p.clientRif!.isNotEmpty && c.rif == p.clientRif) || (c.name == p.clientName)) {
          address = (c.deliveryAddress ?? '').isNotEmpty ? c.deliveryAddress : c.address;
          email = c.email;
          clientId = c.id;
          break;
        }
      }
    } catch (_) {}
    final pedido = Pedido(
      id: p.id,
      userId: '',
      clientName: p.clientName,
      clientRif: p.clientRif,
      clientPhone: p.clientPhone,
      clientAddress: address,
      clientEmail: email,
      clientId: clientId,
      sellerId: p.sellerId,
      sellerName: p.sellerName,
      status: p.status,
      total: p.total,
      notes: p.notes,
      createdAt: p.createdAt,
      items: [
        for (final i in items)
          PedidoItem(
            id: i.id,
            pedidoId: p.id,
            productId: i.productId,
            productName: i.productName,
            productSku: i.productSku,
            quantity: i.quantity,
            unitPrice: i.unitPrice,
            scannedQty: i.scannedQty,
            reviewed: i.reviewed,
          ),
      ],
      preparedAt: p.packedAt,
    );
    if (!context.mounted) return;
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => PedidoInvoiceScreen(pedido: pedido, orderLabel: p.status != 'entregado')));
  } catch (e) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No se pudo abrir el documento. Revisa tu conexión e intenta de nuevo.')));
  }
}

/// Abre el documento del pedido (imprimir, enviar, exportar) a partir de una factura del vendedor.
/// Si la factura viene de un pedido, es el mismo documento de Mis pedidos; si no (cargada del otro sistema o de prueba),
/// se arma el mismo documento con los datos de la factura y lo despachado que haya registrado.
/// Devuelve false solo si no se pudo abrir.
Future<bool> openPedidoDocumentForCuenta(BuildContext context, int cuentaId) async {
  try {
    final id = await SupabaseService.getRoleCxcPedidoId(cuentaId);
    if (id != null) {
      final all = await SupabaseService.getRolePedidos();
      final p = all.where((x) => x.id == id).firstOrNull;
      if (p != null) {
        if (!context.mounted) return false;
        // igual que en Pedidos: la hoja con el estado y los artículos, y desde ahí el documento (PDF / WhatsApp)
        await showPedidoStatusSheet(context, p);
        return true;
      }
    }
    // sin pedido: el documento sale de la factura
    final res = await Future.wait<Object?>([SupabaseService.getRoleCxc(), SupabaseService.getRoleCxcItems(cuentaId)]);
    final c = (res[0] as List<RoleCxc>).where((x) => x.id == cuentaId).firstOrNull;
    if (c == null) return false;
    final items = res[1] as List<({String name, String sku, int quantity, double unitPrice, int unitsPerBox, String? notes})>;
    String? phone, address, email;
    int? clientId = c.clientId;
    try {
      final clients = await SupabaseService.getRoleClients();
      for (final k in clients) {
        if ((clientId != null && k.id == clientId) || k.name == c.clientName) {
          phone = k.phone;
          address = (k.deliveryAddress ?? '').isNotEmpty ? k.deliveryAddress : k.address;
          email = k.email;
          clientId = k.id;
          break;
        }
      }
    } catch (_) {}
    final pedido = Pedido(
      id: c.saleNumber ?? c.id,
      userId: '',
      clientName: c.clientName,
      clientRif: c.clientRif,
      clientPhone: phone,
      clientAddress: address,
      clientEmail: email,
      clientId: clientId,
      status: 'listo_despacho',
      total: c.total,
      createdAt: c.issueDate ?? DateTime.now(),
      items: [
        for (final i in items)
          PedidoItem(productName: i.name, productSku: i.sku, quantity: i.quantity, unitPrice: i.unitPrice, scannedQty: i.quantity, reviewed: true),
      ],
    );
    if (!context.mounted) return false;
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => PedidoInvoiceScreen(pedido: pedido, orderLabel: false)));
    return true;
  } catch (_) {
    return false;
  }
}
