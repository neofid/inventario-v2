class StockMovement {
  final int? id;
  final int productId;
  final int quantityChange; // Positivo para entradas, negativo para salidas
  final String type; // 'Entrada', 'Salida', 'Ajuste', etc.
  final String notes;
  final DateTime timestamp;
  final int? supplierId;
  final int? clientId;
  final double? unitPrice; // Costo para entradas, Precio de venta para salidas
  final double? costAtSale; // El average_cost del producto en el momento de la venta
  final String? purchaseId; // Agrupa todos los movimientos de una misma compra
  final String? invoiceNumber; // Número de factura opcional
  final int? saleNumber; // Consecutivo de nota de entrega
  final String? paymentMethod;
  final String? receiptUrl;
  final int? sellerId; // Vendedor que realizó la venta (solo para 'Salida')

  StockMovement({
    this.id,
    required this.productId,
    required this.quantityChange,
    required this.type,
    this.notes = '',
    required this.timestamp,
    this.supplierId,
    this.clientId,
    this.unitPrice,
    this.costAtSale,
    this.purchaseId,
    this.invoiceNumber,
    this.saleNumber,
    this.paymentMethod,
    this.receiptUrl,
    this.sellerId,
  });

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'product_id': productId,
      'quantity_change': quantityChange,
      'type': type,
      'notes': notes,
      'timestamp': timestamp.toIso8601String(),
      'supplier_id': supplierId,
      'client_id': clientId,
      'unit_price': unitPrice,
      'cost_at_sale': costAtSale,
      'purchase_id': purchaseId,
      'invoice_number': invoiceNumber,
      'sale_number': saleNumber,
      'payment_method': paymentMethod,
      'receipt_url': receiptUrl,
      'seller_id': sellerId,
    };
  }

  factory StockMovement.fromMap(Map<String, dynamic> map) {
    return StockMovement(
      id: map['id'] as int?,
      productId: map['product_id'] as int,
      quantityChange: map['quantity_change'] as int,
      type: map['type'] as String,
      notes: map['notes'] as String,
      timestamp: DateTime.parse(map['timestamp'] as String),
      supplierId: map['supplier_id'] as int?,
      clientId: map['client_id'] as int?,
      unitPrice: map['unit_price'] as double?,
      costAtSale: map['cost_at_sale'] as double?,
      purchaseId: map['purchase_id'] as String?,
      invoiceNumber: map['invoice_number'] as String?,
      saleNumber: map['sale_number'] as int?,
      paymentMethod: map['payment_method'] as String?,
      receiptUrl: map['receipt_url'] as String?,
      sellerId: map['seller_id'] as int?,
    );
  }
}