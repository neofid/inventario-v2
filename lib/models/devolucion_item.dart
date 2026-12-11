class DevolucionItem {
  final int? id;
  final int? devolucionId;
  final int? productId;
  final String productName;
  final int quantity;
  final double unitPrice;
  final String? productSku; // código del producto (se llena al cargar)

  const DevolucionItem({
    this.id,
    this.devolucionId,
    this.productId,
    required this.productName,
    required this.quantity,
    required this.unitPrice,
    this.productSku,
  });

  double get subtotal => quantity * unitPrice;

  factory DevolucionItem.fromJson(Map<String, dynamic> json) => DevolucionItem(
        id: json['id'] as int?,
        devolucionId: json['devolucion_id'] as int?,
        productId: json['product_id'] as int?,
        productName: json['product_name'] as String? ?? '',
        quantity: json['quantity'] as int,
        unitPrice: (json['unit_price'] as num).toDouble(),
        productSku: json['sku_lookup'] as String?,
      );

  Map<String, dynamic> toJson(int devolucionId) => {
        'devolucion_id': devolucionId,
        'product_id': productId,
        'product_name': productName,
        'quantity': quantity,
        'unit_price': unitPrice,
        'subtotal': subtotal,
      };
}
