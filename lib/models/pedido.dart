import 'package:intl/intl.dart';
import 'pedido_item.dart';

class Pedido {
  final int? id;
  final String userId;
  final String? clientName;
  final String? clientRif;
  final String? clientPhone;
  final String? clientAddress;
  final String? clientDeliveryAddress;
  final String? clientEmail;
  final int? clientId;
  final int? sellerId;
  final String? sellerName;
  final String status; // pending, processing, completed, cancelled
  final double total;
  final String? notes;
  final DateTime createdAt;
  final List<PedidoItem> items;
  final double discountPercent;
  final String? paymentType; // 'contado' | 'credito'
  final int? creditDays;
  final String? paymentMethod;
  final String? paymentReceiptUrl;
  /// Facturado = confirmado que hay existencias y que puede salir a entregarse (mismo número de pedido).
  final DateTime? invoicedAt;
  /// Venta (factura) que se generó al facturar el pedido: lleva el mismo número del pedido.
  final int? saleNumber;
  /// Cuándo el despachador marcó el pedido como entregado.
  final DateTime? deliveredAt;
  final String? salePurchaseId;
  final int? rutaId; // ruta en la que va (null: sin ruta)
  /// Almacén preparó menos de lo pedido en algún artículo: Oficina debe revisarlo antes de facturar.
  final bool prepChanges;
  /// Cuándo y quién lo dejó en estado Preparado (null: todavía no, o es anterior a este registro).
  final DateTime? preparedAt;
  final String? preparedBy;

  /// Desde que Almacén lo prepara, el pedido muestra lo pedido y lo que realmente se despachó.
  /// Mientras el pedido se aprueba y se arma (aún sin facturar) no se muestran montos en el comprobante ni en la lista.
  /// Productos distintos del pedido.
  int get productCount => items.length;

  /// Unidades pedidas en total (la suma de las cantidades de todas las líneas).
  int get unitCount => items.fold(0, (s, i) => s + i.quantity);

  /// Peso total en kg: cantidad de cada línea por el peso del producto (los que no tienen peso registrado no suman).
  double get totalWeightKg => items.fold(0.0, (s, i) => s + i.quantity * (i.weightKg ?? 0));

  /// Líneas cuyo producto no tiene peso registrado (el peso total es parcial).
  int get itemsWithoutWeight => items.where((i) => i.weightKg == null).length;

  /// Suma de los subtotales de cada línea, sin descuento.
  double get itemsSubtotal => items.fold(0.0, (s, i) => s + i.subtotal);

  /// Descuento que se aplicó al pedido (la diferencia entre lo que suman los artículos y el total guardado).
  double get discountAmount => (itemsSubtotal - total) > 0.004 ? itemsSubtotal - total : 0;

  bool get hideAmounts => const {'aprobado', 'preparando', 'preparado'}.contains(status);
  bool get showDispatched => prepChanges || const {'preparado', 'facturado', 'listo_despacho', 'en_ruta', 'entregado'}.contains(status);

  /// Unidades que salieron de un artículo: lo que Almacén despachó (si hubo cambios) o todo lo pedido.
  int dispatched(PedidoItem item) => prepChanges ? item.scannedQty : item.quantity;

  const Pedido({
    this.id,
    required this.userId,
    this.clientName,
    this.clientRif,
    this.clientPhone,
    this.clientAddress,
    this.clientDeliveryAddress,
    this.clientEmail,
    this.clientId,
    this.sellerId,
    this.sellerName,
    this.status = 'nuevo',
    required this.total,
    this.notes,
    required this.createdAt,
    this.items = const [],
    this.discountPercent = 0,
    this.paymentType,
    this.creditDays,
    this.paymentMethod,
    this.paymentReceiptUrl,
    this.invoicedAt,
    this.deliveredAt,
    this.saleNumber,
    this.salePurchaseId,
    this.rutaId,
    this.prepChanges = false,
    this.preparedAt,
    this.preparedBy,
  });

  /// "Preparado por Fulano · 16/10/2026 09:06 a. m." (sin el nombre si no se registró), o null si aún no se prepara.
  String? get preparedText {
    final at = preparedAt;
    if (at == null || !showDispatched) return null;
    final when = DateFormat('dd/MM/yyyy hh:mm a', 'es').format(at.toLocal());
    final by = (preparedBy ?? '').trim();
    return by.isEmpty ? 'Preparado el $when' : 'Preparado por $by · $when';
  }

  /// El dato que guardó el pedido; si está vacío, el de la ficha actual del cliente.
  static String? _firstFilled(String? a, String? b) => (a ?? '').trim().isNotEmpty ? a : ((b ?? '').trim().isNotEmpty ? b : null);

  factory Pedido.fromJson(Map<String, dynamic> json, List<PedidoItem> items, {DateTime? preparedAt, String? preparedBy}) {
    return Pedido(
      id: json['id'] as int?,
      userId: json['user_id'] as String? ?? '',
      clientName: json['client_name'] as String?,
      clientRif: json['client_rif'] as String?,
      clientPhone: _firstFilled(json['client_phone'] as String?, (json['clients'] as Map<String, dynamic>?)?['phone'] as String?),
      clientAddress: (json['clients'] as Map<String, dynamic>?)?['address'] as String?,
      clientDeliveryAddress: (json['clients'] as Map<String, dynamic>?)?['delivery_address'] as String?,
      clientEmail: _firstFilled(json['client_email'] as String?, (json['clients'] as Map<String, dynamic>?)?['email'] as String?),
      clientId: json['client_id'] as int?,
      sellerId: json['seller_id'] as int?,
      sellerName: (json['sellers'] as Map<String, dynamic>?)?['name'] as String?,
      status: json['status'] as String? ?? 'nuevo',
      total: (json['total'] as num?)?.toDouble() ?? 0,
      notes: json['notes'] as String?,
      createdAt: DateTime.parse(json['created_at'] as String),
      items: items,
      discountPercent: (json['discount_percent'] as num?)?.toDouble() ?? 0,
      paymentType: json['payment_type'] as String?,
      creditDays: json['credit_days'] as int?,
      paymentMethod: json['payment_method'] as String?,
      paymentReceiptUrl: json['payment_receipt_url'] as String?,
      invoicedAt: json['invoiced_at'] == null ? null : DateTime.parse(json['invoiced_at'] as String),
      deliveredAt: json['delivered_at'] == null ? null : DateTime.parse(json['delivered_at'] as String),
      saleNumber: json['sale_number'] as int?,
      salePurchaseId: json['sale_purchase_id'] as String?,
      rutaId: json['ruta_id'] as int?,
      prepChanges: json['prep_changes'] as bool? ?? false,
      preparedAt: preparedAt,
      preparedBy: preparedBy,
    );
  }
}
