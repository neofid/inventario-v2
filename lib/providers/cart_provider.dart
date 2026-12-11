import 'package:flutter/foundation.dart';
import '../models/product.dart';

class CartItem {
  final Product product;
  final int quantity;
  final double unitPrice;
  final double itemDiscount;
  // 'caja' o 'unidad' cuando el producto se vende por caja (unitsPerBox > 1);
  // null si el producto no maneja cajas. Solo se usa para mostrar/imprimir
  // "CAJA X12" o "X UNIDAD" en el comprobante — `quantity`/`unitPrice`
  // siempre están en unidades reales, sin importar este valor.
  final String? saleMode;

  const CartItem({
    required this.product,
    required this.quantity,
    required this.unitPrice,
    this.itemDiscount = 0.0,
    this.saleMode,
  });

  CartItem copyWith({
    Product? product,
    int? quantity,
    double? unitPrice,
    double? itemDiscount,
    String? saleMode,
  }) {
    return CartItem(
      product: product ?? this.product,
      quantity: quantity ?? this.quantity,
      unitPrice: unitPrice ?? this.unitPrice,
      itemDiscount: itemDiscount ?? this.itemDiscount,
      saleMode: saleMode ?? this.saleMode,
    );
  }
}

class CartProvider extends ChangeNotifier {
  final List<CartItem> _items = [];
  int? selectedClientId;
  String? selectedClientName;
  String? selectedClientRif;
  double globalDiscountPct = 0.0;
  bool isCredit = true; // los pedidos parten a crédito por defecto
  int creditDays = 30;
  String? paymentMethod;
  String? receiptUrl;
  int? sellerId;
  String? sellerName;

  List<CartItem> get items => List.unmodifiable(_items);
  bool get hasItems => _items.isNotEmpty;

  void addItem(CartItem item) {
    _items.add(item);
    notifyListeners();
  }

  void removeAt(int index) {
    _items.removeAt(index);
    notifyListeners();
  }

  void updateAt(int index, CartItem item) {
    _items[index] = item;
    notifyListeners();
  }

  void setClient({int? id, String? name, String? rif}) {
    selectedClientId = id;
    selectedClientName = name;
    selectedClientRif = rif;
    notifyListeners();
  }

  void setGlobalDiscount(double pct) {
    globalDiscountPct = pct;
    notifyListeners();
  }

  void setCredit({required bool isCredit, required int days}) {
    this.isCredit = isCredit;
    creditDays = days;
    notifyListeners();
  }

  void setPaymentMethod(String? method) {
    paymentMethod = method;
    receiptUrl = null; // reset receipt when method changes
    notifyListeners();
  }

  void setReceiptUrl(String? url) {
    receiptUrl = url;
    notifyListeners();
  }

  void clear() {
    _items.clear();
    selectedClientId = null;
    selectedClientName = null;
    selectedClientRif = null;
    globalDiscountPct = 0.0;
    isCredit = true;
    creditDays = 30;
    paymentMethod = null;
    receiptUrl = null;
    sellerId = null;
    sellerName = null;
    notifyListeners();
  }

  double resolvedDiscount(CartItem item) =>
      item.itemDiscount > 0 ? item.itemDiscount : globalDiscountPct;

  double effectivePrice(CartItem item) =>
      item.unitPrice * (1.0 - resolvedDiscount(item) / 100.0);

  double get subtotal =>
      _items.fold(0.0, (sum, item) => sum + item.unitPrice * item.quantity);

  double get total =>
      _items.fold(0.0, (sum, item) => sum + effectivePrice(item) * item.quantity);
}
