part of 'dashboard_screen.dart';

/// Pantalla de inicio en celular: arriba "Requiere tu atención", luego los accesos rápidos
/// (favoritos de cada persona) y un resumen corto. Todos los módulos viven en el menú lateral.
extension _MobileHome on _DashboardScreenState {
  Widget buildMobileHome(BuildContext context, InventoryProvider provider) {
    final cp = Provider.of<CurrencyProvider>(context, listen: true);
    final cs = Theme.of(context).colorScheme;
    _syncFavicon(cp);
    _syncPageTitle(context);
    final actions = _dashboardModuleActions(context, pendingPedidos: _pendingPedidos, onOpenPedidos: _loadPendingPedidos);

    return CustomScrollView(
      physics: const AlwaysScrollableScrollPhysics(parent: BouncingScrollPhysics()),
      slivers: [
        _mobileHeader(context, cp),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 18, 16, 28),
          sliver: SliverList(
            delegate: SliverChildListDelegate([
              // tasas del día (las mismas que se ven en la computadora)
              _mobileRatesCards(context),
              Row(children: [
                Expanded(child: _mobileTitle('Requiere tu atención')),
                TextButton.icon(
                  onPressed: () => _editAttn(context),
                  icon: const Icon(Icons.edit_outlined, size: 16),
                  label: const Text('Editar'),
                  style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                ),
              ]),
              const SizedBox(height: 4),
              _attentionBlock(context, provider, cs),
              const SizedBox(height: 22),
              Row(children: [
                Expanded(child: _mobileTitle('Accesos rápidos')),
                TextButton.icon(
                  onPressed: () => _editFavs(context, actions),
                  icon: const Icon(Icons.edit_outlined, size: 16),
                  label: const Text('Editar'),
                  style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                ),
              ]),
              const SizedBox(height: 6),
              _quickBlock(context, actions),
              const SizedBox(height: 14),
              // métodos de pago autorizados, como los ve el vendedor
              Card(
                color: Colors.white,
                margin: EdgeInsets.zero,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: const BorderSide(color: Color(0xFFFFD2A8))),
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: () => showPaymentAccounts(context),
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Row(children: [
                      Icon(Icons.account_balance_outlined, color: cs.primary, size: 28),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          const Text('Métodos de pago', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                          const SizedBox(height: 2),
                          Text('Cuentas autorizadas · envíalas por WhatsApp o correo', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
                        ]),
                      ),
                      const Icon(Icons.chevron_right_rounded),
                    ]),
                  ),
                ),
              ),
              const SizedBox(height: 22),
              _mobileTitle('Resumen'),
              const SizedBox(height: 8),
              _summaryBlock(context, cp, cs),
            ]),
          ),
        ),
      ],
    );
  }

  /// Tasas del día en dos tarjetas, igual que las ve el vendedor: Binance (Bs por USDT) y los pesos con que se reciben los pagos.
  Widget _mobileRatesCards(BuildContext context) {
    final r = _rates;
    if (r == null || (r.ves == null && r.cop == null)) return const SizedBox.shrink();
    final cs = Theme.of(context).colorScheme;
    final bs = NumberFormat('#,##0.00', 'es');
    final cop = NumberFormat('#,##0', 'es');
    String ago(DateTime d) {
      final m = DateTime.now().difference(d).inMinutes;
      return m < 1 ? 'ahora' : (m < 60 ? 'hace $m min' : (m < 1440 ? 'hace ${m ~/ 60} h' : 'hace ${m ~/ 1440} d'));
    }

    Widget cell(IconData icon, Color color, String label, String value, String sub) => Expanded(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12), border: Border.all(color: const Color(0xFFFFD2A8))),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                MethodIcon(label, icon, size: 15, color: color),
                const SizedBox(width: 4),
                Expanded(child: Text(label, style: TextStyle(fontSize: 11.5, color: cs.onSurface, fontWeight: FontWeight.w700))),
              ]),
              const SizedBox(height: 4),
              FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text(value, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800))),
              if (sub.isNotEmpty) Text(sub, style: TextStyle(fontSize: 10.5, color: cs.onSurfaceVariant)),
            ]),
          ),
        );

    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Row(children: [
        cell(Icons.currency_bitcoin_rounded, const Color(0xFFF0B90B), 'Tasa Binance', r.ves == null ? '—' : 'Bs ${bs.format(r.ves)}',
            r.vesFetchedAt == null ? 'por USDT' : 'por USDT · ${ago(r.vesFetchedAt!)}'),
        const SizedBox(width: 8),
        cell(Icons.payments_outlined, const Color(0xFF2563EB), 'Tasa en pesos', r.cop == null ? '—' : '${cop.format(r.cop)} COP', 'por dólar, pagos recibidos'),
      ]),
    );
  }

  Widget _mobileTitle(String t) => Text(t, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800));

  Widget _mobileHeader(BuildContext context, CurrencyProvider cp) {
    final title = cp.companyName.isNotEmpty ? cp.companyName : 'Inventario';
    final greeting = cp.displayName.isNotEmpty ? 'Hola, ${cp.displayName}' : 'Bienvenido';
    return SliverToBoxAdapter(
      child: Container(
        padding: EdgeInsets.only(top: MediaQuery.of(context).padding.top + 10, left: 6, right: 16, bottom: 18),
        decoration: BoxDecoration(
          gradient: _brandGradient,
          borderRadius: const BorderRadius.only(bottomLeft: Radius.circular(26), bottomRight: Radius.circular(26)),
        ),
        child: Row(children: [
          Builder(
            builder: (c) => IconButton(
              tooltip: 'Menú',
              onPressed: () => Scaffold.of(c).openDrawer(),
              icon: const Icon(Icons.menu_rounded, color: Colors.white, size: 30),
            ),
          ),
          const SizedBox(width: 2),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(greeting, style: TextStyle(color: Colors.white.withAlpha(210), fontSize: 13)),
              const SizedBox(height: 2),
              if (isDiservenca(cp.companyName))
                ColorFiltered(
                  colorFilter: const ColorFilter.mode(Colors.white, BlendMode.srcIn),
                  child: Image.asset('assets/diservenca_logo.png', height: 34, alignment: Alignment.centerLeft, fit: BoxFit.contain),
                )
              else
                Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 21, fontWeight: FontWeight.w800)),
            ]),
          ),
        ]),
      ),
    );
  }

  // ───────── Requiere tu atención ─────────

  Widget _attentionBlock(BuildContext context, InventoryProvider provider, ColorScheme cs) {
    final items = <Widget>[];
    Widget row(IconData icon, String text, VoidCallback onTap, {Color? color}) {
      final c = color ?? const Color(0xFFE65100);
      return Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Material(
          color: c.withAlpha(24),
          borderRadius: BorderRadius.circular(14),
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
              child: Row(children: [
                Icon(icon, color: c, size: 22),
                const SizedBox(width: 12),
                Expanded(child: Text(text, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14))),
                Icon(Icons.chevron_right_rounded, color: cs.onSurfaceVariant),
              ]),
            ),
          ),
        ),
      );
    }

    String n(int v, String one, String many) => '$v ${v == 1 ? one : many}';

    bool show(String k) => !_attnHidden.contains(k);
    if (show('pedidos') && DashboardAccess.allows('pedidos') && _pendingPedidos > 0) {
      items.add(row(Icons.receipt_long_outlined, n(_pendingPedidos, 'pedido nuevo por revisar', 'pedidos nuevos por revisar'),
          () => _navigateTo(context, const PedidosScreen(), moduleKey: 'pedidos', onReturn: () {
                _loadRecentPedidos();
                _loadPendingPedidos();
              })));
    }
    if (show('clientes') && DashboardAccess.allows('clientes') && _pendingClientsN.value > 0) {
      items.add(row(Icons.how_to_reg_outlined, n(_pendingClientsN.value, 'cliente nuevo por aprobar', 'clientes nuevos por aprobar'),
          () => _navigateTo(context, const ClientListScreen(), moduleKey: 'clientes')));
    }
    if (!ViewerSession.active && DashboardAccess.allows('cxc')) {
      if (show('pagos') && _cobPorConfirmar > 0) {
        items.add(row(Icons.payments_outlined, n(_cobPorConfirmar, 'pago por confirmar', 'pagos por confirmar'),
            () => _navigateTo(context, const PettyCashScreen(initialBank: true, openPorConfirmar: true), moduleKey: 'cobranza')));
      }
      if (show('efectivo') && _cobEnTransito > 0) {
        items.add(row(Icons.local_shipping_outlined, n(_cobEnTransito, 'cobro en efectivo en tránsito', 'cobros en efectivo en tránsito'),
            () => _navigateTo(context, const PettyCashScreen(initialBank: true, openPorConfirmar: true), moduleKey: 'cobranza')));
      }
    }
    if (show('vencidas') && DashboardAccess.allows('cxc') && _cuentasVencidas > 0) {
      items.add(row(Icons.error_outline_rounded, n(_cuentasVencidas, 'cuenta por cobrar vencida', 'cuentas por cobrar vencidas'),
          () => _navigateTo(context, const CuentasPorCobrarScreen(), moduleKey: 'cxc'), color: const Color(0xFFD32F2F)));
    }
    final low = provider.lowStockProducts.length;
    if (show('stock') && DashboardAccess.allows('productos') && low > 0) {
      items.add(row(Icons.warning_amber_rounded, n(low, 'producto con existencia baja', 'productos con existencia baja'),
          () => _navigateTo(context, const ProductListScreen(), moduleKey: 'productos')));
    }
    if (items.isEmpty) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
        decoration: BoxDecoration(color: const Color(0xFF16A34A).withAlpha(20), borderRadius: BorderRadius.circular(14)),
        child: Row(children: [
          const Icon(Icons.check_circle_outline_rounded, color: Color(0xFF16A34A), size: 22),
          const SizedBox(width: 12),
          const Expanded(child: Text('Todo al día. No hay nada pendiente.', style: TextStyle(fontWeight: FontWeight.w600))),
        ]),
      );
    }
    return Column(children: items);
  }

  static const _attnChoices = <(String, String, IconData)>[
    ('pedidos', 'Pedidos nuevos por revisar', Icons.receipt_long_outlined),
    ('clientes', 'Clientes nuevos por aprobar', Icons.how_to_reg_outlined),
    ('pagos', 'Pagos por confirmar', Icons.payments_outlined),
    ('efectivo', 'Cobros en efectivo en tránsito', Icons.local_shipping_outlined),
    ('vencidas', 'Cuentas por cobrar vencidas', Icons.error_outline_rounded),
    ('stock', 'Productos con existencia baja', Icons.warning_amber_rounded),
  ];

  /// Elegir cuáles avisos se ven en "Requiere tu atención" (se guarda por persona).
  Future<void> _editAttn(BuildContext context) async {
    final shown = {for (final c in _attnChoices) if (!_attnHidden.contains(c.$1)) c.$1};
    final result = await showDialog<Set<String>>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: const Text('Mis avisos'),
          content: SizedBox(
            width: 360,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Elige cuáles avisos quieres ver.', style: TextStyle(fontSize: 12.5)),
              const SizedBox(height: 4),
              for (final c in _attnChoices)
                CheckboxListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  secondary: Icon(c.$3, color: const Color(0xFFE65100)),
                  title: Text(c.$2),
                  value: shown.contains(c.$1),
                  onChanged: (v) => setD(() => v == true ? shown.add(c.$1) : shown.remove(c.$1)),
                ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
            FilledButton(onPressed: () => Navigator.pop(ctx, shown), child: const Text('Guardar')),
          ],
        ),
      ),
    );
    if (result == null) return;
    final hidden = [for (final c in _attnChoices) if (!result.contains(c.$1)) c.$1];
    setState(() => _attnHidden = hidden);
    try {
      final p = await SharedPreferences.getInstance();
      await p.setStringList(_attnPrefsKey, hidden);
    } catch (_) {}
  }

  // ───────── Accesos rápidos (favoritos) ─────────

  static const _defaultFavOrder = ['pedidos', 'ventas', 'cajachica', 'cxc', 'productos', 'compras', 'clientes', 'cotizaciones', 'cxp'];

  List<_QuickAction> _favActions(List<_QuickAction> actions) {
    final byKey = {for (final a in actions) if (a.moduleKey != null && !a.sub) a.moduleKey!: a};
    final keys = (_favKeys == null || _favKeys!.isEmpty ? _defaultFavOrder.where(byKey.containsKey).take(4).toList() : _favKeys!);
    return [for (final k in keys) if (byKey.containsKey(k)) byKey[k]!];
  }

  Widget _quickBlock(BuildContext context, List<_QuickAction> actions) {
    final favs = _favActions(actions);
    if (favs.isEmpty) return const Text('Elige tus accesos con "Editar".');
    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 3, mainAxisSpacing: 10, crossAxisSpacing: 10, childAspectRatio: 1.0),
      itemCount: favs.length,
      itemBuilder: (_, i) => _buildActionTile(context, favs[i]),
    );
  }

  Future<void> _editFavs(BuildContext context, List<_QuickAction> actions) async {
    final choices = [for (final a in actions) if (a.moduleKey != null && !a.sub) a];
    final selected = _favActions(actions).map((a) => a.moduleKey!).toList();
    final result = await showDialog<List<String>>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: const Text('Mis accesos rápidos'),
          content: SizedBox(
            width: 360,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Elige hasta 6 (${selected.length} elegidos).', style: const TextStyle(fontSize: 12.5)),
              const SizedBox(height: 4),
              Flexible(
                child: ListView(shrinkWrap: true, children: [
                  for (final a in choices)
                    CheckboxListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      secondary: Icon(a.icon, color: a.color),
                      title: Text(a.label),
                      value: selected.contains(a.moduleKey),
                      onChanged: (v) => setD(() {
                        if (v == true) {
                          if (selected.length < 6) selected.add(a.moduleKey!);
                        } else {
                          selected.remove(a.moduleKey);
                        }
                      }),
                    ),
                ]),
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
            FilledButton(onPressed: selected.isEmpty ? null : () => Navigator.pop(ctx, selected), child: const Text('Guardar')),
          ],
        ),
      ),
    );
    if (result == null) return;
    _setFavs(result);
    try {
      final p = await SharedPreferences.getInstance();
      await p.setStringList(_favPrefsKey, result);
    } catch (_) {}
  }

  // ───────── Resumen ─────────

  Widget _summaryBlock(BuildContext context, CurrencyProvider cp, ColorScheme cs) {
    final cards = <Widget>[];
    Widget card(String label, String value, IconData icon, VoidCallback onTap) => Expanded(
          child: Material(
            color: cs.surfaceContainerHighest.withAlpha(150),
            borderRadius: BorderRadius.circular(14),
            child: InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    Icon(icon, size: 15, color: cs.onSurfaceVariant),
                    const SizedBox(width: 4),
                    Expanded(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant))),
                  ]),
                  const SizedBox(height: 6),
                  FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text(value, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800))),
                ]),
              ),
            ),
          ),
        );
    if (DashboardAccess.allows('cajachica')) {
      cards.add(card('Caja en dólares', '\$${NumberFormat('#,##0.00', 'es').format(_pettyCashBalances['USD'] ?? 0)}', Icons.savings_outlined,
          () => _navigateTo(context, const PettyCashScreen(), moduleKey: 'cajachica')));
    }
    if (DashboardAccess.allows('cxc')) {
      cards.add(card('Por cobrar', cp.formatFixed(_totalPorCobrar, decimals: 2), Icons.account_balance_wallet_outlined,
          () => _navigateTo(context, const CuentasPorCobrarScreen(), moduleKey: 'cxc')));
    }
    if (DashboardAccess.allows('cxp')) {
      cards.add(card('Por pagar', cp.formatFixed(_totalPorPagar, decimals: 2), Icons.credit_card_outlined,
          () => _navigateTo(context, const CuentasPorPagarScreen(), moduleKey: 'cxp')));
    }
    final movs = Provider.of<InventoryProvider>(context).movements;
    final sales = <Widget>[];
    if (DashboardAccess.allows('reportes') || DashboardAccess.allows('ventas')) {
      final now = DateTime.now();
      final yest = now.subtract(const Duration(days: 1));
      sales.add(card('Ventas hoy', cp.formatFixed(salesTotalBetween(movs, now, now), decimals: 2), Icons.point_of_sale_rounded,
          () => _navigateTo(context, const SalesReportScreen(initialPeriod: 'hoy'), moduleKey: 'reportes')));
      sales.add(card('Ventas ayer', cp.formatFixed(salesTotalBetween(movs, yest, yest), decimals: 2), Icons.history_rounded,
          () => _navigateTo(context, const SalesReportScreen(initialPeriod: 'ayer'), moduleKey: 'reportes')));
    }
    if (cards.isEmpty && sales.isEmpty) return const SizedBox.shrink();
    Widget line(List<Widget> l) => Row(children: [
          for (var i = 0; i < l.length; i++) ...[if (i > 0) const SizedBox(width: 8), l[i]],
        ]);
    return Column(children: [
      if (sales.isNotEmpty) line(sales),
      if (sales.isNotEmpty && cards.isNotEmpty) const SizedBox(height: 8),
      if (cards.isNotEmpty) line(cards),
    ]);
  }
}

