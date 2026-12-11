import 'package:flutter/material.dart';

/// Tasas con las que se convierte lo cobrado a dólares.
class CobranzaRates {
  final double? cop; // pesos por dólar (tasa de la empresa)
  final double? ves; // bolívares por USDT (Binance P2P)
  final String vesSource;
  final DateTime? vesFetchedAt;
  const CobranzaRates({this.cop, this.ves, this.vesSource = '', this.vesFetchedAt});

  double? rateFor(String currency) => switch (currency) {
        'USD' => 1,
        'COP' => cop,
        'VES' => ves,
        _ => null,
      };
}

/// Métodos de pago que acepta la cobranza.
class CobranzaMethod {
  final String key;
  final String label;
  final List<String> currencies; // monedas posibles (la primera es la predeterminada)
  final bool cash; // efectivo: queda en tránsito con el vendedor
  final IconData icon;
  final int? id; // método configurado en Bancos (null = los de siempre, sin configurar)
  const CobranzaMethod(this.key, this.label, this.currencies, this.cash, this.icon, {this.id});
}

const kCobranzaMethods = <CobranzaMethod>[
  CobranzaMethod('efectivo', 'Efectivo', ['USD', 'COP'], true, Icons.payments_outlined),
  CobranzaMethod('zelle', 'Zelle', ['USD'], false, Icons.account_balance_outlined),
  CobranzaMethod('binance_pay', 'Binance Pay', ['USD'], false, Icons.currency_bitcoin_rounded),
  CobranzaMethod('transferencia_ves', 'Transferencia en Bs', ['VES'], false, Icons.swap_horiz_rounded),
  CobranzaMethod('bancolombia', 'Bancolombia', ['COP'], false, Icons.account_balance_rounded),
  CobranzaMethod('otro', 'Otro', ['USD', 'COP', 'VES'], false, Icons.more_horiz_rounded),
  CobranzaMethod('saldo_favor', 'Saldo a favor', ['USD'], false, Icons.account_balance_wallet_outlined),
];

CobranzaMethod methodByKey(String key) => kCobranzaMethods.firstWhere((m) => m.key == key, orElse: () => kCobranzaMethods.firstWhere((m) => m.key == 'otro'));

/// Una corrección hecha a un pago antes de aprobarlo (queda el motivo, quién la hizo y el monto antes y después).
class PagoEdit {
  final String reason;
  final String by;
  final DateTime at;
  final double? oldAmount;
  final double? newAmount;
  final String currency;
  const PagoEdit({required this.reason, required this.by, required this.at, this.oldAmount, this.newAmount, this.currency = 'USD'});

  /// "Corregido por Wilmara el 21/10/2026 12:23: motivo (monto de 225 a 25)".
  String get text {
    String two(int n) => n.toString().padLeft(2, '0');
    final when = '${two(at.day)}/${two(at.month)}/${at.year} ${two(at.hour)}:${two(at.minute)}';
    final change = (oldAmount != null && newAmount != null && (oldAmount! - newAmount!).abs() > 0.0001)
        ? ' (monto de ${oldAmount!.toStringAsFixed(2)} a ${newAmount!.toStringAsFixed(2)} $currency)'
        : '';
    return 'Corregido por ${by.isEmpty ? 'Usuario' : by} el $when: $reason$change';
  }
}

