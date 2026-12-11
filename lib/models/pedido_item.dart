class PedidoItem {
  final int? id;
  final int? pedidoId;
  final int? productId;
  final String productName;
  final String productSku;
  final int quantity;
  final double unitPrice;
  final int scannedQty; // lo que Almacén preparó
  final bool reviewed; // Almacén ya anotó la cantidad de este artículo
  final double? weightKg; // peso de lo que se vende (la caja si viene en cajas); null: el producto no tiene peso registrado
  final int deliveredQty; // lo que el despachador entregó de verdad
  final bool deliveryConfirmed; // el despachador ya resolvió esta línea (completa, parcial o cero)
  final String? noEntregaReason; // motivo de lo que faltó, si deliveredQty < quantity

  const PedidoItem({
    this.id,
    this.pedidoId,
    this.productId,
    required this.productName,
    required this.productSku,
    required this.quantity,
    required this.unitPrice,
    this.scannedQty = 0,
    this.reviewed = false,
    this.weightKg,
    this.deliveredQty = 0,
    this.deliveryConfirmed = false,
    this.noEntregaReason,
  });

  double get subtotal => unitPrice * quantity;
  bool get isShortfall => deliveryConfirmed && deliveredQty < quantity;

  /// [weights]: peso por producto (id → kg); el pedido no guarda el peso, sale del producto.
  factory PedidoItem.fromJson(Map<String, dynamic> json, {Map<int, double>? weights}) {
    return PedidoItem(
      id: json['id'] as int?,
      pedidoId: json['pedido_id'] as int?,
      productId: json['product_id'] as int?,
      productName: json['product_name'] as String? ?? '',
      productSku: json['product_sku'] as String? ?? '',
      quantity: (json['quantity'] as num?)?.toInt() ?? 1,
      unitPrice: (json['unit_price'] as num?)?.toDouble() ?? 0,
      scannedQty: (json['scanned_qty'] as num?)?.toInt() ?? 0,
      reviewed: json['scanned_at'] != null,
      weightKg: weights?[json['product_id'] as int?],
      deliveredQty: (json['delivered_qty'] as num?)?.toInt() ?? 0,
      deliveryConfirmed: json['delivery_confirmed'] as bool? ?? false,
      noEntregaReason: json['no_entrega_reason'] as String?,
    );
  }
}
