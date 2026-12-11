/// Marca si la sesión actual es una cuenta "viewer" (acceso de solo
/// lectura, con login real, a los datos de otra empresa). Se usa para
/// que el panel completo (DashboardScreen y su barra lateral) se vea
/// exactamente igual al de una cuenta normal, pero Inventario y
/// Cuentas x Cobrar carguen los datos de la empresa vista en vez de
/// los propios (que no existen).
class ViewerSession {
  ViewerSession._();
  static bool active = false;

  static void reset() => active = false;
}
