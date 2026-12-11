import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';
import '../models/cobranza.dart';
import '../models/role_pedido.dart';
import '../services/role_session.dart';
import '../services/supabase_service.dart';
import 'collapsible_header.dart';
import 'product_gallery.dart';
import 'cobranza_pagos_section.dart' show showCobranzaPagoDetail;
import 'admin_mode_switch.dart';
import '../screens/reset_password_screen.dart' show openChangeMyPassword;

final _m = NumberFormat('#,##0.00', 'es');

/// Lo que el vendedor hizo hoy: pedidos tomados y dinero cobrado (en dólares).
class VendorToday {
  final int orders;
  final double sold;
  final int collections;
  final double collected;
  final double confirmed; // ya en oficina o confirmado
  final double pendingConfirm; // esperando a Oficina
  final double inTransit; // efectivo que aún no llega a Oficina (solo hoy)
  final double transitAll; // todo lo que está en tránsito, de cualquier día, en dólares equivalentes (solo referencia)
  final double transitUsd; // billetes en DÓLARES que debe entregar en la caja de Oficina
  final double transitCop; // billetes en PESOS que debe entregar en la caja de Oficina

  const VendorToday({this.orders = 0, this.sold = 0, this.collections = 0, this.collected = 0, this.confirmed = 0, this.pendingConfirm = 0, this.inTransit = 0, this.transitAll = 0, this.transitUsd = 0, this.transitCop = 0});

  static bool _isToday(DateTime d) {
    final l = d.toLocal(), n = DateTime.now();
    return l.year == n.year && l.month == n.month && l.day == n.day;
  }

  factory VendorToday.of(List<RolePedido> pedidos, List<CobranzaPago> pagos) {
    final today = pedidos.where((p) => p.status != 'cancelado' && _isToday(p.createdAt)).toList();
    final seen = <int>{};
    double collected = 0, confirmed = 0, pending = 0, transit = 0;
    var n = 0;
    for (final p in pagos) {
      if (p.status == 'rechazado' || !_isToday(p.createdAt) || !seen.add(p.id)) continue;
      n++;
      collected += p.amountUsd;
      switch (p.status) {
        case 'por_confirmar':
          pending += p.amountUsd;
        case 'en_transito':
          transit += p.amountUsd;
        default:
          confirmed += p.amountUsd;
      }
    }
    final seenT = <int>{};
    final transitList = pagos.where((p) => p.status == 'en_transito' && seenT.add(p.id)).toList();
    final transitAll = transitList.fold(0.0, (s, p) => s + p.amountUsd);
    final tUsd = transitList.where((p) => p.currency == 'USD').fold(0.0, (s, p) => s + p.amount);
    final tCop = transitList.where((p) => p.currency == 'COP').fold(0.0, (s, p) => s + p.amount);
    return VendorToday(
      transitAll: transitAll,
      transitUsd: tUsd,
      transitCop: tCop,
      orders: today.length,
      sold: today.fold(0.0, (s, p) => s + p.total),
      collections: n,
      collected: collected,
      confirmed: confirmed,
      pendingConfirm: pending,
      inTransit: transit,
    );
  }
}