// ───────────────────────── Menú lateral (por áreas) ─────────────────────────

class _MobileDrawer extends StatefulWidget {
  /// Contexto del panel: las pantallas se abren desde él, porque el del menú desaparece al cerrarse.
  final BuildContext parentContext;
  const _MobileDrawer({required this.parentContext});

  @override
  State<_MobileDrawer> createState() => _MobileDrawerState();
}

class _DrawerItem {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final int badge;
  final List<_DrawerItem> children; // submenú (siempre visible, un nivel más adentro)
  const _DrawerItem(this.icon, this.label, this.onTap, {this.badge = 0, this.children = const []});
}

class _MobileDrawerState extends State<_MobileDrawer> {
  String? _open = 'ventas';

  static const _groups = <(String, String, IconData, List<String>)>[
    ('ventas', 'Ventas', Icons.shopping_bag_outlined, ['pedidos', 'vendedores', 'ventas', 'clientes', 'credito']),
    ('compras', 'Compras e inventario', Icons.inventory_2_outlined, ['compras', 'productos', 'proveedores']),
    ('finanzas', 'Finanzas', Icons.payments_outlined, ['cxc', 'cxp', 'cajachica', 'bancos', 'contabilidad', 'comisiones', 'nomina', 'reportes']),
    ('logistica', 'Logística', Icons.local_shipping_outlined, ['rutas', 'camiones', 'despachadores', 'almacenes']),
    ('admin', 'Administración', Icons.settings_outlined, ['correos', 'config']),
  ];

