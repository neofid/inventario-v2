import 'package:flutter/material.dart';
import '../screens/reset_password_screen.dart' show openChangeMyPassword;
import '../services/role_session.dart';
import 'admin_mode_switch.dart';
import '../services/catalog_url_web.dart' if (dart.library.io) '../services/catalog_url_stub.dart' as catalog_url;

/// Empuja [screen] conservando la barra lateral de escritorio (la misma
/// instancia de [RoleDesktopShell] solo cambia de contenido) en vez de
/// que la pantalla nueva ocupe el ancho completo sin ella. Usar esto en
/// vez de Navigator.push directo para cualquier pantalla a la que un rol
/// navegue desde su tablero (Rutas, Historial, editar pedido, etc.).
///
/// [route]: clave de la pantalla en la URL (#/r/clave): al refrescar la página vuelve a esa misma pantalla.
/// Al cerrarla, la URL vuelve a la de la pantalla anterior.
Future<T?> pushRoleScreen<T>(BuildContext context, Widget screen, {String? route}) async {
  var prev = route == null ? '' : catalog_url.getRawHash();
  // Al recargar la página se reabre la pantalla de la URL: esa misma dirección no es "la anterior"; al cerrarla se vuelve al inicio.
  if (route != null && (prev == '#/r/$route' || prev == '/r/$route')) prev = '';
  if (route != null) catalog_url.setRoleRoute(route);
  final r = await Navigator.of(context).push<T>(
    MaterialPageRoute(builder: (_) => RoleDesktopShell(child: screen)),
  );
  if (route != null) {
    if (prev.isEmpty) {
      catalog_url.clearModuleHash();
    } else {
      catalog_url.preserveHash(prev);
    }
  }
  return r;
}

/// Pantalla de rol que estaba abierta al cargar la página (de la URL), para volver a ella una sola vez.
class RoleRoutes {
  static String? pending;
}

/// Envuelve una pantalla de una cuenta de rol (Vendedor/Oficina/Almacén/
/// Despachador) con la misma barra lateral oscura del panel principal
/// (mismo color, mismo estilo de logo/cuenta), para que en escritorio se
/// vea como un módulo más de la app y no como una pantalla aparte. En
/// celular no se usa (cada pantalla ocupa toda la pantalla, igual que el
/// panel principal en móvil).
class RoleDesktopShell extends StatelessWidget {
  final Widget child;
  const RoleDesktopShell({super.key, required this.child});

  static const _kDesktopBreakpoint = 1000.0;

  static const _roleIcons = {
    'vendedor': Icons.point_of_sale_rounded,
    'oficina': Icons.business_center_rounded,
    'almacen': Icons.inventory_2_outlined,
    'despachador': Icons.local_shipping_outlined,
  };

  @override
  Widget build(BuildContext context) {
    final isDesktop = MediaQuery.of(context).size.width >= _kDesktopBreakpoint;
    if (!isDesktop) return child;
    return Scaffold(
      body: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const _RoleSidebar(),
          Expanded(child: child),
        ],
      ),
    );
  }
}

class _RoleSidebar extends StatelessWidget {
  const _RoleSidebar();

  @override
  Widget build(BuildContext context) {
    final title = RoleSession.companyName.isNotEmpty ? RoleSession.companyName : 'Inventario';
    // El ítem del menú dice "Pedidos" (el módulo), no el rol — el rol ya
    // se ve en el título de la pantalla ("Oficina · Empresa") y en el
    // nombre de la cuenta abajo; repetirlo aquí confundía ("el usuario
    // se llama oficina pero el módulo es el de pedidos").
    const roleLabel = 'Pedidos';
    final roleIcon = RoleDesktopShell._roleIcons[RoleSession.role] ?? Icons.receipt_long_outlined;

    return Container(
      width: 240,
      decoration: const BoxDecoration(color: Colors.white, border: Border(right: BorderSide(color: Color(0xFFEEEEEA)))),
      padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          // logo original de Diservenca, igual que en el módulo principal
          Image.asset('assets/diservenca_logo.png', width: 190, fit: BoxFit.contain,
              errorBuilder: (_, __, ___) => Text(title, textAlign: TextAlign.center, style: const TextStyle(color: Color(0xFF262626), fontWeight: FontWeight.w800, fontSize: 15))),
          const SizedBox(height: 10),
          const Divider(color: Color(0xFFE9E9E4), height: 1),
          const SizedBox(height: 6),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  margin: const EdgeInsets.symmetric(vertical: 2),
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFFE9DA),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Row(
                    children: [
                      Icon(roleIcon, color: const Color(0xFFF2600C), size: 20),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(roleLabel,
                            style: const TextStyle(color: Color(0xFFB34A00), fontWeight: FontWeight.w700, fontSize: 13)),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const Divider(color: Color(0xFFE9E9E4), height: 1),
          const SizedBox(height: 6),
          const AdminModeTile(dark: true),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            child: Row(
              children: [
                CircleAvatar(
                  radius: 12,
                  backgroundColor: const Color(0xFFFFE9DA),
                  child: Text(
                    RoleSession.displayName.isNotEmpty ? RoleSession.displayName[0].toUpperCase() : '?',
                    style: const TextStyle(color: Color(0xFFB34A00), fontSize: 11, fontWeight: FontWeight.w700),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    RoleSession.displayName.isNotEmpty ? RoleSession.displayName : 'Cuenta',
                    style: const TextStyle(color: Color(0xFF3A3A38), fontSize: 12, fontWeight: FontWeight.w600),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                Tooltip(
                  message: 'Cambiar mi contraseña',
                  child: Material(
                    color: Colors.transparent,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(8),
                      onTap: () => openChangeMyPassword(context),
                      child: const Padding(padding: EdgeInsets.all(4), child: Icon(Icons.key_rounded, size: 15, color: Color(0xFF6B6B66))),
                    ),
                  ),
                ),
                Material(
                  color: Colors.transparent,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(8),
                    onTap: () async {
                      await RoleSession.logout();
                    },
                    child: const Padding(
                      padding: EdgeInsets.all(4),
                      child: Icon(Icons.logout_rounded, size: 15, color: Color(0xFF6B6B66)),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