/// Inicio del vendedor: accesos directos (Nuevo pedido, Cobranza, Catálogo) y el resumen del día.
class VendorHomeHeader extends StatelessWidget {
  final VendorToday today;
  final VoidCallback onNewPedido;
  final VoidCallback onNewCobranza;
  final VoidCallback onCatalog;
  final VoidCallback? onSold; // la tarjeta "Vendido hoy" abre los pedidos de hoy
  final VoidCallback? onCollected; // la tarjeta "Cobrado hoy" abre los cobros de hoy
  final VoidCallback? onTransit; // el dinero en tránsito: lo que debe entregar a la caja de Oficina
  const VendorHomeHeader({super.key, required this.today, required this.onNewPedido, required this.onNewCobranza, required this.onCatalog, this.onSold, this.onCollected, this.onTransit});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    Widget shortcut(IconData icon, String label, VoidCallback onTap) => Expanded(
          child: Material(
            color: Colors.white,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14), side: const BorderSide(color: Color(0xFFFFD2A8))),
            child: InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Icon(icon, size: 28, color: const Color(0xFFF2600C)),
                  const SizedBox(height: 4),
                  FittedBox(fit: BoxFit.scaleDown, child: Text(label, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13, color: Color(0xFF7A3300)))),
                ]),
              ),
            ),
          ),
        );

    // vendido y cobrado hoy: degradado naranja de Diservenca con texto blanco
    Widget stat(String label, String value, String sub, IconData icon, List<Color> grad, VoidCallback? onTap) => Expanded(
          child: Container(
            decoration: BoxDecoration(gradient: LinearGradient(colors: grad, begin: Alignment.topLeft, end: Alignment.bottomRight), borderRadius: BorderRadius.circular(14)),
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: onTap,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Icon(icon, size: 15, color: Colors.white),
                const SizedBox(width: 4),
                Expanded(child: Text(label, style: const TextStyle(fontSize: 11.5, color: Colors.white, fontWeight: FontWeight.w700))),
              ]),
              const SizedBox(height: 4),
              FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text(value, style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w800, color: Colors.white))),
              const SizedBox(height: 2),
              Text(sub, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11, color: Colors.white70)),
            ]),
                ),
              ),
            ),
          ),
        );

    final cobSub = today.collections == 0
        ? 'Sin cobros hoy'
        : [
            if (today.confirmed > 0.004) 'Confirmado \$${_m.format(today.confirmed)}',
            if (today.pendingConfirm > 0.004) 'Por confirmar \$${_m.format(today.pendingConfirm)}',
            if (today.inTransit > 0.004) 'En tránsito \$${_m.format(today.inTransit)}',
          ].join(' · ');

    return CollapsibleHeader(
      summary: 'Hoy · vendido \$${_m.format(today.sold)} · cobrado \$${_m.format(today.collected)}',
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 2),
        child: Column(children: [
          Row(children: [
            shortcut(Icons.add_shopping_cart_rounded, 'Nuevo pedido', onNewPedido),
            const SizedBox(width: 8),
            shortcut(Icons.payments_outlined, 'Cuentas por cobrar', onNewCobranza),
            const SizedBox(width: 8),
            shortcut(Icons.menu_book_outlined, 'Catálogo', onCatalog),
          ]),
          const SizedBox(height: 10),
          IntrinsicHeight(child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            stat('Vendido hoy', '\$${_m.format(today.sold)}', today.orders == 0 ? 'Sin pedidos hoy' : '${today.orders} pedido${today.orders == 1 ? '' : 's'}', Icons.receipt_long_outlined, const [Color(0xFFFFC25A), Color(0xFFFF8A1F)], onSold),
            const SizedBox(width: 8),
            stat('Cobrado hoy', '\$${_m.format(today.collected)}', cobSub, Icons.price_check_rounded, const [Color(0xFFFF9A3D), Color(0xFFF2600C)], onCollected),
          ])),
          // dinero en tránsito: lo que el vendedor tiene en la mano y debe entregar a la caja de Oficina
          const SizedBox(height: 8),
          Material(
            color: Colors.white,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14), side: const BorderSide(color: Color(0xFFF2600C), width: 1.5)),
            child: InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: onTransit,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                child: Row(children: [
                  const Icon(Icons.local_shipping_outlined, size: 22, color: Color(0xFFF2600C)),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      const Text('Dinero en tránsito', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: Color(0xFF7A3300))),
                      Text(today.transitAll > 0.004 ? 'Por entregar a la caja de Oficina' : 'Nada por entregar', style: const TextStyle(fontSize: 11, color: Color(0xFF6B6B66))),
                    ]),
                  ),
                  Column(crossAxisAlignment: CrossAxisAlignment.end, mainAxisSize: MainAxisSize.min, children: [
                    if (today.transitUsd > 0.004 || today.transitCop <= 0.004)
                      Text('\$${_m.format(today.transitUsd)}', style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w800, color: Color(0xFFF2600C))),
                    if (today.transitCop > 0.004)
                      Text('COP ${_m.format(today.transitCop)}', style: TextStyle(fontSize: today.transitUsd > 0.004 ? 14 : 19, fontWeight: FontWeight.w800, color: const Color(0xFFF2600C))),
                  ]),
                  const Icon(Icons.chevron_right_rounded, color: Color(0xFFF2600C)),
                ]),
              ),
            ),
          ),
        ]),
      ),
    );
  }
}

