import 'package:flutter/material.dart';
import '../services/supabase_service.dart';
import '../theme/app_theme.dart';
import 'cuentas_por_cobrar_screen.dart';
import 'product_list_screen.dart';

/// Vista de solo lectura, sin necesidad de iniciar sesión, para compartir
/// con un cliente potencial mientras se evalúa el sistema. Se accede con
/// un enlace temporal (`#/demo/<token>`) que vence a las horas acordadas.
/// Usa las MISMAS pantallas reales de Inventario y Cuentas por Cobrar (en
/// modo demo, sin acciones de edición), dentro de una barra lateral que
/// imita la del panel real, para que se vea exactamente igual.
class DemoScreen extends StatefulWidget {
  final String token;
  const DemoScreen({super.key, required this.token});

  @override
  State<DemoScreen> createState() => _DemoScreenState();
}

enum _DemoView { cxc, inventario }

class _DemoScreenState extends State<DemoScreen> {
  bool _loading = true;
  bool _validToken = false;
  String _companyName = '';
  _DemoView _view = _DemoView.inventario;

  @override
  void initState() {
    super.initState();
    _checkToken();
  }

  Future<void> _checkToken() async {
    try {
      final ctx = await SupabaseService.getDemoContext(widget.token);
      if (!mounted) return;
      setState(() {
        _validToken = ctx != null;
        _companyName = ctx?.companyName ?? '';
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() { _loading = false; _validToken = false; });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (!_validToken) {
      return Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.link_off_rounded, size: 56, color: Theme.of(context).colorScheme.outline),
                const SizedBox(height: 16),
                const Text('Este enlace de demostración venció o no es válido.',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
                const SizedBox(height: 6),
                const Text('Pide un enlace nuevo.',
                    textAlign: TextAlign.center, style: TextStyle(color: Colors.grey)),
              ],
            ),
          ),
        ),
      );
    }

    // Fuerza tema claro en el contenido, sin importar el modo del sistema
    // del visitante — así se ve igual para todos.
    final content = Theme(
      data: AppTheme.light(),
      child: _view == _DemoView.cxc
          ? CuentasPorCobrarScreen(demoToken: widget.token)
          : ProductListScreen(demoToken: widget.token),
    );

    final isDesktop = MediaQuery.of(context).size.width >= 1100;

    return Scaffold(
      body: isDesktop
          ? Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _DemoSidebar(
                  companyName: _companyName,
                  view: _view,
                  onSelect: (v) => setState(() => _view = v),
                ),
                Expanded(child: content),
              ],
            )
          : Column(
              children: [
                Material(
                  color: const Color(0xFF191510),
                  child: SafeArea(
                    bottom: false,
                    child: Row(
                      children: [
                        Expanded(
                          child: _MobileTab(
                            label: 'Inventario',
                            icon: Icons.inventory_2_outlined,
                            active: _view == _DemoView.inventario,
                            onTap: () => setState(() => _view = _DemoView.inventario),
                          ),
                        ),
                        Expanded(
                          child: _MobileTab(
                            label: 'Cuentas x Cobrar',
                            icon: Icons.account_balance_wallet_outlined,
                            active: _view == _DemoView.cxc,
                            onTap: () => setState(() => _view = _DemoView.cxc),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                Expanded(child: content),
              ],
            ),
    );
  }
}

class _MobileTab extends StatelessWidget {
  const _MobileTab({required this.label, required this.icon, required this.active, required this.onTap});
  final String label;
  final IconData icon;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 12),
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: active ? const Color(0xFFF57C00) : Colors.transparent, width: 2)),
        ),
        child: Column(
          children: [
            Icon(icon, size: 18, color: active ? const Color(0xFFF57C00) : Colors.white54),
            const SizedBox(height: 2),
            Text(label,
                style: TextStyle(
                    fontSize: 11,
                    color: active ? const Color(0xFFF57C00) : Colors.white54,
                    fontWeight: active ? FontWeight.w700 : FontWeight.w500)),
          ],
        ),
      ),
    );
  }
}

/// Barra lateral con el mismo look que la del panel real: logo, nombre de
/// la empresa y la lista completa de módulos (para que se vea igual de
/// completa que la app), pero solo Inventario y Cuentas x Cobrar están
/// disponibles — el resto aparece atenuado, sin acción.
class _DemoSidebar extends StatelessWidget {
  const _DemoSidebar({required this.companyName, required this.view, required this.onSelect});
  final String companyName;
  final _DemoView view;
  final ValueChanged<_DemoView> onSelect;

  static const _otherModules = [
    (Icons.description_outlined, 'Cotización'),
    (Icons.credit_card_outlined, 'Cuentas x Pagar'),
    (Icons.undo_rounded, 'Devoluciones'),
    (Icons.receipt_long_outlined, 'Pedidos'),
    (Icons.point_of_sale_rounded, 'Venta'),
    (Icons.add_shopping_cart_rounded, 'Compra'),
    (Icons.history_rounded, 'Historial'),
    (Icons.local_shipping_outlined, 'Proveedores'),
    (Icons.people_outline_rounded, 'Clientes'),
    (Icons.insights_rounded, 'Reportes'),
    (Icons.savings_outlined, 'Flujo de Caja'),
    (Icons.badge_outlined, 'Vendedores'),
  ];

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 240,
      color: const Color(0xFF191510),
      padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(14)),
            child: const Icon(Icons.store_rounded, color: Colors.grey, size: 22),
          ),
          const SizedBox(height: 8),
          Text(companyName.isNotEmpty ? companyName : 'Inventario',
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 15)),
          const SizedBox(height: 10),
          const Divider(color: Colors.white24, height: 1),
          const SizedBox(height: 6),
          Expanded(
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _NavItem(
                    icon: Icons.inventory_2_outlined,
                    label: 'Inventario',
                    active: view == _DemoView.inventario,
                    onTap: () => onSelect(_DemoView.inventario),
                  ),
                  _NavItem(
                    icon: Icons.account_balance_wallet_outlined,
                    label: 'Cuentas x Cobrar',
                    active: view == _DemoView.cxc,
                    onTap: () => onSelect(_DemoView.cxc),
                  ),
                  for (final m in _otherModules)
                    _NavItem(icon: m.$1, label: m.$2, active: false, disabled: true, onTap: () {}),
                ],
              ),
            ),
          ),
          const Divider(color: Colors.white24, height: 1),
          const SizedBox(height: 6),
          const _NavItem(icon: Icons.settings_outlined, label: 'Configuración', active: false, disabled: true),
        ],
      ),
    );
  }
}

class _NavItem extends StatelessWidget {
  const _NavItem({required this.icon, required this.label, required this.active, this.disabled = false, this.onTap});
  final IconData icon;
  final String label;
  final bool active;
  final bool disabled;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final fg = active ? Colors.white : (disabled ? const Color(0xFF6B655C) : const Color(0xFFC9BFB2));
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: disabled ? null : onTap,
          borderRadius: BorderRadius.circular(9),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
            decoration: BoxDecoration(
              color: active ? const Color(0xFFF57C00) : null,
              borderRadius: BorderRadius.circular(9),
            ),
            child: Row(
              children: [
                Icon(icon, color: fg, size: 18),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: fg, fontSize: 13, fontWeight: active ? FontWeight.w700 : FontWeight.w500)),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
