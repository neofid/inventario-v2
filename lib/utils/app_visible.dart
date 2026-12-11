import 'package:flutter/widgets.dart';

/// La app está a la vista (pestaña o pantalla activa). Los refrescos automáticos se saltan cuando no lo está:
/// con datos móviles de pago, consultar cada pocos segundos a una app que nadie está mirando gasta MB sin servir de nada.
bool appIsVisible() {
  final s = WidgetsBinding.instance.lifecycleState;
  return s == null || s == AppLifecycleState.resumed;
}
