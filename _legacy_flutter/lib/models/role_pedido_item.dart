/// Artículo de un pedido visto por una cuenta de rol
/// (get_role_pedido_items), con su progreso de escaneo.
class RolePedidoItem {
  final int id;
  final int? productId;
  final String productName;
  final String productSku;
  final int quantity;
  final int scannedQty;
  final String? barcode;
  final double unitPrice;
  final bool reviewed; // ya se escaneó o se escribió su cantidad
  final bool canPack; // solo los filtros (chicos) se pueden empacar juntos en una caja

  const RolePedidoItem({
    required this.id,
    this.productId,
    required this.productName,
    required this.productSku,
    required this.quantity,
    required this.scannedQty,
    this.barcode,
    this.unitPrice = 0,
    this.reviewed = false,
    this.canPack = false,
  });

  bool get isComplete => scannedQty >= quantity;

  /// Código que identifica este artículo al escanear: su código de
  /// barras propio si lo tiene, o si no, el SKU (que también es lo que
  /// codifica su QR generado).
  String get scanCode => (barcode != null && barcode!.isNotEmpty) ? barcode! : productSku;

  factory RolePedidoItem.fromJson(Map<String, dynamic> json) {
    return RolePedidoItem(
      id: json['id'] as int,
      productId: json['product_id'] as int?,
      productName: json['product_name'] as String? ?? '',
      productSku: json['product_sku'] as String? ?? '',
      quantity: (json['quantity'] as num?)?.toInt() ?? 0,
      scannedQty: (json['scanned_qty'] as num?)?.toInt() ?? 0,
      barcode: json['barcode'] as String?,
      unitPrice: (json['unit_price'] as num?)?.toDouble() ?? 0,
      reviewed: json['reviewed'] as bool? ?? false,
      canPack: json['can_pack'] as bool? ?? false,
    );
  }
}
