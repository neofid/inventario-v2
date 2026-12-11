import 'package:flutter/material.dart';
import 'cpc_abono.dart';

class CuentaPorCobrar {
  final int? id;
  final String? userId;
  final String? purchaseId;
  final int? saleNumber;
  final int? clientId;
  final String? clientName;
  final String? clientRif;
  final double totalAmount;
  final double paidAmount;
  final int creditDays;
  final DateTime issueDate;
  final DateTime dueDate;
  final String status; // pendiente | parcial | pagado
  final List<CpcAbono> abonos;
  // Vendedor asignado directamente a la cuenta (ej. facturas importadas sin
  // venta real asociada). Si es null, la pantalla busca el vendedor por
  // purchase_id en stock_movements como hace normalmente.
  final String? sellerName;
  /// 'credito' (se paga en el plazo) o 'contado' (se cobra al entregar la mercancía).
  final String paymentType;

  const CuentaPorCobrar({
    this.id,
    this.userId,
    this.purchaseId,
    this.saleNumber,
    this.clientId,
    this.clientName,
    this.clientRif,
    required this.totalAmount,
    required this.paidAmount,
    required this.creditDays,
    required this.issueDate,
    required this.dueDate,
    this.status = 'pendiente',
    this.abonos = const [],
    this.sellerName,
    this.paymentType = 'credito',
  });

  bool get isContado => paymentType == 'contado';
  /// Dinero ya cobrado a cada factura (id) que todavía no recibe ni confirma Cobranza (efectivo en tránsito o por confirmar).
  /// Lo llena la pantalla de cuentas por cobrar al cargar los cobros.
  static final Map<int, double> transitUsd = {};
  bool get hasTransit => id != null && (transitUsd[id] ?? 0) > 0.004;

  /// Una factura solo se ve "Pagada" cuando su dinero ya fue recibido y confirmado.
  bool get isConfirmedPaid => isPaid && !hasTransit;
  String get statusLabel => isPaid ? (hasTransit ? 'Pago en tránsito' : 'Pagado') : (isOverdue ? 'Vencido' : 'Pendiente');

  double get balance => totalAmount - paidAmount;

  /// Parte de lo abonado que es devolución (nota de crédito): baja el saldo, pero no es dinero cobrado.
  double get returnedAmount => abonos.where((a) => a.isNotCollected).fold<double>(0, (s, a) => s + a.amount);

  /// Dinero realmente cobrado (sin devoluciones). El saldo sigue siendo total − abonado.
  double get collectedAmount => paidAmount - returnedAmount;
  bool get isPaid => status == 'pagado';

  bool get isOverdue =>
      !isPaid && !isContado && DateTime.now().isAfter(dueDate); // el contado no vence: se cobra al entregar

  DateTime? get lastPaymentDate =>
      abonos.isEmpty ? null : abonos.map((a) => a.paymentDate).reduce((a, b) => a.isAfter(b) ? a : b);

  /// Días restantes hasta vencimiento (negativo = vencido)
  int get daysRemaining => dueDate.difference(DateTime.now()).inDays;

  /// Días hasta el vencimiento como en el Excel original: vencida = negativo («-5 días»), por vencer = positivo.
  String get daysText {
    final d = daysRemaining;
    return '$d ${d.abs() == 1 ? 'día' : 'días'}';
  }

  /// Color según estado: verde = pagado, rojo = vencido, amarillo =
  /// pendiente o parcial (sin importar cuánto falte para vencer).
  Color get statusColor {
    if (isPaid) return hasTransit ? const Color(0xFFF57C00) : const Color(0xFF388E3C);
    if (isOverdue) return const Color(0xFFD32F2F);
    return const Color(0xFFF57C00);
  }

  Color get statusColorLight {
    if (isPaid) return hasTransit ? const Color(0xFFFFF3E0) : const Color(0xFFE8F5E9);
    if (isOverdue) return const Color(0xFFFFEBEE);
    return const Color(0xFFFFF3E0);
  }
}