/// Un pago de una cobranza (una factura puede tener varios, con distinto método y moneda).
class CobranzaPago {
  final int id;
  final int cobranzaId;
  final int cuentaId;
  final int? saleNumber;
  final int? clientId;
  final String clientName;
  final int? sellerId;
  final String? sellerName;
  final String method;
  final String currency;
  final double amount;
  final double rate;
  final double amountUsd;
  final List<String> photos;
  final String status; // en_transito | por_confirmar | recibido | confirmado | rechazado
  final String? note;
  final DateTime createdAt;
  final DateTime? reviewedAt;
  final String? rejectReason;
  final double invoiceTotal;
  final double invoicePaid;
  final String? reference;
  final DateTime? proofDate;
  final double? detectedAmount;
  final bool mismatch; // el monto del comprobante no coincide con el cobrado
  final String? authorizedNote;
  final String? senderName;
  final String? methodName; // nombre del método configurado (p. ej. "PayPal")
  final int? accountId;
  final String? accountLabel; // a qué cuenta se pagó (p. ej. "Zelle – Cuenta 1")
  final double creditUsd; // excedente que realmente queda como saldo a favor (lo aplicado solo a otras facturas no cuenta)
  final int? sourcePagoId; // si es un abono automático con el excedente de otro pago
  final List<({int? cuentaId, int? saleNumber, double usd})> excessApplied; // pedidos a los que se aplicó el excedente de este pago
  final List<({int? cuentaId, int? saleNumber, double usd})> invoices;
  final String paymentType; // 'credito' o 'contado' (la venta se cobra al entregar)

  const CobranzaPago({
    required this.id,
    required this.cobranzaId,
    required this.cuentaId,
    this.saleNumber,
    this.clientId,
    required this.clientName,
    this.sellerId,
    this.sellerName,
    required this.method,
    required this.currency,
    required this.amount,
    required this.rate,
    required this.amountUsd,
    required this.photos,
    required this.status,
    this.note,
    required this.createdAt,
    this.reviewedAt,
    this.rejectReason,
    required this.invoiceTotal,
    required this.invoicePaid,
    this.reference,
    this.proofDate,
    this.detectedAmount,
    this.mismatch = false,
    this.authorizedNote,
    this.senderName,
    this.methodName,
    this.accountId,
    this.accountLabel,
    this.creditUsd = 0,
    this.sourcePagoId,
    this.excessApplied = const [],
    this.invoices = const [],
    this.paymentType = 'credito',
  });

  factory CobranzaPago.fromJson(Map<String, dynamic> j) => CobranzaPago(
        id: (j['pago_id'] as num).toInt(),
        cobranzaId: (j['cobranza_id'] as num).toInt(),
        cuentaId: (j['cuenta_id'] as num).toInt(),
        saleNumber: (j['sale_number'] as num?)?.toInt(),
        clientId: (j['client_id'] as num?)?.toInt(),
        clientName: j['client_name'] as String? ?? 'Sin cliente',
        sellerId: (j['seller_id'] as num?)?.toInt(),
        sellerName: j['seller_name'] as String?,
        method: j['method'] as String? ?? 'otro',
        currency: j['currency'] as String? ?? 'USD',
        amount: (j['amount'] as num).toDouble(),
        rate: (j['rate'] as num).toDouble(),
        amountUsd: (j['amount_usd'] as num).toDouble(),
        photos: [for (final p in (j['photos'] as List? ?? const [])) '$p'],
        status: j['status'] as String? ?? 'por_confirmar',
        note: j['note'] as String?,
        createdAt: DateTime.parse(j['created_at'] as String).toLocal(),
        reviewedAt: j['reviewed_at'] == null ? null : DateTime.parse(j['reviewed_at'] as String).toLocal(),
        rejectReason: j['reject_reason'] as String?,
        invoiceTotal: (j['invoice_total'] as num?)?.toDouble() ?? 0,
        invoicePaid: (j['invoice_paid'] as num?)?.toDouble() ?? 0,
        reference: j['reference'] as String?,
        proofDate: j['proof_date'] == null ? null : DateTime.tryParse('${j['proof_date']}'),
        detectedAmount: (j['detected_amount'] as num?)?.toDouble(),
        mismatch: j['mismatch'] as bool? ?? false,
        authorizedNote: j['authorized_note'] as String?,
        senderName: j['sender_name'] as String?,
        methodName: j['method_label'] as String?,
        accountId: (j['account_id'] as num?)?.toInt(),
        accountLabel: j['account_label'] as String?,
        creditUsd: (j['credit_usd'] as num?)?.toDouble() ?? 0,
        sourcePagoId: (j['source_pago_id'] as num?)?.toInt(),
        paymentType: j['payment_type'] as String? ?? 'credito',
        excessApplied: [
          for (final i in (j['excess_applied'] as List? ?? const []))
            (
              cuentaId: ((i as Map)['cuenta_id'] as num?)?.toInt(),
              saleNumber: (i['sale_number'] as num?)?.toInt(),
              usd: (i['usd'] as num?)?.toDouble() ?? 0,
            ),
        ],
        invoices: [
          for (final i in (j['invoices'] as List? ?? const []))
            (
              cuentaId: ((i as Map)['cuenta_id'] as num?)?.toInt(),
              saleNumber: (i['sale_number'] as num?)?.toInt(),
              usd: (i['usd'] as num?)?.toDouble() ?? 0,
            ),
        ],
      );

