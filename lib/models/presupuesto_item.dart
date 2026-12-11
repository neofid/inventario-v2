class PresupuestoItem {
  final int? id;
  final int? productId;
  final String productName;
  final int quantity;
  final double unitPrice;
  final double itemDiscount;
  final String? productSku; // código del producto (se llena al cargar)

  const PresupuestoItem({
    this.id,
    this.productId,
    required this.productName,
    required this.quantity,
    required this.unitPrice,
    this.itemDiscount = 0.0,
    this.productSku,
  });

  double get effectivePrice => unitPrice * (1.0 - itemDiscount / 100.0);
  double get subtotal => effectivePrice * quantity;

  factory PresupuestoItem.fromJson(Map<String, dynamic> json) => PresupuestoItem(
        id: json['id'] as int?,
        productId: json['product_id'] as int?,
        productName: json['product_name'] as String,
        quantity: json['quantity'] as int,
        unitPrice: (json['unit_price'] as num).toDouble(),
        itemDiscount: (json['item_discount'] as num?)?.toDouble() ?? 0.0,
        productSku: json['sku_lookup'] as String?,
      );

  Map<String, dynamic> toJson() => {
        if (productId != null) 'product_id': productId,
        'product_name': productName,
        'quantity': quantity,
        'unit_price': unitPrice,
        'item_discount': itemDiscount,
      };
}
