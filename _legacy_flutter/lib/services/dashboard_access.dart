/// Módulos del panel completo a los que tiene acceso la cuenta actual.
/// null = todos (dueño o viewer con acceso total). Una cuenta de rol con
/// módulos asignados ve el panel completo pero solo esos módulos.
class DashboardAccess {
  DashboardAccess._();
  static Set<String>? allowed;

  /// Submenús: se permiten si se permite su módulo padre.
  static const _parent = {'cobranza': 'cxc', 'rutas': 'pedidos', 'almacenes': 'pedidos', 'camiones': 'pedidos', 'despachadores': 'pedidos', 'vendedores': 'pedidos', 'credito': 'clientes', 'precios': 'ventas', 'lista_precios': 'ventas', 'ajustes_inventario': 'productos', 'bancos': 'cajachica', 'compras_locales': 'compras', 'compras_importaciones': 'compras', 'compras_historial': 'compras'};

  /// Un módulo se permite si está marcado (o su padre, en los submenús) y no se quitó con "-clave".
  static bool allows(String moduleKey) {
    if (allowed == null) return true;
    final k = _parent[moduleKey] ?? moduleKey;
    // "cxc_ver": Cuentas por Cobrar solo para consultar (se ve el módulo, pero no sus acciones ni la Cobranza)
    if (k == 'cxc' && moduleKey == 'cxc' && allowed!.contains('cxc_ver') && !allowed!.contains('-cxc')) return true;
    return allowed!.contains(k) && !allowed!.contains('-$moduleKey');
  }

  /// Cuentas por Cobrar solo para ver: sin registrar abonos, cobros, extender días, marcar pagado, corregir ni anular.
  static bool get cxcReadOnly => allowed != null && allowed!.contains('cxc_ver') && !allowed!.contains('cxc');

  static void reset() => allowed = null;
}