/// Resumen del dinero en tránsito: lo que el vendedor cobró en efectivo y aún no entrega en la caja de Oficina.
Future<void> showVendorTransit(BuildContext context, List<CobranzaPago> pagos) {
  final seen = <int>{};
  final list = pagos.where((p) => p.status == 'en_transito' && seen.add(p.id)).toList()..sort((a, b) => b.createdAt.compareTo(a.createdAt));
  final total = list.fold(0.0, (s, p) => s + p.amountUsd);
  final byCur = <String, double>{};
  for (final p in list) {
    byCur[p.currency] = (byCur[p.currency] ?? 0) + p.amount;
  }
  final todayTotal = list.where((p) => VendorToday._isToday(p.createdAt)).fold(0.0, (s, p) => s + p.amountUsd);
  final dayFmt = DateFormat('dd/MM/yyyy');
  final days = <String, List<CobranzaPago>>{};
  for (final p in list) {
    days.putIfAbsent(dayFmt.format(p.createdAt.toLocal()), () => []).add(p);
  }
  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.white,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
    builder: (ctx) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.75,
      maxChildSize: 0.95,
      builder: (_, sc) => ListView(controller: sc, padding: const EdgeInsets.fromLTRB(16, 16, 16, 24), children: [
        const Text('Dinero en tránsito', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
        const SizedBox(height: 10),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(color: const Color(0xFFFFE9DA), borderRadius: BorderRadius.circular(14), border: Border.all(color: const Color(0xFFFFD2A8))),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Debes entregar en la caja de Oficina', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Color(0xFF7A3300))),
            const SizedBox(height: 2),
            // lo que se entrega son billetes de cada moneda: se muestran por separado (no sumados)
            if ((byCur['USD'] ?? 0) > 0.004 || byCur.isEmpty)
              Text('\$${_m.format(byCur['USD'] ?? 0)}', style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w800, color: Color(0xFFF2600C))),
            if ((byCur['COP'] ?? 0) > 0.004)
              Text('COP ${_m.format(byCur['COP']!)}', style: TextStyle(fontSize: (byCur['USD'] ?? 0) > 0.004 ? 20 : 28, fontWeight: FontWeight.w800, color: const Color(0xFFF2600C))),
            if ((byCur['USD'] ?? 0) > 0.004 && (byCur['COP'] ?? 0) > 0.004) ...[
              const SizedBox(height: 4),
              Text('Entrega los dólares en dólares y los pesos en pesos. En total equivale a \$${_m.format(total)} (solo referencia).', style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: Color(0xFF3A3A38))),
            ],
            const SizedBox(height: 4),
            Text('De hoy: \$${_m.format(todayTotal)}  ·  ${list.length} cobro${list.length == 1 ? '' : 's'}', style: const TextStyle(fontSize: 12, color: Color(0xFF6B6B66))),
          ]),
        ),
        const SizedBox(height: 14),
        if (list.isEmpty)
          const Padding(padding: EdgeInsets.all(24), child: Center(child: Text('No tienes dinero en tránsito.')))
        else
          for (final e in days.entries) ...[
            Padding(
              padding: const EdgeInsets.only(top: 6, bottom: 4),
              child: Row(children: [
                Text(e.key, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: Color(0xFFF2600C))),
                const Spacer(),
                Text('\$${_m.format(e.value.fold(0.0, (s, p) => s + p.amountUsd))}', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800)),
              ]),
            ),
            // un renglón por cliente y factura (los cobros de la misma factura se suman, con el detalle por moneda)
            for (final g in _groupTransit(e.value))
              InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () => _verCobrosTransito(ctx, g),
                child: Container(
                margin: const EdgeInsets.only(bottom: 6),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(borderRadius: BorderRadius.circular(12), border: Border.all(color: const Color(0xFFFFD2A8))),
                child: Row(children: [
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(g.client, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                      Text('${g.sale == null ? '' : 'Pedido #${g.sale} · '}${g.contado ? 'Contado' : 'Crédito'} · Efectivo', style: const TextStyle(fontSize: 11.5, color: Color(0xFF6B6B66))),
                    ]),
                  ),
                  const SizedBox(width: 8),
                  Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                    Text('\$${_m.format(g.usd)}', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
                    Text(g.byCur.entries.map((c) => '${c.key} ${_m.format(c.value)}').join(' + '), style: const TextStyle(fontSize: 11, color: Color(0xFF6B6B66))),
                    Row(mainAxisSize: MainAxisSize.min, children: [
                      if (g.pagos.any((p) => p.photos.isNotEmpty)) ...[
                        const Icon(Icons.photo_camera_outlined, size: 13, color: Color(0xFFF2600C)),
                        const SizedBox(width: 3),
                        Text('${g.pagos.fold<int>(0, (a, p) => a + p.photos.length)}', style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: Color(0xFFF2600C))),
                      ],
                      const Icon(Icons.chevron_right_rounded, size: 18, color: Color(0xFF6B6B66)),
                    ]),
                  ]),
                ]),
                ),
              ),
          ],
      ]),
    ),
  );
}

