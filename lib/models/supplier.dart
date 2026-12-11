import 'client.dart';

class Supplier {
  final int? id;
  final String name;
  final String? contactName;
  final String? phone;
  final String? email;
  final String? rif;

  /// Proveedor del exterior (importaciones): su documento (RIF, ID, pasaporte u otro) es obligatorio pero NO se valida como RIF venezolano.
  final bool isForeign;
  final String? docType;

  /// 'comercial' (proveedor normal) u 'organismo' (Tesoro Nacional, SENIAT, aduana…: contablemente son impuestos y tasas por pagar).
  final String kind;

  Supplier({
    this.id,
    required this.name,
    this.contactName,
    this.phone,
    this.email,
    this.rif,
    this.isForeign = false,
    this.docType,
    this.kind = 'comercial',
  });

  Supplier copyWith({
    int? id,
    String? name,
    String? contactName,
    String? phone,
    String? email,
    String? rif,
    bool? isForeign,
    String? docType,
    String? kind,
  }) {
    return Supplier(
      id: id ?? this.id,
      name: name ?? this.name,
      contactName: contactName ?? this.contactName,
      phone: phone ?? this.phone,
      email: email ?? this.email,
      rif: rif ?? this.rif,
      isForeign: isForeign ?? this.isForeign,
      docType: docType ?? this.docType,
      kind: kind ?? this.kind,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'name': name,
      'contactName': contactName,
      'phone': phone,
      'email': email,
      'rif': rif,
      'isForeign': isForeign,
      'docType': docType,
      'kind': kind,
    };
  }

  factory Supplier.fromMap(Map<String, dynamic> map) {
    return Supplier(
      id: map['id'],
      name: map['name'] ?? '',
      contactName: map['contactName'],
      phone: map['phone'],
      email: map['email'],
      rif: map['rif'],
      isForeign: map['isForeign'] == true,
      docType: map['docType'],
      kind: (map['kind'] as String?) ?? 'comercial',
    );
  }

  // Reutiliza la validación y formato del RIF del modelo Client
  static String? validateRif(String? value) => Client.validateRif(value);
  static String formatRif(String raw) => Client.formatRif(raw);
}
