import '../utils/app_visible.dart';
import '../widgets/method_icon.dart';
import '../widgets/admin_mode_switch.dart';
import '../widgets/cobranza_toast.dart';
import '../services/cobranza_watcher.dart';
import '../models/cobranza.dart';
import '../widgets/cobranza_badge.dart';
import '../widgets/devoluciones_sin_nc_badge.dart';
import '../widgets/success_banner.dart';
import 'dart:async';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/gestures.dart' show PointerDeviceKind, kMiddleMouseButton;
import 'package:flutter/services.dart' show HardwareKeyboard;
import 'package:flutter/material.dart';
import '../widgets/payment_accounts_sheet.dart';
import 'package:provider/provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show RealtimeChannel;
import 'package:intl/intl.dart';
import '../providers/currency_provider.dart';
import '../providers/inventory_provider.dart';
import '../services/auth_service.dart';
import '../theme/app_theme.dart';
import 'product_list_screen.dart';
import 'stock_movements_screen.dart';
import 'catalog_tab.dart';
import 'supplier_list_screen.dart';
import 'client_list_screen.dart';
import 'reports/reports_home_screen.dart';
import 'reports/sales_report_screen.dart';
import 'settings_screen.dart';
import 'reset_password_screen.dart' show openChangeMyPassword;
import 'sales_screen.dart';
import 'purchases_screen.dart';
import 'presupuestos_screen.dart';
import 'cuentas_por_cobrar_screen.dart';
import 'cuentas_por_pagar_screen.dart';
import 'devoluciones_screen.dart';
import 'price_adjust_screen.dart';
import 'price_list_print_screen.dart';
import 'inventory_adjustments_screen.dart';
import 'pedidos_screen.dart';
import 'petty_cash_screen.dart';
import 'accounting_screen.dart';
import 'seller_list_screen.dart';
import 'emails_screen.dart';
import 'aliados_comisiones_screen.dart';
import 'nomina_screen.dart';
import '../services/supabase_service.dart';
import '../widgets/ves_rate_schedule.dart';
import '../services/viewer_session.dart';
import '../services/dashboard_access.dart';
import '../utils/format_utils.dart';
import '../utils/context_menu_hook_web.dart' if (dart.library.io) '../utils/context_menu_hook_stub.dart' as ctx_hook;
import '../services/catalog_url_web.dart' if (dart.library.io) '../services/catalog_url_stub.dart' as catalog_url;
import '../utils/brand.dart';
import '../models/stock_movement_detail.dart';
import '../models/pedido.dart';
import 'submenu_screens.dart';
import 'package:shared_preferences/shared_preferences.dart';

part 'dashboard_mobile.dart';

/// Si la barra lateral de escritorio está recogida (solo íconos). Vive fuera
/// del árbol de widgets para que el estado sobreviva a la navegación entre
/// módulos (cada uno envuelve su propia instancia de la barra lateral).
final ValueNotifier<bool> _sidebarCollapsed = ValueNotifier<bool>(false);

/// Pedidos nuevos por revisar: se muestra como contador en "Pedidos" del menú lateral (también dentro de los módulos).
final ValueNotifier<int> _pendingPedidosN = ValueNotifier<int>(0);
/// Clientes creados por vendedores que Oficina aún no aprueba.
final ValueNotifier<int> _pendingClientsN = ValueNotifier<int>(0);

/// Submenú desplegado del menú lateral (módulo padre: cxc, pedidos, clientes, cajachica). Solo uno a la vez:
/// al abrir uno, los demás se recogen para que el menú no se alargue.
final ValueNotifier<String?> _navOpen = ValueNotifier<String?>(null);

const TextStyle _kTableHeaderStyle = TextStyle(
  fontSize: 10.5,
  fontWeight: FontWeight.w700,
  color: Color(0xFF8A8880),
  letterSpacing: 0.3,
);

/// Navega a un módulo de la app. En pantallas de escritorio, envuelve el
/// destino en [_DesktopScreenShell] para que la barra lateral se mantenga
/// visible también dentro de cada módulo (no solo en el panel principal).
/// Nombres cortos de cada módulo, para armar el título de la pestaña del
/// navegador (ej: "Diservenca - Pedidos").
const Map<String, String> _moduleTitles = {
  'productos': 'Inventario',
  'ajustes_inventario': 'Ajustes de inventario',
  'cotizaciones': 'Cotizaciones',
  'cxc': 'Cuentas por Cobrar',
  'cobranza': 'Cobranza',
  'rutas': 'Rutas',
  'almacenes': 'Almacenes',
  'camiones': 'Camiones',
  'despachadores': 'Despachadores',
  'credito': 'Reglas de crédito',
  'bancos': 'Bancos',
  'cxp': 'Cuentas por Pagar',
  'devoluciones': 'Devoluciones',
  'pedidos': 'Pedidos',
  'ventas': 'Ventas',
  'precios': 'Ajuste de precios',
  'lista_precios': 'Lista de precios',
  'compras': 'Compras',
  'compras_locales': 'Compras nacionales',
  'compras_importaciones': 'Importaciones',
  'compras_historial': 'Historial de compras',
  'movimientos': 'Historial',
  'proveedores': 'Proveedores',
  'clientes': 'Clientes',
  'reportes': 'Reportes',
  'config': 'Configuración',
  'cajachica': 'Flujo de Caja',
  'contabilidad': 'Contabilidad',
  'vendedores': 'Vendedores',
  'comisiones': 'Aliados comerciales',
  'nomina': 'Nómina',
  'correos': 'Correos',
};

/// Título de pestaña "Empresa - Módulo" (o solo "Empresa"/"Inventario" en
/// el panel principal).
void _syncPageTitle(BuildContext context, {String? moduleKey}) {
  final cp = Provider.of<CurrencyProvider>(context, listen: false);
  final company = cp.companyName.isNotEmpty ? cp.companyName : 'Inventario';
  final moduleLabel = moduleKey != null ? _moduleTitles[moduleKey] : null;
  catalog_url.setPageTitle(moduleLabel != null ? '$company - $moduleLabel' : company);
}

void navigateToModule(BuildContext context, Widget screen, String moduleKey,
    {VoidCallback? onReturn}) {
  if (ViewerSession.active) {
    // Cuenta de solo lectura: solo Inventario y Cuentas x Cobrar tienen
    // datos (los de la empresa vista); el resto de módulos no aplica.
    if (moduleKey == 'productos') {
      screen = const ProductListScreen(viewerMode: true);
    } else if (moduleKey == 'cxc') {
      screen = const CuentasPorCobrarScreen(viewerMode: true);
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Este módulo no está disponible en el acceso de solo lectura.')),
      );
      return;
    }
  }
  catalog_url.setModuleHash(moduleKey);
  _syncPageTitle(context, moduleKey: moduleKey);
  // El ancho se evalúa dentro de _ResponsiveModuleShell (no aquí) para que
  // reaccione si la ventana se redimensiona después de haber navegado, en
  // vez de quedar fija con el ancho que había al momento de tocar el menú.
  final target = _ResponsiveModuleShell(activeKey: moduleKey, child: screen);
  Navigator.push(
    context,
    PageRouteBuilder(
      pageBuilder: (context, animation, secondaryAnimation) => target,
      transitionsBuilder: (context, animation, secondaryAnimation, child) {
        return FadeTransition(
          opacity: animation,
          child: SlideTransition(
            position: Tween<Offset>(
              begin: const Offset(0.03, 0),
              end: Offset.zero,
            ).animate(CurvedAnimation(parent: animation, curve: Curves.easeOutCubic)),
            child: child,
          ),
        );
      },
      transitionDuration: const Duration(milliseconds: 300),
    ),
  ).then((_) {
    catalog_url.clearModuleHash();
    if (context.mounted) _syncPageTitle(context);
    onReturn?.call();
  });
}

/// Lista de módulos de la app, compartida entre la cuadrícula de "Acciones
/// Rápidas" del panel principal y la barra lateral de escritorio (tanto la
/// del panel como la que envuelve a cada módulo individual).
List<_QuickAction> _dashboardModuleActions(
  BuildContext context, {
  int pendingPedidos = 0,
  VoidCallback? onOpenPedidos,
}) {
  final colorScheme = Theme.of(context).colorScheme;
  return _allDashboardActions(context, colorScheme, pendingPedidos, onOpenPedidos)
      .where((a) => a.moduleKey == null || DashboardAccess.allows(a.moduleKey!))
      .toList();
}

List<_QuickAction> _allDashboardActions(BuildContext context, ColorScheme colorScheme,
    int pendingPedidos, VoidCallback? onOpenPedidos) {
  return [
    _QuickAction(
      icon: Icons.inventory_2_outlined,
      label: 'Inventario',
      color: const Color(0xFF5C6BC0),
      moduleKey: 'productos',
      onTap: () => navigateToModule(context, const ProductListScreen(), 'productos'),
    ),
    _QuickAction(
      icon: Icons.description_outlined,
      label: 'Cotizaciones',
      color: const Color(0xFF0277BD),
      moduleKey: 'cotizaciones',
      sub: true,
      onTap: () => navigateToModule(context, const PresupuestosScreen(), 'cotizaciones'),
    ),
    _QuickAction(
      icon: Icons.account_balance_wallet_outlined,
      label: 'Cuentas x Cobrar',
      color: const Color(0xFFF57C00),
      moduleKey: 'cxc',
      onTap: () => navigateToModule(context, const CuentasPorCobrarScreen(), 'cxc'),
    ),
    _QuickAction(
      icon: Icons.credit_card_outlined,
      label: 'Cuentas x Pagar',
      color: const Color(0xFF1565C0),
      moduleKey: 'cxp',
      onTap: () => navigateToModule(context, const CuentasPorPagarScreen(), 'cxp'),
    ),
    _QuickAction(
      icon: Icons.undo_rounded,
      label: 'Devoluciones',
      color: const Color(0xFFD32F2F),
      moduleKey: 'devoluciones',
      sub: true,
      onTap: () => navigateToModule(context, const DevolucionesScreen(), 'devoluciones'),
    ),
    _QuickAction(
      icon: Icons.receipt_long_outlined,
      label: 'Pedidos',
      color: const Color(0xFF7B1FA2),
      moduleKey: 'pedidos',
      onTap: () async {
        navigateToModule(context, const PedidosScreen(), 'pedidos');
        if (onOpenPedidos != null) {
          await Future.delayed(const Duration(milliseconds: 300));
          onOpenPedidos();
        }
      },
      badge: pendingPedidos,
    ),
    _QuickAction(
      icon: Icons.point_of_sale_rounded,
      label: 'Ventas',
      color: colorScheme.tertiary,
      moduleKey: 'ventas',
      onTap: () => navigateToModule(context, const SalesScreen(), 'ventas'),
    ),
    _QuickAction(
      icon: Icons.add_shopping_cart_rounded,
      label: 'Compras',
      color: colorScheme.primary,
      moduleKey: 'compras',
      onTap: () => navigateToModule(context, const PurchasesScreen(), 'compras'),
    ),
    _QuickAction(
      icon: Icons.local_shipping_outlined,
      label: 'Proveedores',
      color: const Color(0xFF7E57C2),
      moduleKey: 'proveedores',
      onTap: () => navigateToModule(context, const SupplierListScreen(), 'proveedores'),
    ),
    _QuickAction(
      icon: Icons.people_outline_rounded,
      label: 'Clientes',
      color: const Color(0xFF26A69A),
      moduleKey: 'clientes',
      badge: _pendingClientsN.value,
      onTap: () => navigateToModule(context, const ClientListScreen(), 'clientes'),
    ),
    _QuickAction(
      icon: Icons.insights_rounded,
      label: 'Reportes',
      color: const Color(0xFFFF8F00),
      moduleKey: 'reportes',
      onTap: () => navigateToModule(context, const ReportsHomeScreen(), 'reportes'),
    ),
    _QuickAction(
      icon: Icons.savings_outlined,
      label: 'Flujo de Caja',
      color: const Color(0xFF2E7D32),
      moduleKey: 'cajachica',
      onTap: () => navigateToModule(context, const PettyCashScreen(), 'cajachica'),
    ),
    _QuickAction(
      icon: Icons.balance_rounded,
      label: 'Contabilidad',
      color: const Color(0xFF455A64),
      moduleKey: 'contabilidad',
      onTap: () => navigateToModule(context, const AccountingScreen(), 'contabilidad'),
    ),
    _QuickAction(
      icon: Icons.alt_route_rounded,
      label: 'Rutas',
      color: const Color(0xFF00897B),
      moduleKey: 'rutas',
      sub: true,
      onTap: () => navigateToModule(context, const RutasScreen(), 'rutas'),
    ),
    _QuickAction(
      icon: Icons.local_shipping_outlined,
      label: 'Camiones',
      color: const Color(0xFF8D6E63),
      moduleKey: 'camiones',
      sub: true,
      onTap: () => navigateToModule(context, const CamionesScreen(), 'camiones'),
    ),
    _QuickAction(
      icon: Icons.badge_outlined,
      label: 'Despachadores',
      color: const Color(0xFF00796B),
      moduleKey: 'despachadores',
      sub: true,
      onTap: () => navigateToModule(context, const DespachadoresScreen(), 'despachadores'),
    ),
    _QuickAction(
      icon: Icons.warehouse_outlined,
      label: 'Almacenes',
      color: const Color(0xFF546E7A),
      moduleKey: 'almacenes',
      sub: true,
      onTap: () => navigateToModule(context, const AlmacenesScreen(), 'almacenes'),
    ),
    _QuickAction(
      icon: Icons.rule_rounded,
      label: 'Reglas de crédito',
      color: const Color(0xFF5E35B1),
      moduleKey: 'credito',
      sub: true,
      onTap: () => navigateToModule(context, const ReglasCreditoScreen(), 'credito'),
    ),
    _QuickAction(
      icon: Icons.account_balance_rounded,
      label: 'Bancos',
      color: const Color(0xFF1565C0),
      moduleKey: 'bancos',
      sub: true,
      onTap: () => navigateToModule(context, const PettyCashScreen(initialBank: true), 'bancos'),
    ),
    _QuickAction(
      icon: Icons.badge_outlined,
      label: 'Vendedores',
      color: const Color(0xFF6D4C41),
      moduleKey: 'vendedores',
      sub: true, // ahora vive dentro de Pedidos
      onTap: () => navigateToModule(context, const SellerListScreen(), 'vendedores'),
    ),
    _QuickAction(
      icon: Icons.groups_2_outlined,
      label: 'Nómina',
      color: const Color(0xFF00695C),
      moduleKey: 'nomina',
      onTap: () => navigateToModule(context, const NominaScreen(), 'nomina'),
    ),
    _QuickAction(
      icon: Icons.handshake_outlined,
      label: 'Aliados comerciales',
      color: const Color(0xFF2E7D32),
      moduleKey: 'comisiones',
      onTap: () => navigateToModule(context, const AliadosComisionesScreen(), 'comisiones'),
    ),
    _QuickAction(
      icon: Icons.mark_email_unread_outlined,
      label: 'Correos',
      color: const Color(0xFFE65100),
      moduleKey: 'correos',
      onTap: () => navigateToModule(context, const EmailsScreen(), 'correos'),
    ),
  ];
}