  bool get isContado => paymentType == 'contado';
  bool get isCash => method == 'efectivo';

  /// "Excedente aplicado a: #12067 \$12.00, #11800 \$60.00" (null si no hubo).
  String? get excessAppliedText => excessApplied.isEmpty
      ? null
      : excessApplied.map((i) => '#${i.saleNumber ?? i.cuentaId} \$${i.usd.toStringAsFixed(2)}').join(', ');

  /// Pago que cubre más de una factura.
  bool get coversSeveral => invoices.length > 1;

  /// Facturas a las que se aplica (las de este pago, o la única de las cobranzas antiguas).
  List<int> get cuentaIds => invoices.isEmpty ? [cuentaId] : [for (final i in invoices) if (i.cuentaId != null) i.cuentaId!];
  /// Saldo a favor que ya es real: solo cuando el pago está recibido o confirmado (antes es solo una previsión).
  double get creditShown => (status == 'confirmado' || status == 'recibido') ? creditUsd : 0;

  String get methodLabel => (methodName ?? '').isNotEmpty ? methodName! : methodByKey(method).label;

  String get statusLabel => switch (status) {
        'en_transito' => 'En tránsito',
        'por_confirmar' => 'Por confirmar',
        'recibido' => 'Recibido en oficina',
        'confirmado' => 'Confirmado',
        'rechazado' => 'Rechazado',
        _ => status,
      };

  Color get statusColor => switch (status) {
        'en_transito' => const Color(0xFFF59E0B),
        'por_confirmar' => const Color(0xFF3B82F6),
        'recibido' => const Color(0xFF0891B2), // recibido en oficina (efectivo): turquesa, distinto del verde de confirmado
        'confirmado' => const Color(0xFF10B981),
        'rechazado' => const Color(0xFFEF4444),
        _ => Colors.grey,
      };
}

/// Línea de pago que arma el vendedor antes de registrar la cobranza.
class CobranzaDraftLine {
  final String method;
  final String currency;
  final double amount;
  final List<String> photos;
  // Lectura del comprobante (solo pagos digitales)
  final String? reference;
  final DateTime? proofDate;
  final double? detectedAmount;
  final List<String> photoHashes;
  final String? senderName;
  final String? detectedCurrency; // lo que dijo el comprobante: USD, USDT o VES
  final int? methodId; // método configurado en Bancos
  final String? methodName;
  final int? accountId; // cuenta destino elegida
  final String? accountLabel;
  /// Solo si quien registra puede marcarlo: true = el pago ya está confirmado (se acredita al registrar); false = queda por confirmar.
  final bool? confirmed;
  /// Tasa a la que realmente se recibió el pago (pesos o bolívares por dólar), si es distinta a la del día. Solo la pueden poner administradores
  /// o quien tenga el permiso «cobranza_tasa»; el servidor también lo exige. Nulo = tasa del día.
  final double? rate;
  /// Comisión que cobra el banco al recibir un Pago móvil (en bolívares). El pago queda por su monto completo y el movimiento del banco entra neto.
  final double? commission;
  const CobranzaDraftLine({
    required this.method,
    required this.currency,
    required this.amount,
    required this.photos,
    this.reference,
    this.proofDate,
    this.detectedAmount,
    this.photoHashes = const [],
    this.senderName,
    this.detectedCurrency,
    this.methodId,
    this.methodName,
    this.accountId,
    this.accountLabel,
    this.confirmed,
    this.rate,
    this.commission,
  });

