class CppAbono {
  final int? id;
  final int cuentaId;
  final double amount;
  final DateTime paymentDate;
  final String? notes;
  final String? receiptUrl;
  /// 'factura' = abono a la factura; 'gasto' = pago de un gasto (flete, Tesoro Nacional…) que también se descuenta de la factura.
  final String kind;

  const CppAbono({
    this.id,
    required this.cuentaId,
    required this.amount,
    required this.paymentDate,
    this.notes,
    this.receiptUrl,
    this.kind = 'factura',
  });

  factory CppAbono.fromJson(Map<String, dynamic> json) => CppAbono(
        id: json['id'] as int?,
        cuentaId: json['cuenta_id'] as int,
        amount: (json['amount'] as num).toDouble(),
        paymentDate: DateTime.parse(json['payment_date'] as String),
        notes: json['notes'] as String?,
        receiptUrl: json['receipt_url'] as String?,
        kind: (json['kind'] as String?) ?? 'factura',
      );
}
