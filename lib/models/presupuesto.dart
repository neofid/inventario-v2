import 'presupuesto_item.dart';

class Presupuesto {
  final int? id;
  final String? userId;
  final int presupuestoNumber;
  final int? clientId;
  final String? clientName;
  final String? clientRif;
  final DateTime timestamp;
  final List<PresupuestoItem> items;
  final int? sellerId;
  final String? sellerName;
  /// 'pendiente' (recién creada) | 'aprobada' (el cliente dijo que sí) | 'rechazada' (el cliente dijo que no).
  final String status;
  /// Pedido que salió de esta cotización una vez aprobada, o null si todavía no se ha convertido.
  final int? pedidoId;

  const Presupuesto({
    this.id,
    this.userId,
    required this.presupuestoNumber,
    this.clientId,
    this.clientName,
    this.clientRif,
    required this.timestamp,
    this.items = const [],
    this.sellerId,
    this.sellerName,
    this.status = 'pendiente',
    this.pedidoId,
  });

  double get total => items.fold(0.0, (sum, item) => sum + item.subtotal);
  bool get isPendiente => status == 'pendiente';
  bool get isAprobada => status == 'aprobada';
  bool get isRechazada => status == 'rechazada';
  bool get isConvertida => pedidoId != null;
}