Future<void> _confirmLogoutDialog(BuildContext context) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) {
      final cs = Theme.of(ctx).colorScheme;
      return AlertDialog(
        backgroundColor: cs.surface,
        title: Row(children: [
          Icon(Icons.logout_rounded, color: cs.onSurface, size: 22),
          const SizedBox(width: 10),
          Text('Cerrar sesión', style: TextStyle(color: cs.onSurface)),
        ]),
        content: Text('¿Seguro que deseas cerrar sesión?',
            style: TextStyle(color: cs.onSurfaceVariant)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              style: TextButton.styleFrom(foregroundColor: cs.onSurfaceVariant),
              child: const Text('Cancelar')),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(
                backgroundColor: cs.errorContainer,
                foregroundColor: cs.onErrorContainer),
            child: const Text('Cerrar sesión'),
          ),
        ],
      );
    },
  );
  if (confirmed == true && context.mounted) {
    await AuthService.signOut();
  }
}

/// Contenido de la barra lateral de escritorio: logo grande en su propia
/// línea, nombre y RIF de la empresa, el menú de módulos, y abajo el
/// usuario con la sesión activa junto a "Cerrar sesión".
class _SidebarContent extends StatelessWidget {
  final String? activeKey;
  const _SidebarContent({this.activeKey});

  @override
  Widget build(BuildContext context) {
    final cp = Provider.of<CurrencyProvider>(context, listen: true);
    final title = cp.companyName.isNotEmpty ? cp.companyName : 'Inventario';
    final activeColor = cp.accentColor ?? const Color(0xFFE96B10);

    return ListenableBuilder(
      listenable: Listenable.merge([_pendingPedidosN, _pendingClientsN]),
      builder: (context, _) {
    final pend = _pendingPedidosN.value;
    final actions = _dashboardModuleActions(context, pendingPedidos: pend);
    return ValueListenableBuilder<bool>(
      valueListenable: _sidebarCollapsed,
      builder: (context, collapsed, _) {
        final width = collapsed ? 76.0 : 240.0;
        return Stack(
          clipBehavior: Clip.none,
          children: [
            AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          width: width,
          decoration: const BoxDecoration(color: Colors.white, border: Border(right: BorderSide(color: Color(0xFFEEEEEA)))),
          padding: EdgeInsets.symmetric(vertical: 16, horizontal: collapsed ? 10 : 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Material(
                color: Colors.transparent,
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: () => Navigator.of(context).popUntil((route) => route.isFirst),
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: Column(
                      children: [
                        if (isDiservenca(cp.companyName))
                          // Diservenca: logo original (D naranja y letras negras), sin recuadro ni nombre;
                          // con la barra recogida solo se ve la "D".
                          collapsed
                              ? Image.asset('assets/diservenca_logo.png', width: 40, height: 40, fit: BoxFit.cover, alignment: Alignment.centerLeft)
                              : Image.asset('assets/diservenca_logo.png', width: 190, fit: BoxFit.contain)
                        else
                        Container(
                          width: 44,
                          height: 44,
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: cp.companyLogoUrl != null
                              ? ClipRRect(
                                  borderRadius: BorderRadius.circular(13),
                                  child: Image.network(
                                    cp.companyLogoUrl!,
                                    fit: BoxFit.contain,
                                    errorBuilder: (_, __, ___) => const Icon(
                                        Icons.store_rounded, color: Colors.grey, size: 22),
                                  ),
                                )
                              : const Icon(Icons.store_rounded, color: Colors.grey, size: 22),
                        ),
                        if (!collapsed) ...[
                          const SizedBox(height: 8),
                          if (!isDiservenca(cp.companyName))
                          Text(
                            title,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                                color: Color(0xFF262626), fontWeight: FontWeight.w800, fontSize: 15),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          if (cp.companyRif.isNotEmpty) ...[
                            const SizedBox(height: 2),
                            Text(
                              cp.companyRif,
                              textAlign: TextAlign.center,
                              style: const TextStyle(color: Color(0xFF8A8A85), fontSize: 11),
                            ),
                          ],
                        ],
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              const Divider(color: Color(0xFFE9E9E4), height: 1),
              const SizedBox(height: 6),
              Expanded(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _DesktopNavItem(
                        collapsed: collapsed,
                        active: activeKey == null,
                        activeColor: activeColor,
                        action: _QuickAction(
                          icon: Icons.home_rounded,
                          label: 'Inicio',
                          color: Colors.white,
                          onTap: () => Navigator.of(context)
                              .popUntil((route) => route.isFirst),
                        ),
                      ),
                      ...actions.where((a) => !a.sub).map((a) => _navChildren(a.moduleKey).isNotEmpty && !ViewerSession.active
                          ? _NavGroup(action: a, activeKey: activeKey, activeColor: activeColor, collapsed: collapsed)
                          : _DesktopNavItem(
                              action: a,
                              active: a.moduleKey == activeKey,
                              activeColor: activeColor,
                              collapsed: collapsed)),
                    ],
                  ),
                ),
              ),
              const Divider(color: Color(0xFFE9E9E4), height: 1),
              const SizedBox(height: 6),
              if (DashboardAccess.allows('config')) ...[
                _DesktopNavItem(
                  collapsed: collapsed,
                  action: _QuickAction(
                    icon: Icons.settings_outlined,
                    label: 'Configuración',
                    color: Colors.white,
                    onTap: () => navigateToModule(context, const SettingsScreen(), 'config'),
                  ),
                ),
                const SizedBox(height: 6),
              ],
              AdminModeTile(dark: true, collapsed: collapsed),
              _AccountMenu(
                displayName: cp.displayName,
                collapsed: collapsed,
                onLogout: () => _confirmLogoutDialog(context),
              ),
            ],
          ),
            ),
            // Botón para recoger/expandir el menú: flota sobre el borde
            // derecho de la barra lateral en vez de ocupar una fila propia,
            // para no restarle espacio vertical a la lista de módulos.
            Positioned(
              top: 66,
              right: 4, // dentro de la barra: lo que sobresale del borde no recibe el toque
              child: Material(
                color: Colors.white,
                shape: const CircleBorder(side: BorderSide(color: Color(0xFFE0E0DB))),
                elevation: 2,
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: () => _sidebarCollapsed.value = !collapsed,
                  child: Tooltip(
                    message: collapsed ? 'Expandir menú' : 'Recoger menú',
                    child: SizedBox(
                      width: 30,
                      height: 30,
                      child: Icon(
                        collapsed ? Icons.chevron_right_rounded : Icons.chevron_left_rounded,
                        color: const Color(0xFFF2600C),
                        size: 22,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
      },
    );
  }
}

/// Fila compacta de cuenta (avatar + nombre + botón de salida, siempre
/// visible y a un solo clic, sin menú intermedio) — reemplaza los dos
/// bloques que antes ocupaban su propia fila fija al fondo de la barra
/// lateral.
class _AccountMenu extends StatelessWidget {
  final String displayName;
  final bool collapsed;
  final VoidCallback onLogout;

  const _AccountMenu({
    required this.displayName,
    required this.collapsed,
    required this.onLogout,
  });

  @override
  Widget build(BuildContext context) {
    final initial = displayName.isNotEmpty ? displayName[0].toUpperCase() : '?';
    final avatar = CircleAvatar(
      radius: 12,
      backgroundColor: const Color(0xFFFFE9DA),
      child: Text(initial,
          style: const TextStyle(
              color: Color(0xFFB34A00), fontSize: 11, fontWeight: FontWeight.w700)),
    );
    final passwordButton = Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: () => openChangeMyPassword(context),
        child: const Padding(
          padding: EdgeInsets.all(4),
          child: Icon(Icons.key_rounded, size: 15, color: Color(0xFF6B6B66)),
        ),
      ),
    );
    final logoutButton = Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onLogout,
        child: const Padding(
          padding: EdgeInsets.all(4),
          child: Icon(Icons.logout_rounded, size: 15, color: Color(0xFF6B6B66)),
        ),
      ),
    );

    return Padding(
      padding: EdgeInsets.symmetric(horizontal: collapsed ? 0 : 6, vertical: 2),
      child: collapsed
          ? Column(
              children: [
                avatar,
                const SizedBox(height: 4),
                Tooltip(message: 'Cambiar mi contraseña', child: passwordButton),
                Tooltip(message: 'Cerrar sesión', child: logoutButton),
              ],
            )
          : Row(
              children: [
                avatar,
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    displayName.isNotEmpty ? displayName : 'Cuenta',
                    style: const TextStyle(
                        color: Color(0xFF3A3A38), fontSize: 12, fontWeight: FontWeight.w600),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                Tooltip(message: 'Cambiar mi contraseña', child: passwordButton),
                Tooltip(message: 'Cerrar sesión', child: logoutButton),
              ],
            ),
    );
  }
}

/// Envuelve una pantalla de módulo con la barra lateral de escritorio, para
/// que se mantenga visible al navegar fuera del panel principal.
/// Decide en cada build (no solo al navegar) si un módulo debe verse con
/// la barra lateral de escritorio o solo, para que si la ventana se
/// redimensiona mientras ya se está dentro del módulo, cambie de layout
/// en el momento en vez de quedar con el que tenía al entrar.
class _ResponsiveModuleShell extends StatelessWidget {
  final String activeKey;
  final Widget child;
  const _ResponsiveModuleShell({required this.activeKey, required this.child});

  @override
  Widget build(BuildContext context) {
    final isDesktop = MediaQuery.of(context).size.width >=
        _DashboardScreenState._kDesktopBreakpoint;
    return isDesktop
        ? _DesktopScreenShell(activeKey: activeKey, child: child)
        : child;
  }
}

class _DesktopScreenShell extends StatelessWidget {
  final String activeKey;
  final Widget child;
  const _DesktopScreenShell({required this.activeKey, required this.child});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _SidebarContent(activeKey: activeKey),
          Expanded(child: child),
        ],
      ),
    );
  }
}

