import 'package:flutter/foundation.dart';
import '../models/product.dart';
import '../models/client.dart';
import '../models/stock_movement.dart';
import '../models/stock_movement_detail.dart';
import '../models/supplier.dart';
import '../services/supabase_service.dart';
import '../utils/sku_label.dart';

class InventoryProvider extends ChangeNotifier {
  List<Product> _products = [];
  List<String> _categories = [];
  List<String> _presentations = [];
  List<String> _marcas = [];
  List<StockMovementDetail> _movements = [];
  List<Supplier> _suppliers = [];
  List<Client> _clients = [];
  bool _isLoading = false;
  String? _errorMessage;

  List<Product> get products => _products;
  // Solo los productos que todavía se distribuyen (para elegir en
  // Ventas/Compras); el listado de Inventario sigue mostrando todos.
  List<Product> get activeProducts => _products.where((p) => p.active).toList();
  bool get isLoading => _isLoading;
  List<String> get categories => _categories;
  List<String> get presentations => _presentations;
  List<String> get marcas => _marcas;
  String? get errorMessage => _errorMessage;
  List<StockMovementDetail> get movements => _movements;
  List<Supplier> get suppliers => _suppliers;
  List<Client> get clients => _clients;

  int get totalProducts => _products.length;

  /// Valor total del inventario basado en COSTO PROMEDIO.
  double get totalInventoryCost => _products.fold(
      0.0, (sum, product) {
        final cost = product.averageCost > 0 ? product.averageCost : product.price;
        return sum + cost * product.quantity;
      });

  /// Valor total del inventario a precio de venta.
  double get totalValue => _products.fold(
      0.0, (sum, product) => sum + (product.price * product.quantity));

  List<Product> get lowStockProducts =>
      _products.where((p) => p.active && p.quantity <= p.minStock).toList();

  Map<String, double> get categoryValueDistribution {
    if (_products.isEmpty) return {};
    final Map<String, double> distribution = {};
    for (var product in _products) {
      final category =
          product.category.isEmpty ? 'Sin Categoría' : product.category;
      final cost = product.averageCost > 0 ? product.averageCost : product.price;
      final value = cost * product.quantity;
      distribution.update(category, (v) => v + value, ifAbsent: () => value);
    }
    return distribution;
  }

  Map<String, int> get topMovingProducts {
    final salesMovements = _movements.where((m) => m.type == 'Salida');
    if (salesMovements.isEmpty) return {};
    final Map<String, int> productSales = {};
    for (var movement in salesMovements) {
      productSales.update(
        movement.productName,
        (value) => value + movement.quantityChange.abs(),
        ifAbsent: () => movement.quantityChange.abs(),
      );
    }
    var sortedEntries = productSales.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    if (sortedEntries.length > 5) sortedEntries = sortedEntries.sublist(0, 5);
    return Map.fromEntries(sortedEntries);
  }

  double get totalRevenue => _movements
      .where((m) => m.type == 'Salida' && m.unitPrice != null)
      .fold(0.0, (sum, m) => sum + (m.unitPrice! * m.quantityChange.abs()));

  double get totalCostOfGoodsSold => _movements
      .where((m) => m.type == 'Salida' && m.costAtSale != null)
      .fold(0.0, (sum, m) => sum + (m.costAtSale! * m.quantityChange.abs()));

  double get grossProfit => totalRevenue - totalCostOfGoodsSold;

  double get profitMargin {
    if (totalRevenue == 0) return 0.0;
    return (grossProfit / totalRevenue) * 100;
  }

  InventoryProvider() {
    loadedProducts = () => _products;
  }

  /// Limpia todos los datos (al cerrar sesión)
  void clear() {
    _products = [];
    _categories = [];
    _presentations = [];
    _marcas = [];
    _movements = [];
    _suppliers = [];
    _clients = [];
    _errorMessage = null;
    notifyListeners();
  }

  // ==================== CARGA DE DATOS ====================

  /// Vuelve a pedir solo los clientes (los vendedores crean clientes nuevos mientras la app está abierta).
  Future<void> refreshClients() async {
    try {
      _clients = await SupabaseService.getClients();
      notifyListeners();
    } catch (_) {}
  }

  /// Vuelve a pedir solo los productos (nombre, precio, existencia...) sin mostrar la pantalla de carga.
  Future<void> refreshProducts() async {
    try {
      _products = await SupabaseService.getProducts();
      notifyListeners();
    } catch (_) {}
  }

