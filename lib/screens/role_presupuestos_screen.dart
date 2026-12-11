import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../models/presupuesto.dart';
import '../models/presupuesto_item.dart';
import '../models/role_product.dart';
import '../providers/currency_provider.dart';
import '../services/role_session.dart';
import '../services/supabase_service.dart';
import '../utils/format_utils.dart';
import '../utils/notification_helper.dart';
import '../utils/sku_label.dart';
import '../widgets/person_picker_screen.dart';
import '../widgets/price_text.dart';
import 'presupuesto_invoice_screen.dart';

/// Cotizaciones del Vendedor: arma una cotización, se la manda al cliente (Ver → PDF/imagen por
/// WhatsApp) y, cuando el cliente responde (por fuera del sistema), la marca como aprobada o
/// rechazada. Una aprobada se puede convertir en un pedido real hacia Oficina con un toque.
class RolePresupuestosScreen extends StatefulWidget {
  const RolePresupuestosScreen({super.key});

  @override
  State<RolePresupuestosScreen> createState() => _RolePresupuestosScreenState();
}

class _RolePresupuestosScreenState extends State<RolePresupuestosScreen> with SingleTickerProviderStateMixin {
  late final TabController _tab = TabController(length: 2, vsync: this);

  @override
  void dispose() {
    _tab.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Cotizaciones'),
        bottom: TabBar(controller: _tab, tabs: const [
          Tab(icon: Icon(Icons.add_rounded), text: 'Nueva Cotización'),
          Tab(icon: Icon(Icons.history_rounded), text: 'Historial'),
        ]),
      ),
      body: TabBarView(controller: _tab, children: [
        _NuevaCotizacionTab(onDone: () => _tab.animateTo(1)),
        const _HistorialTab(),
      ]),
    );
  }
}

class _CartLine {
  final RoleProduct product;
  final String productName; // puede traer "· CAJA x…" / "· UNIDAD"
  int quantity;
  double unitPrice;
  double itemDiscount;
  _CartLine({required this.product, required this.productName, required this.quantity, required this.unitPrice, this.itemDiscount = 0});

  double get effectivePrice => unitPrice * (1.0 - itemDiscount / 100.0);
  double get subtotal => effectivePrice * quantity;
}

class _NuevaCotizacionTab extends StatefulWidget {
  final VoidCallback onDone;
  const _NuevaCotizacionTab({required this.onDone});

  @override
  State<_NuevaCotizacionTab> createState() => _NuevaCotizacionTabState();
}

