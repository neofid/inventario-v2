class Seller {
  final int? id;
  final String name;
  final String? phone;
  final String? email;
  final bool active;

  const Seller({
    this.id,
    required this.name,
    this.phone,
    this.email,
    this.active = true,
  });

  factory Seller.fromMap(Map<String, dynamic> map) {
    return Seller(
      id: map['id'] as int?,
      name: map['name'] as String? ?? '',
      phone: map['phone'] as String?,
      email: map['email'] as String?,
      active: map['active'] as bool? ?? true,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'name': name,
      'phone': phone,
      'email': email,
      'active': active,
    };
  }
}