  void _go(VoidCallback f) {
    Navigator.of(context).pop();
    f();
  }

  List<_DrawerItem> _itemsFor(List<String> keys, List<_QuickAction> actions) {
    final pc = widget.parentContext;
    final byKey = {for (final a in actions) if (a.moduleKey != null) a.moduleKey!: a};
    final out = <_DrawerItem>[];
    for (final k in keys) {
      if (k == 'compras') {
        if (!DashboardAccess.allows('compras')) continue;
        for (final c in _navChildren('compras')) {
          final label = switch (c.key) {
            'compras_locales' => 'Compras nacionales',
            'compras_historial' => 'Historial de compras',
            _ => c.label,
          };
          out.add(_DrawerItem(c.icon, label, () => navigateToModule(pc, c.screen(), c.key)));
        }
        continue;
      }
      if (k == 'config') {
        if (!DashboardAccess.allows('config')) continue;
        out.add(_DrawerItem(Icons.settings_outlined, 'Configuración', () => navigateToModule(pc, const SettingsScreen(), 'config')));
        continue;
      }
      if (k == 'ventas') {
        final subs = [
          for (final sk in const ['cotizaciones', 'devoluciones'])
            if (byKey[sk] != null) _DrawerItem(byKey[sk]!.icon, byKey[sk]!.label, byKey[sk]!.onTap),
        ];
        final v = byKey['ventas'];
        if (v != null) {
          out.add(_DrawerItem(v.icon, 'Ventas', v.onTap, children: subs));
        } else {
          out.addAll(subs);
        }
        continue;
      }
      final a = byKey[k];
      if (a == null) continue;
      out.add(_DrawerItem(a.icon, a.label, a.onTap, badge: a.badge));
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final cp = Provider.of<CurrencyProvider>(context, listen: true);
    final name = cp.displayName.isNotEmpty ? cp.displayName : 'Cuenta';
    final company = cp.companyName.isNotEmpty ? cp.companyName : 'Inventario';
    return Drawer(
      child: SafeArea(
        child: ListenableBuilder(
          listenable: Listenable.merge([_pendingPedidosN, _pendingClientsN]),
          builder: (context, _) {
            final pend = _pendingPedidosN.value;
            final actions = _dashboardModuleActions(widget.parentContext, pendingPedidos: pend);
            return Column(children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
                child: Row(children: [
                  CircleAvatar(
                    radius: 19,
                    backgroundColor: cs.primaryContainer,
                    child: Text(name[0].toUpperCase(), style: TextStyle(color: cs.onPrimaryContainer, fontWeight: FontWeight.w800)),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(company, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                      Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
                    ]),
                  ),
                ]),
              ),
              const Divider(height: 1),
              Expanded(
                child: ListView(padding: const EdgeInsets.symmetric(vertical: 6), children: [
                  ListTile(
                    leading: const Icon(Icons.home_rounded),
                    title: const Text('Inicio', style: TextStyle(fontWeight: FontWeight.w700)),
                    onTap: () => Navigator.of(context).pop(),
                  ),
                  for (final g in _groups) ..._group(context, g, actions, cs),
                ]),
              ),
              const Divider(height: 1),
              const AdminModeTile(),
              ListTile(
                leading: const Icon(Icons.logout_rounded),
                title: const Text('Cerrar sesión'),
                onTap: () => _go(() => _confirmLogoutDialog(widget.parentContext)),
              ),
            ]);
          },
        ),
      ),
    );
  }

  Widget _tile(_DrawerItem it, double left, ColorScheme cs, {bool small = false}) => ListTile(
        dense: true,
        visualDensity: small ? const VisualDensity(vertical: -2) : null,
        contentPadding: EdgeInsets.only(left: left, right: 16),
        leading: Icon(it.icon, size: small ? 18 : 20, color: cs.onSurfaceVariant),
        title: Text(it.label, style: TextStyle(fontSize: small ? 13 : null, color: small ? cs.onSurfaceVariant : null)),
        trailing: it.badge > 0
            ? Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(color: Colors.red, borderRadius: BorderRadius.circular(10)),
                child: Text('${it.badge}', style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w700)),
              )
            : null,
        onTap: () => _go(it.onTap),
      );

  List<Widget> _group(BuildContext context, (String, String, IconData, List<String>) g, List<_QuickAction> actions, ColorScheme cs) {
    final items = _itemsFor(g.$4, actions);
    if (items.isEmpty) return const [];
    final open = _open == g.$1;
    final badge = items.fold<int>(0, (s, i) => s + i.badge);
    return [
      ListTile(
        leading: Icon(g.$3),
        title: Text(g.$2, style: const TextStyle(fontWeight: FontWeight.w700)),
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          if (badge > 0 && !open)
            Container(
              margin: const EdgeInsets.only(right: 8),
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
              decoration: BoxDecoration(color: Colors.red, borderRadius: BorderRadius.circular(10)),
              child: Text('$badge', style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w700)),
            ),
          AnimatedRotation(turns: open ? 0.25 : 0, duration: const Duration(milliseconds: 150), child: const Icon(Icons.chevron_right_rounded)),
        ]),
        onTap: () => setState(() => _open = open ? null : g.$1),
      ),
      if (open)
        for (final it in items) ...[
          _tile(it, 56, cs),
          for (final c in it.children) _tile(c, 84, cs, small: true),
        ],
    ];
  }
}