class _NuevaCotizacionTabState extends State<_NuevaCotizacionTab> {
  bool _loading = true;
  List<RoleProduct> _products = [];
  List<RoleClient> _clients = [];
  int? _clientId;
  final List<_CartLine> _cart = [];
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final (products, clients) = await (SupabaseService.getRoleProducts(), SupabaseService.getRoleClients()).wait;
    if (!mounted) return;
    setState(() {
      _products = products;
      _clients = clients.where((c) => !c.isPending && c.active).toList();
      _loading = false;
    });
  }

  double get _total => _cart.fold(0.0, (s, l) => s + l.subtotal);

  Future<void> _confirm() async {
    if (_clientId == null) {
      NotificationHelper.showError(context, message: 'Elige un cliente para continuar');
      return;
    }
    if (_cart.isEmpty) {
      NotificationHelper.showError(context, message: 'Agrega al menos un producto');
      return;
    }
    final client = _clients.firstWhere((c) => c.id == _clientId);
    setState(() => _saving = true);
    try {
      final items = [
        for (final l in _cart)
          PresupuestoItem(productId: l.product.id, productName: l.productName, quantity: l.quantity, unitPrice: l.unitPrice, itemDiscount: l.itemDiscount),
      ];
      await SupabaseService.createRolePresupuesto(clientId: client.id, clientName: client.name, clientRif: client.rif, items: items);
      if (!mounted) return;
      final cp = Provider.of<CurrencyProvider>(context, listen: false);
      NotificationHelper.showSuccess(context, message: 'Cotización registrada: ${cp.format(_total)}');
      setState(() {
        _cart.clear();
        _clientId = null;
      });
      widget.onDone();
    } catch (e) {
      if (mounted) NotificationHelper.showError(context, message: 'No se pudo registrar: $e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _pickClient() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PersonPickerScreen(
          title: 'Seleccionar cliente',
          people: _clients.map((c) => PickablePerson(id: c.id, name: c.name, rif: c.rif)).toList(),
          selectedId: _clientId,
          onSelected: (p) => setState(() => _clientId = p.id),
        ),
      ),
    );
  }

  void _addProduct(RoleProduct product) {
    // El vendedor solo cotiza (y vende) por caja completa, nunca por unidad suelta.
    final hasBox = product.unitsPerBox > 1;
    const mode = 'caja';
    final qtyCtrl = TextEditingController(text: '1');
    final priceCtrl = TextEditingController(text: product.price.priceField);

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setD) {
        final cp = Provider.of<CurrencyProvider>(context, listen: false);
        double effPrice() => double.tryParse(priceCtrl.text) ?? 0;

        return AlertDialog(
          title: Text(product.name),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(controller: qtyCtrl, decoration: InputDecoration(labelText: hasBox ? 'Cantidad de cajas (x${product.unitsPerBox})' : 'Cantidad'), keyboardType: TextInputType.number, autofocus: true, onChanged: (_) => setD(() {})),
              const SizedBox(height: 12),
              TextField(controller: priceCtrl, decoration: const InputDecoration(labelText: 'Precio de venta', prefixText: '\$ '), keyboardType: const TextInputType.numberWithOptions(decimal: true), onChanged: (_) => setD(() {})),
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(color: Theme.of(context).colorScheme.primaryContainer.withAlpha(100), borderRadius: BorderRadius.circular(10)),
                child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                  const Text('Precio final:'),
                  PriceText(formatted: cp.format(effPrice()), style: TextStyle(fontWeight: FontWeight.w800, color: Theme.of(context).colorScheme.primary)),
                ]),
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
            ElevatedButton(
              onPressed: () {
                final qty = int.tryParse(qtyCtrl.text);
                final price = double.tryParse(priceCtrl.text);
                if (qty == null || qty <= 0 || price == null || price < 0) return;
                setState(() => _cart.add(_CartLine(
                      product: product,
                      productName: hasBox ? '${product.name} · ${mode == 'caja' ? 'CAJA x${product.unitsPerBox}' : 'UNIDAD'}' : product.name,
                      quantity: qty,
                      unitPrice: price,
                    )));
                Navigator.pop(ctx);
              },
              child: const Text('Agregar'),
            ),
          ],
        );
      }),
    );
  }

  void _showProductPicker() {
    final searchCtrl = TextEditingController();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (ctx) => StatefulBuilder(builder: (ctx, setM) {
        final q = searchCtrl.text.toLowerCase();
        final list = _products.where((p) => q.isEmpty || p.name.toLowerCase().contains(q) || p.sku.toLowerCase().contains(q)).toList();
        return DraggableScrollableSheet(
          initialChildSize: 0.75,
          maxChildSize: 0.92,
          minChildSize: 0.4,
          expand: false,
          builder: (ctx, scrollCtrl) => Padding(
            padding: const EdgeInsets.all(16),
            child: Column(children: [
              TextField(controller: searchCtrl, decoration: const InputDecoration(hintText: 'Buscar producto...', prefixIcon: Icon(Icons.search_rounded)), onChanged: (_) => setM(() {})),
              const SizedBox(height: 10),
              Expanded(
                child: ListView.builder(
                  controller: scrollCtrl,
                  itemCount: list.length,
                  itemBuilder: (_, i) {
                    final p = list[i];
                    final cp = Provider.of<CurrencyProvider>(context, listen: false);
                    return Card(
                      margin: const EdgeInsets.symmetric(vertical: 4),
                      child: ListTile(
                        title: Text(skuName(p.sku, p.name), maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Text(fmtStockBoxes(p.quantity, p.unitsPerBox)),
                        trailing: PriceText(formatted: cp.format(p.price), style: const TextStyle(fontWeight: FontWeight.w700)),
                        onTap: () {
                          Navigator.pop(ctx);
                          _addProduct(p);
                        },
                      ),
                    );
                  },
                ),
              ),
            ]),
          ),
        );
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final cp = Provider.of<CurrencyProvider>(context);
    if (_loading) return const Center(child: CircularProgressIndicator());
    final client = _clients.where((c) => c.id == _clientId).firstOrNull;

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 800),
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
            child: Card(
              margin: EdgeInsets.zero,
              child: ListTile(
                leading: Icon(Icons.person_outline_rounded, color: client == null ? cs.onSurfaceVariant : cs.primary),
                title: Text(client?.name ?? 'Seleccionar cliente', style: client == null ? TextStyle(color: cs.onSurfaceVariant) : const TextStyle(fontWeight: FontWeight.w700)),
                subtitle: client?.rif == null ? null : Text('RIF: ${client!.rif}'),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: _pickClient,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Card(
              margin: EdgeInsets.zero,
              child: ListTile(
                leading: Icon(Icons.add_shopping_cart_rounded, color: cs.primary),
                title: const Text('Agregar producto'),
                onTap: _showProductPicker,
              ),
            ),
          ),
          Expanded(
            child: _cart.isEmpty
                ? Center(child: Text('Agrega productos a la cotización', style: TextStyle(color: cs.onSurfaceVariant)))
                : ListView.builder(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    itemCount: _cart.length,
                    itemBuilder: (_, i) {
                      final l = _cart[i];
                      return Card(
                        margin: const EdgeInsets.symmetric(vertical: 4),
                        child: ListTile(
                          title: Text(l.productName, maxLines: 1, overflow: TextOverflow.ellipsis),
                          subtitle: Text('${l.quantity} × ${cp.format(l.effectivePrice)}${l.itemDiscount > 0 ? '  (−${l.itemDiscount.toStringAsFixed(0)}%)' : ''}'),
                          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                            PriceText(formatted: cp.format(l.subtotal), style: const TextStyle(fontWeight: FontWeight.w700)),
                            IconButton(icon: Icon(Icons.remove_circle_outline, color: cs.error, size: 20), onPressed: () => setState(() => _cart.removeAt(i))),
                          ]),
                        ),
                      );
                    },
                  ),
          ),
          if (_cart.isNotEmpty)
            Container(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
              decoration: BoxDecoration(color: Theme.of(context).cardTheme.color ?? Colors.white, boxShadow: [BoxShadow(color: Colors.black.withAlpha(10), blurRadius: 8, offset: const Offset(0, -4))]),
              child: Column(children: [
                Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                  Text('${_cart.length} producto${_cart.length != 1 ? 's' : ''}', style: TextStyle(color: cs.onSurfaceVariant)),
                  PriceText(formatted: cp.format(_total), style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: cs.primary)),
                ]),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  height: 50,
                  child: ElevatedButton.icon(
                    onPressed: _saving ? null : _confirm,
                    icon: _saving ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.check_rounded),
                    label: const Text('Confirmar Cotización'),
                  ),
                ),
              ]),
            ),
        ]),
      ),
    );
  }
}

