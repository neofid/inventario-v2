/// Fila del tablero de una cuenta de rol (get_role_pedidos): versión
/// liviana de Pedido, ya filtrada y sin necesidad de cargar los
/// artículos (eso se pide aparte, solo al abrir el detalle).
class RolePedido {
  final int id;
  final String? clientName;
  final String? clientRif;
  final int? sellerId;
  final String? sellerName;
  final String status;
  final double total;
  final String? notes;
  final DateTime createdAt;
  final int itemCount;
  final DateTime? packedAt;
  final DateTime? deliveredAt;
  final String? clientPhone;
  final double weightKg; // peso del pedido (cantidad x peso por unidad de cada producto)
  final int missingWeight; // renglones cuyo producto no tiene peso registrado
  final int? zoneId; // zona (ruta designada) del cliente
  final String? zoneName;
  final bool invoiced; // facturado (confirmadas las existencias): solo estos pueden ir en una ruta

  const RolePedido({
    required this.id,
    this.clientName,
    this.clientRif,
    this.sellerId,
    this.sellerName,
    required this.status,
    required this.total,
    this.notes,
    required this.createdAt,
    required this.itemCount,
    this.packedAt,
    this.deliveredAt,
    this.clientPhone,
    this.weightKg = 0,
    this.missingWeight = 0,
    this.invoiced = true,
    this.zoneId,
    this.zoneName,
  });

  factory RolePedido.fromJson(Map<String, dynamic> json) {
    return RolePedido(
      id: json['id'] as int,
      clientName: json['client_name'] as String?,
      clientRif: json['client_rif'] as String?,
      sellerId: json['seller_id'] as int?,
      sellerName: json['seller_name'] as String?,
      status: json['status'] as String? ?? 'nuevo',
      total: (json['total'] as num?)?.toDouble() ?? 0,
      notes: json['notes'] as String?,
      createdAt: DateTime.parse(json['created_at'] as String),
      itemCount: (json['item_count'] as num?)?.toInt() ?? 0,
      packedAt: json['packed_at'] == null ? null : DateTime.parse(json['packed_at'] as String),
      deliveredAt: json['delivered_at'] == null ? null : DateTime.parse(json['delivered_at'] as String),
      weightKg: (json['weight_kg'] as num?)?.toDouble() ?? 0,
      missingWeight: (json['missing_weight'] as num?)?.toInt() ?? 0,
      invoiced: json['invoiced'] as bool? ?? true,
      zoneId: (json['zone_id'] as num?)?.toInt(),
      zoneName: json['zone_name'] as String?,
    );
  }
}