class DashboardScreen extends StatefulWidget {
  const DashboardScreen({super.key});

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen>
    with SingleTickerProviderStateMixin {
  late AnimationController _animController;
  late Animation<double> _fadeAnimation;
  late Animation<Offset> _slideAnimation;
  int _pendingPedidos = 0;
  int _cobPorConfirmar = 0; // pagos esperando a Oficina
  int _cobEnTransito = 0; // efectivo de vendedores en camino
  List<String>? _favKeys; // accesos rápidos elegidos (celular)
  List<String> _attnHidden = const []; // avisos de "Requiere tu atención" que la persona quitó (celular)
  double _totalPorCobrar = 0;
  double _totalPorPagar = 0;
  int _cuentasVencidas = 0;
  Map<String, double> _pettyCashBalances = const {'USD': 0.0, 'COP': 0.0};
  List<Pedido> _recentPedidos = [];
  List<Pedido> _allPedidos = [];
  RealtimeChannel? _pedidosChannel;
  Set<int>? _knownPedidoIds;
  Set<int>? _knownPrepChangeIds; // pedidos "preparado" con cambios de Almacén ya avisados
  Set<int>? _knownPendingClients;
  int? _highlightPedidoId;
  OverlayEntry? _toastEntry;
  CobranzaRates? _rates; // tasa Binance (Bs por USDT) y tasa de pesos de la empresa, las mismas que se editan en Configuración
  Timer? _ratesPoll;
  Timer? _pedidosPoll; // respaldo: si la conexión en vivo se cae, igual se detectan los pedidos nuevos
  Timer? _toastTimer;
  StreamSubscription<List<CobranzaPago>>? _cobSub; // avisos de pagos nuevos
  StreamSubscription<int>? _verifSub; // avisos de verificaciones de Zelle recibidas
  bool _cobWatching = false;

  // Se captura de forma síncrona en initState (antes de que Flutter tenga
  // oportunidad de limpiar la URL a "/"), igual que se hace para el enlace
  // del catálogo público — así sobrevive aunque el navegador ya haya
  // sobrescrito location.hash para cuando corre el postFrameCallback.
  String? _restoreModuleKey;

  @override
  void initState() {
    super.initState();
    _restoreModuleKey = catalog_url.getModuleKey();
    // pagos que esperan confirmación: aviso emergente cuando llega uno nuevo
    if (!ViewerSession.active && DashboardAccess.allows('cxc')) {
      _cobWatching = true;
      CobranzaWatcher.start();
      _cobSub = CobranzaWatcher.events.listen(_onNewCobranzas);
      _verifSub = CobranzaWatcher.verifications.listen(_onNewVerification);
      CobranzaWatcher.tick.addListener(_loadCobCounts);
    }
    _animController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 800),
    );
    _fadeAnimation = CurvedAnimation(
      parent: _animController,
      curve: Curves.easeOut,
    );
    _slideAnimation = Tween<Offset>(
      begin: const Offset(0, 0.05),
      end: Offset.zero,
    ).animate(CurvedAnimation(
      parent: _animController,
      curve: Curves.easeOutCubic,
    ));

    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ip = Provider.of<InventoryProvider>(context, listen: false);
      // Los productos ya se piden al iniciar sesión: no se vuelven a bajar si están en camino o cargados.
      if (!ip.isLoading && ip.products.isEmpty) ip.loadProducts();
      // Limitado a los últimos 6 meses: es la pantalla que más gente abre (el inicio), y traer todo
      // el historial sin límite de fecha es, de lejos, la consulta más pesada de la app.
      ip.loadStockMovements(fromDate: DateTime.now().subtract(const Duration(days: 180)));
      _animController.forward();
      _loadPendingPedidos();
      _loadRecentPedidos();
      _subscribeToPedidos();
      _pedidosPoll = Timer.periodic(const Duration(seconds: 30), (_) {
        if (mounted && appIsVisible()) {
          _loadRecentPedidos();
          _loadPendingClients();
        }
      });
      _loadRates();
      _ratesPoll = Timer.periodic(const Duration(minutes: 5), (_) {
        if (mounted && appIsVisible()) _loadRates();
      });
      _loadTotalPorCobrar();
      _loadTotalPorPagar();
      _loadCuentasVencidas();
      _loadPettyCashBalances();
      _loadCobCounts();
      _loadPendingClients();
      _loadFavs();
      _loadAttn();
      _restoreModuleFromUrl();
    });
  }

  /// Mapa de módulos alcanzables desde el dashboard, para poder volver al
  /// mismo módulo si el usuario recarga la página estando adentro (web).
  Map<String, Widget Function()> get _moduleScreens => {
        'productos': () => const ProductListScreen(),
        'ajustes_inventario': () => const InventoryAdjustmentsScreen(),
        'cotizaciones': () => const PresupuestosScreen(),
        'cxc': () => const CuentasPorCobrarScreen(),
        'cobranza': () => const PettyCashScreen(initialBank: true, openPorConfirmar: true),
        'rutas': () => const RutasScreen(),
        'almacenes': () => const AlmacenesScreen(),
        'camiones': () => const CamionesScreen(),
        'despachadores': () => const DespachadoresScreen(),
        'credito': () => const ReglasCreditoScreen(),
        'bancos': () => const PettyCashScreen(initialBank: true),
        'cxp': () => const CuentasPorPagarScreen(),
        'devoluciones': () => const DevolucionesScreen(),
        'pedidos': () => const PedidosScreen(),
        'ventas': () => const SalesScreen(),
        'compras': () => const PurchasesScreen(),
        'compras_locales': () => const PurchasesScreen(),
        'compras_importaciones': () => const PurchasesScreen(initialTab: 1),
        'compras_historial': () => const PurchasesScreen(initialTab: 2),
        'movimientos': () => const ProductListScreen(),
        'proveedores': () => const SupplierListScreen(),
        'clientes': () => const ClientListScreen(),
        'reportes': () => const ReportsHomeScreen(),
        'config': () => const SettingsScreen(),
        'cajachica': () => const PettyCashScreen(),
        'contabilidad': () => const AccountingScreen(),
        'vendedores': () => const SellerListScreen(),
        'correos': () => const EmailsScreen(),
        'comisiones': () => const AliadosComisionesScreen(),
        'nomina': () => const NominaScreen(),
      };

  void _restoreModuleFromUrl() {
    final key = _restoreModuleKey;
    if (key == null) return;
    final builder = _moduleScreens[key];
    if (builder == null) return;
    _navigateTo(context, builder(), moduleKey: key);
  }

  // Identidad de marca por cuenta (opt-in). Por defecto todos usan el
  // degradado azul de la app; Diservenca usa su naranja de marca (logo).
  static const _diservencaGradient = LinearGradient(
    colors: [Color(0xFFF0894A), Color(0xFFC4560A)],
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
  );

  LinearGradient get _brandGradient {
    final cp = Provider.of<CurrencyProvider>(context, listen: true);
    // si se eligió un color en Apariencia, todo el panel lo sigue; si no, el naranja de marca (Diservenca) o el azul de la app
    final accent = cp.accentColor;
    if (accent != null) return _gradientOf(accent);
    return isDiservenca(cp.companyName) ? _diservencaGradient : AppTheme.primaryGradient;
  }

  /// Degradado del color elegido: un poco más claro arriba a la izquierda y más oscuro abajo a la derecha.
  static LinearGradient _gradientOf(Color c) {
    final hsl = HSLColor.fromColor(c);
    return LinearGradient(
      colors: [hsl.withLightness((hsl.lightness + 0.08).clamp(0.0, 0.85)).toColor(), hsl.withLightness((hsl.lightness - 0.1).clamp(0.12, 1.0)).toColor()],
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
    );
  }

  /// Tarjeta oscura del mismo tono que el color elegido (o el marrón de marca si no hay color).
  LinearGradient get _darkAccentGradient {
    final accent = Provider.of<CurrencyProvider>(context, listen: true).accentColor;
    if (accent == null) {
      return const LinearGradient(colors: [Color(0xFF993C1D), Color(0xFF712B13)], begin: Alignment.topLeft, end: Alignment.bottomRight);
    }
    final hsl = HSLColor.fromColor(accent);
    return LinearGradient(
      colors: [hsl.withLightness(0.3).toColor(), hsl.withLightness(0.2).toColor()],
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
    );
  }

  /// El contador de pendientes sale de la misma consulta que "Últimos pedidos"
  /// (_loadRecentPedidos): antes se descargaba toda la lista dos veces.
  Future<void> _loadPendingPedidos() async {}

  /// Clientes nuevos de vendedores: se vuelven a pedir cada 30 s; si llega uno nuevo, aviso emergente.
  Future<void> _loadPendingClients() async {
    if (ViewerSession.active || !DashboardAccess.allows('clientes')) return;
    try {
      final ip = Provider.of<InventoryProvider>(context, listen: false);
      await ip.refreshClients();
      final pend = ip.clients.where((c) => c.isPending).toList();
      final ids = {for (final c in pend) if (c.id != null) c.id!};
      final known = _knownPendingClients;
      _knownPendingClients = ids;
      if (!mounted) return;
      _pendingClientsN.value = pend.length;
      if (known == null) return;
      final fresh = pend.where((c) => c.id != null && !known.contains(c.id)).toList();
      if (fresh.isEmpty) return;
      showSuccessBanner(
        context,
        text: fresh.length == 1 ? 'Cliente nuevo por aprobar: ${fresh.first.name}' : '${fresh.length} clientes nuevos por aprobar',
        actionLabel: 'Ver',
        duration: const Duration(seconds: 8),
        onAction: () => _navigateTo(context, const ClientListScreen(), moduleKey: 'clientes'),
      );
    } catch (_) {}
  }

  String get _favPrefsKey => 'home_favs_${SupabaseService.currentUserId ?? ''}';

  void _setFavs(List<String> keys) => setState(() => _favKeys = keys);

  String get _attnPrefsKey => 'home_attn_hidden_${SupabaseService.currentUserId ?? ''}';

  Future<void> _loadAttn() async {
    try {
      final p = await SharedPreferences.getInstance();
      final l = p.getStringList(_attnPrefsKey);
      if (mounted && l != null) setState(() => _attnHidden = l);
    } catch (_) {}
  }

  Future<void> _loadFavs() async {
    try {
      final p = await SharedPreferences.getInstance();
      final l = p.getStringList(_favPrefsKey);
      if (mounted && l != null) setState(() => _favKeys = l);
    } catch (_) {}
  }

  Future<void> _loadCobCounts() async {
    if (ViewerSession.active || !DashboardAccess.allows('cxc')) return;
    try {
      final c = await SupabaseService.getCobranzaPendingCount();
      if (mounted) {
        setState(() {
          _cobPorConfirmar = c.porConfirmar;
          _cobEnTransito = c.enTransito;
        });
      }
    } catch (_) {}
  }

  Future<void> _loadRecentPedidos() async {
    try {
      if (SupabaseService.currentUserId == null) return;
      // Esta pantalla solo necesita el pedido (cliente, vendedor, total, estado) -- nunca
      // el detalle de productos -- así que se evita traer pedido_items de cada uno: esta
      // consulta se repite cada 30 s y en cada cambio en vivo, es la que más se llama de la app.
      final pedidos = await SupabaseService.getPedidos(withItems: false);
      pedidos.sort((a, b) => b.createdAt.compareTo(a.createdAt));
      if (mounted) {
        final known = _knownPedidoIds;
        final ids = pedidos.where((p) => p.id != null).map((p) => p.id!).toSet();
        // Pedidos pendientes que no estaban en la carga anterior = nuevos.
        // (En la primera carga solo se registran, sin avisar.)
        final fresh = known == null
            ? <Pedido>[]
            : pedidos.where((p) => p.id != null && !known.contains(p.id) && p.status == 'nuevo').toList();
        _knownPedidoIds = ids;
        // Almacén dejó "preparado" un pedido con menos de lo pedido: Oficina recibe un aviso para revisarlo y facturar
        final prepIds = pedidos.where((p) => p.id != null && p.status == 'preparado' && p.prepChanges).map((p) => p.id!).toSet();
        final knownPrep = _knownPrepChangeIds;
        _knownPrepChangeIds = prepIds;
        final freshPrep = knownPrep == null ? <Pedido>[] : pedidos.where((p) => p.id != null && prepIds.contains(p.id) && !knownPrep.contains(p.id)).toList();
        setState(() {
          _pendingPedidos = pedidos.where((p) => p.status == 'nuevo').length;
          _pendingPedidosN.value = _pendingPedidos;
          _allPedidos = pedidos;
          _recentPedidos = pedidos.take(5).toList();
          if (fresh.isNotEmpty) _highlightPedidoId = fresh.first.id;
        });
        if (fresh.isNotEmpty) {
          var shown = fresh.first;
          // El vendedor del pedido lo asigna el catálogo un instante después
          // de crearlo: si aún no está, se espera un momento y se relee para
          // que el aviso ya lo muestre.
          if (shown.sellerName == null) {
            await Future.delayed(const Duration(milliseconds: 2500));
            try {
              final again = await SupabaseService.getPedidos(withItems: false);
              final match = again.where((x) => x.id == shown.id);
              if (match.isNotEmpty) shown = match.first;
            } catch (_) {}
          }
          if (mounted) _showNewOrderToast(shown, fresh.length);
        }
        if (freshPrep.isNotEmpty && mounted) {
          final f = freshPrep.first;
          _showNewOrderToast(
            f,
            freshPrep.length,
            title: freshPrep.length > 1 ? '⚠️ ${freshPrep.length} pedidos con cambios' : '⚠️ Hubo cambios en el pedido',
            detail: freshPrep.length > 1
                ? 'Almacén preparó menos de lo pedido. Revísalos antes de facturar.'
                : '#${(f.id ?? 0).toString().padLeft(4, '0')} · ${f.clientName ?? 'Sin cliente'}\nAlmacén preparó menos de lo pedido: revísalo y factúralo.',
          );
        }
      }
    } catch (_) {}
  }

  /// Aviso de "pago recibido" (igual al de pedidos nuevos); si el de pedidos está visible, queda debajo.
  void _onNewVerification(int n) {
    if (!mounted) return;
    final cp = Provider.of<CurrencyProvider>(context, listen: false);
    CobranzaToast.showText(
      context,
      title: '📋 ¡Verificación de Zelle recibida!',
      detail: n > 1 ? '$n verificaciones esperan que les des entrada.' : 'La persona terminó de verificar los pagos Zelle. Dale entrada para acreditarlos.',
      buttonLabel: 'Revisar y dar entrada',
      accent: cp.accentColor ?? const Color(0xFFC4560A),
      topOffset: _toastEntry != null ? 118 : 16,
      onOpen: () => navigateToModule(context, const PettyCashScreen(initialBank: true, openPorConfirmar: true), 'bancos'),
    );
  }

  void _onNewCobranzas(List<CobranzaPago> news) {
    if (!mounted) return;
    final cp = Provider.of<CurrencyProvider>(context, listen: false);
    // el efectivo en tránsito se recibe en Caja; los demás pagos (Zelle, Bs…) se confirman en Bancos
    final allCash = news.every((p) => p.method == 'efectivo');
    CobranzaToast.show(
      context,
      news,
      accent: cp.accentColor ?? const Color(0xFFC4560A),
      topOffset: _toastEntry != null ? 118 : 16,
      buttonLabel: allCash ? 'Ver efectivo en Caja' : 'Ver cobranza',
      onOpen: () => allCash
          ? navigateToModule(context, const PettyCashScreen(), 'cajachica')
          : navigateToModule(context, const PettyCashScreen(initialBank: true, openPorConfirmar: true), 'bancos'),
    );
  }

  void _dismissToast() {
    _toastTimer?.cancel();
    _toastEntry?.remove();
    _toastEntry = null;
    if (mounted && _highlightPedidoId != null) {
      setState(() => _highlightPedidoId = null);
    }
  }

  /// Aviso emergente arriba a la derecha cuando llega un pedido nuevo; se va
  /// solo a los 8 segundos. La fila nueva queda resaltada en la tabla.
  void _showNewOrderToast(Pedido p, int count, {String? title, String? detail}) {
    _toastTimer?.cancel();
    _toastEntry?.remove();
    final cp = Provider.of<CurrencyProvider>(context, listen: false);
    final accent = cp.accentColor ?? const Color(0xFFC4560A);
    final num = (p.id ?? 0).toString().padLeft(4, '0');
    final entry = OverlayEntry(
      builder: (ctx) => Positioned(
        top: 16,
        right: 16,
        child: TweenAnimationBuilder<double>(
          tween: Tween(begin: 0, end: 1),
          duration: const Duration(milliseconds: 280),
          curve: Curves.easeOutCubic,
          builder: (_, t, child) => Opacity(
            opacity: t,
            child: Transform.translate(offset: Offset(30 * (1 - t), 0), child: child),
          ),
          child: Material(
            color: Colors.transparent,
            child: Container(
              width: 290,
              padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(12),
                border: Border(left: BorderSide(color: accent, width: 4)),
                boxShadow: const [BoxShadow(color: Color(0x33000000), blurRadius: 18, offset: Offset(0, 6))],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          title ??
                              (count > 1
                                  ? '🛒 ¡$count pedidos nuevos!'
                                  : (p.sellerName?.isNotEmpty == true
                                      ? '🛒 Nuevo pedido de: ${p.sellerName}'
                                      : '🛒 ¡Nuevo pedido!')),
                          style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14, color: Color(0xFF1A1A18)),
                        ),
                      ),
                      InkWell(
                        onTap: _dismissToast,
                        child: const Padding(
                          padding: EdgeInsets.all(2),
                          child: Icon(Icons.close_rounded, size: 16, color: Color(0xFF7A776F)),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(detail ?? '#$num · ${cp.formatFixed(p.total, decimals: 2)}',
                      style: const TextStyle(fontSize: 12.5, color: Color(0xFF5F5E5A))),
                  const SizedBox(height: 8),
                  FilledButton(
                    onPressed: () {
                      _dismissToast();
                      _navigateTo(context, PedidosScreen(initialPedidoId: p.id),
                          moduleKey: 'pedidos',
                          onReturn: () {
                            _loadRecentPedidos();
                            _loadPendingPedidos();
                          });
                    },
                    style: FilledButton.styleFrom(
                      backgroundColor: accent,
                      minimumSize: Size.zero,
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    ),
                    child: const Text('Ver pedido', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5)),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    _toastEntry = entry;
    // overlay raíz: se ve encima de cualquier pantalla abierta (igual que el aviso de cobranza)
    Overlay.of(context, rootOverlay: true).insert(entry);
    _toastTimer = Timer(const Duration(seconds: 8), _dismissToast);
  }

  /// Por cobrar, por pagar y vencidas salen de dos consultas hechas a la vez
  /// (antes eran cuatro descargas: cada lista se bajaba dos veces).
  Future<void> _loadTotalPorCobrar() async {
    try {
      if (SupabaseService.currentUserId == null) return;
      final (cxc, cxp) = await (SupabaseService.getCuentasPorCobrar(), SupabaseService.getCuentasPorPagar()).wait;
      final totalCxc = cxc.where((c) => !c.isPaid).fold(0.0, (s, c) => s + c.balance);
      final totalCxp = cxp.where((c) => !c.isPaid).fold(0.0, (s, c) => s + c.balance);
      final vencidas = cxc.where((c) => c.isOverdue).length + cxp.where((c) => c.isOverdue).length;
      if (mounted) {
        setState(() {
          _totalPorCobrar = totalCxc;
          _totalPorPagar = totalCxp;
          _cuentasVencidas = vencidas;
        });
      }
    } catch (_) {}
  }

  Future<void> _loadTotalPorPagar() async {} // lo calcula _loadTotalPorCobrar con la misma consulta

  Future<void> _loadCuentasVencidas() async {} // ídem

  /// Total vendido (salidas de inventario) agrupado por cliente o vendedor,
  /// ordenado de mayor a menor, limitado a los primeros [limit].
  Map<String, double> _topByName(
    InventoryProvider provider, {
    required String? Function(StockMovementDetail movement) nameOf,
    int? limit = 5,
  }) {
    final totals = <String, double>{};
    for (final m in provider.movements) {
      if (m.type != 'Salida') continue;
      final name = nameOf(m);
      if (name == null || name.isEmpty) continue;
      final amount = (m.unitPrice ?? 0) * (-m.quantityChange);
      totals[name] = (totals[name] ?? 0) + amount;
    }
    final sorted = totals.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final limited = limit != null ? sorted.take(limit) : sorted;
    return {for (final e in limited) e.key: e.value};
  }

  // Clientes: solo el top 5, en base a ventas ya registradas.
  Map<String, double> _topClients(InventoryProvider provider) =>
      _topByName(provider, nameOf: (m) => m.clientName);

  /// Vendedores Top: todos, de mayor a menor. Por ahora se calcula sobre el
  /// vendedor asignado a cada pedido (no solo el elegido al confirmar una
  /// venta), para que se vea reflejado también lo asignado manualmente
  /// desde el listado de Pedidos mientras las ventas antiguas no tengan
  /// vendedor obligatorio.
  Map<String, double> _topSellers(InventoryProvider provider) {
    final totals = <String, double>{};
    for (final p in _allPedidos) {
      final name = p.sellerName;
      if (name == null || name.isEmpty) continue;
      totals[name] = (totals[name] ?? 0) + p.total;
    }
    final sorted = totals.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return {for (final e in sorted) e.key: e.value};
  }

  Future<void> _loadPettyCashBalances() async {
    try {
      if (SupabaseService.currentUserId == null) return;
      final balances = await SupabaseService.getPettyCashBalances();
      if (mounted) setState(() => _pettyCashBalances = balances);
    } catch (_) {}
  }

  Future<void> _loadRates() async {
    try {
      final r = await SupabaseService.getCobranzaRates();
      if (mounted) setState(() => _rates = r);
    } catch (_) {}
  }

  /// Cambiar las tasas: pesos por dólar y la tasa de Binance (variable, por franjas o fija). Solo con el permiso "tasas" o administrador.
  Future<void> _showRatesDialog(BuildContext context) async {
    final copCtrl = TextEditingController(text: _rates?.cop == null ? '' : _rates!.cop!.toStringAsFixed(0));
    String? error;
    bool saving = false;
    bool savedCop = false;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: const Text('Tasas de cambio'),
          content: SizedBox(
            width: 520,
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('Pesos por dólar (COP)', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                const SizedBox(height: 8),
                Row(children: [
                  Expanded(
                    child: TextField(
                      controller: copCtrl,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      decoration: InputDecoration(isDense: true, prefixText: '1 USD = ', suffixText: 'COP', errorText: error),
                      onChanged: (_) => setD(() {
                        error = null;
                        savedCop = false;
                      }),
                    ),
                  ),
                  const SizedBox(width: 10),
                  FilledButton(
                    onPressed: saving
                        ? null
                        : () async {
                            final v = double.tryParse(copCtrl.text.trim().replaceAll('.', '').replaceAll(',', '.'));
                            if (v == null || v <= 0) {
                              setD(() => error = 'Escribe una tasa válida');
                              return;
                            }
                            setD(() => saving = true);
                            try {
                              await SupabaseService.setCopRate(v);
                              // el dueño también la guarda en este equipo; las demás cuentas la reciben del servidor
                              if (DashboardAccess.allowed == null) {
                                try {
                                  await Provider.of<CurrencyProvider>(context, listen: false).setCopRate(v);
                                } catch (_) {}
                              }
                              await _loadRates();
                              setD(() {
                                saving = false;
                                savedCop = true;
                              });
                            } catch (e) {
                              setD(() {
                                saving = false;
                                error = e.toString().contains('permiso') ? 'No tienes permiso para cambiar las tasas' : 'No se pudo guardar. Intenta de nuevo';
                              });
                            }
                          },
                    child: Text(saving ? 'Guardando…' : (savedCop ? 'Guardado' : 'Guardar')),
                  ),
                ]),
                const SizedBox(height: 20),
                const Text('Tasa Binance (Bs por USDT)', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                const SizedBox(height: 8),
                VesRateSchedule(onSaved: _loadRates),
              ]),
            ),
          ),
          actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cerrar'))],
        ),
      ),
    );
    copCtrl.dispose();
    _loadRates();
  }

  /// Tasas del día, a la derecha sobre las tarjetas: Binance (Bs por USDT) y pesos por dólar.
  Widget _buildRatesStrip(BuildContext context, {bool alignEnd = true}) {
    final r = _rates;
    if (r == null || (r.ves == null && r.cop == null)) return const SizedBox.shrink();
    final cs = Theme.of(context).colorScheme;
    final bs = NumberFormat('#,##0.00', 'es');
    final cop = NumberFormat('#,##0', 'es');
    String ago(DateTime d) {
      final m = DateTime.now().difference(d).inMinutes;
      return m < 1 ? 'ahora' : (m < 60 ? 'hace $m min' : (m < 1440 ? 'hace ${m ~/ 60} h' : 'hace ${m ~/ 1440} d'));
    }

    Widget pill(IconData icon, Color color, String label, String value, String sub) => Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          decoration: BoxDecoration(color: cs.surface, borderRadius: BorderRadius.circular(20), border: Border.all(color: const Color(0xFFFFD2A8))),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            MethodIcon(label, icon, size: 16, color: color),
            const SizedBox(width: 6),
            Text('$label ', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant, fontWeight: FontWeight.w600)),
            Text(value, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800)),
            if (sub.isNotEmpty) ...[
              const SizedBox(width: 6),
              Text(sub, style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
            ],
          ]),
        );

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Align(
        alignment: alignEnd ? Alignment.centerRight : Alignment.centerLeft,
        child: Wrap(spacing: 8, runSpacing: 6, alignment: alignEnd ? WrapAlignment.end : WrapAlignment.start, crossAxisAlignment: WrapCrossAlignment.center, children: [
          if (r.ves != null)
            pill(Icons.currency_bitcoin_rounded, const Color(0xFFF0B90B), 'Binance', 'Bs ${bs.format(r.ves)}', r.vesFetchedAt == null ? 'por USDT' : 'por USDT · ${ago(r.vesFetchedAt!)}'),
          if (r.cop != null) pill(Icons.payments_outlined, const Color(0xFF2563EB), 'Pesos', 'COP ${cop.format(r.cop)}', 'por dólar'),
          if (DashboardAccess.allows('tasas'))
            IconButton(
              tooltip: 'Cambiar las tasas',
              visualDensity: VisualDensity.compact,
              icon: Icon(Icons.edit_outlined, size: 18, color: cs.primary),
              onPressed: () => _showRatesDialog(context),
            ),
        ]),
      ),
    );
  }

  /// Mantiene "Últimos 5 pedidos" y el contador de pendientes al día en
  /// vivo: cada vez que entra o cambia un pedido, se recargan solos.
  void _subscribeToPedidos() {
    if (SupabaseService.currentUserId == null) return;
    _pedidosChannel?.unsubscribe();
    _pedidosChannel = SupabaseService.subscribeToPedidos(() {
      if (!mounted) return;
      _loadRecentPedidos();
      _loadPendingPedidos();
    });
  }

  @override
  void dispose() {
    _toastTimer?.cancel();
    _pedidosPoll?.cancel();
    _ratesPoll?.cancel();
    _toastEntry?.remove();
    _pedidosChannel?.unsubscribe();
    _cobSub?.cancel();
    _verifSub?.cancel();
    CobranzaToast.dismiss();
    if (_cobWatching) {
      CobranzaWatcher.tick.removeListener(_loadCobCounts);
      CobranzaWatcher.stop();
    }
    _animController.dispose();
    super.dispose();
  }

  // A partir de este ancho se usa el layout de escritorio (barra lateral +
  // panel de resumen) en vez del layout de una sola columna pensado para
  // celular. Aplica a todas las cuentas, no solo a Diservenca.
  static const _kDesktopBreakpoint = 1000.0;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      drawer: MediaQuery.of(context).size.width < _kDesktopBreakpoint ? _MobileDrawer(parentContext: context) : null,
      body: Consumer<InventoryProvider>(
        builder: (context, provider, child) {
          if (provider.isLoading) {
            return const Center(child: CircularProgressIndicator());
          }

          if (provider.errorMessage != null) {
            return _buildErrorState(provider.errorMessage!);
          }

          final isDesktop =
              MediaQuery.of(context).size.width >= _kDesktopBreakpoint;

          return RefreshIndicator(
            onRefresh: () async {
              _loadCobCounts();
              _loadRecentPedidos();
              _loadTotalPorCobrar();
              await provider.loadProducts();
            },
            child: FadeTransition(
            opacity: _fadeAnimation,
            child: SlideTransition(
              position: _slideAnimation,
              child: isDesktop
                  ? _buildDesktopLayout(context, provider)
                  : buildMobileHome(context, provider),
            ),
          ),
          );
        },
      ),
    );
  }

  Widget _buildDesktopLayout(BuildContext context, InventoryProvider provider) {
    final cp = Provider.of<CurrencyProvider>(context, listen: true);
    _syncFavicon(cp);
    _syncPageTitle(context);

    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _SidebarContent(activeKey: null),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(28),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1560),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _buildRatesStrip(context),
                    _buildDesktopSummaryRow(context, provider, cp),
                    const SizedBox(height: 22),
                    _buildSectionTitle('Últimos 5 pedidos'),
                    const SizedBox(height: 10),
                    _buildRecentOrdersTable(),
                    const SizedBox(height: 22),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              _buildSectionTitle('Valor por Categoría'),
                              const SizedBox(height: 10),
                              _buildCategoryChart(provider),
                            ],
                          ),
                        ),
                        const SizedBox(width: 16),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              _buildSectionTitle('Top 5 — Mayor Rotación'),
                              const SizedBox(height: 10),
                              _buildTopMoversChart(provider),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 22),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              _buildSectionTitle('Clientes Top'),
                              const SizedBox(height: 10),
                              _buildTopNamesChart(_topClients(provider)),
                            ],
                          ),
                        ),
                        const SizedBox(width: 16),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              _buildSectionTitle('Vendedores Top'),
                              const SizedBox(height: 10),
                              _buildTopNamesChart(_topSellers(provider)),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }


  /// Todas las tarjetas del resumen comparten un único gradiente derivado
  /// del color de acento (o de la marca, si el usuario no eligió uno) — solo
  /// la tarjeta de alerta usa un color distinto (rojo), para que el color
  /// siga transmitiendo significado en vez de ser decorativo.
  LinearGradient _summaryCardGradient(BuildContext context, CurrencyProvider cp) {
    // Color plano, exactamente el mismo que el ítem activo del menú lateral
    // (cp.accentColor tal cual, sin degradado ni oscurecimiento) para que no
    // haya ninguna diferencia de tono entre el naranja del menú y el de las
    // tarjetas.
    final accent = cp.accentColor ?? Theme.of(context).colorScheme.primary;
    return LinearGradient(
      colors: [accent, accent],
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
    );
  }

  Widget _buildDesktopSummaryRow(
      BuildContext context, InventoryProvider provider, CurrencyProvider cp) {
    final gradient = _summaryCardGradient(context, cp);
    const alertGradient = LinearGradient(
      colors: [Color(0xFFE24B4A), Color(0xFFA32D2D)],
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
    );
    // Fila de una sola línea: cada tarjeta reparte el ancho disponible
    // (Expanded) en vez de tener un ancho fijo en píxeles, para que nunca
    // salte a una segunda fila sin importar el tamaño de letra elegido.
    final cards = [
      _DenseStatCard(
        title: 'Existencia baja',
        value: provider.lowStockProducts.length.toString(),
        icon: Icons.warning_amber_rounded,
        gradient: gradient,
        onTap: () => _navigateTo(context, const ProductListScreen(), moduleKey: 'productos'),
      ),
      if (DashboardAccess.allows('reportes') || DashboardAccess.allows('ventas'))
        _DenseStatCard(
          title: 'Ventas hoy',
          value: cp.formatFixed(salesTotalBetween(provider.movements, DateTime.now(), DateTime.now()), decimals: 2),
          icon: Icons.point_of_sale_rounded,
          gradient: gradient,
          onTap: () => _navigateTo(context, const SalesReportScreen(initialPeriod: 'hoy'), moduleKey: 'reportes'),
        ),
      if (DashboardAccess.allows('reportes') || DashboardAccess.allows('ventas'))
        _DenseStatCard(
          title: 'Ventas ayer',
          value: cp.formatFixed(salesTotalBetween(provider.movements, DateTime.now().subtract(const Duration(days: 1)), DateTime.now().subtract(const Duration(days: 1))), decimals: 2),
          icon: Icons.history_rounded,
          gradient: gradient,
          onTap: () => _navigateTo(context, const SalesReportScreen(initialPeriod: 'ayer'), moduleKey: 'reportes'),
        ),
      _DenseStatCard(
        title: 'Por Pagar',
        value: cp.formatFixed(_totalPorPagar, decimals: 2),
        icon: Icons.local_shipping_outlined,
        gradient: gradient,
        onTap: () => _navigateTo(context, const CuentasPorPagarScreen(), moduleKey: 'cxp'),
      ),
      _DenseStatCard(
        title: 'Por Cobrar',
        value: cp.formatFixed(_totalPorCobrar, decimals: 2),
        icon: Icons.account_balance_wallet_outlined,
        gradient: gradient,
        onTap: () => _navigateTo(context, const CuentasPorCobrarScreen(), moduleKey: 'cxc'),
      ),
      _DenseStatCard(
        title: 'Pedidos pendientes',
        value: _pendingPedidos.toString(),
        icon: Icons.receipt_long_outlined,
        gradient: gradient,
        onTap: () => _navigateTo(context, const PedidosScreen(), moduleKey: 'pedidos',
            onReturn: () {
              _loadRecentPedidos();
              _loadPendingPedidos();
            }),
      ),
      _DenseStatCard(
        title: 'Valor del inventario',
        value: cp.formatFixed(provider.totalInventoryCost, decimals: 2),
        icon: Icons.inventory_2_outlined,
        gradient: gradient,
        onTap: () => _navigateTo(context, const ProductListScreen(), moduleKey: 'productos'),
      ),
      _DenseStatCard(
        title: 'Flujo de Caja',
        value: '\$${NumberFormat('#,##0.00', 'es').format(_pettyCashBalances['USD'] ?? 0)}',
        secondValue: 'COP \$${NumberFormat('#,##0', 'es').format(_pettyCashBalances['COP'] ?? 0)}',
        icon: Icons.savings_outlined,
        gradient: gradient,
        onTap: () => _navigateTo(context, const PettyCashScreen(), moduleKey: 'cajachica'),
      ),
      _DenseStatCard(
        title: 'Cuentas vencidas',
        value: _cuentasVencidas.toString(),
        icon: Icons.error_outline_rounded,
        gradient: alertGradient,
        onTap: () => _navigateTo(context, const CuentasPorCobrarScreen(), moduleKey: 'cxc'),
      ),
    ];
    return Row(
      children: [
        for (var i = 0; i < cards.length; i++) ...[
          if (i > 0) const SizedBox(width: 10),
          Expanded(flex: cards[i] is _DenseStatCard && (cards[i] as _DenseStatCard).secondValue != null ? 2 : 1, child: cards[i]),
        ],
      ],
    );
  }

  /// Favicon de marca solo para esta cuenta; el resto conserva el ícono
  /// por defecto de la app.
  void _syncFavicon(CurrencyProvider cp) {
    catalog_url.setFavicon(
        isDiservenca(cp.companyName) ? diservencaFaviconDataUri : '');
  }

  Widget _buildHeader(BuildContext context) {
    final cp = Provider.of<CurrencyProvider>(context, listen: true);
    final title     = cp.companyName.isNotEmpty ? cp.companyName : 'Inventario';
    final greeting  = cp.displayName.isNotEmpty ? 'Hola, ${cp.displayName}' : 'Bienvenido';

    _syncFavicon(cp);
    _syncPageTitle(context);

    return SliverToBoxAdapter(
      child: Container(
        padding: EdgeInsets.only(
          top: MediaQuery.of(context).padding.top + 20,
          left: 24,
          right: 24,
          bottom: 28,
        ),
        decoration: BoxDecoration(
          gradient: _brandGradient,
          borderRadius: const BorderRadius.only(
            bottomLeft: Radius.circular(32),
            bottomRight: Radius.circular(32),
          ),
          boxShadow: [
            BoxShadow(
              color: Theme.of(context).colorScheme.primary.withAlpha(60),
              blurRadius: 20,
              offset: const Offset(0, 8),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Row(
                    children: [
                      // Logo de empresa
                      if (!isDiservenca(cp.companyName) && cp.companyLogoUrl != null) ...[
                        Container(
                          width: 52,
                          height: 52,
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(14),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withAlpha(30),
                                blurRadius: 8,
                                offset: const Offset(0, 3),
                              ),
                            ],
                          ),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(13),
                            child: Image.network(
                              cp.companyLogoUrl!,
                              fit: BoxFit.contain,
                              errorBuilder: (_, __, ___) => const Icon(
                                  Icons.store_rounded,
                                  color: Colors.grey, size: 28),
                            ),
                          ),
                        ),
                        const SizedBox(width: 14),
                      ],
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              greeting,
                              style: TextStyle(
                                color: Colors.white.withAlpha(200),
                                fontSize: 14,
                                fontWeight: FontWeight.w400,
                              ),
                            ),
                            const SizedBox(height: 2),
                            // Diservenca: el logo completo reemplaza al nombre (en blanco, sobre el degradado naranja)
                            if (isDiservenca(cp.companyName))
                              ColorFiltered(
                                colorFilter: const ColorFilter.mode(Colors.white, BlendMode.srcIn),
                                child: Image.asset('assets/diservenca_logo.png', height: 44, alignment: Alignment.centerLeft, fit: BoxFit.contain),
                              )
                            else
                            Text(
                              title,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 24,
                                fontWeight: FontWeight.w800,
                                letterSpacing: -0.5,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            if (cp.companyRif.isNotEmpty) ...[
                              const SizedBox(height: 2),
                              Text(
                                cp.companyRif,
                                style: TextStyle(
                                  color: Colors.white.withAlpha(180),
                                  fontSize: 12,
                                  fontWeight: FontWeight.w500,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: Colors.white.withAlpha(30),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: InkWell(
                        onTap: () => _navigateTo(context, const SettingsScreen(), moduleKey: 'config'),
                        child: const Icon(
                          Icons.settings_outlined,
                          color: Colors.white,
                          size: 28,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: Colors.white.withAlpha(30),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: InkWell(
                        onTap: () => openChangeMyPassword(context),
                        child: const Icon(Icons.key_rounded, color: Colors.white, size: 28),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: Colors.white.withAlpha(30),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: InkWell(
                        onTap: () => _confirmLogout(context),
                        child: const Icon(
                          Icons.logout_rounded,
                          color: Colors.white,
                          size: 28,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSummaryRow(InventoryProvider provider) {
    final cp = Provider.of<CurrencyProvider>(context, listen: true);
    return Row(
      children: [
        Expanded(
          child: _GradientSummaryCard(
            title: 'Productos',
            value: provider.totalProducts.toString(),
            icon: Icons.all_inbox_rounded,
            gradient: _brandGradient,
            compact: true,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: _GradientSummaryCard(
            title: 'Valor Inventario',
            value: cp.formatFixed(provider.totalInventoryCost, decimals: 2),
            icon: Icons.trending_up_rounded,
            gradient: AppTheme.secondaryGradient,
            isPrice: true,
            compact: true,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: _GradientSummaryCard(
            title: 'Por Cobrar',
            value: cp.formatFixed(_totalPorCobrar, decimals: 2),
            icon: Icons.account_balance_wallet_outlined,
            gradient: _darkAccentGradient,
            isPrice: true,
            compact: true,
            onTap: () => _navigateTo(context, const CuentasPorCobrarScreen(), moduleKey: 'cxc'),
          ),
        ),
      ],
    );
  }

  Widget _buildLowStockBanner(BuildContext context, int count) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: const Color(0xFFFAEEDA),
        border: Border.all(color: const Color(0xFFF5C04A)),
        borderRadius: BorderRadius.circular(14),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => _navigateTo(context, const ProductListScreen(), moduleKey: 'productos'),
        child: Row(
          children: [
            const Icon(Icons.warning_amber_rounded, color: Color(0xFF854F0B), size: 20),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                '$count producto${count != 1 ? 's' : ''} con existencia baja',
                style: const TextStyle(
                  color: Color(0xFF633806),
                  fontWeight: FontWeight.w600,
                  fontSize: 13,
                ),
              ),
            ),
            const Icon(Icons.chevron_right_rounded, color: Color(0xFF854F0B), size: 20),
          ],
        ),
      ),
    );
  }

  Widget _buildSectionTitle(String title) {
    return Text(
      title,
      style: Theme.of(context).textTheme.titleLarge?.copyWith(
            fontWeight: FontWeight.w700,
            letterSpacing: -0.3,
          ),
    );
  }

  List<_QuickAction> _buildActionsList(
      BuildContext context, InventoryProvider provider) {
    return _dashboardModuleActions(context, pendingPedidos: _pendingPedidos,
        onOpenPedidos: _loadPendingPedidos);
  }

  Widget _buildQuickActions(
      BuildContext context, InventoryProvider provider) {
    final actions = _buildActionsList(context, provider);
    final screenWidth = MediaQuery.of(context).size.width;
    // Escalar el aspect ratio y la cantidad de columnas según el ancho
    double aspectRatio;
    int crossAxisCount;
    if (screenWidth > 1200) {
      aspectRatio = 1.5;
      crossAxisCount = 6;
    } else if (screenWidth > 900) {
      aspectRatio = 2.0;
      crossAxisCount = 4;
    } else if (screenWidth > 600) {
      aspectRatio = 1.4;
      crossAxisCount = 4;
    } else {
      aspectRatio = 0.9;
      crossAxisCount = 4;
    }

    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: crossAxisCount,
        mainAxisSpacing: 12,
        crossAxisSpacing: 12,
        childAspectRatio: aspectRatio,
      ),
      itemCount: actions.length,
      itemBuilder: (context, index) {
        final action = actions[index];
        return _buildActionTile(context, action);
      },
    );
  }

  Widget _buildActionTile(BuildContext context, _QuickAction action) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final iconColor = isDark ? Colors.white : action.color;
    final labelColor = isDark ? Colors.white.withAlpha(220) : action.color;
    final circleBg = isDark ? action.color.withAlpha(80) : action.color.withAlpha(30);
    final cardBg = isDark ? action.color.withAlpha(30) : action.color.withAlpha(18);
    final cardBorder = isDark ? action.color.withAlpha(80) : action.color.withAlpha(40);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: action.onTap,
        borderRadius: BorderRadius.circular(18),
        child: Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: cardBg,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: cardBorder),
          ),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: circleBg,
                        shape: BoxShape.circle,
                      ),
                      child: Icon(action.icon, color: iconColor, size: 26),
                    ),
                    if (action.badge > 0)
                      Positioned(
                        top: -4,
                        right: -4,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                          decoration: BoxDecoration(
                            color: Colors.red,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: Colors.white, width: 1.5),
                          ),
                          constraints: const BoxConstraints(minWidth: 18, minHeight: 18),
                          child: Text(
                            action.badge > 99 ? '99+' : '${action.badge}',
                            style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.bold),
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  action.label,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: labelColor,
                  ),
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCategoryChart(InventoryProvider provider) {
    final distribution = provider.categoryValueDistribution;
    if (distribution.isEmpty || provider.totalInventoryCost == 0) {
      return _buildEmptyChart('No hay datos de valor para mostrar.');
    }

    final cp = Provider.of<CurrencyProvider>(context, listen: false);
    final chartColors = [
      const Color(0xFF1565C0),
      const Color(0xFF00897B),
      const Color(0xFFFF8F00),
      const Color(0xFF5C6BC0),
      const Color(0xFF26A69A),
      const Color(0xFFEF5350),
    ];

    final sortedEntries = distribution.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final maxVal = sortedEntries.first.value;

    // Categoría líder
    final leaderCategory = distribution.entries.reduce((a, b) => a.value >= b.value ? a : b).key;

    // Producto estrella (mayor rotación)
    final topMovers = provider.topMovingProducts;
    final starProduct = topMovers.isNotEmpty ? topMovers.entries.first.key : '—';

    // Productos sin movimiento
    final movedProductIds = provider.movements.map((m) => m.productId).toSet();
    final stagnantCount = provider.products
        .where((p) => !movedProductIds.contains(p.id) && p.quantity > 0)
        .length;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          children: [
            Column(
              children: sortedEntries.map((entry) {
                final idx = distribution.keys.toList().indexOf(entry.key);
                final color = chartColors[idx % chartColors.length];
                final percentage = provider.totalInventoryCost == 0
                    ? 0.0
                    : entry.value / provider.totalInventoryCost * 100;
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 5),
                  child: _RankedBarRow(
                    name: entry.key,
                    valueLabel:
                        '${cp.formatCompact(entry.value)} · ${percentage.toStringAsFixed(0)}%',
                    fraction: maxVal == 0 ? 0 : entry.value / maxVal,
                    color: color,
                  ),
                );
              }).toList(),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: _MiniStatBox(
                    label: 'Categoría líder',
                    value: leaderCategory,
                    color: const Color(0xFF0C447C),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _MiniStatBox(
                    label: 'Producto estrella',
                    value: starProduct,
                    color: const Color(0xFF27500A),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _MiniStatBox(
                    label: 'Sin movimiento',
                    value: '$stagnantCount producto${stagnantCount != 1 ? 's' : ''}',
                    color: const Color(0xFF854F0B),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTopMoversChart(InventoryProvider provider) {
    final topMovers = provider.topMovingProducts;
    if (topMovers.isEmpty) {
      return _buildEmptyChart('No hay datos de salidas para mostrar.');
    }

    final maxVal = topMovers.values.fold(0, (a, b) => a > b ? a : b).toDouble();
    final intFmt = NumberFormat('#,##0', 'es');

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          children: topMovers.entries.map((entry) {
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 5),
              child: _RankedBarRow(
                name: entry.key,
                valueLabel: intFmt.format(entry.value),
                fraction: maxVal == 0 ? 0 : entry.value / maxVal,
                color: _brandGradient.colors.first,
              ),
            );
          }).toList(),
        ),
      ),
    );
  }

  /// "hace 5h", "ayer", "12 mar" — igual de conciso en cualquier zona
  /// horaria del usuario.
  String _relativeTime(DateTime dt) {
    final diff = DateTime.now().difference(dt);
    if (diff.inMinutes < 1) return 'ahora';
    if (diff.inMinutes < 60) return 'hace ${diff.inMinutes}m';
    if (diff.inHours < 24) return 'hace ${diff.inHours}h';
    if (diff.inDays == 1) return 'ayer';
    if (diff.inDays < 7) return 'hace ${diff.inDays}d';
    return DateFormat('d MMM', 'es').format(dt);
  }

  ({String label, Color fg, Color bg}) _pedidoStatusStyle(String status) {
    switch (status) {
      case 'entregado':
        return (label: 'Entregado', fg: const Color(0xFF1A7F4B), bg: const Color(0xFFE3F5EA));
      case 'en_ruta':
        return (label: 'En ruta', fg: const Color(0xFF0C5FA8), bg: const Color(0xFFE1EFFB));
      case 'preparado':
        return (label: 'Preparado', fg: const Color(0xFF0F766E), bg: const Color(0xFFD9F3EF));
      case 'listo_despacho':
        return (label: 'Facturado', fg: const Color(0xFFBE185D), bg: const Color(0xFFFCE7F3));
      case 'preparando':
        return (label: 'Preparando', fg: const Color(0xFF0C5FA8), bg: const Color(0xFFE1EFFB));
      case 'aprobado':
        return (label: 'Aprobado', fg: const Color(0xFF6C4FC7), bg: const Color(0xFFEFEAF8));
      case 'cancelado':
        return (label: 'Cancelado', fg: const Color(0xFFB3261E), bg: const Color(0xFFFCE8E6));
      default:
        return (label: 'Nuevo', fg: const Color(0xFF15803D), bg: const Color(0xFFDCFCE7));
    }
  }

  Widget _buildRecentOrdersTable() {
    final cp = Provider.of<CurrencyProvider>(context, listen: false);
    if (_recentPedidos.isEmpty) {
      return _buildEmptyChart('No hay pedidos recientes para mostrar.');
    }
    // Separador muy suave en el mismo naranja de marca, en vez de un
    // Divider gris plano, para que la tabla no se sienta tan fría.
    final accent = cp.accentColor ?? const Color(0xFFC4560A);
    final softDivider = accent.withAlpha(30);
    final scale = Provider.of<CurrencyProvider>(context, listen: false).textSize.spaceScale;

    return Card(
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8 * scale),
        child: Column(
          children: [
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 10),
              child: Row(
                children: [
                  Expanded(flex: 1, child: Text('N°', style: _kTableHeaderStyle)),
                  Expanded(flex: 10, child: Text('CLIENTE', style: _kTableHeaderStyle)),
                  Expanded(flex: 3, child: Text('VENDEDOR', style: _kTableHeaderStyle)),
                  Expanded(flex: 2, child: Text('TOTAL', style: _kTableHeaderStyle)),
                  Expanded(flex: 2, child: Text('ESTADO', style: _kTableHeaderStyle)),
                ],
              ),
            ),
            Divider(height: 1, color: softDivider, thickness: 1.5),
            ..._recentPedidos.map((p) {
              final status = _pedidoStatusStyle(p.status);
              return Column(
                children: [
                  Material(
                    color: p.id != null && p.id == _highlightPedidoId
                        ? accent.withAlpha(30)
                        : Colors.transparent,
                    child: InkWell(
                      onTap: () => _navigateTo(
                          context, PedidosScreen(initialPedidoId: p.id),
                          moduleKey: 'pedidos',
                          onReturn: () {
                            _loadRecentPedidos();
                            _loadPendingPedidos();
                          }),
                      hoverColor: accent.withAlpha(18),
                      splashColor: accent.withAlpha(30),
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                            horizontal: 4, vertical: 10 * scale),
                        child: Row(
                          children: [
                            Expanded(
                              flex: 1,
                              child: Text(
                                '#${(p.id ?? 0).toString().padLeft(4, '0')}',
                                style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: Theme.of(context).colorScheme.onSurfaceVariant),
                              ),
                            ),
                            Expanded(
                              flex: 10,
                              child: Padding(
                                padding: const EdgeInsets.only(right: 12),
                                child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    p.clientName?.isNotEmpty == true
                                        ? p.clientName!
                                        : 'Sin cliente',
                                    style: const TextStyle(
                                        fontSize: 12.5, fontWeight: FontWeight.w600),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    _relativeTime(p.createdAt),
                                    style: TextStyle(
                                        fontSize: 11,
                                        color: Theme.of(context).colorScheme.onSurfaceVariant),
                                  ),
                                ],
                              ),
                              ),
                            ),
                            Expanded(
                              flex: 3,
                              child: Text(
                                p.sellerName?.isNotEmpty == true ? p.sellerName! : '—',
                                style: const TextStyle(fontSize: 14),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            Expanded(
                              flex: 2,
                              child: Text(cp.formatFixed(p.total, decimals: 2),
                                  style: const TextStyle(
                                      fontSize: 15, fontWeight: FontWeight.w800)),
                            ),
                            Expanded(
                              flex: 2,
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                children: [
                                  Container(
                                    padding: EdgeInsets.symmetric(
                                        horizontal: 12 * scale, vertical: 5 * scale),
                                    decoration: BoxDecoration(
                                      color: status.bg,
                                      borderRadius: BorderRadius.circular(20),
                                    ),
                                    child: Text(status.label,
                                        style: TextStyle(
                                            fontSize: 13,
                                            fontWeight: FontWeight.w700,
                                            color: status.fg)),
                                  ),
                                  Icon(Icons.chevron_right_rounded,
                                      size: 18,
                                      color: Theme.of(context).colorScheme.onSurfaceVariant),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  if (p != _recentPedidos.last) Divider(height: 1, color: softDivider),
                ],
              );
            }),
          ],
        ),
      ),
    );
  }

  Widget _buildTopNamesChart(Map<String, double> totals) {
    if (totals.isEmpty) {
      return _buildEmptyChart('No hay datos de ventas para mostrar.');
    }
    final cp = Provider.of<CurrencyProvider>(context, listen: false);
    final maxVal = totals.values.fold(0.0, (a, b) => a > b ? a : b);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          children: totals.entries.map((entry) {
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 5),
              child: _RankedBarRow(
                name: entry.key,
                valueLabel: cp.formatCompact(entry.value),
                fraction: maxVal == 0 ? 0 : entry.value / maxVal,
                color: _brandGradient.colors.first,
              ),
            );
          }).toList(),
        ),
      ),
    );
  }

  Widget _buildEmptyChart(String message) {
    return Card(
      child: SizedBox(
        height: 160,
        child: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.bar_chart_rounded,
                  size: 40,
                  color: Theme.of(context).colorScheme.outlineVariant),
              const SizedBox(height: 8),
              Text(
                message,
                style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildErrorState(String message) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.errorContainer,
                shape: BoxShape.circle,
              ),
              child: Icon(Icons.error_outline_rounded,
                  color: Theme.of(context).colorScheme.error, size: 48),
            ),
            const SizedBox(height: 20),
            Text(
              'Error al cargar datos',
              style: Theme.of(context)
                  .textTheme
                  .titleLarge
                  ?.copyWith(fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            Text(message,
                textAlign: TextAlign.center,
                style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurfaceVariant)),
          ],
        ),
      ),
    );
  }

  Future<void> _confirmLogout(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final cs = Theme.of(ctx).colorScheme;
        return AlertDialog(
          backgroundColor: cs.surface,
          title: Row(children: [
            Icon(Icons.logout_rounded, color: cs.onSurface, size: 22),
            const SizedBox(width: 10),
            Text('Cerrar sesión', style: TextStyle(color: cs.onSurface)),
          ]),
          content: Text('¿Seguro que deseas cerrar sesión?',
              style: TextStyle(color: cs.onSurfaceVariant)),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                style: TextButton.styleFrom(foregroundColor: cs.onSurfaceVariant),
                child: const Text('Cancelar')),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: FilledButton.styleFrom(
                  backgroundColor: cs.errorContainer,
                  foregroundColor: cs.onErrorContainer),
              child: const Text('Cerrar sesión'),
            ),
          ],
        );
      },
    );
    if (confirmed == true && context.mounted) {
      await AuthService.signOut();
    }
  }

  void _navigateTo(BuildContext context, Widget screen,
      {String? moduleKey, VoidCallback? onReturn}) {
    if (moduleKey != null) {
      navigateToModule(context, screen, moduleKey, onReturn: onReturn);
      return;
    }
    Navigator.push(
      context,
      PageRouteBuilder(
        pageBuilder: (context, animation, secondaryAnimation) => screen,
        transitionsBuilder: (context, animation, secondaryAnimation, child) {
          return FadeTransition(
            opacity: animation,
            child: SlideTransition(
              position: Tween<Offset>(
                begin: const Offset(0.03, 0),
                end: Offset.zero,
              ).animate(CurvedAnimation(
                parent: animation,
                curve: Curves.easeOutCubic,
              )),
              child: child,
            ),
          );
        },
        transitionDuration: const Duration(milliseconds: 300),
      ),
    );
  }

  String _formatNumber(double value) {
    final cp = Provider.of<CurrencyProvider>(context, listen: true);
    return cp.formatCompact(value);
  }
}

