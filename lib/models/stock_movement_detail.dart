class StockMovementDetail {
  final int id;
  final int productId;
  final String productName;
  final int quantityChange;
  final String type;
  final String? notes;
  final DateTime timestamp;
  final String? supplierName;
  final String? supplierRif;
  final String? clientName;
  final String? clientRif;
  final String? sellerName;
  final double? unitPrice;
  final double? costAtSale;
  final String? purchaseId;
  final String? invoiceNumber;
  final int? saleNumber;
  final String? category;
  final String? marca;
  final String? productSku;
  final String? paymentMethod;
  final String? receiptUrl;
  // 'mostrario' cuando la venta se facturó desde el Mostrario detallados (mostrario_sale), en vez del
  // Almacén Principal -- una devolución de esa línea debe reingresar al mostrario, no al almacén principal.
  final String? warehouse;

  StockMovementDetail({
    required this.id,
    required this.productId,
    required this.productName,
    required this.quantityChange,
    required this.type,
    this.notes,
    required this.timestamp,
    this.supplierName,
    this.supplierRif,
    this.clientName,
    this.clientRif,
    this.sellerName,
    this.unitPrice,
    this.costAtSale,
    this.purchaseId,
    this.invoiceNumber,
    this.saleNumber,
    this.category,
    this.marca,
    this.productSku,
    this.paymentMethod,
    this.receiptUrl,
    this.warehouse,
  });

  factory StockMovementDetail.fromMap(Map<String, dynamic> map) {
    return StockMovementDetail(
      id: map['id'],
      productId: map['product_id'],
      productName: map['productName'],
      quantityChange: map['quantity_change'],
      type: map['type'],
      notes: map['notes'],
      timestamp: DateTime.parse(map['timestamp']),
      supplierName: map['supplierName'],
      supplierRif: map['supplierRif'],
      clientName: map['clientName'],
      clientRif: map['clientRif'],
      sellerName: map['sellerName'],
      unitPrice: map['unit_price'],
      costAtSale: map['cost_at_sale'],
      purchaseId: map['purchase_id'] as String?,
      invoiceNumber: map['invoice_number'] as String?,
      saleNumber: map['sale_number'] as int?,
      category: map['category'] as String?,
      marca: map['marca'] as String?,
      paymentMethod: map['payment_method'] as String?,
      receiptUrl: map['receipt_url'] as String?,
      warehouse: map['warehouse'] as String?,
    );
  }
}