/// Menú lateral del vendedor (celular).
class VendorDrawer extends StatelessWidget {
  final VoidCallback onPedidos;
  final VoidCallback onNewPedido;
  final VoidCallback onNewCobranza;
  final VoidCallback onMisCobros;
  final VoidCallback? onMisRecibos;
  final VoidCallback? onEfectivo; // Efectivo recibido: sus cobros en efectivo y su estado
  final VoidCallback onVencidas;
  final VoidCallback onNuevoCliente;
  final VoidCallback onClientes;
  final VoidCallback onCatalog;
  final VoidCallback? onTransit;
  final VoidCallback? onMisMuestras;
  final VoidCallback? onCotizaciones;
  const VendorDrawer({
    super.key,
    required this.onPedidos,
    required this.onNewPedido,
    required this.onNewCobranza,
    required this.onMisCobros,
    this.onMisRecibos,
    this.onEfectivo,
    required this.onVencidas,
    required this.onNuevoCliente,
    required this.onClientes,
    required this.onCatalog,
    this.onTransit,
    this.onMisMuestras,
    this.onCotizaciones,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final name = RoleSession.displayName.isNotEmpty ? RoleSession.displayName : 'Vendedor';
    final company = RoleSession.companyName.isNotEmpty ? RoleSession.companyName : 'Inventario';
    Widget item(IconData icon, String label, VoidCallback f, {bool bold = false}) => ListTile(
          leading: Icon(icon, color: bold ? const Color(0xFFF2600C) : const Color(0xFF6B6B66)),
          tileColor: bold ? const Color(0xFFFFE9DA) : null,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          contentPadding: const EdgeInsets.symmetric(horizontal: 14),
          title: Text(label, style: TextStyle(fontWeight: bold ? FontWeight.w800 : FontWeight.w600, color: bold ? const Color(0xFFB34A00) : const Color(0xFF3A3A38))),
          onTap: () {
            Navigator.of(context).pop();
            f();
          },
        );
    Widget section(String t) => Padding(
          padding: const EdgeInsets.fromLTRB(18, 6, 16, 0),
          child: Text(t, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800, letterSpacing: 0.8, color: Color(0xFFF2600C))),
        );
    return Drawer(
      child: SafeArea(
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
            child: Row(children: [
              CircleAvatar(radius: 19, backgroundColor: cs.primaryContainer, child: Text(name[0].toUpperCase(), style: TextStyle(color: cs.onPrimaryContainer, fontWeight: FontWeight.w800))),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Image.asset('assets/diservenca_logo.png', height: 28, alignment: Alignment.centerLeft, errorBuilder: (_, __, ___) => Text(company, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15))),
                  Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
                ]),
              ),
            ]),
          ),
          const Divider(height: 1),
          Expanded(
            child: ListView(padding: const EdgeInsets.symmetric(vertical: 6), children: [
              item(Icons.home_rounded, 'Inicio', () {}, bold: true),
              const Divider(height: 12),
              section('PEDIDOS Y CLIENTES'),
              item(Icons.receipt_long_outlined, 'Pedidos', onPedidos),
              item(Icons.add_shopping_cart_rounded, 'Nuevo pedido', onNewPedido),
              item(Icons.people_alt_outlined, 'Mis clientes', onClientes),
              item(Icons.person_add_alt_1_outlined, 'Nuevo cliente', onNuevoCliente),
              if (onCotizaciones != null) item(Icons.description_outlined, 'Cotizaciones', onCotizaciones!),
              const Divider(height: 12),
              section('COBRANZA'),
              item(Icons.payments_outlined, 'Cuentas por cobrar', onNewCobranza),
              item(Icons.history_rounded, 'Mis cobros', onMisCobros),
              if (onEfectivo != null) item(Icons.payments_outlined, 'Efectivo recibido', onEfectivo!),
              if (onMisRecibos != null) item(Icons.receipt_long_outlined, 'Mis recibos', onMisRecibos!),
              if (onTransit != null) item(Icons.local_shipping_outlined, 'Dinero en tránsito', onTransit!),
              item(Icons.event_busy_outlined, 'Facturas vencidas', onVencidas),
              const Divider(height: 12),
              section('CATÁLOGO'),
              item(Icons.menu_book_outlined, 'Catálogo', onCatalog),
              if (onMisMuestras != null) item(Icons.inventory_2_outlined, 'Mis Muestras', onMisMuestras!),
            ]),
          ),
          const Divider(height: 1),
          const AdminModeTile(),
          ListTile(leading: const Icon(Icons.key_rounded), title: const Text('Cambiar mi contraseña'), onTap: () {
            Navigator.of(context).pop();
            openChangeMyPassword(context);
          }),
          ListTile(leading: const Icon(Icons.logout_rounded), title: const Text('Cerrar sesión'), onTap: () => RoleSession.logout()),
        ]),
      ),
    );
  }
}