// --- Widgets auxiliares ---

/// Tarjeta chica para la fila de resumen de escritorio: 7 caben en una sola
/// fila en vez de estirarse en 3 filas de tarjetas grandes.
class _DenseStatCard extends StatelessWidget {
  final String title;
  final String value;
  final IconData icon;
  final LinearGradient gradient;
  final VoidCallback? onTap;
  final String? secondValue;

  const _DenseStatCard({
    required this.title,
    required this.value,
    required this.icon,
    required this.gradient,
    this.onTap,
    this.secondValue,
  });

  @override
  Widget build(BuildContext context) {
    final scale = Provider.of<CurrencyProvider>(context).textSize.spaceScale;
    return ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 90),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(12),
          child: Container(
            padding: EdgeInsets.all(10 * scale),
            decoration: BoxDecoration(
              gradient: gradient,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(icon, color: Colors.white, size: 16 * scale),
                SizedBox(height: 6 * scale),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    title,
                    maxLines: 1,
                    style: const TextStyle(
                        color: Colors.white, fontSize: 10.5, fontWeight: FontWeight.w600),
                  ),
                ),
                const SizedBox(height: 2),
                if (secondValue == null)
                  Text(
                    value,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        color: Colors.white, fontSize: 14, fontWeight: FontWeight.w700),
                  )
                else
                  Row(
                    children: [
                      Expanded(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: Text(value,
                              maxLines: 1,
                              style: const TextStyle(
                                  color: Colors.white, fontSize: 14, fontWeight: FontWeight.w700)),
                        ),
                      ),
                      Container(
                        width: 1,
                        height: 14,
                        margin: const EdgeInsets.symmetric(horizontal: 8),
                        color: Colors.white38,
                      ),
                      Expanded(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: Text(secondValue!,
                              maxLines: 1,
                              style: const TextStyle(
                                  color: Colors.white, fontSize: 14, fontWeight: FontWeight.w700)),
                        ),
                      ),
                    ],
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _GradientSummaryCard extends StatelessWidget {
  final String title;
  final String value;
  final IconData icon;
  final LinearGradient gradient;
  final bool isPrice;
  final bool compact;
  final VoidCallback? onTap;

  const _GradientSummaryCard({
    required this.title,
    required this.value,
    required this.icon,
    required this.gradient,
    this.isPrice = false,
    this.compact = false,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final valueFontSize = compact ? 16.0 : 22.0;
    final content = Container(
      padding: EdgeInsets.all(compact ? 14 : 18),
      decoration: BoxDecoration(
        gradient: gradient,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: gradient.colors.first.withAlpha(50),
            blurRadius: 12,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: EdgeInsets.all(compact ? 6 : 8),
            decoration: BoxDecoration(
              color: Colors.white.withAlpha(35),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(icon, color: Colors.white, size: compact ? 18 : 22),
          ),
          SizedBox(height: compact ? 10 : 14),
          Text(
            title,
            style: TextStyle(
              color: Colors.white.withAlpha(200),
              fontSize: compact ? 11 : 13,
              fontWeight: FontWeight.w500,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 4),
          isPrice
              ? Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: valueFontSize,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.5,
                  ),
                )
              : Text(
                  value,
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: valueFontSize,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.5,
                  ),
                ),
        ],
      ),
    );

    if (onTap == null) return content;
    return InkWell(
      borderRadius: BorderRadius.circular(20),
      onTap: onTap,
      child: content,
    );
  }
}

