import 'package:flutter/material.dart';

/// Un color distinto para cada estado del pedido; el mismo en las tarjetas, los filtros y los botones de todas las pantallas.
const Map<String, Color> kPedidoStatusColors = {
  'nuevo': Color(0xFF2563EB), // azul
  'aprobado': Color(0xFF7C3AED), // violeta
  'preparando': Color(0xFFCA8A04), // mostaza
  'preparado': Color(0xFF0D9488), // verde azulado
  'listo_despacho': Color(0xFFDB2777), // rosa (Facturado)
  'en_ruta': Color(0xFFF2600C), // naranja Diservenca
  'entregado': Color(0xFF16A34A), // verde
  'cancelado': Color(0xFFDC2626), // rojo
};