class _HistorialTab extends StatefulWidget {
  const _HistorialTab();

  @override
  State<_HistorialTab> createState() => _HistorialTabState();
}

class _HistorialTabState extends State<_HistorialTab> {
  bool _loading = true;
  List<Presupuesto> _list = [];
  final Set<int> _busy = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final list = await SupabaseService.getRolePresupuestos();
      if (mounted) setState(() => _list = list);
    } catch (_) {
      if (mounted) setState(() => _list = []);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _setStatus(Presupuesto p, String status) async {
    setState(() => _busy.add(p.id!));
    try {
      await SupabaseService.setPresupuestoStatus(p.id!, status);
      await _load();
    } catch (e) {
      if (mounted) NotificationHelper.showError(context, message: 'No se pudo actualizar: $e');
    } finally {
      if (mounted) setState(() => _busy.remove(p.id));
    }
  }

  Future<void> _convertir(Presupuesto p) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Convertir a pedido'),
        content: Text('¿Enviar la Cotización N° ${p.presupuestoNumber.toString().padLeft(4, '0')} de ${p.clientName ?? 'el cliente'} como pedido a Oficina?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Enviar')),
        ],
      ),
    );
    if (ok != true) return;
    setState(() => _busy.add(p.id!));
    try {
      final pedidoId = await SupabaseService.convertPresupuestoToPedido(p);
      if (mounted) NotificationHelper.showSuccess(context, message: 'Pedido N° $pedidoId enviado a Oficina');
      await _load();
    } catch (e) {
      if (mounted) NotificationHelper.showError(context, message: 'No se pudo convertir: $e');
    } finally {
      if (mounted) setState(() => _busy.remove(p.id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_list.isEmpty) {
      return Center(
        child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
          Icon(Icons.description_outlined, size: 56, color: cs.outlineVariant),
          const SizedBox(height: 12),
          Text('No hay cotizaciones registradas', style: TextStyle(color: cs.onSurfaceVariant)),
        ]),
      );
    }
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 800),
        child: RefreshIndicator(
          onRefresh: _load,
          child: ListView.builder(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            itemCount: _list.length,
            itemBuilder: (_, i) => _PresupuestoCard(
              p: _list[i],
              busy: _busy.contains(_list[i].id),
              showSeller: RoleSession.role != 'vendedor',
              onAprobar: () => _setStatus(_list[i], 'aprobada'),
              onRechazar: () => _setStatus(_list[i], 'rechazada'),
              onConvertir: () => _convertir(_list[i]),
            ),
          ),
        ),
      ),
    );
  }
}