  CobranzaDraftLine withConfirmed(bool? c) => CobranzaDraftLine(
        method: method, currency: currency, amount: amount, photos: photos, reference: reference, proofDate: proofDate, detectedAmount: detectedAmount,
        photoHashes: photoHashes, senderName: senderName, detectedCurrency: detectedCurrency, methodId: methodId, methodName: methodName,
        accountId: accountId, accountLabel: accountLabel, confirmed: c, rate: rate, commission: commission,
      );

  /// Para guardar lo cargado a medias (si se recarga la página, no se pierde).
  Map<String, dynamic> toDraft() => {
        'method': method, 'currency': currency, 'amount': amount, 'photos': photos, 'reference': reference,
        'proof_date': proofDate?.toIso8601String(), 'detected_amount': detectedAmount, 'hashes': photoHashes, 'sender': senderName,
        'detected_currency': detectedCurrency, 'method_id': methodId, 'method_name': methodName, 'account_id': accountId, 'account_label': accountLabel,
        'confirmed': confirmed, 'rate': rate, 'commission': commission,
      };

  factory CobranzaDraftLine.fromDraft(Map<String, dynamic> j) => CobranzaDraftLine(
        method: j['method'] as String,
        currency: j['currency'] as String,
        amount: (j['amount'] as num).toDouble(),
        photos: [for (final x in (j['photos'] as List? ?? const [])) '$x'],
        reference: j['reference'] as String?,
        proofDate: j['proof_date'] == null ? null : DateTime.tryParse('${j['proof_date']}'),
        detectedAmount: (j['detected_amount'] as num?)?.toDouble(),
        photoHashes: [for (final x in (j['hashes'] as List? ?? const [])) '$x'],
        senderName: j['sender'] as String?,
        detectedCurrency: j['detected_currency'] as String?,
        methodId: (j['method_id'] as num?)?.toInt(),
        methodName: j['method_name'] as String?,
        accountId: (j['account_id'] as num?)?.toInt(),
        accountLabel: j['account_label'] as String?,
        confirmed: j['confirmed'] as bool?,
        rate: (j['rate'] as num?)?.toDouble(),
        commission: (j['commission'] as num?)?.toDouble(),
      );

  /// El comprobante dice más de lo cobrado: queda con diferencia (por menos, no se acepta).
  bool get hasDifference => detectedAmount != null && detectedAmount! > amount + 0.009;

  Map<String, dynamic> toJson() => {
        'method': method,
        'currency': currency,
        'amount': amount,
        'photos': photos,
        if (reference != null && reference!.isNotEmpty) 'reference': reference,
        if (proofDate != null) 'proof_date': proofDate!.toIso8601String().substring(0, 10),
        if (detectedAmount != null) 'detected_amount': detectedAmount,
        if (photoHashes.isNotEmpty) 'photo_hashes': photoHashes,
        if (senderName != null && senderName!.isNotEmpty) 'sender_name': senderName,
        if (detectedCurrency != null) 'detected_currency': detectedCurrency,
        if (methodId != null) 'method_id': methodId,
        if (accountId != null) 'account_id': accountId,
        if (confirmed != null) 'confirmed': confirmed,
        if (rate != null && currency != 'USD') 'rate': rate,
        if (commission != null && commission! > 0 && currency == 'VES') 'commission': commission,
      };
}

/// Factura que se va a cobrar (una o varias del mismo cliente).
class CobranzaInvoice {
  final int id;
  final int? saleNumber;
  final double total;
  final double paid;
  final double pendingUsd; // pagos por confirmar que ya la cubren en parte
  final DateTime? issueDate; // para repartir un pago corto desde la más antigua
  final String? clientName; // solo cuando la factura es de OTRO cliente (cobro combinado): null = el cliente principal de la pantalla
  const CobranzaInvoice({required this.id, this.saleNumber, required this.total, required this.paid, this.pendingUsd = 0, this.issueDate, this.clientName});
  double get balance => (total - paid - pendingUsd).clamp(0, double.infinity);
  String get label => '#${saleNumber ?? id}';
}