/// Catálogo de productos para mostrar o mandar a un cliente: abrir, copiar el enlace o enviarlo por WhatsApp.
Future<void> showVendorCatalog(BuildContext context) {
  final owner = SupabaseService.currentUserId ?? '';
  final url = 'https://app.diservenca.com/c/$owner';
  final company = RoleSession.companyName;
  return showModalBottomSheet(
    context: context,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
    builder: (ctx) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Catálogo de productos', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
          const SizedBox(height: 4),
          Text('Es el mismo que ven tus clientes, con los precios y productos activos.', style: TextStyle(fontSize: 12.5, color: Theme.of(ctx).colorScheme.onSurfaceVariant)),
          const SizedBox(height: 8),
          ListTile(
            leading: const Icon(Icons.open_in_new_rounded),
            title: const Text('Ver catálogo'),
            onTap: () {
              Navigator.pop(ctx);
              launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
            },
          ),
          ListTile(
            leading: const Icon(Icons.send_rounded, color: Color(0xFF25D366)),
            title: const Text('Enviar por WhatsApp'),
            onTap: () {
              Navigator.pop(ctx);
              final text = Uri.encodeComponent('¡Mira el catálogo de productos de ${company.isNotEmpty ? company : 'nuestra tienda'}!\n\n$url');
              launchUrl(Uri.parse('https://wa.me/?text=$text'), mode: LaunchMode.externalApplication);
            },
          ),
          ListTile(
            leading: const Icon(Icons.copy_rounded),
            title: const Text('Copiar enlace'),
            onTap: () {
              Clipboard.setData(ClipboardData(text: url));
              Navigator.pop(ctx);
              ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Enlace copiado')));
            },
          ),
        ]),
      ),
    ),
  );
}


