import 'package:flutter/material.dart';
import 'cpp_abono.dart';

class CuentaPorPagar {
  final int? id;
  final String? userId;
  final String? purchaseId;
  final String? invoiceNumber;
  final int? supplierId;
  final String? supplierName;
  final double totalAmount;
  final double paidAmount;
  final int creditDays;
  final DateTime issueDate;
  final DateTime? dueDate; // null = sin vencimiento (inversión de socios)
  final String status;
  final List<CppAbono> abonos;

  const CuentaPorPagar({
    this.id,
    this.userId,
    this.purchaseId,
    this.invoiceNumber,
    this.supplierId,
    this.supplierName,
    required this.totalAmount,
    this.paidAmount = 0,
    this.creditDays = 30,
    required this.issueDate,
    this.dueDate,
    this.status = 'pendiente',
    this.abonos = const [],
  });

  double get balance => totalAmount - paidAmount;

  /// Tasa (pesos por dólar) de cada importación cuya factura viene en pesos (id de la importación → tasa).
  /// La llena la pantalla de cuentas por pagar al cargar.
  static final Map<int, double> copRates = {};

  /// Tasa a la que se cargó esta factura si viene en pesos; null si es en dólares.
  double? get copRate {
    final pid = purchaseId ?? '';
    if (!pid.startsWith('imp-')) return null;
    final id = int.tryParse(pid.substring(4));
    return id == null ? null : copRates[id];
  }

  /// Pesos y tasa que dice el detalle de un abono («… · COP 99.800.999,11 a tasa 3.039,97»), si los trae.
  static ({double cop, double rate})? copFromNote(String? note) {
    if (note == null) return null;
    final m = RegExp(r'COP\s*([\d\.]+(?:,\d+)?)\s*a tasa\s*([\d\.]+(?:,\d+)?)').firstMatch(note);
    if (m == null) return null;
    double p(String s) => double.tryParse(s.replaceAll('.', '').replaceAll(',', '.')) ?? 0;
    final cop = p(m.group(1)!), rate = p(m.group(2)!);
    return cop > 0 && rate > 0 ? (cop: cop, rate: rate) : null;
  }

  /// Total de la factura en pesos (a la tasa en que se cargó).
  double? get copTotal => copRate == null ? null : (totalAmount * copRate! * 100).round() / 100;

  /// Pesos ya abonados a la factura: los de cada abono (con su propia tasa) o, si no lo dice, los dólares a la tasa de la factura.
  double? get copPaid {
    final r = copRate;
    if (r == null) return null;
    return abonos.where((a) => a.kind != 'gasto').fold<double>(0, (s, a) => s + (copFromNote(a.notes)?.cop ?? a.amount * r));
  }

  /// Lo que falta en pesos: total - pesos ya abonados.
  double? get copBalance => copRate == null ? null : (copTotal! - copPaid!);

  bool get isPaid => status == 'pagado';
  bool get sinVencimiento => dueDate == null;
  bool get isOverdue => !isPaid && dueDate != null && DateTime.now().isAfter(dueDate!);
  int get daysRemaining => dueDate == null ? 0 : dueDate!.difference(DateTime.now()).inDays;

  /// Días hasta el vencimiento como en el Excel original: vencida = negativo («-5 días»), por vencer = positivo.
  String get daysText {
    if (sinVencimiento) return '—';
    final d = daysRemaining;
    return '$d ${d.abs() == 1 ? 'día' : 'días'}';
  }

  Color get statusColor {
    if (isPaid) return Colors.green;
    if (isOverdue) return Colors.red;
    return Colors.orange; // por pagar, con o sin abono: lo que importa es que aún se debe
  }

  /// Solo dos estados le importan al usuario: si ya se pagó por completo, o si todavía se le debe
  /// al proveedor (sea que no se haya abonado nada o que se haya abonado parte). "Vencido" se marca
  /// aparte con el color y los días, no como una tercera etiqueta.
  String get statusLabel {
    if (isPaid) return 'Pagado';
    if (isOverdue) return 'Vencido';
    return 'Por Pagar';
  }
}
