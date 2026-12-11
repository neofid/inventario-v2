import 'package:flutter/material.dart';
import '../models/product.dart';

class PurchaseDraftItem {
  final Product product;
  final int quantity;
  final double unitCost;
  // 'caja' o 'unidad' cuando el producto se compra por caja
  // (unitsPerBox > 1); null si no maneja cajas. `quantity`/`unitCost`
  // siempre están en unidades reales, este valor es solo para mostrar
  // "CAJA X12" o "X UNIDAD" en el comprobante de compra.
  final String? purchaseMode;

  PurchaseDraftItem({
    required this.product,
    required this.quantity,
    required this.unitCost,
    this.purchaseMode,
  });

  PurchaseDraftItem copyWith({int? quantity, double? unitCost, String? purchaseMode}) => PurchaseDraftItem(
        product: product,
        quantity: quantity ?? this.quantity,
        unitCost: unitCost ?? this.unitCost,
        purchaseMode: purchaseMode ?? this.purchaseMode,
      );
}

class PurchaseDraftProvider extends ChangeNotifier {
  List<PurchaseDraftItem> items = [];
  int? selectedSupplierId;
  String invoiceNumber = '';
  DateTime purchaseDate = DateTime.now();
  bool isCredit = false;
  int creditDays = 30;

  bool get hasPending =>
      items.isNotEmpty ||
      selectedSupplierId != null ||
      invoiceNumber.isNotEmpty;

  void addItem(PurchaseDraftItem item) {
    items = [...items, item];
    notifyListeners();
  }

  void removeItem(int index) {
    items = [...items]..removeAt(index);
    notifyListeners();
  }

  void updateItem(int index, PurchaseDraftItem item) {
    final list = [...items];
    list[index] = item;
    items = list;
    notifyListeners();
  }

  void setSupplier(int? id) {
    selectedSupplierId = id;
    notifyListeners();
  }

  void setInvoice(String value) {
    invoiceNumber = value;
    notifyListeners();
  }

  void setDate(DateTime date) {
    purchaseDate = date;
    notifyListeners();
  }

  void setCredit({required bool isCredit, required int days}) {
    this.isCredit = isCredit;
    creditDays = days;
    notifyListeners();
  }

  void clear() {
    items = [];
    selectedSupplierId = null;
    invoiceNumber = '';
    purchaseDate = DateTime.now();
    isCredit = false;
    creditDays = 30;
    notifyListeners();
  }

  double get total =>
      items.fold(0.0, (sum, item) => sum + item.unitCost * item.quantity);
}