  Future<void> loadProducts() async {
    _isLoading = true;
    _errorMessage = null;
    notifyListeners();
    try {
      final results = await Future.wait([
        SupabaseService.getProducts(),
        SupabaseService.getCategories(),
        SupabaseService.getPresentations(),
        SupabaseService.getMarcas(),
        SupabaseService.getSuppliers(),
        SupabaseService.getClients(),
      ]);
      _products = results[0] as List<Product>;
      _categories = results[1] as List<String>;
      _presentations = results[2] as List<String>;
      _marcas = results[3] as List<String>;
      _suppliers = results[4] as List<Supplier>;
      _clients = results[5] as List<Client>;
    } catch (e, s) {
      debugPrint('Error al cargar datos: $e\n$s');
      _errorMessage = 'Error de conexión: $e';
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<void> loadStockMovements({
    DateTime? fromDate,
    DateTime? toDate,
  }) async {
    _isLoading = true;
    _errorMessage = null;
    if (_movements.isEmpty) notifyListeners();
    try {
      _movements = await SupabaseService.getStockMovements(
        fromDate: fromDate,
        toDate: toDate,
      );
    } catch (e, s) {
      debugPrint('Error al cargar movimientos: $e\n$s');
      _movements = [];
      _errorMessage = 'Error al cargar el historial: $e';
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  // ==================== CRUD PRODUCTOS ====================

  Future<bool> addProduct(Product product) async {
    try {
      final isDuplicate =
          await SupabaseService.isSkuDuplicate(product.sku);
      if (isDuplicate) {
        _errorMessage = 'Ya existe un producto con el SKU "${product.sku}"';
        notifyListeners();
        return false;
      }

      // Insertar con quantity=0 para que el movimiento inicial establezca
      // la cantidad correcta sin duplicarla.
      final newProduct = await SupabaseService.insertProduct(
          product.copyWith(quantity: 0, averageCost: 0));

      // Registrar stock inicial si es mayor que 0
      if (product.quantity > 0) {
        final initialCost =
            product.averageCost > 0 ? product.averageCost : product.price;
        final movement = StockMovement(
          productId: newProduct.id!,
          quantityChange: product.quantity,
          type: 'Entrada',
          notes: 'Existencia inicial al crear producto',
          timestamp: DateTime.now(),
          unitPrice: initialCost,
        );
        await SupabaseService.recordStockMovement(movement,
            newAverageCost: initialCost);
      }

      // Agregar a la lista local con los valores finales correctos
      final finalProduct = newProduct.copyWith(
        quantity: product.quantity,
        averageCost:
            product.averageCost > 0 ? product.averageCost : product.price,
      );
      _products.add(finalProduct);
      _products.sort(
          (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

      _errorMessage = null;
      notifyListeners();
      return true;
    } catch (e) {
      debugPrint('Error al agregar producto: $e');
      _errorMessage = 'Error al guardar el producto: $e';
      notifyListeners();
      return false;
    }
  }

  Future<bool> updateProduct(Product product) async {
    try {
      final isDuplicate = await SupabaseService.isSkuDuplicate(
          product.sku,
          excludeProductId: product.id);
      if (isDuplicate) {
        _errorMessage =
            'Ya existe otro producto con el SKU "${product.sku}"';
        notifyListeners();
        return false;
      }

      await SupabaseService.updateProduct(product);
      final index = _products.indexWhere((p) => p.id == product.id);
      if (index != -1) _products[index] = product;
      // lo que se muestra debe ser lo que quedó en la base de datos (y de paso se traen los cambios de otros usuarios)
      try {
        _products = await SupabaseService.getProducts();
      } catch (_) {}

      _errorMessage = null;
      notifyListeners();
      return true;
    } catch (e) {
      debugPrint('Error al actualizar producto: $e');
      _errorMessage = 'Error al actualizar el producto: $e';
      notifyListeners();
      return false;
    }
  }

  Future<bool> deleteProduct(int id) async {
    try {
      await SupabaseService.deleteProduct(id);
      _products.removeWhere((p) => p.id == id);
      _errorMessage = null;
      notifyListeners();
      return true;
    } catch (e) {
      debugPrint('Error al eliminar producto: $e');
      _errorMessage = 'Error al eliminar el producto: $e';
      notifyListeners();
      return false;
    }
  }

  Future<bool> undoDelete(Product product) async {
    try {
      final restored = await SupabaseService.insertProduct(product);
      _products.add(restored);
      _products.sort(
          (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      _errorMessage = null;
      notifyListeners();
      return true;
    } catch (e) {
      debugPrint('Error al restaurar producto: $e');
      _errorMessage = 'Error al restaurar el producto: $e';
      notifyListeners();
      return false;
    }
  }

  // ==================== CATEGORÍAS ====================

  Future<void> addCategory(String name) async {
    if (name.trim().isEmpty) return;
    try {
      await SupabaseService.insertCategory(name.trim());
      _categories = await SupabaseService.getCategories();
      notifyListeners();
    } catch (e) {
      debugPrint('Error al agregar categoría: $e');
    }
  }

  Future<void> updateCategory(String oldName, String newName) async {
    if (newName.trim().isEmpty || oldName == newName.trim()) return;
    try {
      await SupabaseService.updateCategory(oldName, newName.trim());
      final (cats, prods) = await (SupabaseService.getCategories(), SupabaseService.getProducts()).wait;
      _categories = cats;
      _products = prods;
      notifyListeners();
    } catch (e) {
      debugPrint('Error al actualizar categoría: $e');
    }
  }

  Future<void> deleteCategory(String name) async {
    try {
      await SupabaseService.deleteCategory(name);
      final (cats, prods) = await (SupabaseService.getCategories(), SupabaseService.getProducts()).wait;
      _categories = cats;
      _products = prods;
      notifyListeners();
    } catch (e) {
      debugPrint('Error al eliminar categoría: $e');
    }
  }

  // ==================== PRESENTACIONES ====================

  Future<void> addPresentation(String name) async {
    if (name.trim().isEmpty) return;
    try {
      await SupabaseService.insertPresentation(name.trim());
      _presentations = await SupabaseService.getPresentations();
      notifyListeners();
    } catch (e) {
      debugPrint('Error al agregar presentación: $e');
    }
  }

  Future<void> updatePresentation(String oldName, String newName) async {
    if (newName.trim().isEmpty || oldName == newName.trim()) return;
    try {
      await SupabaseService.updatePresentation(oldName, newName.trim());
      final (pres, prods) = await (SupabaseService.getPresentations(), SupabaseService.getProducts()).wait;
      _presentations = pres;
      _products = prods;
      notifyListeners();
    } catch (e) {
      debugPrint('Error al actualizar presentación: $e');
    }
  }

  // ==================== MARCAS ====================

  Future<void> addMarca(String name) async {
    if (name.trim().isEmpty) return;
    try {
      await SupabaseService.insertMarca(name.trim());
      _marcas = await SupabaseService.getMarcas();
      notifyListeners();
    } catch (e) {
      debugPrint('Error al agregar marca: $e');
    }
  }

  Future<void> updateMarca(String oldName, String newName) async {
    if (newName.trim().isEmpty || oldName == newName.trim()) return;
    try {
      await SupabaseService.updateMarca(oldName, newName.trim());
      final (marcas, prods) = await (SupabaseService.getMarcas(), SupabaseService.getProducts()).wait;
      _marcas = marcas;
      _products = prods;
      notifyListeners();
    } catch (e) {
      debugPrint('Error al actualizar marca: $e');
    }
  }

  // ==================== PROVEEDORES ====================

  Future<bool> addSupplier(Supplier supplier) async {
    try {
      final newSupplier = await SupabaseService.insertSupplier(supplier);
      _suppliers.add(newSupplier);
      _suppliers.sort(
          (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      _errorMessage = null;
      notifyListeners();
      return true;
    } catch (e) {
      debugPrint('Error al agregar proveedor: $e');
      _errorMessage = 'Error al guardar el proveedor: $e';
      notifyListeners();
      return false;
    }
  }

  Future<bool> updateSupplier(Supplier supplier) async {
    try {
      await SupabaseService.updateSupplier(supplier);
      final index = _suppliers.indexWhere((s) => s.id == supplier.id);
      if (index != -1) _suppliers[index] = supplier;
      _errorMessage = null;
      notifyListeners();
      return true;
    } catch (e) {
      debugPrint('Error al actualizar proveedor: $e');
      _errorMessage = 'Error al actualizar el proveedor: $e';
      notifyListeners();
      return false;
    }
  }

  Future<bool> deleteSupplier(int id) async {
    try {
      await SupabaseService.deleteSupplier(id);
      _suppliers.removeWhere((s) => s.id == id);
      _errorMessage = null;
      notifyListeners();
      return true;
    } catch (e) {
      debugPrint('Error al eliminar proveedor: $e');
      _errorMessage = 'Error al eliminar el proveedor: $e';
      notifyListeners();
      return false;
    }
  }

  // ==================== CLIENTES ====================

  Future<bool> addClient(Client client) async {
    try {
      final newClient = await SupabaseService.insertClient(client);
      _clients.add(newClient);
      _clients.sort(
          (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      _errorMessage = null;
      notifyListeners();
      return true;
    } catch (e) {
      debugPrint('Error al agregar cliente: $e');
      _errorMessage = 'Error al guardar el cliente: $e';
      notifyListeners();
      return false;
    }
  }

  Future<bool> updateClient(Client client) async {
    try {
      await SupabaseService.updateClient(client);
      final index = _clients.indexWhere((c) => c.id == client.id);
      if (index != -1) _clients[index] = client;
      _errorMessage = null;
      notifyListeners();
      return true;
    } catch (e) {
      debugPrint('Error al actualizar cliente: $e');
      _errorMessage = 'Error al actualizar el cliente: $e';
      notifyListeners();
      return false;
    }
  }

  Future<bool> deleteClient(int id) async {
    try {
      await SupabaseService.deleteClient(id);
      _clients.removeWhere((c) => c.id == id);
      _errorMessage = null;
      notifyListeners();
      return true;
    } catch (e) {
      debugPrint('Error al eliminar cliente: $e');
      _errorMessage = 'Error al eliminar el cliente: $e';
      notifyListeners();
      return false;
    }
  }

  // ==================== AJUSTE DE STOCK ====================

  Future<bool> isDuplicateInvoice(String invoiceNumber, int supplierId) {
    return SupabaseService.isDuplicateInvoice(invoiceNumber, supplierId);
  }

  Future<bool> adjustStock({
    required int productId,
    required int quantityChange,
    required String type,
    String notes = '',
    required double unitPrice,
    int? supplierId,
    int? clientId,
    String? purchaseId,
    String? invoiceNumber,
    int? saleNumber,
    DateTime? timestamp,
    String? paymentMethod,
    String? receiptUrl,
    int? sellerId,
  }) async {
    final index = _products.indexWhere((p) => p.id == productId);
    if (index == -1) {
      _errorMessage = 'Producto no encontrado';
      notifyListeners();
      return false;
    }

    final oldProduct = _products[index];
    final newQuantity = oldProduct.quantity + quantityChange;

    if (newQuantity < 0) {
      _errorMessage =
          'Existencia insuficiente. Disponible: ${oldProduct.quantity}';
      notifyListeners();
      return false;
    }

    try {
      double? newAverageCost;
      double? costAtSale;

      if (type == 'Entrada') {
        final oldTotalValue = oldProduct.averageCost * oldProduct.quantity;
        final newItemsValue = unitPrice * quantityChange;
        newAverageCost = newQuantity > 0
            ? (oldTotalValue + newItemsValue) / newQuantity
            : unitPrice;
      } else if (type == 'Salida') {
        costAtSale = oldProduct.averageCost;
      }

      final movement = StockMovement(
        productId: productId,
        quantityChange: quantityChange,
        type: type,
        notes: notes,
        timestamp: timestamp ?? DateTime.now(),
        supplierId: supplierId,
        clientId: clientId,
        unitPrice: unitPrice,
        costAtSale: costAtSale,
        purchaseId: purchaseId,
        invoiceNumber: invoiceNumber,
        saleNumber: saleNumber,
        paymentMethod: paymentMethod,
        receiptUrl: receiptUrl,
        sellerId: sellerId,
      );

      final newMovementId = await SupabaseService.recordStockMovement(
        movement,
        newAverageCost: newAverageCost,
      );

      _products[index] = oldProduct.copyWith(
        quantity: newQuantity,
        averageCost: newAverageCost ?? oldProduct.averageCost,
      );

      String? supplierName;
      if (supplierId != null) {
        supplierName = _suppliers
            .firstWhere((s) => s.id == supplierId,
                orElse: () => Supplier(name: 'Desconocido'))
            .name;
      }

      String? clientName;
      if (clientId != null) {
        clientName = _clients
            .firstWhere((c) => c.id == clientId,
                orElse: () => Client(name: 'Desconocido'))
            .name;
      }

      final newMovementDetail = StockMovementDetail(
        id: newMovementId,
        productId: productId,
        productName: oldProduct.name,
        quantityChange: quantityChange,
        type: type,
        notes: notes,
        timestamp: movement.timestamp,
        supplierName: supplierName,
        clientName: clientName,
        unitPrice: unitPrice,
        costAtSale: costAtSale,
        purchaseId: purchaseId,
        invoiceNumber: invoiceNumber,
        saleNumber: saleNumber,
      );
      _movements.insert(0, newMovementDetail);

      _errorMessage = null;
      notifyListeners();
      return true;
    } catch (e) {
      debugPrint('Error al ajustar stock: $e');
      _errorMessage = 'Error al registrar el movimiento: $e';
      notifyListeners();
      return false;
    }
  }
}
