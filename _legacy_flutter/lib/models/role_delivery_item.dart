/// Artículo de un pedido durante la entrega (get_role_delivery_items):
/// el despachador debe volver a escanear cada uno antes de poder
/// marcar el pedido como entregado, para evitar despachar el pedido o
/// el producto equivocado.
class RoleDeliveryItem {
  final int id;
  final String productName;
  final String productSku;
  final int quantity;
  final int deliveredQty;
  final String? barcode;
  /// El despachador ya resolvió esta línea (completa, parcial o cero, siempre con motivo si no fue completa).
  final bool confirmed;
  final String? noEntregaReason;

  const RoleDeliveryItem({
    required this.id,
    required this.productName,
    required this.productSku,
    required this.quantity,
    required this.deliveredQty,
    this.barcode,
    this.confirmed = false,
    this.noEntregaReason,
  });

  /// Escaneo: completo cuando llegó a la cantidad. Sin escaneo: completo cuando el despachador ya lo confirmó
  /// (aunque haya entregado menos, con motivo).
  bool get isComplete => confirmed || deliveredQty >= quantity;
  bool get isShortfall => confirmed && deliveredQty < quantity;
  String get scanCode => (barcode != null && barcode!.isNotEmpty) ? barcode! : productSku;

  /// Aplica lo que el despachador ya hizo sin señal (todavía no confirmado por el servidor), para que la
  /// pantalla lo muestre igual mientras [PendingActions] lo sincroniza solo.
  RoleDeliveryItem withOverride({required int deliveredQty, String? reason, required bool confirmed}) => RoleDeliveryItem(
        id: id,
        productName: productName,
        productSku: productSku,
        quantity: quantity,
        deliveredQty: deliveredQty,
        barcode: barcode,
        confirmed: confirmed,
        noEntregaReason: reason,
      );

  factory RoleDeliveryItem.fromJson(Map<String, dynamic> json) {
    return RoleDeliveryItem(
      id: json['id'] as int,
      productName: json['product_name'] as String? ?? '',
      productSku: json['product_sku'] as String? ?? '',
      quantity: (json['quantity'] as num?)?.toInt() ?? 0,
      deliveredQty: (json['delivered_qty'] as num?)?.toInt() ?? 0,
      barcode: json['barcode'] as String?,
      confirmed: json['confirmed'] as bool? ?? false,
      noEntregaReason: json['no_entrega_reason'] as String?,
    );
  }
}

/// Entrega ya completada (get_role_delivery_history).
class RoleDeliveryRecord {
  final int id;
  final String? clientName;
  final String? clientAddress;
  final double total;
  final DateTime? deliveredAt;
  final String? deliveryPhotoUrl;

  const RoleDeliveryRecord({
    required this.id,
    this.clientName,
    this.clientAddress,
    required this.total,
    this.deliveredAt,
    this.deliveryPhotoUrl,
  });

  factory RoleDeliveryRecord.fromJson(Map<String, dynamic> json) {
    return RoleDeliveryRecord(
      id: json['id'] as int,
      clientName: json['client_name'] as String?,
      clientAddress: json['client_address'] as String?,
      total: (json['total'] as num?)?.toDouble() ?? 0,
      deliveredAt: json['delivered_at'] == null ? null : DateTime.parse(json['delivered_at'] as String),
      deliveryPhotoUrl: json['delivery_photo_url'] as String?,
    );
  }
}
