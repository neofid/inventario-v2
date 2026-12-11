import 'devolucion_item.dart';

class Devolucion {
  final int? id;
  final String? userId;
  final int devolucionNumber;
  final String? salePurchaseId;
  final int? saleNumber;
  final int? clientId;
  final String? clientName;
  final String? clientRif;
  final double totalAmount;
  final String? notes;
  final DateTime createdAt;
  final List<DevolucionItem> items;
  final String? sellerName;
  final String? requestedByName;
  final String? approvedByName;

  const Devolucion({
    this.id,
    this.userId,
    required this.devolucionNumber,
    this.salePurchaseId,
    this.saleNumber,
    this.clientId,
    this.clientName,
    this.clientRif,
    required this.totalAmount,
    this.notes,
    required this.createdAt,
    this.items = const [],
    this.sellerName,
    this.requestedByName,
    this.approvedByName,
  });

  factory Devolucion.fromJson(Map<String, dynamic> json,
      {List<DevolucionItem> items = const []}) =>
      Devolucion(
        id: json['id'] as int?,
        userId: json['user_id'] as String?,
        devolucionNumber: json['devolucion_number'] as int,
        salePurchaseId: json['sale_purchase_id'] as String?,
        saleNumber: json['sale_number'] as int?,
        clientId: json['client_id'] as int?,
        clientName: json['client_name'] as String?,
        clientRif: json['client_rif'] as String?,
        totalAmount: (json['total_amount'] as num).toDouble(),
        notes: json['notes'] as String?,
        createdAt: DateTime.parse(json['created_at'] as String),
        items: items,
        sellerName: json['seller_name'] as String?,
        requestedByName: json['requested_by_name'] as String?,
        approvedByName: json['approved_by_name'] as String?,
      );
}