class _PresupuestoCard extends StatelessWidget {
  final Presupuesto p;
  final bool busy;
  final bool showSeller;
  final VoidCallback onAprobar;
  final VoidCallback onRechazar;
  final VoidCallback onConvertir;
  const _PresupuestoCard({required this.p, required this.busy, required this.showSeller, required this.onAprobar, required this.onRechazar, required this.onConvertir});

  (String, Color, Color) get _statusInfo => switch (p.status) {
        'aprobada' => ('Aprobada por el cliente', const Color(0xFF27500A), const Color(0xFFEAF3DE)),
        'rechazada' => ('Rechazada por el cliente', const Color(0xFF791F1F), const Color(0xFFFCEBEB)),
        _ => ('Esperando respuesta del cliente', const Color(0xFF854F0B), const Color(0xFFFAEEDA)),
      };

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final cp = Provider.of<CurrencyProvider>(context, listen: false);
    final numStr = p.presupuestoNumber.toString().padLeft(4, '0');
    final (statusLabel, statusFg, statusBg) = _statusInfo;
    final formattedDate = DateFormat('dd MMM yyyy, hh:mm a', 'es').format(p.timestamp);

    return Card(
      margin: const EdgeInsets.symmetric(vertical: 5),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(p.clientName ?? 'Sin cliente', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
                Text('COTIZACIÓN N° $numStr', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: cs.tertiary)),
                Text(formattedDate, style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                if (showSeller && (p.sellerName ?? '').isNotEmpty) Text('Vendedor: ${p.sellerName}', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
              ]),
            ),
            Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
              PriceText(formatted: cp.format(p.total), style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: cs.tertiary)),
              IconButton(
                icon: Icon(Icons.article_outlined, color: cs.tertiary),
                tooltip: 'Ver cotización (PDF / imagen / WhatsApp)',
                onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => PresupuestoInvoiceScreen(presupuesto: p))),
              ),
            ]),
          ]),
          const SizedBox(height: 6),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(color: statusBg, borderRadius: BorderRadius.circular(8)),
            child: Text(statusLabel, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: statusFg)),
          ),
          if (p.isConvertida) ...[
            const SizedBox(height: 8),
            Row(children: [
              Icon(Icons.check_circle_rounded, size: 16, color: cs.primary),
              const SizedBox(width: 6),
              Text('Enviada a Oficina como Pedido N° ${p.pedidoId}', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: cs.primary)),
            ]),
          ] else if (p.isPendiente) ...[
            const SizedBox(height: 10),
            Row(children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: busy ? null : onRechazar,
                  style: OutlinedButton.styleFrom(foregroundColor: const Color(0xFF993C1D)),
                  icon: const Icon(Icons.close_rounded, size: 18),
                  label: const Text('Cliente rechazó'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: FilledButton.icon(
                  onPressed: busy ? null : onAprobar,
                  icon: busy ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white)) : const Icon(Icons.check_rounded, size: 18),
                  label: const Text('Cliente aprobó'),
                ),
              ),
            ]),
          ] else if (p.isAprobada) ...[
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: busy ? null : onConvertir,
                icon: busy ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white)) : const Icon(Icons.send_rounded, size: 18),
                label: const Text('Convertir a pedido y enviar a Oficina'),
              ),
            ),
          ],
        ]),
      ),
    );
  }
}