/// Los cobros de un renglón de «Dinero en tránsito»: cada uno con su hora, su monto y las fotos que se tomaron (por ejemplo, de los billetes).
void _verCobrosTransito(BuildContext context, _TransitGroup g) {
  final hora = DateFormat('dd/MM/yyyy hh:mm a');
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.white,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
    builder: (ctx) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.7,
      maxChildSize: 0.95,
      builder: (_, sc) => ListView(controller: sc, padding: const EdgeInsets.fromLTRB(16, 16, 16, 24), children: [
        Text(g.client, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
        Text('${g.sale == null ? '' : 'Pedido #${g.sale} · '}${g.contado ? 'Contado' : 'Crédito'} · Efectivo en tránsito', style: const TextStyle(fontSize: 12.5, color: Color(0xFF6B6B66))),
        const SizedBox(height: 12),
        for (final p in g.pagos)
          Container(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(borderRadius: BorderRadius.circular(12), border: Border.all(color: const Color(0xFFFFD2A8))),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(child: Text(hora.format(p.createdAt.toLocal()), style: const TextStyle(fontSize: 12.5, color: Color(0xFF6B6B66)))),
                Text('${p.currency} ${_m.format(p.amount)}', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
              ]),
              if ((p.note ?? '').isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4), child: Text('Nota: ${p.note}', style: const TextStyle(fontSize: 12.5))),
              const SizedBox(height: 8),
              if (p.photos.isEmpty)
                const Text('Este cobro no tiene fotos.', style: TextStyle(fontSize: 12.5, color: Color(0xFF6B6B66)))
              else
                Wrap(spacing: 8, runSpacing: 8, children: [
                  for (var i = 0; i < p.photos.length; i++)
                    InkWell(
                      onTap: () => showProductGallery(context, name: '${p.currency} ${_m.format(p.amount)}', urls: p.photos, subtitle: g.client, initialIndex: i),
                      child: Container(
                        width: 92,
                        height: 92,
                        decoration: BoxDecoration(borderRadius: BorderRadius.circular(10), border: Border.all(color: const Color(0xFFE0D5CC))),
                        clipBehavior: Clip.antiAlias,
                        child: Image.network(p.photos[i], fit: BoxFit.cover, errorBuilder: (_, __, ___) => const Icon(Icons.image_outlined)),
                      ),
                    ),
                ]),
              if (p.photos.isNotEmpty) const Padding(padding: EdgeInsets.only(top: 6), child: Text('Toca una foto para verla en grande.', style: TextStyle(fontSize: 11.5, color: Color(0xFF6B6B66)))),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(onPressed: () => showCobranzaPagoDetail(context, p.id), icon: const Icon(Icons.receipt_long_outlined, size: 18), label: const Text('Ver detalle completo')),
              ),
            ]),
          ),
      ]),
    ),
  );
}

class _TransitGroup {
  final String client;
  final int? sale;
  final bool contado;
  double usd = 0;
  final Map<String, double> byCur = {};
  final List<CobranzaPago> pagos = []; // los cobros de este renglón (con sus fotos)
  _TransitGroup(this.client, this.sale, this.contado);
}

List<_TransitGroup> _groupTransit(List<CobranzaPago> l) {
  final m = <String, _TransitGroup>{};
  for (final p in l) {
    final g = m.putIfAbsent('${p.clientName}|${p.saleNumber}', () => _TransitGroup(p.clientName, p.saleNumber, p.isContado));
    g.usd += p.amountUsd;
    g.byCur[p.currency] = (g.byCur[p.currency] ?? 0) + p.amount;
    g.pagos.add(p);
  }
  return m.values.toList();
}
