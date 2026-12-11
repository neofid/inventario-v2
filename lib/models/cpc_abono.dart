class CpcAbono {
  final int? id;
  final int cuentaId;
  final double amount;
  final DateTime paymentDate;
  final String? notes;
  final String? receiptUrl;
  /// 'pago' (dinero cobrado) o 'devolucion' (nota de crédito: baja el saldo pero no es un cobro).
  final String kind;

  bool get isDevolucion => kind == 'devolucion';

  /// Baja el saldo de la factura pero no es dinero cobrado en este sistema: una devolución o un pago que ya se registró en el otro sistema.
  bool get isNotCollected => kind != 'pago';

  const CpcAbono({
    this.kind = 'pago',
    this.id,
    required this.cuentaId,
    required this.amount,
    required this.paymentDate,
    this.notes,
    this.receiptUrl,
  });

  factory CpcAbono.fromJson(Map<String, dynamic> json) => CpcAbono(
        id: json['id'] as int?,
        cuentaId: json['cuenta_id'] as int,
        amount: (json['amount'] as num).toDouble(),
        paymentDate: DateTime.parse(json['payment_date'] as String),
        notes: json['notes'] as String?,
        receiptUrl: json['receipt_url'] as String?,
        kind: json['kind'] as String? ?? 'pago',
      );

  Map<String, dynamic> toJson() => {
        'cuenta_id': cuentaId,
        'amount': amount,
        'payment_date': paymentDate.toIso8601String(),
        if (notes != null) 'notes': notes,
      };
}
