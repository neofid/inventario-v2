/// Zona geográfica de la empresa (p. ej. Ureña, Rubio): agrupa a los clientes
/// para filtrarlos y para planificar rutas.
class Zone {
  final int id;
  final String name;
  const Zone({required this.id, required this.name});

  factory Zone.fromJson(Map<String, dynamic> json) =>
      Zone(id: (json['id'] as num).toInt(), name: json['name'] as String? ?? '');
}
