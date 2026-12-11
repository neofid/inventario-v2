/// Producto visible para una cuenta de rol (get_role_products): lo
/// mínimo para armar un pedido, sin costos ni datos de edición.
class RoleProduct {
  final int id;
  final String name;
  final String sku;
  final double price;
  final int quantity;
  final String category;
  final String marca;
  final int minStock;
  final int unitsPerBox;
  final List<String> imageUrls; // fotos del producto (hasta 3)
  final double? weightKg; // peso por unidad (null: sin registrar)
  /// Unidades apartadas en pedidos sin facturar. Solo lo ven Oficina y administradores; al vendedor le llega 0 y su `quantity` ya es lo DISPONIBLE.
  final int reserved;

  const RoleProduct({
    required this.id,
    required this.name,
    required this.sku,
    required this.price,
    required this.quantity,
    required this.category,
    required this.marca,
    this.minStock = 0,
    this.unitsPerBox = 1,
    this.imageUrls = const [],
    this.weightKg,
    this.reserved = 0,
  });

  factory RoleProduct.fromJson(Map<String, dynamic> json) {
    return RoleProduct(
      id: json['id'] as int,
      name: json['name'] as String? ?? '',
      sku: json['sku'] as String? ?? '',
      price: (json['price'] as num?)?.toDouble() ?? 0,
      quantity: (json['quantity'] as num?)?.toInt() ?? 0,
      category: json['category'] as String? ?? '',
      marca: json['marca'] as String? ?? '',
      minStock: (json['min_stock'] as num?)?.toInt() ?? 0,
      unitsPerBox: (json['units_per_box'] as num?)?.toInt() ?? 1,
      weightKg: (json['weight_kg'] as num?)?.toDouble(),
      reserved: (json['reserved'] as num?)?.toInt() ?? 0,
      imageUrls: [
        for (final k in ['image_url', 'image_url_2', 'image_url_3'])
          if ((json[k] as String?)?.trim().isNotEmpty ?? false) (json[k] as String).trim(),
      ],
    );
  }
}

/// Cliente visible para una cuenta de rol (get_role_clients).
class RoleClient {
  final int id;
  final String name;
  final String? rif;
  final String? phone;
  final String? phone2; // segundo teléfono
  final String? address;
  final String? deliveryAddress;
  final double? creditLimit;
  final String? contactName;
  final String? email;
  final double? lat;
  final double? lng;
  final int? sellerId;
  final String? sellerName;
  final String status; // 'aprobado' | 'pendiente'
  final bool active;
  final int? creditDays;
  final String? photoUrl;
  final String? rifDocUrl;
  final String? commercialRef;
  final double? requestedCreditLimit;
  final int? zoneId;
  final String? zoneName;
  final DateTime? createdAt;
  final Map<String, dynamic>? pendingChanges;

  bool get isPending => status == 'pendiente';
  bool get hasPendingChanges => pendingChanges != null && pendingChanges!.isNotEmpty;

  const RoleClient({
    required this.id,
    required this.name,
    this.rif,
    this.phone,
    this.phone2,
    this.address,
    this.deliveryAddress,
    this.creditLimit,
    this.contactName,
    this.email,
    this.lat,
    this.lng,
    this.sellerId,
    this.sellerName,
    this.status = 'aprobado',
    this.active = true,
    this.creditDays,
    this.photoUrl,
    this.rifDocUrl,
    this.commercialRef,
    this.requestedCreditLimit,
    this.zoneId,
    this.zoneName,
    this.createdAt,
    this.pendingChanges,
  });

  factory RoleClient.fromJson(Map<String, dynamic> json) {
    return RoleClient(
      id: json['id'] as int,
      name: json['name'] as String? ?? '',
      rif: json['rif'] as String?,
      phone: json['phone'] as String?,
      phone2: json['phone2'] as String?,
      address: json['address'] as String?,
      deliveryAddress: json['delivery_address'] as String?,
      creditLimit: (json['credit_limit'] as num?)?.toDouble(),
      contactName: json['contact_name'] as String?,
      email: json['email'] as String?,
      lat: (json['lat'] as num?)?.toDouble(),
      lng: (json['lng'] as num?)?.toDouble(),
      sellerId: (json['seller_id'] as num?)?.toInt(),
      sellerName: json['seller_name'] as String?,
      status: json['status'] as String? ?? 'aprobado',
      active: json['active'] as bool? ?? true,
      creditDays: (json['credit_days'] as num?)?.toInt(),
      photoUrl: json['photo_url'] as String?,
      rifDocUrl: json['rif_doc_url'] as String?,
      commercialRef: json['commercial_ref'] as String?,
      requestedCreditLimit: (json['requested_credit_limit'] as num?)?.toDouble(),
      zoneId: (json['zone_id'] as num?)?.toInt(),
      zoneName: json['zone_name'] as String?,
      createdAt: json['created_at'] == null ? null : DateTime.parse(json['created_at'] as String),
      pendingChanges: (json['pending_changes'] as Map?)?.cast<String, dynamic>(),
    );
  }
}
