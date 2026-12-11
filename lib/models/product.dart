class Product {
  final int? id;
  final String name;
  final String sku;
  final double price;
  final int quantity;
  final int minStock;
  final String category;
  final String presentation;
  final String marca;
  final String? imagePath;
  final String? imagePath2;
  final String? imagePath3;
  final double averageCost;
  // Unidades por caja (ej. 12). 1 = el producto no se vende por caja, solo
  // por unidad, y no se muestra ningún selector al facturar. Cuando es > 1,
  // `price` representa el precio de la CAJA completa; el precio por unidad
  // suelta se calcula siempre como price / unitsPerBox.
  final int unitsPerBox;
  // Si es false, el producto ya no se distribuye (dejó de llegar o se
  // discontinuó): no aparece para venderlo/comprarlo, pero se conserva
  // junto con todo su historial (reportes, ventas, devoluciones, etc.).
  final bool active;
  // Código de barras / QR propio del producto (no se deriva del SKU).
  final String? barcode;
  // Peso por unidad en kg (para la capacidad de los camiones). Null = sin peso registrado.
  final double? weightKg;
  // Lugar del producto en el orden del catálogo (1, 2, 3…); null = sin ordenar (va al final).
  final int? sortOrder;
  // Detallado fijado por inventario (ej. 21 sueltas con cajas de 12): se muestra tal cual mientras el total siga cuadrando con cajas completas.
  final int? looseUnits;
  // Listas de precio por caja (o por unidad si no tiene caja): `price` es el Mayor 1; además Mayor 2 y Gran mayor.
  final double priceMayor2;
  final double priceGranMayor;
  // Precio especial "Por deterioro" (por caja): para unidades dañadas o sin caja. 0/null = este producto no tiene.
  final double? priceDeterioro;

  Product({
    this.id,
    required this.name,
    required this.sku,
    required this.price,
    required this.quantity,
    required this.minStock,
    required this.category,
    this.presentation = '',
    this.marca = '',
    this.imagePath,
    this.imagePath2,
    this.imagePath3,
    this.averageCost = 0.0,
    this.unitsPerBox = 1,
    this.active = true,
    this.barcode,
    this.weightKg,
    this.sortOrder,
    this.looseUnits,
    this.priceMayor2 = 0,
    this.priceGranMayor = 0,
    this.priceDeterioro,
  });

  /// Unidades sueltas (detallado) como se muestran: el detallado fijado si cuadra con cajas completas; si no, lo que sobra de armar cajas.
  int get looseCount {
    if (unitsPerBox <= 1) return 0;
    final l = looseUnits;
    if (l != null && l >= 0 && l <= quantity && (quantity - l) % unitsPerBox == 0) return l;
    return quantity % unitsPerBox;
  }

  /// Cajas completas como se muestran (con el detallado fijado, las cajas son las del inventario).
  int get boxCount => unitsPerBox <= 1 ? quantity : (quantity - looseCount) ~/ unitsPerBox;

  /// Peso de una unidad suelta: si el producto viene en cajas, el de la caja entre las unidades por caja.
  double? get unitWeightKg => weightKg == null ? null : (unitsPerBox > 1 ? weightKg! / unitsPerBox : weightKg);

  /// Las hasta 3 imágenes del producto, sin huecos (solo las que existen).
  List<String> get images =>
      [imagePath, imagePath2, imagePath3].whereType<String>().where((s) => s.isNotEmpty).toList();

  Product copyWith({
    int? id,
    String? name,
    String? sku,
    double? price,
    int? quantity,
    int? minStock,
    String? category,
    String? presentation,
    String? marca,
    String? imagePath,
    String? imagePath2,
    String? imagePath3,
    double? averageCost,
    int? unitsPerBox,
    bool? active,
    String? barcode,
    double? weightKg,
    int? sortOrder,
    int? looseUnits,
    double? priceMayor2,
    double? priceGranMayor,
    double? priceDeterioro,
  }) {
    return Product(
      id: id ?? this.id,
      name: name ?? this.name,
      sku: sku ?? this.sku,
      price: price ?? this.price,
      quantity: quantity ?? this.quantity,
      minStock: minStock ?? this.minStock,
      category: category ?? this.category,
      presentation: presentation ?? this.presentation,
      marca: marca ?? this.marca,
      imagePath: imagePath ?? this.imagePath,
      imagePath2: imagePath2 ?? this.imagePath2,
      imagePath3: imagePath3 ?? this.imagePath3,
      averageCost: averageCost ?? this.averageCost,
      unitsPerBox: unitsPerBox ?? this.unitsPerBox,
      active: active ?? this.active,
      barcode: barcode ?? this.barcode,
      weightKg: weightKg ?? this.weightKg,
      sortOrder: sortOrder ?? this.sortOrder,
      looseUnits: looseUnits ?? this.looseUnits,
      priceMayor2: priceMayor2 ?? this.priceMayor2,
      priceGranMayor: priceGranMayor ?? this.priceGranMayor,
      priceDeterioro: priceDeterioro ?? this.priceDeterioro,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'name': name,
      'sku': sku,
      'price': price,
      'quantity': quantity,
      'minStock': minStock,
      'category': category,
      'presentation': presentation,
      'marca': marca,
      'imagePath': imagePath,
      'imagePath2': imagePath2,
      'imagePath3': imagePath3,
      'average_cost': averageCost,
      'units_per_box': unitsPerBox,
      'active': active,
      'barcode': barcode,
      'weight_kg': weightKg,
    };
  }

  factory Product.fromMap(Map<String, dynamic> map) {
    return Product(
      id: map['id'],
      name: map['name'],
      sku: map['sku'],
      price: map['price']?.toDouble() ?? 0.0,
      quantity: map['quantity']?.toInt() ?? 0,
      minStock: map['minStock']?.toInt() ?? 0,
      category: map['category'] ?? '',
      presentation: map['presentation'] ?? '',
      marca: map['marca'] ?? '',
      imagePath: map['imagePath'],
      imagePath2: map['imagePath2'],
      imagePath3: map['imagePath3'],
      averageCost: map['average_cost']?.toDouble() ?? 0.0,
      unitsPerBox: map['units_per_box']?.toInt() ?? 1,
      active: map['active'] ?? true,
      barcode: map['barcode'] as String?,
      weightKg: (map['weight_kg'] as num?)?.toDouble(),
    );
  }
}
