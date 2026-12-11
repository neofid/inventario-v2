class Client {
  final int? id;
  final String name;
  final String? contactName;
  final String? phone;
  final String? phone2; // segundo teléfono
  final String? email;
  final String? rif;
  final String? address;
  /// Dirección de despacho (puede ser distinta de la fiscal del RIF).
  final String? deliveryAddress;
  final int? sellerId;
  final bool active; // desactivado: no se elimina (tiene historial) pero no se usa en ventas ni pedidos
  final String status; // 'aprobado' | 'pendiente' (creado por un vendedor, falta que Oficina lo revise)
  final double? lat;
  final double? lng;
  final String? photoUrl;
  /// Archivo del RIF (imagen o PDF) y referencia comercial (opcional).
  final String? rifDocUrl;
  final String? commercialRef; // enlace del documento de la referencia comercial
  /// Límite que pidió el vendedor al crear el cliente (Oficina lo aprueba o lo ajusta en creditLimit).
  final double? requestedCreditLimit;
  final double? creditLimit;
  final int? creditDays;
  final int? zoneId;
  final DateTime? createdAt;
  final Map<String, dynamic>? pendingChanges;

  bool get isPending => status == 'pendiente';
  bool get hasPendingChanges => pendingChanges != null && pendingChanges!.isNotEmpty;

  Client({
    this.id,
    required this.name,
    this.contactName,
    this.phone,
    this.phone2,
    this.email,
    this.rif,
    this.address,
    this.deliveryAddress,
    this.sellerId,
    this.status = 'aprobado',
    this.active = true,
    this.lat,
    this.lng,
    this.photoUrl,
    this.rifDocUrl,
    this.commercialRef,
    this.requestedCreditLimit,
    this.creditLimit,
    this.creditDays,
    this.zoneId,
    this.createdAt,
    this.pendingChanges,
  });

  Client copyWith({
    int? id,
    String? name,
    String? contactName,
    String? phone,
    String? phone2,
    String? email,
    String? rif,
    String? address,
    String? deliveryAddress,
    int? sellerId,
    String? status,
    bool? active,
    double? lat,
    double? lng,
    String? photoUrl,
    String? rifDocUrl,
    String? commercialRef,
    double? creditLimit,
    int? creditDays,
    int? zoneId,
    bool clearSeller = false,
    bool clearCoords = false,
  }) {
    return Client(
      id: id ?? this.id,
      name: name ?? this.name,
      contactName: contactName ?? this.contactName,
      phone: phone ?? this.phone,
      phone2: phone2 ?? this.phone2,
      email: email ?? this.email,
      rif: rif ?? this.rif,
      address: address ?? this.address,
      deliveryAddress: deliveryAddress ?? this.deliveryAddress,
      sellerId: clearSeller ? null : (sellerId ?? this.sellerId),
      status: status ?? this.status,
      active: active ?? this.active,
      lat: clearCoords ? null : (lat ?? this.lat),
      lng: clearCoords ? null : (lng ?? this.lng),
      photoUrl: photoUrl ?? this.photoUrl,
      rifDocUrl: rifDocUrl ?? this.rifDocUrl,
      commercialRef: commercialRef ?? this.commercialRef,
      creditLimit: creditLimit ?? this.creditLimit,
      creditDays: creditDays ?? this.creditDays,
      zoneId: zoneId ?? this.zoneId,
      createdAt: createdAt,
      pendingChanges: pendingChanges,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'name': name,
      'contactName': contactName,
      'phone': phone,
      'phone2': phone2,
      'email': email,
      'rif': rif,
      'address': address,
      'deliveryAddress': deliveryAddress,
      'sellerId': sellerId,
      'status': status,
      'lat': lat,
      'lng': lng,
    };
  }

  factory Client.fromMap(Map<String, dynamic> map) {
    return Client(
      id: map['id'],
      name: map['name'] ?? '',
      contactName: map['contactName'],
      phone: map['phone'],
      phone2: map['phone2'],
      email: map['email'],
      rif: map['rif'],
      address: map['address'],
      deliveryAddress: map['deliveryAddress'],
      sellerId: map['sellerId'],
      status: map['status'] ?? 'aprobado',
      lat: (map['lat'] as num?)?.toDouble(),
      lng: (map['lng'] as num?)?.toDouble(),
    );
  }

  /// Formatea un teléfono venezolano mientras se escribe: (0414)-6593211.
  /// Solo deja dígitos (máximo 11): los paréntesis y el guión se ponen solos.
  static String formatPhone(String raw) {
    final t = raw.trimLeft();
    var digits = raw.replaceAll(RegExp(r'[^\d]'), '');
    // código de país: +58 424-7164578, 0058 424…, 58424… (12 dígitos) -> se quita y queda el número local
    final withCountry = t.startsWith('+58') || t.startsWith('0058') || (digits.startsWith('58') && digits.length >= 12);
    if (withCountry) {
      if (digits.startsWith('0058')) {
        digits = digits.substring(4);
      } else if (digits.startsWith('58')) {
        digits = digits.substring(2);
      }
      if (digits.isNotEmpty && !digits.startsWith('0')) digits = '0$digits';
    } else if (digits.length == 10 && digits.startsWith('4')) {
      digits = '0$digits'; // 4247164578 -> 04247164578
    }
    final d = digits.length > 11 ? digits.substring(0, 11) : digits;
    if (d.isEmpty) return '';
    if (d.length <= 4) return '($d';
    return '(${d.substring(0, 4)})-${d.substring(4)}';
  }

  /// Teléfono ya guardado, para mostrarlo con formato: si viene sin el cero
  /// inicial (4121234567) se le agrega; si no, solo se le da formato.
  static String displayPhone(String? raw) {
    if (raw == null || raw.trim().isEmpty) return '';
    var digits = raw.replaceAll(RegExp(r'[^\d]'), '');
    if (digits.length == 10 && !digits.startsWith('0')) digits = '0$digits';
    return formatPhone(digits);
  }

  /// Número para marcar una llamada en Venezuela: sin el cero inicial y con +58
  /// (04147895411 -> +584147895411). Si ya viene con 58 o +58 se respeta.
  static String callNumber(String raw) {
    var d = raw.replaceAll(RegExp(r'[^\d]'), '');
    if (d.startsWith('58') && d.length >= 12) d = d.substring(2);
    while (d.startsWith('0')) {
      d = d.substring(1);
    }
    return '+58$d';
  }

  /// Extrae solo letra y dígitos del RIF ingresado
  static String _cleanRif(String raw) {
    String letter = '';
    String digits = '';
    for (int i = 0; i < raw.toUpperCase().length; i++) {
      final c = raw.toUpperCase()[i];
      if (letter.isEmpty && 'VEJGP'.contains(c)) {
        letter = c;
      } else if (RegExp(r'\d').hasMatch(c)) {
        if (digits.length < 9) digits += c;
      }
    }
    return letter + digits;
  }

  /// Formatea mientras se escribe: V-26.655.484-9
  static String formatRif(String raw) {
    final clean = _cleanRif(raw);
    if (clean.isEmpty) return '';

    final letter = clean[0];
    if (clean.length == 1) return letter;

    final digits = clean.substring(1);
    final buf = StringBuffer(letter);
    buf.write('-');

    if (digits.length <= 2) {
      buf.write(digits);
    } else if (digits.length <= 5) {
      buf.write('${digits.substring(0, 2)}.${digits.substring(2)}');
    } else if (digits.length <= 8) {
      buf.write('${digits.substring(0, 2)}.${digits.substring(2, 5)}.${digits.substring(5)}');
    } else {
      buf.write('${digits.substring(0, 2)}.${digits.substring(2, 5)}.${digits.substring(5, 8)}-${digits[8]}');
    }

    return buf.toString();
  }

  /// Valida el RIF venezolano. Formato: [V|E|J|G|P]-XX.XXX.XXX-D
  static String? validateRif(String? value) {
    if (value == null || value.trim().isEmpty) return 'El RIF es obligatorio';

    final clean = _cleanRif(value.trim());

    if (!RegExp(r'^[VEJGP]\d{9}$').hasMatch(clean)) {
      return 'Formato inválido. Ej: J-12345678-0';
    }

    const letterValues = {'V': 1, 'E': 2, 'J': 3, 'G': 4, 'P': 5};
    const weights = [4, 3, 2, 7, 6, 5, 4, 3, 2];

    final letter = clean[0];
    final digits = clean.substring(1);

    int sum = letterValues[letter]! * weights[0];
    for (int i = 0; i < 8; i++) {
      sum += int.parse(digits[i]) * weights[i + 1];
    }

    final remainder = sum % 11;
    final checkDigit = remainder < 2 ? 0 : 11 - remainder;

    if (int.parse(digits[8]) != checkDigit) {
      return 'Dígito verificador incorrecto';
    }

    return null;
  }
}
