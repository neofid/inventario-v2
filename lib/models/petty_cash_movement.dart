enum PettyCashType { ingreso, retiro, depositoCajaFuerte }

extension PettyCashTypeX on PettyCashType {
  String get dbValue {
    switch (this) {
      case PettyCashType.ingreso:
        return 'ingreso';
      case PettyCashType.retiro:
        return 'retiro';
      case PettyCashType.depositoCajaFuerte:
        return 'deposito_caja_fuerte';
    }
  }

  static PettyCashType fromDb(String value) {
    switch (value) {
      case 'retiro':
        return PettyCashType.retiro;
      case 'deposito_caja_fuerte':
        return PettyCashType.depositoCajaFuerte;
      default:
        return PettyCashType.ingreso;
    }
  }

  String get label {
    switch (this) {
      case PettyCashType.ingreso:
        return 'Ingreso';
      case PettyCashType.retiro:
        return 'Retiro';
      case PettyCashType.depositoCajaFuerte:
        return 'Entrega a caja mayor';
    }
  }
}

class PettyCashMovement {
  final int? id;
  final PettyCashType type;
  final String currency; // 'USD' | 'COP'
  final double amount;
  final String? concept;
  final String? notes; // observación opcional
  final int? sellerId; // Vendedor asociado (usado para sugerir monto en ingresos)
  final String? sellerName;
  final int? receiptNumber;
  final String? amountInWords;
  // Quién entrega el dinero (persona registrada o texto libre)
  final String? deliveredBy;
  final int? deliveredBySellerId;
  final String? deliveredBySellerName;
  // Quién recibe el dinero (persona registrada o texto libre)
  final String? receivedBy;
  final int? receivedBySellerId;
  final String? receivedBySellerName;
  // Solo para préstamos a socios/personal: a quién se le carga la deuda, cuando es distinto de quien recibe el dinero
  final String? debtorName;
  // Solo para COP: tasa (COP por 1 USD) a la que se recibió/entregó ese efectivo
  final double? exchangeRate;
  // Desglose de billetes: { "100000": 5, "50000": 2, ... }
  final Map<String, int>? billBreakdown;
  final int? entregaId; // entrega de efectivo de un vendedor que originó este ingreso
  final DateTime movementDate;
  final DateTime? createdAt;
  final List<String> receipts; // screenshots y comprobantes adjuntos
  // true si en realidad es un gasto en Bs pagado desde una cuenta bancaria (bank_movements,
  // no petty_cash_movements): solo para mostrarlo en la lista/impresión de Caja principal,
  // nunca se edita ni se le adjuntan recibos desde aquí (eso se hace desde Bancos).
  final bool fromBank;
  final String? bankAccountLabel;

  const PettyCashMovement({
    this.id,
    required this.type,
    required this.currency,
    required this.amount,
    this.concept,
    this.notes,
    this.sellerId,
    this.sellerName,
    this.receiptNumber,
    this.amountInWords,
    this.deliveredBy,
    this.deliveredBySellerId,
    this.deliveredBySellerName,
    this.receivedBy,
    this.receivedBySellerId,
    this.receivedBySellerName,
    this.debtorName,
    this.exchangeRate,
    this.billBreakdown,
    this.entregaId,
    required this.movementDate,
    this.createdAt,
    this.receipts = const [],
    this.fromBank = false,
    this.bankAccountLabel,
  });

  factory PettyCashMovement.fromMap(Map<String, dynamic> map) {
    return PettyCashMovement(
      id: map['id'] as int?,
      type: PettyCashTypeX.fromDb(map['type'] as String? ?? 'ingreso'),
      currency: map['currency'] as String? ?? 'USD',
      amount: (map['amount'] as num?)?.toDouble() ?? 0,
      concept: map['concept'] as String?,
      notes: map['notes'] as String?,
      sellerId: map['seller_id'] as int?,
      sellerName: (map['sellers'] as Map<String, dynamic>?)?['name'] as String?,
      receiptNumber: map['receipt_number'] as int?,
      amountInWords: map['amount_in_words'] as String?,
      deliveredBy: map['delivered_by'] as String?,
      deliveredBySellerId: map['delivered_by_seller_id'] as int?,
      deliveredBySellerName:
          (map['delivered_seller'] as Map<String, dynamic>?)?['name'] as String?,
      receivedBy: map['received_by'] as String?,
      receivedBySellerId: map['received_by_seller_id'] as int?,
      receivedBySellerName:
          (map['received_seller'] as Map<String, dynamic>?)?['name'] as String?,
      debtorName: map['debtor_name'] as String?,
      exchangeRate: (map['exchange_rate'] as num?)?.toDouble(),
      billBreakdown: (map['bill_breakdown'] as Map<String, dynamic>?)
          ?.map((k, v) => MapEntry(k, (v as num).toInt())),
      entregaId: (map['entrega_id'] as num?)?.toInt(),
      movementDate: DateTime.parse(map['movement_date'] as String),
      createdAt: map['created_at'] != null
          ? DateTime.parse(map['created_at'] as String)
          : null,
      receipts: [for (final u in (map['receipts'] as List? ?? const [])) '$u'],
    );
  }

  /// Convierte una fila de bank_movements (gasto en Bs registrado desde la Caja principal,
  /// account='bs') al mismo modelo, solo para mostrarla junto a los demás movimientos.
  factory PettyCashMovement.fromBankGastoMap(Map<String, dynamic> map) {
    return PettyCashMovement(
      id: map['id'] as int?,
      type: PettyCashType.retiro,
      currency: 'VES',
      amount: (map['amount'] as num?)?.toDouble() ?? 0,
      concept: map['concept'] as String?,
      notes: map['notes'] as String?,
      movementDate: DateTime.parse(map['movement_date'] as String),
      createdAt: map['created_at'] != null ? DateTime.parse(map['created_at'] as String) : null,
      fromBank: true,
      bankAccountLabel: (map['payment_accounts'] as Map<String, dynamic>?)?['label'] as String?,
    );
  }
}