/// Fila de ranking horizontal: nombre completo + barra proporcional + valor.
/// Reemplaza la dona y las barras verticales del panel principal, que
/// truncaban nombres y escondían categorías/productos pequeños cuando la
/// distribución era muy desigual.
class _RankedBarRow extends StatelessWidget {
  final String name;
  final String valueLabel;
  final double fraction;
  final Color color;

  const _RankedBarRow({
    required this.name,
    required this.valueLabel,
    required this.fraction,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Row(
      children: [
        SizedBox(
          width: 130,
          child: Text(
            name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Stack(
            children: [
              Container(
                height: 16,
                decoration: BoxDecoration(
                  color: cs.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(6),
                ),
              ),
              FractionallySizedBox(
                widthFactor: fraction.clamp(0.02, 1.0),
                child: Container(
                  height: 16,
                  decoration: BoxDecoration(
                    color: color,
                    borderRadius: BorderRadius.circular(6),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 10),
        SizedBox(
          width: 90,
          child: Text(
            valueLabel,
            textAlign: TextAlign.right,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
                fontSize: 12, fontWeight: FontWeight.w600, color: cs.onSurfaceVariant),
          ),
        ),
      ],
    );
  }
}

class _MiniStatBox extends StatelessWidget {
  final String label;
  final String value;
  final Color color;

  const _MiniStatBox({
    required this.label,
    required this.value,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
      decoration: BoxDecoration(
        color: color.withAlpha(24),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            value,
            style: const TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              color: Colors.black87,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }
}

class _QuickAction {
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;
  final int badge;
  final String? moduleKey;

  /// Submenú: va en la cuadrícula del panel, pero en la barra lateral cuelga de su módulo.
  final bool sub;

  _QuickAction({
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
    this.badge = 0,
    this.moduleKey,
    this.sub = false,
  });
}

/// Submenús del menú lateral, por módulo padre.
class _NavChild {
  final String key;
  final String label;
  final IconData icon;
  final Widget Function() screen;
  final bool cobranzaBadge;
  final bool devolucionesBadge;
  const _NavChild(this.key, this.label, this.icon, this.screen, {this.cobranzaBadge = false, this.devolucionesBadge = false});
}

List<_NavChild> _navChildren(String? parentKey) {
  switch (parentKey) {
    case 'productos':
      return [
        _NavChild('ajustes_inventario', 'Ajustes', Icons.tune_rounded, () => const InventoryAdjustmentsScreen()),
        _NavChild('catalogo', 'Catálogo', Icons.storefront_outlined, () => Scaffold(appBar: AppBar(title: const Text('Catálogo')), body: const CatalogTab())),
        _NavChild('historial_inventario', 'Historial', Icons.history_rounded, () => const StockMovementsScreen()),
      ];
    case 'pedidos':
      return [
        _NavChild('rutas', 'Rutas', Icons.alt_route_rounded, () => const RutasScreen()),
        _NavChild('camiones', 'Camiones', Icons.local_shipping_outlined, () => const CamionesScreen()),
        _NavChild('vendedores', 'Vendedores', Icons.storefront_outlined, () => const SellerListScreen()),
        _NavChild('despachadores', 'Despachadores', Icons.badge_outlined, () => const DespachadoresScreen()),
        _NavChild('almacenes', 'Almacenes', Icons.warehouse_outlined, () => const AlmacenesScreen()),
      ];
    case 'ventas':
      return [
        _NavChild('cotizaciones', 'Cotizaciones', Icons.description_outlined, () => const PresupuestosScreen()),
        _NavChild('devoluciones', 'Devoluciones', Icons.undo_rounded, () => const DevolucionesScreen(), devolucionesBadge: true),
        _NavChild('precios', 'Ajuste de precios', Icons.attach_money_rounded, () => const PriceAdjustScreen()),
        _NavChild('lista_precios', 'Lista de precios', Icons.price_change_outlined, () => const PriceListPrintScreen()),
      ];
    case 'compras':
      return [
        _NavChild('compras_locales', 'Nacionales', Icons.add_shopping_cart_rounded, () => const PurchasesScreen()),
        _NavChild('compras_importaciones', 'Importaciones', Icons.directions_boat_rounded, () => const PurchasesScreen(initialTab: 1)),
        _NavChild('compras_historial', 'Historial', Icons.history_rounded, () => const PurchasesScreen(initialTab: 2)),
      ];
    case 'clientes':
      return [_NavChild('credito', 'Reglas de crédito', Icons.rule_rounded, () => const ReglasCreditoScreen())];
    case 'cajachica':
      return [_NavChild('bancos', 'Bancos', Icons.account_balance_rounded, () => const PettyCashScreen(initialBank: true))];
  }
  return const [];
}

/// Módulo con un submenú desplegable (Cuentas x Cobrar, Pedidos, Clientes, Flujo de caja).
/// Tocar el ítem abre el módulo y despliega el submenú; la flechita solo lo despliega o lo recoge.
class _NavGroup extends StatefulWidget {
  final _QuickAction action;
  final String? activeKey;
  final Color activeColor;
  final bool collapsed;
  const _NavGroup({required this.action, required this.activeKey, required this.activeColor, required this.collapsed});

  @override
  State<_NavGroup> createState() => _NavGroupState();
}

class _NavGroupState extends State<_NavGroup> {
  late final String _parentKey = widget.action.moduleKey!;
  late final List<_NavChild> _children = _navChildren(_parentKey).where((c) => DashboardAccess.allows(c.key)).toList();

  @override
  void initState() {
    super.initState();
    // si se llegó aquí por una de sus pantallas (o al recargar), el submenú queda abierto
    if (widget.activeKey == _parentKey || _children.any((c) => c.key == widget.activeKey)) {
      _navOpen.value = _parentKey;
    }
  }

  Widget _childItem(_NavChild c) {
    // en Cobranza, el aviso de cobros pendientes es el mismo punto que usa Pedidos, pegado al nombre
    Widget item(int badge) => _DesktopNavItem(
          action: _QuickAction(
            icon: c.icon,
            label: c.label,
            color: Colors.white,
            badge: badge,
            moduleKey: c.key,
            onTap: () => navigateToModule(context, c.screen(), c.key),
          ),
          active: widget.activeKey == c.key,
          activeColor: widget.activeColor,
        );
    if (c.cobranzaBadge) return CobranzaBadge(builder: item);
    if (c.devolucionesBadge) return DevolucionesSinNcBadge(builder: item);
    return item(0);
  }

  @override
  Widget build(BuildContext context) {
    final a = widget.action;
    final parent = _DesktopNavItem(
      action: _QuickAction(
        icon: a.icon,
        label: a.label,
        color: a.color,
        badge: a.badge,
        moduleKey: a.moduleKey,
        onTap: () {
          _navOpen.value = _parentKey;
          a.onTap();
        },
      ),
      active: widget.activeKey == _parentKey,
      activeColor: widget.activeColor,
      collapsed: widget.collapsed,
    );
    if (widget.collapsed || _children.isEmpty) return parent;
    return ValueListenableBuilder<String?>(
      valueListenable: _navOpen,
      builder: (context, open, _) {
        final expanded = open == _parentKey;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Stack(
              alignment: Alignment.centerRight,
              children: [
                parent,
                Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: Material(
                    color: Colors.transparent,
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: () => _navOpen.value = expanded ? null : _parentKey,
                      child: Padding(
                        padding: const EdgeInsets.all(6),
                        child: AnimatedRotation(
                          turns: expanded ? 0.5 : 0,
                          duration: const Duration(milliseconds: 180),
                          child: Icon(Icons.expand_more_rounded, size: 20, color: widget.activeKey == _parentKey ? const Color(0xFFB34A00) : const Color(0xFF8A8A85)),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
            AnimatedSize(
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOut,
              alignment: Alignment.topCenter,
              child: expanded
                  ? Container(
                      margin: const EdgeInsets.only(left: 14, top: 2, bottom: 4),
                      padding: const EdgeInsets.only(left: 10),
                      decoration: const BoxDecoration(
                        border: Border(left: BorderSide(color: Color(0xFFDEDDD6), width: 1.5)),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [for (final c in _children) _childItem(c)],
                      ),
                    )
                  : const SizedBox(width: double.infinity),
            ),
          ],
        );
      },
    );
  }
}

/// Ítem de la barra lateral en el layout de escritorio del panel.
/// En la web se puede abrir en una pestaña nueva: Ctrl/Cmd/Shift + clic, clic con la rueda, clic derecho
/// ("Abrir en una pestaña nueva").
class _DesktopNavItem extends StatefulWidget {
  final _QuickAction action;
  final bool active;
  final Color activeColor;
  final bool collapsed;

  const _DesktopNavItem({
    required this.action,
    this.active = false,
    this.activeColor = const Color(0xFFE96B10),
    this.collapsed = false,
  });

  @override
  State<_DesktopNavItem> createState() => _DesktopNavItemState();
}

class _DesktopNavItemState extends State<_DesktopNavItem> {
  _QuickAction get action => widget.action;
  bool get active => widget.active;
  Color get activeColor => widget.activeColor;
  bool get collapsed => widget.collapsed;

  final GlobalKey _boxKey = GlobalKey();
  bool _hover = false;

  // Todos los ítems visibles; un único oyente del clic derecho del navegador decide cuál corresponde.
  static final Set<_DesktopNavItemState> _live = {};
  static bool _hooked = false;

  static bool _menuOpen = false;
  static BuildContext? _menuContext;
  static DateTime _menuAt = DateTime.fromMillisecondsSinceEpoch(0);

  static bool _handleContextMenu(double x, double y) {
    // con el menú abierto, un clic derecho (donde sea) solo lo cierra: no abre otro encima ni el del navegador
    if (_menuOpen) {
      final c = _menuContext;
      final fresh = DateTime.now().difference(_menuAt).inSeconds < 30;
      _menuOpen = false;
      _menuContext = null;
      if (c != null && c.mounted && fresh) {
        Navigator.of(c).maybePop();
        return true;
      }
      // estado viejo (el menú ya no existe): se ignora y se sigue con un clic derecho normal
    }
    for (final st in _live) {
      final box = st._boxKey.currentContext?.findRenderObject();
      if (!st.mounted || box is! RenderBox || !box.attached) continue;
      final rect = box.localToGlobal(Offset.zero) & box.size;
      if (rect.contains(Offset(x, y))) {
        st._openMenuAt(Offset(x, y));
        return true;
      }
    }
    return false;
  }

  @override
  void initState() {
    super.initState();
    if (kIsWeb) {
      _live.add(this);
      if (!_hooked) {
        _hooked = true;
        ctx_hook.installContextMenuHook(_handleContextMenu);
      }
    }
  }

  @override
  void dispose() {
    _live.remove(this);
    super.dispose();
  }

  Future<void> _openMenuAt(Offset pos) async {
    _menuOpen = true;
    _menuContext = context;
    _menuAt = DateTime.now();
    if (_hover) setState(() => _hover = false);
    final choice = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(pos.dx, pos.dy, pos.dx, pos.dy),
      items: const [
        PopupMenuItem(value: 'tab', child: Row(children: [Icon(Icons.open_in_new_rounded, size: 18), SizedBox(width: 10), Text('Abrir en una pestaña nueva')])),
      ],
    );
    if (identical(_menuContext, context)) {
      _menuOpen = false;
      _menuContext = null;
    }
    // mientras el menú está abierto el mouse no avisa que salió del ítem: se apaga el icono ↗ al cerrarlo
    if (mounted && _hover) setState(() => _hover = false);
    if (choice == 'tab') catalog_url.openModuleInNewTab(action.moduleKey);
  }

  @override
  Widget build(BuildContext context) {
    final fg = active ? const Color(0xFFB34A00) : const Color(0xFF3A3A38);
    final iconColor = active ? const Color(0xFFF2600C) : const Color(0xFF6B6B66);
    final content = Container(
      key: _boxKey,
      padding: EdgeInsets.symmetric(horizontal: collapsed ? 0 : 10, vertical: 9),
      alignment: collapsed ? Alignment.center : null,
      decoration: BoxDecoration(
        color: active ? const Color(0xFFFFE9DA) : null,
        borderRadius: BorderRadius.circular(9),
      ),
      child: collapsed
          ? Stack(
              alignment: Alignment.center,
              children: [
                Icon(action.icon, color: iconColor, size: 20),
                if (action.badge > 0)
                  Positioned(
                    top: -2,
                    right: 14,
                    child: Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        color: const Color(0xFFF2600C),
                        shape: BoxShape.circle,
                      ),
                    ),
                  ),
              ],
            )
          : Row(
              children: [
                Icon(action.icon, color: iconColor, size: 18),
                const SizedBox(width: 10),
                // el punto de "hay pedidos nuevos" va pegado al nombre (no al borde, donde está la flechita del submenú)
                Expanded(
                  child: Row(
                    children: [
                      Flexible(
                        child: Text(
                          action.label,
                          style: TextStyle(
                            color: fg,
                            fontSize: 13,
                            fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (action.badge > 0)
                        Container(
                          width: 8,
                          height: 8,
                          margin: const EdgeInsets.only(left: 8),
                          decoration: BoxDecoration(
                            color: const Color(0xFFF2600C),
                            shape: BoxShape.circle,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
    );
    // Varias pestañas a la vez (web): clic con Ctrl/Cmd/Shift, clic con la rueda o clic derecho → "Abrir en pestaña nueva".
    final kb = HardwareKeyboard.instance;
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: Listener(
      onPointerDown: (e) {
        if (e.kind == PointerDeviceKind.mouse && e.buttons == kMiddleMouseButton) catalog_url.openModuleInNewTab(action.moduleKey);
      },
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: () {
            if (kIsWeb && (kb.isControlPressed || kb.isMetaPressed || kb.isShiftPressed)) {
              catalog_url.openModuleInNewTab(action.moduleKey);
            } else {
              action.onTap();
            }
          },
          // el clic derecho lo atiende solo el oyente del documento (_handleContextMenu): si también se atendiera aquí,
          // un mismo clic abriría el menú y el oyente lo cerraría enseguida
          borderRadius: BorderRadius.circular(9),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: collapsed
                ? Tooltip(message: action.label, child: content)
                : content,
          ),
        ),
      ),
      ),
    );
  }
}
