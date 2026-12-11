import 'dart:async';
import 'dart:convert';
import 'pedido_email.dart';
import 'dart:typed_data';
import '../utils/image_compress.dart';
import 'offline_store.dart';
import 'offline_actions.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../models/payment_setup.dart';
import '../models/product.dart';
import '../models/client.dart';
import 'role_session.dart';
import '../models/zone.dart';
import '../models/pedido_bulto.dart';
import '../models/cobranza.dart';
import '../screens/role_cxc_screen.dart' show RoleCxc;
import '../models/stock_movement.dart';
import '../models/stock_movement_detail.dart';
import '../models/supplier.dart';
import '../models/presupuesto.dart';
import '../models/presupuesto_item.dart';
import '../models/cuenta_por_cobrar.dart';
import '../models/cpc_abono.dart';
import '../models/cuenta_por_pagar.dart';
import '../models/cpp_abono.dart';
import '../models/devolucion.dart';
import '../models/seller.dart';
import '../models/petty_cash_movement.dart';
import '../models/devolucion_item.dart';
import '../models/pedido.dart';
import '../models/pedido_item.dart';
import '../models/role_pedido.dart';
import '../models/role_product.dart';
import '../models/role_pedido_item.dart';
import '../models/role_delivery_item.dart';
import '../models/role_ruta.dart';

/// Crédito de un cliente + resultado de la regla de crédito de la empresa.
typedef RoleClientCredit = ({
  double? creditLimit,
  double pending,
  int overdueCount,
  double overdueAmount,
  int creditDays,
  int openInvoices,
  int? maxOpenInvoices,
  bool blocked, // la regla impide aprobar un pedido a crédito
  List<String> reasons,
  bool canOverride, // el usuario puede autorizar una excepción
  double inTransit, // dinero del cliente en tránsito (cobros en efectivo que el vendedor aún no entregó), en dólares
  double porConfirmar, // dinero del cliente por confirmar (Zelle, Binance, transferencias), en dólares
  double maxCover, // lo máximo que se puede facturar con la excepción (disponible del límite + dinero en tránsito y por confirmar)
  bool covered, // está restringido, pero el dinero en tránsito + por confirmar cubre el pedido (se aprueba con código OTP)
});

class SupabaseService {
  static SupabaseClient get _client => Supabase.instance.client;
  static String? _effectiveUserId;

  /// Id de la empresa sobre la que se trabaja: el propio usuario, o el
  /// dueño cuando la cuenta es un acceso delegado (viewer con acceso
  /// total o usuario con módulos). Lo permiten las reglas de seguridad
  /// de la base de datos (can_access_owner).
  static void setEffectiveUserId(String? id) => _effectiveUserId = id;
  static String? get currentUserId => _effectiveUserId ?? _client.auth.currentUser?.id;
  static String? get realUserId => _client.auth.currentUser?.id;
  static const _bucketName = 'product-images';

  /// Inicializa Supabase
  static Future<void> initialize() async {
    await Supabase.initialize(
      url: 'https://buivmfbeycazvxwbiwuy.supabase.co',
      anonKey:
          'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImJ1aXZtZmJleWNhenZ4d2Jpd3V5Iiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTIyNTAzODgsImV4cCI6MjEwNzgyNjM4OH0.-PNCXYHsvQ4onvdh0JjxSwvUklIsWKo-MK0O7edrKIE',
    );

    await OfflineStore.keepSession();
    // (Antes aquí se consultaba el bucket de imágenes antes de abrir la app: un viaje
    // a la base de datos de ~0,5 s en cada arranque que solo escribía un mensaje en el log.)
    debugPrint('***** Supabase init completed *****');
  }

  // ==================== CATALOGO PUBLICO ====================

  static const _supabaseUrl = 'https://buivmfbeycazvxwbiwuy.supabase.co';
  static const _anonKey =
      'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImJ1aXZtZmJleWNhenZ4d2Jpd3V5Iiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTIyNTAzODgsImV4cCI6MjEwNzgyNjM4OH0.-PNCXYHsvQ4onvdh0JjxSwvUklIsWKo-MK0O7edrKIE';

  /// Pide algo a la REST de Supabase SIEMPRE como visitante anónimo, aunque este navegador tenga guardada
  /// una sesión iniciada (de probar la app como admin/vendedor/etc. en el mismo equipo): si se usara el
  /// cliente normal, arrastraría ese token y las reglas de seguridad dejarían ver 0 productos (porque esa
  /// cuenta no es la dueña ni tiene delegado el catálogo), aunque el enlace público sea válido.
  static Future<dynamic> _publicRest(String path) async {
    final r = await http.get(Uri.parse('$_supabaseUrl/rest/v1/$path'), headers: {'apikey': _anonKey, 'Authorization': 'Bearer $_anonKey'});
    if (r.statusCode >= 400) throw Exception('No se pudo cargar el catálogo (${r.statusCode})');
    return jsonDecode(utf8.decode(r.bodyBytes));
  }

  static Future<List<Product>> getPublicProducts(String userId) async {
    final response = await _publicRest('products?user_id=eq.$userId&active=eq.true&order=sort_order.asc.nullslast,name.asc');
    return (response as List).map((json) => _productFromSupabase(json)).toList();
  }

  static Future<Map<String, dynamic>?> getPublicCompanyInfo(String userId) async {
    final response = await _publicRest('user_settings?user_id=eq.$userId&select=*');
    return (response as List).firstOrNull as Map<String, dynamic>?;
  }

  // ==================== PRODUCTOS ====================

  static Future<List<Product>> getProducts() async {
    final userId = currentUserId;
    final response = await _client
        .from('products')
        .select()
        .eq('user_id', userId!)
        .order('sort_order', ascending: true, nullsFirst: false)
        .order('name', ascending: true);
    return (response as List).map((json) => _productFromSupabase(json)).toList();
  }

  /// Guarda el orden de los productos en el catálogo: el primero de la lista queda en el lugar 1.
  static Future<void> setProductsOrder(List<int> ids) async {
    await _client.rpc('set_products_order', params: {'p_ids': ids});
  }

  static Future<Product> insertProduct(Product product) async {
    final data = _productToSupabase(product);
    data.remove('id');
    data['user_id'] = currentUserId;
    final response =
        await _client.from('products').insert(data).select().single();
    return _productFromSupabase(response);
  }

  static Future<void> updateProduct(Product product) async {
    final data = _productToSupabase(product);
    data.remove('id');
    // la existencia la mueven las compras, ventas y ajustes: guardar la ficha desde una pantalla abierta hace rato no debe pisarla con un valor viejo
    data.remove('quantity');
    final rows = await _client.from('products').update(data).eq('id', product.id!).select('id, name');
    if ((rows as List).isEmpty) {
      throw Exception('No se guardó: tu usuario no tiene permiso para modificar este producto');
    }
    // se comprueba lo que quedó guardado: si el nombre no coincide con el enviado, se avisa en vez de dar por bueno el guardado
    final saved = (rows.first as Map)['name'] as String?;
    if (saved != null && saved != product.name) {
      throw Exception('El servidor guardó "$saved" en vez de "${product.name}"');
    }
  }

  /// Ids de productos que ya tuvieron movimientos (existencias, pedidos, devoluciones, importaciones, ajustes, presupuestos).
  static Future<Set<int>> getProductIdsWithMovements() async {
    final rows = await _client.rpc('product_ids_with_movements');
    return {for (final r in (rows as List)) (r is Map ? (r.values.first as num) : (r as num)).toInt()};
  }

  static Future<void> deleteProduct(int id) async {
    // solo se puede eliminar un producto que nunca tuvo movimientos
    final has = await _client.rpc('product_has_movements', params: {'p_id': id});
    if (has == true) throw Exception('Este producto ya tiene movimientos; no se puede eliminar. Desactívalo.');
    await _client.from('stock_movements').delete().eq('product_id', id);
    await _client.from('products').delete().eq('id', id);
  }

  static Future<bool> isSkuDuplicate(String sku, {int? excludeProductId}) async {
    final userId = currentUserId;
    var query = _client.from('products').select('id').eq('sku', sku).eq('user_id', userId!);
    if (excludeProductId != null) {
      query = query.neq('id', excludeProductId);
    }
    final response = await query;
    return (response as List).isNotEmpty;
  }

  // ==================== CATEGORÍAS ====================

  static Future<List<String>> getCategories() async {
    final userId = currentUserId;
    final response = await _client
        .from('categories')
        .select('name')
        .eq('user_id', userId!)
        .order('name');
    return (response as List).map((json) => json['name'] as String).toList();
  }

  static Future<void> insertCategory(String name) async {
    final userId = currentUserId;
    final existing = await _client
        .from('categories')
        .select('name')
        .eq('name', name)
        .eq('user_id', userId!)
        .maybeSingle();
    if (existing == null) {
      await _client.from('categories').insert({'name': name, 'user_id': userId});
    }
  }

  static Future<void> updateCategory(String oldName, String newName) async {
    final userId = currentUserId;
    await _client
        .from('categories')
        .update({'name': newName})
        .eq('name', oldName)
        .eq('user_id', userId!);
    await _client
        .from('products')
        .update({'category': newName})
        .eq('category', oldName)
        .eq('user_id', userId);
  }

  static Future<void> deleteCategory(String name) async {
    final userId = currentUserId;
    await _client.from('categories').delete().eq('name', name).eq('user_id', userId!);
    await _client
        .from('products')
        .update({'category': ''})
        .eq('category', name)
        .eq('user_id', userId);
  }

  // ==================== PRESENTACIONES ====================

  static Future<List<String>> getPresentations() async {
    try {
      final userId = currentUserId;
      final response = await _client
          .from('presentations')
          .select('name')
          .eq('user_id', userId!)
          .order('name');
      return (response as List).map((json) => json['name'] as String).toList();
    } catch (e) {
      debugPrint('⚠️ No se pudieron cargar presentaciones: $e');
      return [];
    }
  }

  static Future<void> insertPresentation(String name) async {
    final userId = currentUserId;
    final existing = await _client
        .from('presentations')
        .select('name')
        .eq('name', name)
        .eq('user_id', userId!)
        .maybeSingle();
    if (existing == null) {
      await _client.from('presentations').insert({'name': name, 'user_id': userId});
    }
  }

  static Future<void> updatePresentation(
      String oldName, String newName) async {
    final userId = currentUserId;
    await _client
        .from('presentations')
        .update({'name': newName})
        .eq('name', oldName)
        .eq('user_id', userId!);
    await _client
        .from('products')
        .update({'presentation': newName})
        .eq('presentation', oldName)
        .eq('user_id', userId);
  }

  // ==================== MARCAS ====================

  static Future<List<String>> getMarcas() async {
    try {
      final userId = currentUserId;
      final response = await _client
          .from('marcas')
          .select('name')
          .eq('user_id', userId!)
          .order('name');
      return (response as List).map((json) => json['name'] as String).toList();
    } catch (e) {
      debugPrint('⚠️ No se pudieron cargar marcas: $e');
      return [];
    }
  }

  static Future<void> insertMarca(String name) async {
    final userId = currentUserId;
    final existing = await _client
        .from('marcas')
        .select('name')
        .eq('name', name)
        .eq('user_id', userId!)
        .maybeSingle();
    if (existing == null) {
      await _client.from('marcas').insert({'name': name, 'user_id': userId});
    }
  }

  static Future<void> updateMarca(String oldName, String newName) async {
    final userId = currentUserId;
    await _client
        .from('marcas')
        .update({'name': newName})
        .eq('name', oldName)
        .eq('user_id', userId!);
    await _client
        .from('products')
        .update({'marca': newName})
        .eq('marca', oldName)
        .eq('user_id', userId);
  }

  // ==================== PROVEEDORES ====================

  static Future<List<Supplier>> getSuppliers() async {
    final userId = currentUserId;
    final response = await _client
        .from('suppliers')
        .select()
        .eq('user_id', userId!)
        .order('name', ascending: true);
    return (response as List)
        .map((json) => _supplierFromSupabase(json))
        .toList();
  }

  static Future<Supplier> insertSupplier(Supplier supplier) async {
    final data = _supplierToSupabase(supplier);
    data.remove('id');
    data['user_id'] = currentUserId;
    final response =
        await _client.from('suppliers').insert(data).select().single();
    return _supplierFromSupabase(response);
  }

  static Future<void> updateSupplier(Supplier supplier) async {
    final data = _supplierToSupabase(supplier);
    data.remove('id');
    await _client.from('suppliers').update(data).eq('id', supplier.id!);
  }

  static Future<void> deleteSupplier(int id) async {
    await _client.from('suppliers').delete().eq('id', id);
  }

  // ==================== CLIENTES ====================

  static Future<List<Client>> getClients() async {
    final userId = currentUserId;
    // El servidor entrega como máximo 1.000 filas por consulta: con más clientes los últimos de la lista (R a Z) no llegaban. Se pide por páginas.
    const page = 1000;
    final rows = <dynamic>[];
    for (var from = 0;; from += page) {
      final res = await _client
          .from('clients')
          .select()
          .eq('user_id', userId!)
          .order('name', ascending: true)
          .order('id', ascending: true)
          .range(from, from + page - 1);
      rows.addAll(res as List);
      if (res.length < page) break;
    }
    return rows.map((json) => _clientFromSupabase(json)).toList();
  }

  static Future<Client> insertClient(Client client) async {
    final data = _clientToSupabase(client);
    data.remove('id');
    data['user_id'] = currentUserId;
    final response =
        await _client.from('clients').insert(data).select().single();
    return _clientFromSupabase(response);
  }

  /// Actualiza SOLO los campos de contacto y ubicación de un cliente (autoguardado): no toca nombre, RIF, crédito, vendedor ni estado.
  static Future<void> updateClientDirect(int id, Map<String, dynamic> fields) async {
    await _client.from('clients').update(fields).eq('id', id);
  }

  static Future<void> updateClient(Client client) async {
    final data = _clientToSupabase(client);
    data.remove('id');
    await _client.from('clients').update(data).eq('id', client.id!);
  }

  /// Cuántos movimientos tiene el cliente (ventas, cuentas por cobrar, pedidos,
  /// cotizaciones, devoluciones). Con movimiento no se puede eliminar.
  static Future<int> clientMovementCount(int clientId) async {
    final n = await _client.rpc('client_movement_count', params: {'p_client_id': clientId});
    return (n as num?)?.toInt() ?? 0;
  }

  /// Ids de los clientes que ya tienen movimiento (no se pueden eliminar).
  static Future<Set<int>> getClientIdsWithMovement() async {
    final rows = await _client.rpc('clients_with_movement', params: {'p_owner': currentUserId});
    return {for (final r in rows as List) (r as num).toInt()};
  }

  static Future<void> deleteClient(int id) async {
    await _client.from('clients').delete().eq('id', id);
  }

  // ==================== MOVIMIENTOS DE STOCK ====================

  static Future<List<StockMovementDetail>> getStockMovements({
    DateTime? fromDate,
    DateTime? toDate,
  }) async {
    final userId = currentUserId;
    var query = _client.from('stock_movements').select('''
          id,
          product_id,
          quantity_change,
          type,
          notes,
          timestamp,
          unit_price,
          cost_at_sale,
          purchase_id,
          invoice_number,
          sale_number,
          payment_method,
          receipt_url,
          warehouse,
          products(name, category, marca, sku),
          suppliers(name, rif),
          clients(name, rif),
          sellers(name)
        ''').eq('user_id', userId!);

    if (fromDate != null) {
      query = query.gte('timestamp', fromDate.toIso8601String());
    }
    if (toDate != null) {
      query = query.lte('timestamp', toDate.toIso8601String());
    }

    // Sin .limit(), pero PostgREST igual tiene su propio tope de filas por consulta (por defecto 1000):
    // con más de 12.000 movimientos en los últimos 2 años, se cortaban en silencio los más antiguos --
    // cualquier período más allá de unas pocas semanas (Reporte de ventas, "Este año", etc.) quedaba
    // incompleto sin que se notara, porque la consulta nunca fallaba, solo traía menos de lo que había.
    const pageSize = 1000;
    final out = [];
    var offset = 0;
    while (true) {
      final page = await query.order('timestamp', ascending: false).range(offset, offset + pageSize - 1);
      out.addAll(page as List);
      if (page.length < pageSize) break;
      offset += pageSize;
    }
    return out.map((json) {
      return StockMovementDetail(
        id: json['id'],
        productId: json['product_id'],
        productName: json['products']?['name'] ?? 'Desconocido',
        category: json['products']?['category'] as String?,
        marca: json['products']?['marca'] as String?,
        productSku: json['products']?['sku'] as String?,
        quantityChange: json['quantity_change'],
        type: json['type'],
        notes: json['notes'],
        timestamp: DateTime.parse(json['timestamp']),
        supplierName: json['suppliers']?['name'],
        supplierRif: json['suppliers']?['rif'],
        clientName: json['clients']?['name'],
        clientRif: json['clients']?['rif'],
        sellerName: json['sellers']?['name'],
        unitPrice: (json['unit_price'] as num?)?.toDouble(),
        costAtSale: (json['cost_at_sale'] as num?)?.toDouble(),
        purchaseId: json['purchase_id'] as String?,
        invoiceNumber: json['invoice_number'] as String?,
        saleNumber: json['sale_number'] as int?,
        paymentMethod: json['payment_method'] as String?,
        receiptUrl: json['receipt_url'] as String?,
        warehouse: json['warehouse'] as String?,
      );
    }).toList();
  }

  static Future<List<StockMovementDetail>> getStockMovementsByPurchaseId(
      String purchaseId) async {
    final userId = currentUserId;
    final response = await _client.from('stock_movements').select('''
          id,
          product_id,
          quantity_change,
          type,
          notes,
          timestamp,
          unit_price,
          cost_at_sale,
          purchase_id,
          invoice_number,
          sale_number,
          payment_method,
          receipt_url,
          products(name, category, marca, sku),
          suppliers(name, rif),
          clients(name, rif)
        ''').eq('user_id', userId!).eq('purchase_id', purchaseId).order('timestamp');

    return (response as List).map((json) {
      return StockMovementDetail(
        id: json['id'],
        productId: json['product_id'],
        productName: json['products']?['name'] ?? 'Desconocido',
        category: json['products']?['category'] as String?,
        marca: json['products']?['marca'] as String?,
        productSku: json['products']?['sku'] as String?,
        quantityChange: json['quantity_change'],
        type: json['type'],
        notes: json['notes'],
        timestamp: DateTime.parse(json['timestamp']),
        supplierName: json['suppliers']?['name'],
        supplierRif: json['suppliers']?['rif'],
        clientName: json['clients']?['name'],
        clientRif: json['clients']?['rif'],
        unitPrice: (json['unit_price'] as num?)?.toDouble(),
        costAtSale: (json['cost_at_sale'] as num?)?.toDouble(),
        purchaseId: json['purchase_id'] as String?,
        invoiceNumber: json['invoice_number'] as String?,
        saleNumber: json['sale_number'] as int?,
        paymentMethod: json['payment_method'] as String?,
        receiptUrl: json['receipt_url'] as String?,
      );
    }).toList();
  }

  static Future<int> recordStockMovement(StockMovement movement,
      {double? newAverageCost}) async {
    // 1. Insertar movimiento
    final movementData = <String, dynamic>{
      'product_id': movement.productId,
      'quantity_change': movement.quantityChange,
      'type': movement.type,
      'notes': movement.notes,
      'timestamp': movement.timestamp.toIso8601String(),
      'supplier_id': movement.supplierId,
      'client_id': movement.clientId,
      'unit_price': movement.unitPrice,
      'cost_at_sale': movement.costAtSale,
      'user_id': currentUserId,
      if (movement.purchaseId != null) 'purchase_id': movement.purchaseId,
      if (movement.invoiceNumber != null) 'invoice_number': movement.invoiceNumber,
      if (movement.saleNumber != null) 'sale_number': movement.saleNumber,
      if (movement.paymentMethod != null) 'payment_method': movement.paymentMethod,
      if (movement.receiptUrl != null) 'receipt_url': movement.receiptUrl,
      if (movement.sellerId != null) 'seller_id': movement.sellerId,
    };

    final response = await _client
        .from('stock_movements')
        .insert(movementData)
        .select('id')
        .single();

    // 2. Actualizar cantidad y costo promedio del producto
    final productResponse = await _client
        .from('products')
        .select('quantity, average_cost')
        .eq('id', movement.productId)
        .single();

    final currentQty = productResponse['quantity'] as int;
    final newQty = currentQty + movement.quantityChange;

    final updateData = <String, dynamic>{
      'quantity': newQty,
      'updated_at': DateTime.now().toIso8601String(),
    };

    if (newAverageCost != null) {
      updateData['average_cost'] = newAverageCost;
    }

    await _client
        .from('products')
        .update(updateData)
        .eq('id', movement.productId);

    return response['id'] as int;
  }

  /// Devuelve el siguiente número consecutivo para nota de entrega (venta directa,
  /// sin pedido). Sale del mismo contador global que ya usan los pedidos
  /// (pedidos_id_seq): así un número de pedido queda reservado para siempre
  /// desde que se crea, y ninguna venta directa puede tomarlo después —
  /// garantiza que el número impreso en el pedido y el de la factura, una vez
  /// facturado, sean siempre el mismo.
  static Future<int> getNextSaleNumber() async {
    final response = await _client.rpc('next_pedido_sale_number');
    return response as int;
  }

  /// Verifica si ya existe una factura con ese número para ese proveedor
  static Future<bool> isDuplicateInvoice(
      String invoiceNumber, int supplierId) async {
    try {
      final userId = currentUserId;
      final response = await _client
          .from('stock_movements')
          .select('id')
          .eq('user_id', userId!)
          .eq('invoice_number', invoiceNumber)
          .eq('supplier_id', supplierId)
          .eq('type', 'Entrada')
          .limit(1);
      return (response as List).isNotEmpty;
    } catch (_) {
      // Si la columna invoice_number no existe en Supabase, no bloquear
      return false;
    }
  }

  // ==================== MAPPERS ====================

  static Product _productFromSupabase(Map<String, dynamic> json) {
    return Product(
      id: json['id'],
      name: json['name'] ?? '',
      sku: json['sku'] ?? '',
      price: (json['price'] ?? 0).toDouble(),
      quantity: json['quantity'] ?? 0,
      minStock: json['min_stock'] ?? 0,
      category: json['category'] ?? '',
      presentation: json['presentation'] ?? '',
      marca: json['marca'] ?? '',
      imagePath: json['image_url'],
      imagePath2: json['image_url_2'],
      imagePath3: json['image_url_3'],
      averageCost: (json['average_cost'] ?? 0).toDouble(),
      unitsPerBox: json['units_per_box'] ?? 1,
      active: json['active'] ?? true,
      barcode: json['barcode'] as String?,
      weightKg: (json['weight_kg'] as num?)?.toDouble(),
      sortOrder: (json['sort_order'] as num?)?.toInt(),
      looseUnits: (json['loose_units'] as num?)?.toInt(),
      priceMayor2: (json['price_mayor2'] as num?)?.toDouble() ?? 0,
      priceGranMayor: (json['price_gran_mayor'] as num?)?.toDouble() ?? 0,
      priceDeterioro: (json['price_deterioro'] as num?)?.toDouble(),
    );
  }

  static Map<String, dynamic> _productToSupabase(Product product) {
    return {
      'id': product.id,
      'name': product.name,
      'sku': product.sku,
      'price': product.price,
      'quantity': product.quantity,
      'min_stock': product.minStock,
      'category': product.category,
      'presentation': product.presentation,
      'marca': product.marca,
      'image_url': product.imagePath,
      'image_url_2': product.imagePath2,
      'image_url_3': product.imagePath3,
      'average_cost': product.averageCost,
      'units_per_box': product.unitsPerBox,
      'active': product.active,
      'barcode': (product.barcode ?? '').trim().isEmpty ? null : product.barcode!.trim(),
      'weight_kg': product.weightKg,
    };
  }

  static Supplier _supplierFromSupabase(Map<String, dynamic> json) {
    return Supplier(
      id: json['id'],
      name: json['name'] ?? '',
      contactName: json['contact_name'],
      phone: json['phone'],
      email: json['email'],
      rif: json['rif'],
      isForeign: json['is_foreign'] == true,
      docType: json['doc_type'] as String?,
      kind: (json['kind'] as String?) ?? 'comercial',
    );
  }

  static Map<String, dynamic> _supplierToSupabase(Supplier supplier) {
    return {
      'id': supplier.id,
      'name': supplier.name,
      'contact_name': supplier.contactName,
      'phone': supplier.phone,
      'email': supplier.email,
      'rif': supplier.rif,
      'is_foreign': supplier.isForeign,
      'doc_type': supplier.isForeign ? supplier.docType : null,
      'kind': supplier.kind,
    };
  }

  static Client _clientFromSupabase(Map<String, dynamic> json) {
    return Client(
      id: json['id'],
      name: json['name'] ?? '',
      contactName: json['contact_name'],
      phone: json['phone'],
      phone2: json['phone2'],
      email: json['email'],
      rif: json['rif'],
      address: json['address'],
      deliveryAddress: json['delivery_address'],
      sellerId: (json['seller_id'] as num?)?.toInt(),
      status: json['status'] as String? ?? 'aprobado',
      active: json['active'] as bool? ?? true,
      lat: (json['lat'] as num?)?.toDouble(),
      lng: (json['lng'] as num?)?.toDouble(),
      photoUrl: json['photo_url'] as String?,
      rifDocUrl: json['rif_doc_url'] as String?,
      commercialRef: json['commercial_ref'] as String?,
      requestedCreditLimit: (json['requested_credit_limit'] as num?)?.toDouble(),
      creditLimit: (json['credit_limit'] as num?)?.toDouble(),
      creditDays: (json['credit_days'] as num?)?.toInt(),
      zoneId: (json['zone_id'] as num?)?.toInt(),
      createdAt: json['created_at'] == null ? null : DateTime.parse(json['created_at'] as String),
      pendingChanges: (json['pending_changes'] as Map?)?.cast<String, dynamic>(),
    );
  }

  static Map<String, dynamic> _clientToSupabase(Client client) {
    return {
      'id': client.id,
      'name': client.name,
      'contact_name': client.contactName,
      'phone': client.phone,
      'phone2': (client.phone2 ?? '').isEmpty ? null : client.phone2,
      'email': client.email,
      'rif': client.rif,
      'address': client.address,
      'delivery_address': client.deliveryAddress,
      'seller_id': client.sellerId,
      'status': client.status,
      'active': client.active,
      'lat': client.lat,
      'lng': client.lng,
      'photo_url': client.photoUrl,
      'rif_doc_url': client.rifDocUrl,
      'commercial_ref': client.commercialRef,
      'requested_credit_limit': client.requestedCreditLimit,
      'credit_limit': client.creditLimit,
      'credit_days': client.creditDays,
      'zone_id': client.zoneId,
    };
  }

  // ==================== PRESUPUESTOS ====================

  static Future<int> getNextPresupuestoNumber() async {
    final userId = currentUserId;
    final response = await _client
        .from('presupuestos')
        .select('presupuesto_number')
        .eq('user_id', userId!)
        .order('presupuesto_number', ascending: false)
        .limit(1);
    if ((response as List).isEmpty) return 1;
    return ((response.first['presupuesto_number'] as int) + 1);
  }

  static Future<Presupuesto> insertPresupuesto({
    required int? clientId,
    required String? clientName,
    required String? clientRif,
    required List<PresupuestoItem> items,
    required int presupuestoNumber,
  }) async {
    final userId = currentUserId!;
    final now = DateTime.now();
    final pRow = await _client.from('presupuestos').insert({
      'user_id': userId,
      'presupuesto_number': presupuestoNumber,
      'client_id': clientId,
      'client_name': clientName,
      'client_rif': clientRif,
      'timestamp': now.toIso8601String(),
    }).select().single();

    final presupuestoId = pRow['id'] as int;

    for (final item in items) {
      await _client.from('presupuesto_items').insert({
        'presupuesto_id': presupuestoId,
        ...item.toJson(),
      });
    }

    return Presupuesto(
      id: presupuestoId,
      userId: userId,
      presupuestoNumber: presupuestoNumber,
      clientId: clientId,
      clientName: clientName,
      clientRif: clientRif,
      timestamp: now,
      items: items,
    );
  }

  static Future<List<Presupuesto>> getPresupuestos() async {
    final userId = currentUserId;
    final rows = await _client
        .from('presupuestos')
        .select('*, presupuesto_items(*)')
        .eq('user_id', userId!)
        .order('presupuesto_number', ascending: false);
    final skus = await _skuByProductId([for (final r in (rows as List)) for (final i in (r['presupuesto_items'] as List? ?? [])) (i['product_id'] as num?)?.toInt()]);

    return (rows as List).map((row) {
      final itemList = (row['presupuesto_items'] as List? ?? [])
          .map((i) => PresupuestoItem.fromJson({...(i as Map<String, dynamic>), 'sku_lookup': skus[(i['product_id'] as num?)?.toInt()]}))
          .toList();
      return Presupuesto(
        id: row['id'] as int,
        userId: userId,
        presupuestoNumber: row['presupuesto_number'] as int,
        clientId: row['client_id'] as int?,
        clientName: row['client_name'] as String?,
        clientRif: row['client_rif'] as String?,
        timestamp: DateTime.parse(row['timestamp'] as String),
        items: itemList,
      );
    }).toList();
  }

  static Future<void> deletePresupuesto(int id) async {
    await _client.from('presupuesto_items').delete().eq('presupuesto_id', id);
    await _client.from('presupuestos').delete().eq('id', id);
  }

  // ---- Cotizaciones del Vendedor (y lo que ve Oficina de todas): get_role_presupuestos ----

  static Presupuesto _presupuestoFromRoleJson(Map<String, dynamic> row) => Presupuesto(
        id: row['id'] as int,
        presupuestoNumber: row['presupuesto_number'] as int,
        clientId: row['client_id'] as int?,
        clientName: row['client_name'] as String?,
        clientRif: row['client_rif'] as String?,
        sellerId: row['seller_id'] as int?,
        sellerName: row['seller_name'] as String?,
        status: row['status'] as String? ?? 'pendiente',
        pedidoId: row['pedido_id'] as int?,
        timestamp: DateTime.parse(row['timestamp'] as String),
        items: (row['items'] as List? ?? [])
            .map((i) => PresupuestoItem.fromJson({...(i as Map<String, dynamic>), 'sku_lookup': i['product_sku']}))
            .toList(),
      );

  static Future<List<Presupuesto>> getRolePresupuestos() async {
    final rows = await _client.rpc('get_role_presupuestos') as List;
    return rows.map((r) => _presupuestoFromRoleJson(Map<String, dynamic>.from(r as Map))).toList();
  }

  static Future<int> createRolePresupuesto({
    required int? clientId,
    required String? clientName,
    required String? clientRif,
    required List<PresupuestoItem> items,
  }) async {
    return await _client.rpc('create_role_presupuesto', params: {
      'p_client_id': clientId,
      'p_client_name': clientName,
      'p_client_rif': clientRif,
      'p_items': items.map((i) => i.toJson()).toList(),
    }) as int;
  }

  /// p_status: 'aprobada' (el cliente dijo que sí) o 'rechazada' (dijo que no).
  static Future<void> setPresupuestoStatus(int id, String status) async {
    await _client.rpc('set_presupuesto_status', params: {'p_id': id, 'p_status': status});
  }

  /// Convierte una cotización aprobada en un pedido real hacia Oficina: crea el pedido con
  /// create_role_pedido (mismo cliente y artículos, con el precio ya rebajado de la cotización)
  /// y deja la marca de cuál pedido salió de cuál cotización.
  static Future<int> convertPresupuestoToPedido(Presupuesto p) async {
    final items = [
      for (final i in p.items)
        {
          'product_id': i.productId,
          'product_name': i.productName,
          'product_sku': i.productSku,
          'quantity': i.quantity,
          'unit_price': i.effectivePrice,
        },
    ];
    final pedidoId = await createRolePedido(
      clientId: p.clientId,
      clientName: p.clientName ?? '',
      clientRif: p.clientRif,
      items: items,
      paymentType: 'credito',
      notes: 'Convertido de la Cotización N° ${p.presupuestoNumber.toString().padLeft(4, '0')}',
    );
    await _client.rpc('link_presupuesto_pedido', params: {'p_presupuesto_id': p.id, 'p_pedido_id': pedidoId});
    return pedidoId;
  }

  // ==================== STORAGE (Imágenes) ====================

  /// Sube una imagen al bucket y retorna la URL pública
  static Future<String?> uploadProductImage(
      XFile imageFile, String productSku) async {
    try {
      final up = compressForUpload(await imageFile.readAsBytes(), imageFile.name.split('.').last, maxSide: 1000, quality: 70);
      final fileBytes = up.bytes;
      final extension = up.ext;
      final userId = currentUserId ?? 'shared';
      final fileName =
          '${userId}/${productSku}_${DateTime.now().millisecondsSinceEpoch}.$extension';
      final contentType = up.contentType;

      await _client.storage.from(_bucketName).uploadBinary(
            fileName,
            fileBytes,
            fileOptions:
                FileOptions(upsert: true, contentType: contentType),
          );

      return _client.storage.from(_bucketName).getPublicUrl(fileName);
    } catch (e) {
      debugPrint('❌ Error al subir imagen: $e');
      return null;
    }
  }

  // ─── Devoluciones ────────────────────────────────────────────────────────

  static Future<int> getNextDevolucionNumber() async {
    try {
      final userId = currentUserId!;
      final response = await _client
          .from('devoluciones')
          .select('devolucion_number')
          .eq('user_id', userId)
          .order('devolucion_number', ascending: false)
          .limit(1);
      final list = response as List;
      if (list.isEmpty) return 1;
      return ((list.first['devolucion_number'] as int?) ?? 0) + 1;
    } catch (_) {
      return 1;
    }
  }

  static Future<Devolucion> insertDevolucion(
      Devolucion d, List<DevolucionItem> items,
      {String? sellerName, String? requestedByName, String? approvedBy, String? approvedByName}) async {
    final userId = currentUserId!;
    final row = await _client.from('devoluciones').insert({
      'user_id': userId,
      'devolucion_number': d.devolucionNumber,
      'sale_purchase_id': d.salePurchaseId,
      'sale_number': d.saleNumber,
      'client_id': d.clientId,
      'client_name': d.clientName,
      'client_rif': d.clientRif,
      'total_amount': d.totalAmount,
      'notes': d.notes,
      'seller_name': sellerName,
      'requested_by': _client.auth.currentUser?.id,
      'requested_by_name': requestedByName,
      'approved_by': approvedBy,
      'approved_by_name': approvedByName,
    }).select().single();

    final devId = row['id'] as int;
    if (items.isNotEmpty) {
      await _client
          .from('devolucion_items')
          .insert(items.map((i) => i.toJson(devId)).toList());
    }
    return Devolucion.fromJson(row, items: items);
  }

  /// Reingresa unidades detalladas al Mostrario (no al Almacén Principal): para cuando se devuelve una
  /// venta que se había facturado desde el mostrario (mostrario_sale). No toca products.quantity ni el
  /// costo promedio -- el mostrario es una existencia aparte.
  static Future<void> mostrarioDevolucionAdd({required int productId, required int units, String? note}) async {
    await _client.rpc('mostrario_devolucion_add', params: {'p_product': productId, 'p_units': units, 'p_note': note});
  }

  // ─── Ajustes de inventario ────────────────────────────────────────────────

  /// 'admin' (lo hace directo) · 'codigo' (necesita que un administrador lo autorice) · 'ninguno'.
  static Future<String> getAdjustMode() async {
    try {
      return '${await _client.rpc('get_my_adjust_mode')}';
    } catch (_) {
      return 'ninguno';
    }
  }

  static Future<List<Map<String, dynamic>>> getAjusteApprovers() async => _maps(await _client.rpc('get_ajuste_approvers'));

  static Future<int> createInventoryAdjustment({
    required String kind,
    required String reasonCode,
    required String reason,
    required List<Map<String, dynamic>> lines,
    String? codeId,
    String? ref,
    int? truckId,
    String? expenseType,
  }) async {
    final r = await _client.rpc('create_inventory_adjustment', params: {
      'p_truck': truckId,
      'p_expense_type': expenseType,
      'p_kind': kind,
      'p_reason_code': reasonCode,
      'p_reason': reason,
      'p_lines': lines,
      'p_code_id': codeId,
      'p_ref': ref,
    });
    return (r as num).toInt();
  }

  static Future<List<Map<String, dynamic>>> getInventoryAdjustments() async {
    final rows = await _client.from('inventory_adjustments').select('*, inventory_adjustment_lines(*)').order('adj_number', ascending: false).limit(300);
    return [for (final r in (rows as List)) Map<String, dynamic>.from(r as Map)];
  }

  // ─── Notas de crédito (de devoluciones de mercancía) ──────────────────────

  static Future<List<Map<String, dynamic>>> getNotasCredito() async {
    final rows = await _client.from('notas_credito').select().order('nc_number', ascending: false);
    return [for (final r in (rows as List)) Map<String, dynamic>.from(r as Map)];
  }

  /// Emite la nota de crédito de una devolución: descuenta el saldo de la factura y deja el resto como saldo a favor. Devuelve el id.
  static Future<int> emitNotaCredito(int devolucionId, {String? approverId, String? approverName}) async {
    final r = await _client.rpc('emit_nota_credito', params: {'p_devolucion_id': devolucionId, 'p_approver': approverId, 'p_approver_name': approverName});
    return (r as num).toInt();
  }

  /// Cuántas devoluciones no tienen todavía su nota de crédito emitida (no descontaron nada de la factura).
  static Future<int> getDevolucionesSinNcCount() async {
    final r = await _client.rpc('get_devoluciones_sin_nc_count');
    return (r as num?)?.toInt() ?? 0;
  }

  /// Relación de cobros: cada pago real aplicado a una factura en el rango, agrupable por cliente en la
  /// pantalla. A diferencia de los filtros de Cuentas por Cobrar, no clasifica por si la factura quedó
  /// pagada completa o con abono -- es el historial de lo cobrado, punto.
  static Future<List<Map<String, dynamic>>> getCobrosRelacion({required DateTime desde, required DateTime hasta}) async {
    String d(DateTime x) => '${x.year.toString().padLeft(4, '0')}-${x.month.toString().padLeft(2, '0')}-${x.day.toString().padLeft(2, '0')}';
    return _maps(await _client.rpc('get_cobros_relacion', params: {'p_desde': d(desde), 'p_hasta': d(hasta)}));
  }

  static Future<List<Devolucion>> getDevoluciones() async {
    final rows = await _client
        .from('devoluciones')
        .select('*, devolucion_items(*)')
        .order('created_at', ascending: false);
    final skus = await _skuByProductId([for (final r in (rows as List)) for (final i in (r['devolucion_items'] as List? ?? [])) (i['product_id'] as num?)?.toInt()]);
    return (rows as List).map((r) {
      final items = (r['devolucion_items'] as List? ?? [])
          .map((i) => DevolucionItem.fromJson({...(i as Map<String, dynamic>), 'sku_lookup': skus[(i['product_id'] as num?)?.toInt()]}))
          .toList();
      return Devolucion.fromJson(r as Map<String, dynamic>, items: items);
    }).toList();
  }

  // ─── Cuentas por Cobrar ───────────────────────────────────────────────────

  /// Returns (isCredit, creditDays) for a given purchaseId, or (false, null) if not found.
  static Future<({bool isCredit, int? creditDays})> getCreditInfoByPurchaseId(String purchaseId) async {
    final rows = await _client
        .from('cuentas_por_cobrar')
        .select('credit_days')
        .eq('purchase_id', purchaseId)
        .limit(1);
    if ((rows as List).isEmpty) return (isCredit: false, creditDays: null);
    return (isCredit: true, creditDays: rows.first['credit_days'] as int?);
  }

  /// Cuenta por cobrar de una venta (si la tiene): condición de pago y cuánto lleva cobrado.
  static Future<Map<String, dynamic>?> getSaleAccountInfo(String purchaseId) async {
    final rows = await _client
        .from('cuentas_por_cobrar')
        .select('credit_days, payment_type, total_amount, paid_amount, status, due_date')
        .eq('purchase_id', purchaseId)
        .limit(1);
    return (rows as List).isEmpty ? null : Map<String, dynamic>.from(rows.first as Map);
  }

  static Future<void> insertCuentaPorCobrar(CuentaPorCobrar c) async {
    await _client.from('cuentas_por_cobrar').insert({
      'user_id': currentUserId!,
      'purchase_id': c.purchaseId,
      'sale_number': c.saleNumber,
      'client_id': c.clientId,
      'client_name': c.clientName,
      'client_rif': c.clientRif,
      'total_amount': c.totalAmount,
      'paid_amount': c.paidAmount,
      'credit_days': c.creditDays,
      'issue_date': c.issueDate.toIso8601String(),
      'due_date': c.dueDate.toIso8601String(),
      'status': c.status,
      'payment_type': c.paymentType,
    });
  }

  /// De estos purchase_id, cuáles ya tienen el detalle de la venta cargado
  /// (movimientos de inventario): solo a esas ventas se les puede ver el comprobante.
  static Future<Set<String>> getPurchaseIdsWithDetail(List<String> ids) async {
    if (ids.isEmpty) return {};
    final out = <String>{};
    for (var i = 0; i < ids.length; i += 100) {
      final chunk = ids.sublist(i, i + 100 > ids.length ? ids.length : i + 100);
      final rows = await _client.from('stock_movements').select('purchase_id').inFilter('purchase_id', chunk);
      for (final r in rows as List) {
        final id = r['purchase_id'] as String?;
        if (id != null) out.add(id);
      }
    }
    return out;
  }

  /// Cuentas por cobrar de la pantalla en UNA sola llamada (cuentas con abonos y vendedor + ventas con detalle).
  /// Siempre datos del servidor: es dinero, no se muestra una copia guardada.
  static Future<({List<CuentaPorCobrar> cuentas, Set<String> withDetail})> getCuentasPorCobrarScreen() async {
    final r = await _client.rpc('get_cxc_screen') as Map<String, dynamic>;
    return (
      cuentas: _parseCuentas(r['cuentas'] as List),
      withDetail: {for (final x in (r['with_detail'] as List? ?? const [])) '$x'},
    );
  }

  /// Una página de Cuentas por Cobrar, ya filtrada y ordenada en el servidor (solo trae las filas de esa página).
  static Future<({List<CuentaPorCobrar> rows, int total, double sumTotal, double sumPaid, double sumBalance, Set<String> withDetail, Map<int, double> transit})> getCxcPage({
    String filter = 'pendiente',
    String? type,
    String? seller,
    String search = '',
    DateTime? from,
    DateTime? to,
    String sort = 'vencimiento',
    bool asc = true,
    int page = 0,
    int size = 20,
  }) async {
    String? d(DateTime? x) => x == null ? null : '${x.year.toString().padLeft(4, '0')}-${x.month.toString().padLeft(2, '0')}-${x.day.toString().padLeft(2, '0')}';
    final r = await _client.rpc('get_cxc_page', params: {
      'p_filter': filter,
      'p_type': type,
      'p_seller': seller,
      'p_search': search.trim().isEmpty ? null : search.trim(),
      'p_from': d(from),
      'p_to': d(to),
      'p_sort': sort,
      'p_asc': asc,
      'p_page': page,
      'p_size': size,
    }) as Map<String, dynamic>;
    double n(Object? v) => (v as num?)?.toDouble() ?? 0;
    return (
      rows: _parseCuentas(r['rows'] as List),
      total: (r['total_count'] as num?)?.toInt() ?? 0,
      sumTotal: n(r['sum_total']),
      sumPaid: n(r['sum_paid']),
      sumBalance: n(r['sum_balance']),
      withDetail: {for (final x in (r['with_detail'] as List? ?? const [])) '$x'},
      transit: {for (final e in ((r['transit'] as Map?) ?? const {}).entries) int.parse('${e.key}'): n(e.value)},
    );
  }

  /// Tarjetas de Cuentas por Cobrar (por cobrar, vencido, pagado, clientes con deuda) y vendedores, sin bajar las facturas.
  static Future<Map<String, dynamic>> getCxcSummary() async {
    final r = await _client.rpc('get_cxc_summary');
    return Map<String, dynamic>.from(r as Map);
  }

  /// Métodos de pago (y cuentas) ya acreditados, para el filtro por método.
  static Future<List<({String method, String account})>> getCxcPayOptions() async {
    final r = await _client.rpc('get_cxc_pay_options') as List;
    return [for (final x in r) (method: '${(x as Map)['method']}', account: '${x['account'] ?? ''}')];
  }

  /// Los purchase_id de todas las Cuentas por Cobrar del dueño (para marcar una venta como "a crédito"),
  /// sin traer el resto de columnas ni los abonos -- mucho más liviano que [getCuentasPorCobrar].
  static Future<Set<String>> getCxcPurchaseIds() async {
    final ids = await _client.rpc('get_cxc_purchase_ids') as List;
    return {for (final id in ids) '$id'};
  }

  /// Cuánto se le aplicó de saldo a favor a cada cuenta por cobrar (en dólares), de la tabla que de
  /// verdad lleva ese movimiento -- para saber, de una venta pagada en parte con crédito, cuánto fue
  /// crédito de verdad y no el total de la factura (que puede incluir dinero cobrado de otra forma).
  static Future<Map<int, double>> getCreditAppliedByCuenta() async {
    final rows = await _client.from('client_credits').select('cuenta_id, amount_usd').eq('kind', 'aplicado');
    final out = <int, double>{};
    for (final r in (rows as List).cast<Map<String, dynamic>>()) {
      final cid = r['cuenta_id'] as int?;
      if (cid == null) continue;
      out[cid] = (out[cid] ?? 0) + ((r['amount_usd'] as num?)?.toDouble() ?? 0).abs();
    }
    return out;
  }

  static Future<List<CuentaPorCobrar>> getCuentasPorCobrar() async {
    // Sin .limit(), pero PostgREST igual tiene su propio tope de filas por consulta (por defecto 1000):
    // con más de 1000 cuentas por cobrar en total (ya hay miles, desde que toda venta de contado también
    // crea la suya), se cortaban en silencio las últimas -- el Reporte de ventas, que usa esto para saber
    // el saldo real de cada venta a crédito, caía en mostrar el total de la factura para las que quedaban
    // fuera, como si nada se hubiera cobrado.
    const pageSize = 1000;
    final out = [];
    var offset = 0;
    while (true) {
      final page = await _client
          .from('cuentas_por_cobrar')
          .select('*, cpc_abonos(*), sellers(name)')
          .order('due_date', ascending: true)
          .range(offset, offset + pageSize - 1);
      out.addAll(page as List);
      if (page.length < pageSize) break;
      offset += pageSize;
    }
    return _parseCuentas(out);
  }

  /// Cuenta por cobrar de un pedido ya facturado (para cobrarla desde donde se ve el pedido, no solo desde Cuentas x Cobrar).
  static Future<CuentaPorCobrar?> getCuentaPorCobrarForPedido(int pedidoId) async {
    final ped = await _client.from('pedidos').select('sale_purchase_id').eq('id', pedidoId).maybeSingle();
    final purchaseId = ped?['sale_purchase_id'] as String?;
    if (purchaseId == null || purchaseId.isEmpty) return null;
    final rows = await _client.from('cuentas_por_cobrar').select('*, cpc_abonos(*), sellers(name)').eq('purchase_id', purchaseId).limit(1);
    final list = _parseCuentas(rows as List);
    return list.isEmpty ? null : list.first;
  }

  /// Repara un pedido de contado que se facturó pero, por una falla al guardar la venta, nunca creó su
  /// cuenta por cobrar: el dinero quedó sin registrar en ningún lado. La crea ahora con el mismo criterio
  /// que la venta original (contado, sin vencimiento, saldo completo pendiente) para poder cobrarla.
  static Future<CuentaPorCobrar> createMissingCuentaPorCobrarForPedido(int pedidoId) async {
    final ped = await _client
        .from('pedidos')
        .select('client_id, client_name, client_rif, total, sale_number, sale_purchase_id, invoiced_at, created_at')
        .eq('id', pedidoId)
        .single();
    final purchaseId = ped['sale_purchase_id'] as String?;
    if (purchaseId == null || purchaseId.isEmpty) throw Exception('Este pedido no tiene número de venta asignado todavía');
    final issueDate = DateTime.parse((ped['invoiced_at'] ?? ped['created_at']) as String);
    await insertCuentaPorCobrar(CuentaPorCobrar(
      purchaseId: purchaseId,
      saleNumber: (ped['sale_number'] as num?)?.toInt(),
      clientId: (ped['client_id'] as num?)?.toInt(),
      clientName: ped['client_name'] as String?,
      clientRif: ped['client_rif'] as String?,
      totalAmount: ((ped['total'] as num?) ?? 0).toDouble(),
      paidAmount: 0,
      creditDays: 0,
      issueDate: issueDate,
      dueDate: issueDate,
      status: 'pendiente',
      paymentType: 'contado',
    ));
    final created = await getCuentaPorCobrarForPedido(pedidoId);
    if (created == null) throw Exception('No se pudo crear la cuenta por cobrar');
    return created;
  }

  /// Método de pago de cada venta (clave del 1er cobro en Cobranza que se le aplicó), por N° de venta (purchase_id).
  /// La venta misma no guarda el método: se captura al cobrarla (lo haga el vendedor o Cobranza).
  static Future<Map<String, String>> getSalePaymentMethods() async {
    final r = await _client.rpc('get_sale_payment_methods') as Map;
    return {for (final e in r.entries) '${e.key}': '${e.value}'};
  }

  /// Todos los cobros reales (método + monto) que se le aplicaron a cada venta, por N° de venta
  /// (purchase_id) -- a diferencia de `getSalePaymentMethods` (que solo trae el primero), esto trae la
  /// lista completa para poder repartir una venta pagada en parte por varios medios en el reporte de
  /// ventas, en vez de ponerle la etiqueta de un solo método a toda la venta.
  static Future<Map<String, List<Map<String, dynamic>>>> getSalePaymentBreakdown() async {
    final r = await _client.rpc('get_sale_payment_breakdown') as Map;
    return {
      for (final e in r.entries) '${e.key}': (e.value as List).cast<Map>().map((p) => p.cast<String, dynamic>()).toList(),
    };
  }

  static List<CuentaPorCobrar> _parseCuentas(List rows) {
    return rows.map((r) {
      final abonos = (r['cpc_abonos'] as List? ?? [])
          .map((a) => CpcAbono.fromJson(a as Map<String, dynamic>))
          .toList();
      return CuentaPorCobrar(
        id: r['id'] as int?,
        userId: r['user_id'] as String?,
        purchaseId: r['purchase_id'] as String?,
        saleNumber: r['sale_number'] as int?,
        clientId: r['client_id'] as int?,
        clientName: r['client_name'] as String?,
        clientRif: r['client_rif'] as String?,
        totalAmount: (r['total_amount'] as num).toDouble(),
        paidAmount: (r['paid_amount'] as num).toDouble(),
        creditDays: r['credit_days'] as int,
        issueDate: DateTime.parse(r['issue_date'] as String),
        dueDate: DateTime.parse(r['due_date'] as String),
        status: r['status'] as String? ?? 'pendiente',
        abonos: abonos,
        sellerName: r['sellers']?['name'] as String?,
        paymentType: r['payment_type'] as String? ?? 'credito',
      );
    }).toList();
  }

  /// Nota de crédito contra la factura de un cliente (no es una devolución de mercancía): interés perdonado,
  /// error de facturación, descuento posterior o condonación parcial. Baja el saldo sin contar como dinero cobrado.
  static Future<void> registerCxcCreditNote({required int cuentaId, required double amount, required String scenario, String? reason}) async {
    await _client.rpc('register_cxc_credit_note', params: {'p_cuenta_id': cuentaId, 'p_amount': amount, 'p_scenario': scenario, 'p_reason': reason});
  }

  /// Nota de débito contra la factura de un cliente: sube lo que debe (interés moratorio, cobro de menos, cargo adicional).
  static Future<void> registerCxcDebitNote({required int cuentaId, required double amount, required String scenario, String? reason}) async {
    await _client.rpc('register_cxc_debit_note', params: {'p_cuenta_id': cuentaId, 'p_amount': amount, 'p_scenario': scenario, 'p_reason': reason});
  }

  static Future<List<Map<String, dynamic>>> getCxcDebitNotes(int cuentaId) async {
    final r = await _client.rpc('get_cxc_debit_notes', params: {'p_cuenta_id': cuentaId});
    return [for (final e in (r as List)) Map<String, dynamic>.from(e as Map)];
  }

  static Future<void> addAbono(int cuentaId, double amount, String? notes, {String? receiptUrl}) async {
    await _client.from('cpc_abonos').insert({
      'cuenta_id': cuentaId,
      'amount': amount,
      if (notes != null && notes.isNotEmpty) 'notes': notes,
      if (receiptUrl != null && receiptUrl.isNotEmpty) 'receipt_url': receiptUrl,
    });
    final abonos = await _client
        .from('cpc_abonos')
        .select('amount')
        .eq('cuenta_id', cuentaId);
    final totalPaid = (abonos as List)
        .fold<double>(0.0, (s, a) => s + (a['amount'] as num).toDouble());
    final cuenta = await _client
        .from('cuentas_por_cobrar')
        .select('total_amount')
        .eq('id', cuentaId)
        .single();
    final totalAmount = (cuenta['total_amount'] as num).toDouble();
    final status = totalPaid >= totalAmount ? 'pagado' : 'parcial';
    await _client.from('cuentas_por_cobrar').update({
      'paid_amount': totalPaid,
      'status': status,
    }).eq('id', cuentaId);
  }

  /// Cambia la condición de pago de una factura (solo administradores). Si pasa a crédito, vence = emisión + días (los del cliente si no se indican).
  static Future<Map<String, dynamic>> setCuentaCondicion(int cuentaId, String tipo, {int? dias}) async {
    final r = await _client.rpc('set_cuenta_condicion', params: {'p_cuenta': cuentaId, 'p_tipo': tipo, 'p_dias': dias});
    return Map<String, dynamic>.from(r as Map);
  }

  static Future<int?> getClientCreditDays(int clientId) async {
    final r = await _client.from('clients').select('credit_days').eq('id', clientId).maybeSingle();
    return (r?['credit_days'] as num?)?.toInt();
  }

  static Future<void> extendCuentaDays(int cuentaId, int extraDays) async {
    final row = await _client
        .from('cuentas_por_cobrar')
        .select('due_date, credit_days')
        .eq('id', cuentaId)
        .single();
    final currentDue = DateTime.parse(row['due_date'] as String);
    final newDue = currentDue.add(Duration(days: extraDays));
    final newCreditDays = (row['credit_days'] as int) + extraDays;
    await _client.from('cuentas_por_cobrar').update({
      'due_date': newDue.toIso8601String(),
      'credit_days': newCreditDays,
    }).eq('id', cuentaId);
  }

  static Future<void> deleteAbono(int abonoId, int cuentaId) async {
    await _client.from('cpc_abonos').delete().eq('id', abonoId);
    final abonos = await _client
        .from('cpc_abonos')
        .select('amount')
        .eq('cuenta_id', cuentaId);
    final totalPaid = (abonos as List)
        .fold<double>(0.0, (s, a) => s + (a['amount'] as num).toDouble());
    final cuenta = await _client
        .from('cuentas_por_cobrar')
        .select('total_amount')
        .eq('id', cuentaId)
        .single();
    final totalAmount = (cuenta['total_amount'] as num).toDouble();
    final status = totalPaid <= 0
        ? 'pendiente'
        : (totalPaid >= totalAmount ? 'pagado' : 'parcial');
    await _client.from('cuentas_por_cobrar').update({
      'paid_amount': totalPaid,
      'status': status,
    }).eq('id', cuentaId);
  }

  static Future<void> markCuentaPagada(int cuentaId) async {
    final row = await _client
        .from('cuentas_por_cobrar')
        .select('total_amount')
        .eq('id', cuentaId)
        .single();
    await _client.from('cuentas_por_cobrar').update({
      'paid_amount': row['total_amount'],
      'status': 'pagado',
    }).eq('id', cuentaId);
  }

  // ==================== PEDIDOS ====================

  static Future<Client?> getPublicClientByRif(String userId, String rif) async {
    // RPC segura: devuelve solo el cliente de ese RIF (la tabla clients
    // ya no se abre a lectura pública).
    final rows = await _client.rpc('get_public_client_by_rif',
        params: {'p_user_id': userId, 'p_rif': rif});
    if (rows is List && rows.isNotEmpty) {
      return _clientFromSupabase(rows.first as Map<String, dynamic>);
    }
    return null;
  }

  /// Vendedores activos de una empresa, para el catálogo público (RPC
  /// segura: no abre la tabla sellers a lectura pública).
  static Future<List<Seller>> getPublicSellers(String userId) async {
    final rows = await _client.rpc('get_public_sellers', params: {'p_user': userId});
    return (rows as List)
        .map((r) => Seller(id: (r['id'] as num).toInt(), name: r['name'] as String))
        .toList();
  }

  // ─── Enlace de demo temporal (sin login) ──────────────────────────────

  /// Devuelve (userId, companyName) si el token es válido y no ha
  /// vencido; null si el enlace no existe o ya expiró.
  static Future<({String userId, String companyName})?> getDemoContext(String token) async {
    final rows = await _client.rpc('get_demo_context', params: {'p_token': token});
    if ((rows as List).isEmpty) return null;
    final r = rows.first;
    if (r['valid'] != true) return null;
    return (userId: r['user_id'] as String, companyName: r['company_name'] as String? ?? '');
  }

  static Future<List<CuentaPorCobrar>> getDemoCuentasPorCobrar(String token) async {
    final rows = await _client.rpc('get_demo_cuentas_por_cobrar', params: {'p_token': token});
    return (rows as List).map((r) {
      return CuentaPorCobrar(
        clientName: r['client_name'] as String?,
        clientRif: r['client_rif'] as String?,
        saleNumber: r['sale_number'] as int?,
        totalAmount: (r['total_amount'] as num).toDouble(),
        paidAmount: (r['paid_amount'] as num).toDouble(),
        creditDays: 0,
        issueDate: DateTime.parse(r['issue_date'] as String),
        dueDate: DateTime.parse(r['due_date'] as String),
        status: r['status'] as String? ?? 'pendiente',
        sellerName: r['seller_name'] as String?,
      );
    }).toList();
  }

  static Future<List<Product>> getDemoProducts(String token) async {
    final rows = await _client.rpc('get_demo_products', params: {'p_token': token});
    return (rows as List).map((r) {
      return Product(
        sku: r['sku'] as String? ?? '',
        name: r['name'] as String? ?? '',
        category: r['category'] as String? ?? '',
        marca: r['marca'] as String? ?? '',
        quantity: r['quantity'] as int? ?? 0,
        price: (r['price'] as num?)?.toDouble() ?? 0.0,
        minStock: 0,
        active: r['active'] as bool? ?? true,
        unitsPerBox: r['units_per_box'] as int? ?? 1,
        imagePath: r['image_url'] as String?,
      );
    }).toList();
  }

  // ─── Acceso de solo lectura con login (cuenta viewer) ─────────────────

  /// Si el usuario logueado es una cuenta "viewer", devuelve a qué
  /// empresa está viendo; null si no es una cuenta viewer.
  static Future<({String targetUserId, String companyName})?> getViewerContext() async {
    final rows = await _client.rpc('get_viewer_context');
    if ((rows as List).isEmpty) return null;
    final r = rows.first;
    if (r['target_user_id'] == null) return null;
    return (targetUserId: r['target_user_id'] as String, companyName: r['company_name'] as String? ?? '');
  }

  static Future<List<CuentaPorCobrar>> getViewerCuentasPorCobrar() async {
    final rows = await _client.rpc('get_viewer_cuentas_por_cobrar');
    return (rows as List).map((r) {
      return CuentaPorCobrar(
        clientName: r['client_name'] as String?,
        clientRif: r['client_rif'] as String?,
        saleNumber: r['sale_number'] as int?,
        totalAmount: (r['total_amount'] as num).toDouble(),
        paidAmount: (r['paid_amount'] as num).toDouble(),
        creditDays: 0,
        issueDate: DateTime.parse(r['issue_date'] as String),
        dueDate: DateTime.parse(r['due_date'] as String),
        status: r['status'] as String? ?? 'pendiente',
        sellerName: r['seller_name'] as String?,
      );
    }).toList();
  }

  static Future<List<Product>> getViewerProducts() async {
    final rows = await _client.rpc('get_viewer_products');
    return (rows as List).map((r) {
      return Product(
        sku: r['sku'] as String? ?? '',
        name: r['name'] as String? ?? '',
        category: r['category'] as String? ?? '',
        marca: r['marca'] as String? ?? '',
        quantity: r['quantity'] as int? ?? 0,
        price: (r['price'] as num?)?.toDouble() ?? 0.0,
        minStock: 0,
        active: r['active'] as bool? ?? true,
        unitsPerBox: r['units_per_box'] as int? ?? 1,
        imagePath: r['image_url'] as String?,
      );
    }).toList();
  }

  // ─── Cuentas de rol (Vendedor/Oficina/Almacén/Despachador) ────────────

  /// Si el usuario logueado es una cuenta de rol, devuelve su contexto;
  /// null si no lo es (cuenta normal o viewer).
  static Future<({String role, String displayName, int? sellerId, String companyName, List<String>? modules, String? targetUserId})?>
      getRoleContext() async {
    final rows = await OfflineStore.cachedRpc('get_role_context');
    if ((rows as List).isEmpty) return null;
    final r = rows.first;
    return (
      role: r['role'] as String,
      displayName: r['display_name'] as String,
      sellerId: r['seller_id'] as int?,
      companyName: r['company_name'] as String? ?? '',
      modules: (r['modules'] as List?)?.cast<String>(),
      targetUserId: r['target_user_id'] as String?,
    );
  }

  /// Si el usuario es un administrador con ficha de vendedor: {delegated, seller_id, seller_name, vendor_mode}.
  static Future<Map<String, dynamic>> getMyAdminMode() async {
    final r = await _client.rpc('get_my_admin_mode');
    return Map<String, dynamic>.from(r as Map);
  }

  static Future<void> setMyVendorMode(bool on) async {
    await _client.rpc('set_my_vendor_mode', params: {'p_on': on});
  }

  static Future<bool> getViewerFullAccess() async {
    final r = await _client.rpc('get_viewer_full_access');
    return r == true;
  }

  /// La configuración de la empresa para cuentas de rol, tal como llega del servidor (se puede pedir antes de saber el rol).
  static Future<dynamic> getRoleSettingsRaw() => OfflineStore.cachedRpc('get_role_settings');

  static Future<List<RolePedido>> getRolePedidos() async {
    final rows = await OfflineStore.cachedRpc('get_role_pedidos');
    return (rows as List)
        .map((r) => RolePedido.fromJson(r as Map<String, dynamic>))
        .toList();
  }

  static Future<void> advanceRolePedido(int pedidoId, String newStatus) async {
    await _client.rpc('advance_role_pedido',
        params: {'p_pedido_id': pedidoId, 'p_new_status': newStatus});
  }

  /// Cajas/unidades que piden los pedidos nuevos (de todos los vendedores)
  /// por producto, sin contar el pedido que se está revisando.
  static Future<Map<int, ({int qty, int pedidos})>> getRolePedidoDemand(int excludePedidoId) async {
    final rows = await _client.rpc('get_role_pedido_demand', params: {'p_exclude': excludePedidoId});
    return {
      for (final r in rows as List)
        (r['product_id'] as num).toInt(): (qty: (r['qty'] as num).toInt(), pedidos: (r['pedidos'] as num).toInt()),
    };
  }

  static Future<({String? paymentType, int? creditDays, String? paymentMethod, String? receiptUrl, double discountAmount})?> getRolePedidoTerms(int pedidoId) async {
    final rows = await _client.rpc('get_role_pedido_terms', params: {'p_pedido_id': pedidoId});
    final list = rows as List;
    if (list.isEmpty) return null;
    final r = list.first as Map<String, dynamic>;
    return (
      paymentType: r['payment_type'] as String?,
      creditDays: (r['credit_days'] as num?)?.toInt(),
      paymentMethod: r['payment_method'] as String?,
      receiptUrl: r['payment_receipt_url'] as String?,
      discountAmount: (r['discount_amount'] as num?)?.toDouble() ?? 0,
    );
  }

  static Future<String?> uploadPedidoReceipt(XFile imageFile) async {
    try {
      final up = compressForUpload(await imageFile.readAsBytes(), imageFile.name.contains('.') ? imageFile.name.split('.').last : 'jpg');
      final ext = up.ext;
      final path = 'pedidos/${currentUserId ?? 'shared'}/${DateTime.now().millisecondsSinceEpoch}.$ext';
      await _client.storage.from('payment-receipts').uploadBinary(
            path, up.bytes,
            fileOptions: FileOptions(contentType: up.contentType),
          );
      return _client.storage.from('payment-receipts').getPublicUrl(path);
    } catch (e) {
      debugPrint('Error al subir comprobante del pedido: $e');
      return null;
    }
  }

  /// ¿Ese RIF ya es de otro cliente? (con o sin puntos y guiones). Devuelve exists, client_name, seller_name, mine.
  static Future<Map<String, dynamic>> checkClientRif(String rif, {int? excludeId}) async {
    final r = await _client.rpc('check_client_rif', params: {'p_rif': rif, 'p_exclude_id': excludeId});
    return Map<String, dynamic>.from(r as Map);
  }

  /// Comprobantes de pago que el vendedor adjunta a un pedido de contado sin facturar (Oficina los aprueba).
  static Future<Map<int, Map<String, dynamic>>> getPedidoPayClaims() async {
    final rows = await _client.rpc('get_pedido_pay_claims');
    return {for (final r in (rows as List)) (r['pedido_id'] as num).toInt(): Map<String, dynamic>.from(r as Map)};
  }

  static Future<void> submitPedidoPayClaim(int pedidoId, {required String method, required String url}) async {
    await _client.rpc('submit_pedido_pay_claim', params: {'p_id': pedidoId, 'p_method': method, 'p_url': url});
  }

  static Future<void> reviewPedidoPayClaim(int pedidoId, {required bool approve, String? note}) async {
    await _client.rpc('review_pedido_pay_claim', params: {'p_id': pedidoId, 'p_approve': approve, 'p_note': note});
  }

  static Future<List<RoleProduct>> getRoleProducts() async {
    final rows = await OfflineStore.cachedRpc('get_role_products');
    final list = (rows as List).map((r) => RoleProduct.fromJson(r as Map<String, dynamic>)).toList();
    // con internet, las fotos de todo el catálogo se bajan al teléfono en segundo plano (no solo las que se ven en pantalla)
    if (!OfflineStore.offline.value && RoleSession.role == 'vendedor') unawaited(OfflineStore.warmPhotos(list));
    return list;
  }

  static Future<List<RoleClient>> getRoleClients() async {
    final rows = await OfflineStore.cachedRpc('get_role_clients', paged: true);
    return (rows as List).map((r) => RoleClient.fromJson(r as Map<String, dynamic>)).toList();
  }

  /// Clientes que coinciden con lo escrito (nombre o RIF), máximo 30: la búsqueda se hace en el servidor.
  static Future<List<({int id, String name, String? rif})>> searchClientsCobranza(String q) async {
    final rows = _maps(await _client.rpc('search_clients_cobranza', params: {'p_q': q, 'p_limit': 30}));
    return [for (final r in rows) (id: (r['id'] as num).toInt(), name: '${r['name']}', rif: r['rif'] as String?)];
  }

  /// Archivo del RIF del cliente (imagen reducida o PDF) en el almacenamiento; devuelve su enlace.
  /// [offlineOk]: sin internet el archivo queda guardado en el teléfono ("local:ID") y se sube al sincronizar el cliente.
  static Future<String?> uploadRifDocument(Uint8List bytes, String ext, {String prefix = 'rif', bool offlineOk = false}) async {
    try {
      return await uploadClientFile(bytes, ext, prefix: prefix);
    } catch (e) {
      if (offlineOk && OfflineStore.isNetworkError(e)) return OfflinePhotos.save(bytes, ext);
      debugPrint('Error al subir el RIF: $e');
      return null;
    }
  }

  /// Sube el archivo de un cliente (RIF, referencia comercial o foto del local) y devuelve su enlace. Lanza el error si falla.
  static Future<String> uploadClientFile(Uint8List bytes, String ext, {String prefix = 'rif'}) async {
    final path = 'clients/${currentUserId ?? 'shared'}/${prefix}_${DateTime.now().millisecondsSinceEpoch}.$ext';
    await _client.storage.from('delivery-photos').uploadBinary(
          path, bytes,
          fileOptions: FileOptions(contentType: ext == 'pdf' ? 'application/pdf' : (ext == 'png' ? 'image/png' : 'image/jpeg')),
        );
    return _client.storage.from('delivery-photos').getPublicUrl(path);
  }

  static Future<String?> uploadClientPhoto(XFile imageFile, {bool offlineOk = false}) async {
    try {
      final up = compressForUpload(await imageFile.readAsBytes(), imageFile.name.contains('.') ? imageFile.name.split('.').last : 'jpg', maxSide: 1000, quality: 70);
      try {
        return await uploadClientFile(up.bytes, up.ext, prefix: 'foto');
      } catch (e) {
        if (offlineOk && OfflineStore.isNetworkError(e)) return await OfflinePhotos.save(up.bytes, up.ext);
        rethrow;
      }
    } catch (e) {
      debugPrint('Error al subir foto del cliente: $e');
      return null;
    }
  }

  static Future<void> resolveRoleClientChanges(int clientId, bool approve) async {
    await _client.rpc('resolve_role_client_changes', params: {'p_id': clientId, 'p_approve': approve});
  }

  // ---- zonas (agrupan a los clientes)
  static Future<List<Zone>> getZones() async {
    final rows = await _client.from('zones').select().eq('user_id', currentUserId!).order('name');
    return (rows as List).map((r) => Zone.fromJson(r as Map<String, dynamic>)).toList();
  }

  /// Crea la zona, o devuelve la que ya existe con ese nombre (sin distinguir mayúsculas).
  static Future<Zone?> createZone(String name) async {
    final n = name.trim();
    if (n.isEmpty) return null;
    try {
      final existing = (await getZones()).where((z) => z.name.toLowerCase() == n.toLowerCase()).firstOrNull;
      if (existing != null) return existing;
      final row = await _client.from('zones').insert({'user_id': currentUserId, 'name': n}).select().single();
      return Zone.fromJson(row);
    } catch (e) {
      debugPrint('Error al crear zona: $e');
      return null;
    }
  }

  static Future<List<Zone>> getRoleZones() async {
    final rows = await OfflineStore.cachedRpc('get_role_zones');
    return (rows as List).map((r) => Zone.fromJson(r as Map<String, dynamic>)).toList();
  }

  static Future<Zone?> createRoleZone(String name) async {
    try {
      final id = await _client.rpc('create_role_zone', params: {'p_name': name});
      return Zone(id: (id as num).toInt(), name: name.trim());
    } catch (e) {
      debugPrint('Error al crear zona: $e');
      return null;
    }
  }

  static Future<void> setRoleClientActive(int clientId, bool active) async {
    await _client.rpc('set_role_client_active', params: {'p_id': clientId, 'p_active': active});
  }

  static Future<List<({int id, String name})>> getRoleSellers() async {
    final rows = await OfflineStore.cachedRpc('get_role_sellers');
    return (rows as List).map((r) => (id: (r['id'] as num).toInt(), name: r['name'] as String)).toList();
  }

  static Future<int> createRoleClient({
    required String name,
    String? rif,
    String? phone,
    String? address,
    String? deliveryAddress,
    double? lat,
    double? lng,
    String? contact,
    String? email,
    int? sellerId,
    String? photoUrl,
    int? zoneId,
    String? rifDocUrl,
    String? commercialRef,
    double? creditLimit,
    String? phone2,
  }) async {
    final params = <String, dynamic>{
      'phone2': phone2, 'credit_limit': creditLimit, 'email': email, 'rif_doc_url': rifDocUrl, 'commercial_ref': commercialRef,
      'zone_id': zoneId, 'delivery_address': deliveryAddress, 'name': name, 'rif': rif, 'phone': phone, 'address': address,
      'lat': lat, 'lng': lng, 'contact': contact, 'seller_id': sellerId, 'photo_url': photoUrl,
    };
    final ref = OfflineStore.newId();
    try {
      return await sendClientCreate(ref, params);
    } catch (e) {
      // Sin internet: el cliente nuevo queda guardado en el teléfono y se crea al volver la señal (0 = guardado en el teléfono).
      if (!OfflineStore.isNetworkError(e)) rethrow;
      await PendingActions.instance.add(PendingAction(ref: ref, userId: _client.auth.currentUser?.id ?? '', kind: 'cliente_nuevo', label: 'cliente nuevo $name', createdAt: DateTime.now(), payload: {'params': params}));
      return 0;
    }
  }

  static Future<int> sendClientCreate(String ref, Map<String, dynamic> params) async {
    final id = await _client.rpc('create_role_client_idem', params: {'p_ref': ref, 'p': params});
    return (id as num).toInt();
  }

  static Future<void> sendClientUpdate(Map<String, dynamic> params) async {
    await _client.rpc('update_role_client', params: params);
  }

  static Future<void> updateRoleClient({
    required int id,
    required String name,
    String? rif,
    String? phone,
    String? email,
    String? contact,
    String? address,
    String? deliveryAddress,
    double? lat,
    double? lng,
    double? creditLimit,
    int? sellerId,
    bool approve = false,
    String? photoUrl,
    int? zoneId,
    int? creditDays,
    String? rifDocUrl,
    String? commercialRef,
    String? phone2,
  }) async {
    final params = <String, dynamic>{
      'p_phone2': phone2,
      'p_rif_doc_url': rifDocUrl,
      'p_commercial_ref': commercialRef,
      'p_zone_id': zoneId,
      'p_delivery_address': deliveryAddress,
      'p_credit_days': creditDays,
      'p_id': id,
      'p_name': name,
      'p_rif': rif,
      'p_phone': phone,
      'p_email': email,
      'p_contact': contact,
      'p_address': address,
      'p_lat': lat,
      'p_lng': lng,
      'p_credit_limit': creditLimit,
      'p_seller_id': sellerId,
      'p_approve': approve,
      'p_photo_url': photoUrl,
    };
    try {
      await sendClientUpdate(params);
    } catch (e) {
      // Sin internet: el cambio queda guardado en el teléfono y se envía al volver la señal (gana el último cambio de ese cliente).
      if (!OfflineStore.isNetworkError(e)) rethrow;
      await PendingActions.instance.add(
        PendingAction(ref: OfflineStore.newId(), userId: _client.auth.currentUser?.id ?? '', kind: 'cliente_edit', label: 'cambios del cliente $name', createdAt: DateTime.now(), payload: {'params': params}),
        replaceKey: 'c$id',
      );
    }
  }

  static Future<List<RoleCxc>> getRoleCxc() async {
    final rows = await OfflineStore.cachedRpc('get_role_cxc');
    return (rows as List).map((r) => RoleCxc.fromJson(r as Map<String, dynamic>)).toList();
  }

  static Future<List<({double amount, DateTime? date, String? notes})>> getRoleCxcAbonos(int cuentaId) async {
    final rows = await OfflineStore.cachedRpc('get_role_cxc_abonos', params: {'p_cuenta_id': cuentaId});
    return (rows as List)
        .map((r) => (
              amount: (r['amount'] as num).toDouble(),
              date: r['payment_date'] == null ? null : DateTime.parse(r['payment_date'] as String),
              notes: r['notes'] as String?,
            ))
        .toList();
  }

  static Future<List<({String name, String sku, int quantity, double unitPrice, int unitsPerBox, String? notes})>>
      getRoleCxcItems(int cuentaId) async {
    final rows = await _client.rpc('get_role_cxc_items', params: {'p_cuenta_id': cuentaId});
    return (rows as List)
        .map((r) => (
              name: r['product_name'] as String? ?? '',
              sku: r['product_sku'] as String? ?? '',
              quantity: (r['quantity'] as num).toInt(),
              unitPrice: (r['unit_price'] as num?)?.toDouble() ?? 0,
              unitsPerBox: (r['units_per_box'] as num?)?.toInt() ?? 1,
              notes: r['notes'] as String?,
            ))
        .toList();
  }

  /// Detalle completo (con ítems) de una nota de crédito, para verla/imprimirla desde Cuentas por cobrar.
  static Future<Map<String, dynamic>?> getRoleNotaCreditoDetail(int ncId) async {
    final r = await _client.rpc('get_role_nota_credito_detail', params: {'p_nc_id': ncId});
    return r == null ? null : Map<String, dynamic>.from(r as Map);
  }

  /// Devoluciones y notas de crédito de una factura (el vendedor ve las de sus clientes).
  static Future<List<Map<String, dynamic>>> getRoleCxcDevoluciones(int cuentaId) async {
    final r = await _client.rpc('get_role_cxc_devoluciones', params: {'p_cuenta_id': cuentaId});
    return [for (final x in (r as List? ?? const [])) Map<String, dynamic>.from(x as Map)];
  }

  /// Id del pedido del que salió una factura (null si viene del otro sistema o no tiene pedido).
  static Future<int?> getRoleCxcPedidoId(int cuentaId) async {
    final r = await _client.rpc('get_role_cxc_pedido', params: {'p_cuenta_id': cuentaId});
    return (r as num?)?.toInt();
  }

  /// Cuentas de Binance (USDT) y su saldo, para registrar salidas desde "Registrar Retiro".
  static Future<Map<String, dynamic>> getBinanceAccounts() async {
    final r = await _client.rpc('get_binance_accounts');
    return Map<String, dynamic>.from(r as Map);
  }

  /// Salida de Binance: descuenta de la cuenta y guarda a quién se envió (correo electrónico o ID de usuario).
  static Future<Map<String, dynamic>> registerBinanceSalida({
    required int accountId,
    required double amount,
    required String recipient,
    required String concept,
    int? truckId,
    String? expenseType,
    String? notes,
  }) async {
    final r = await _client.rpc('register_binance_salida', params: {
      'p_account_id': accountId,
      'p_amount': amount,
      'p_recipient': recipient,
      'p_concept': concept,
      'p_truck_id': truckId,
      'p_expense_type': expenseType,
      'p_notes': (notes ?? '').trim().isEmpty ? null : notes!.trim(),
    });
    return Map<String, dynamic>.from(r as Map);
  }

  static Future<int> createRolePedido({
    int? clientId,
    required String clientName,
    String? clientRif,
    String? clientPhone,
    String? notes,
    required List<Map<String, dynamic>> items,
    String paymentType = 'credito',
    int? creditDays = 30,
    String? clientRef, // identificador del pedido: un reintento (p. ej. tras un corte de internet) no lo duplica
    bool confirmDuplicate = false, // el vendedor confirmó que quiere enviar un pedido exactamente igual a uno de las últimas 24 horas
  }) async {
    final id = await _client.rpc('create_role_pedido', params: {
      'p_client_ref': clientRef,
      'p_confirm_duplicate': confirmDuplicate,
      'p_payment_type': paymentType,
      'p_credit_days': creditDays,
      'p_client_id': clientId,
      'p_client_name': clientName,
      'p_client_rif': clientRif,
      'p_client_phone': clientPhone,
      'p_notes': notes,
      'p_items': items,
    });
    // el cliente recibe por correo la ORDEN DE PEDIDO (en segundo plano; el servidor no la repite)
    unawaited(sendPedidoEmail(id as int, 'orden'));
    return id;
  }

  static Future<({
    int pedidoId, String status, int? clientId, String? clientName, String? clientPhone,
    String? clientAddress, double? clientLat, double? clientLng,
    String? deliveryReference, String? deliveryPhotoUrl, double total, String? clientPhotoUrl, int? rutaId,
  })?> getRolePedidoDelivery(int pedidoId) async {
    final rows = await OfflineStore.cachedRpc('get_role_pedido_delivery', params: {'p_pedido_id': pedidoId});
    final list = rows as List;
    if (list.isEmpty) return null;
    final r = list.first as Map<String, dynamic>;
    return (
      pedidoId: r['pedido_id'] as int,
      status: r['status'] as String,
      clientId: r['client_id'] as int?,
      clientName: r['client_name'] as String?,
      clientPhone: r['client_phone'] as String?,
      clientAddress: r['client_address'] as String?,
      clientLat: (r['client_lat'] as num?)?.toDouble(),
      clientLng: (r['client_lng'] as num?)?.toDouble(),
      deliveryReference: r['delivery_reference'] as String?,
      deliveryPhotoUrl: r['delivery_photo_url'] as String?,
      total: (r['total'] as num?)?.toDouble() ?? 0,
      clientPhotoUrl: r['client_photo_url'] as String?,
      rutaId: (r['ruta_id'] as num?)?.toInt(),
    );
  }

  static Future<void> updateRoleClientLocation({
    required int clientId,
    String? address,
    double? lat,
    double? lng,
  }) async {
    await _client.rpc('update_role_client_location', params: {
      'p_client_id': clientId,
      'p_address': address,
      'p_lat': lat,
      'p_lng': lng,
    });
  }

  /// Firma del cliente al recibir el pedido (PNG pequeño generado en el teléfono).
  static Future<String?> uploadDeliverySignature(Uint8List png, int pedidoId) async {
    try {
      final fileName = '${currentUserId ?? 'shared'}/signatures/$pedidoId.png';
      await _client.storage.from('delivery-photos').uploadBinary(
            fileName, png,
            fileOptions: const FileOptions(upsert: true, contentType: 'image/png'),
          );
      return _client.storage.from('delivery-photos').getPublicUrl(fileName);
    } catch (e) {
      debugPrint('❌ Error al subir la firma de entrega: $e');
      return null;
    }
  }

  static Future<String?> uploadDeliveryPhoto(XFile imageFile, int pedidoId) async {
    return uploadDeliveryPhotoBytes(await imageFile.readAsBytes(), imageFile.name.split('.').last, pedidoId);
  }

  /// Igual que [uploadDeliveryPhoto], pero a partir de los bytes directamente -- la usa también la cola sin
  /// conexión, que guarda la foto en el teléfono (sin XFile) hasta que vuelve la señal.
  static Future<String?> uploadDeliveryPhotoBytes(Uint8List bytes, String ext, int pedidoId) async {
    try {
      final up = compressForUpload(bytes, ext, maxSide: 1280, quality: 70, minBytes: 120 * 1024);
      final userId = currentUserId ?? 'shared';
      final fileName = '$userId/$pedidoId.${up.ext}';
      await _client.storage.from('delivery-photos').uploadBinary(
            fileName, up.bytes,
            fileOptions: FileOptions(upsert: true, contentType: up.contentType),
          );
      return _client.storage.from('delivery-photos').getPublicUrl(fileName);
    } catch (e) {
      debugPrint('❌ Error al subir foto de entrega: $e');
      return null;
    }
  }

  static Future<List<RoleRutaAdmin>> getRoleRutasAll() async {
    final rows = await _client.rpc('get_role_rutas_all');
    return (rows as List).map((r) => RoleRutaAdmin.fromJson(r as Map<String, dynamic>)).toList();
  }

  static Future<List<RoleRutaStop>> getRoleRutaStopsOficina(int rutaId) async {
    final rows = await _client.rpc('get_role_ruta_stops_oficina', params: {'p_ruta_id': rutaId});
    return (rows as List).map((r) => RoleRutaStop.fromJson(r as Map<String, dynamic>)).toList();
  }

  static Future<void> removeRoleRutaStop({required int rutaId, required int pedidoId, String? reason}) async {
    await _client.rpc('remove_role_ruta_stop', params: {'p_ruta_id': rutaId, 'p_pedido_id': pedidoId, 'p_reason': reason});
  }

  /// Añade a esta ruta un pedido que todavía no está en ninguna (ver [getRolePedidosListosParaRuta]).
  /// Si la ruta ya salió a reparto, [note] se le muestra al despachador para que sepa qué hacer.
  static Future<void> addRoleRutaStop({required int pedidoId, required int rutaId, String? note}) async {
    await _client.rpc('add_role_ruta_stop', params: {'p_pedido_id': pedidoId, 'p_ruta_id': rutaId, 'p_note': note});
  }

  /// Mueve un cliente (pedido listo para despacho) a otra ruta/camión, o lo reordena dentro de la misma.
  /// [position]: lugar (0 = primera parada) entre las paradas del destino.
  static Future<void> moveRoleRutaStop({required int pedidoId, required int toRutaId, required int position}) async {
    await _client.rpc('move_role_ruta_stop', params: {'p_pedido_id': pedidoId, 'p_to_ruta_id': toRutaId, 'p_position': position});
  }

  /// Detalle de la entrega de un pedido (ruta, camión, despachador, fecha/hora, firma y foto) para Oficina.
  static Future<Map<String, dynamic>?> getPedidoDeliveryDetail(int pedidoId) async {
    final rows = await _client.rpc('get_pedido_delivery_detail', params: {'p_pedido_id': pedidoId});
    final list = rows as List;
    return list.isEmpty ? null : Map<String, dynamic>.from(list.first as Map);
  }

  /// Cambia el camión y/o el despachador de una ruta que todavía no sale. [truckId] null = sin camión;
  /// [driverId] null = el del camión (o el que ya tenía la ruta).
  static Future<void> setRoleRutaAssignment({required int rutaId, int? truckId, String? driverId}) async {
    await _client.rpc('set_role_ruta_assignment', params: {'p_ruta_id': rutaId, 'p_truck_id': truckId, 'p_driver_id': driverId});
  }

  /// El despachador comparte la ubicación del camión (se va sobrescribiendo, una fila por ruta).
  static Future<void> reportRutaPosition({required int rutaId, required double lat, required double lng, double? speed, double? heading}) async {
    await _client.rpc('report_ruta_position', params: {'p_ruta_id': rutaId, 'p_lat': lat, 'p_lng': lng, 'p_speed': speed, 'p_heading': heading});
  }

  /// Lote de puntos de ubicación del despachador (cada uno con su hora real: sirve para ponerse al día tras un corte de internet).
  /// Devuelve el modo de ubicación configurado por Oficina ('vivo', '2m', '5m' o '10m'), para aplicarlo sin consultas extra.
  static Future<String?> reportDriverPositions(List<Map<String, dynamic>> points) async {
    final r = await _client.rpc('report_driver_positions', params: {'p_points': points});
    return r is Map ? r['mode'] as String? : null;
  }

  /// Cada cuánto comparten su ubicación los despachadores: 'vivo' | '2m' | '5m' | '10m' (lo elige Oficina).
  static Future<String> getDriverLocationMode() async {
    final r = await _client.rpc('get_driver_location_mode');
    return (r as String?) ?? 'vivo';
  }

  /// Guarda el modo y lo avisa EN EL ACTO a todos los despachadores que están compartiendo (canal en tiempo real del negocio).
  static Future<void> setDriverLocationMode(String mode) async {
    await _client.rpc('set_driver_location_mode', params: {'p_mode': mode});
    try {
      final key = await getBusinessKey();
      if (key == null) return;
      final ch = _client.channel('driver-location-$key');
      await ch.sendBroadcastMessage(event: 'mode', payload: {'mode': mode});
      await _client.removeChannel(ch);
    } catch (_) {/* los despachadores igual lo toman en su próximo envío */}
  }

  /// Identificador del negocio al que pertenece la cuenta (para el canal en tiempo real compartido).
  static Future<String?> getBusinessKey() async {
    final r = await _client.rpc('get_business_key');
    return r as String?;
  }

  /// El despachador escucha los cambios de modo que hace Oficina. Devuelve el canal para cerrarlo con `removeChannel`.
  static Future<RealtimeChannel?> listenDriverLocationMode(void Function(String mode) onMode) async {
    final key = await getBusinessKey();
    if (key == null) return null;
    final ch = _client.channel('driver-location-$key');
    ch.onBroadcast(
      event: 'mode',
      callback: (payload) {
        final inner = payload['payload'];
        final m = (inner is Map ? inner['mode'] : payload['mode']) as String?;
        if (m != null) onMode(m);
      },
    ).subscribe();
    return ch;
  }

  static Future<void> removeRealtimeChannel(RealtimeChannel ch) => _client.removeChannel(ch);

  /// Ubicación en vivo más reciente de cada ruta (por id de ruta).
  static Future<Map<int, RutaPosition>> getRutaPositions() async {
    final rows = await _client.rpc('get_role_ruta_positions');
    final list = (rows as List).map((r) => RutaPosition.fromJson(Map<String, dynamic>.from(r as Map)));
    return {for (final p in list) p.rutaId: p};
  }

  /// Elimina una ruta creada que no tenga ningún pedido (ni activo ni retirado); si tiene alguno, el servidor lo rechaza.
  static Future<void> deleteRoleRuta(int rutaId) async {
    await _client.rpc('delete_role_ruta', params: {'p_ruta_id': rutaId});
  }

  static Future<void> updateRolePedido({
    required int pedidoId,
    int? clientId,
    required String clientName,
    String? clientRif,
    String? clientPhone,
    double discount = 0,
    required List<Map<String, dynamic>> items,
    String? paymentType,
    int? creditDays,
    String? paymentMethod,
    String? receiptUrl,
    String? discountCodeId,
  }) async {
    await _client.rpc('update_role_pedido', params: {
      'p_pedido_id': pedidoId,
      'p_client_id': clientId,
      'p_client_name': clientName,
      'p_client_rif': clientRif,
      'p_client_phone': clientPhone,
      'p_discount': discount,
      'p_items': items,
      'p_payment_type': paymentType,
      'p_credit_days': creditDays,
      'p_payment_method': paymentMethod,
      'p_receipt_url': receiptUrl,
      'p_code_id': discountCodeId,
    });
  }

  static Future<void> deleteRolePedido(int pedidoId) async {
    await _client.rpc('delete_role_pedido', params: {'p_pedido_id': pedidoId});
  }

  static Future<List<RolePedido>> getRolePedidosListosParaRuta() async {
    final rows = await _client.rpc('get_role_pedidos_listos_para_ruta');
    return (rows as List).map((r) => RolePedido.fromJson(r as Map<String, dynamic>)).toList();
  }

  /// Simulador de carga: pedidos sin ruta en cualquier etapa previa al despacho.
  static Future<List<RolePedido>> getRolePedidosParaSimular() async {
    final rows = await _client.rpc('get_role_pedidos_para_simular');
    return (rows as List).map((r) => RolePedido.fromJson(r as Map<String, dynamic>)).toList();
  }

  /// Existencia: lo que piden los pedidos elegidos (no facturados) contra lo que hay, por producto.
  static Future<List<Map<String, dynamic>>> simularCargaStock(List<int> pedidoIds) async {
    if (pedidoIds.isEmpty) return [];
    final rows = await _client.rpc('simular_carga_stock', params: {'p_pedido_ids': pedidoIds});
    return [for (final r in rows as List) Map<String, dynamic>.from(r as Map)];
  }

  /// [includeInactive]: solo la pantalla de administración de camiones ve también los inactivos.
  static Future<List<RoleTruck>> getRoleTrucks({bool includeInactive = false}) async {
    final rows = await _client.rpc('get_role_trucks');
    final all = (rows as List).map((r) => RoleTruck.fromJson(r as Map<String, dynamic>)).toList();
    return includeInactive ? all : all.where((t) => t.active).toList();
  }

  static Future<void> saveRoleTruck({
    int? id,
    required String name,
    String? plate,
    String? description,
    required double capacityKg,
    String? driverAccountId,
  }) async {
    await _client.rpc('save_role_truck', params: {
      'p_id': id,
      'p_name': name,
      'p_plate': plate,
      'p_description': description,
      'p_capacity': capacityKg,
      'p_driver': driverAccountId,
    });
  }

  static Future<void> setRoleTruckActive(int id, bool active) async {
    await _client.rpc('set_role_truck_active', params: {'p_id': id, 'p_active': active});
  }

  static Future<void> deleteRoleTruck(int id) async {
    await _client.rpc('delete_role_truck', params: {'p_id': id});
  }

  /// Asigna el camión de un despachador (null: lo deja sin camión).
  static Future<void> setRoleDriverTruck(String driverAccountId, int? truckId) async {
    await _client.rpc('set_role_driver_truck', params: {'p_driver': driverAccountId, 'p_truck': truckId});
  }

  /// Ganancia global: precio = costo de la caja x (1 + %) en los productos de las categorías/marcas elegidas (vacío = todos).
  static Future<({String batch, int affected, int skipped})> applyGlobalMargin({
    required double margin,
    List<String> categories = const [],
    List<String> brands = const [],
  }) async {
    final rows = await _client.rpc('apply_global_margin', params: {
      'p_owner': currentUserId,
      'p_margin': margin,
      'p_categories': categories,
      'p_brands': brands,
    });
    final r = (rows as List).first as Map<String, dynamic>;
    return (batch: '${r['batch']}', affected: (r['affected'] as num).toInt(), skipped: (r['skipped'] as num).toInt());
  }

  /// Devuelve los precios de una aplicación de ganancia global (solo los que no se hayan editado después).
  static Future<int> undoGlobalMargin(String batch) async {
    final n = await _client.rpc('undo_global_margin', params: {'p_owner': currentUserId, 'p_batch': batch});
    return (n as num).toInt();
  }

  /// ¿Ya hay una venta con ese número? (para que la venta de un pedido pueda llevar el número del pedido)
  static Future<bool> saleNumberExists(int n) async {
    final userId = currentUserId;
    final rows = await _client.from('stock_movements').select('id').eq('user_id', userId!).eq('type', 'Salida').eq('sale_number', n).limit(1);
    if ((rows as List).isNotEmpty) return true;
    final cxc = await _client.from('cuentas_por_cobrar').select('id').eq('user_id', userId).eq('sale_number', n).limit(1);
    return (cxc as List).isNotEmpty;
  }

  /// El pedido queda facturado (con el enlace a su venta). Se puede facturar en cualquier estado desde "Preparado" (también ya en ruta o
  /// entregado) y una sola vez: si estaba "Preparado" pasa a "Listo p/ despacho"; en los demás casos el estado no cambia.
  static Future<void> markPedidoInvoiced(int pedidoId, int saleNumber, String salePurchaseId) async {
    await _client.rpc('mark_pedido_invoiced', params: {'p_pedido_id': pedidoId, 'p_sale_number': saleNumber, 'p_sale_purchase_id': salePurchaseId});
  }

  /// ¿El pedido ya tiene factura? (antes de facturar, para no registrar la venta dos veces)
  static Future<({DateTime? invoicedAt, int? saleNumber})> pedidoInvoiceInfo(int pedidoId) async {
    final r = await _client.from('pedidos').select('invoiced_at, sale_number').eq('id', pedidoId).maybeSingle();
    return (
      invoicedAt: r?['invoiced_at'] == null ? null : DateTime.parse(r!['invoiced_at'] as String),
      saleNumber: (r?['sale_number'] as num?)?.toInt(),
    );
  }

  /// Después de devolver artículos de una venta facturada desde un pedido:
  ///  - la cuenta por cobrar baja en el monto devuelto (sin quedar por debajo de lo ya abonado);
  ///  - si se devolvió todo, el pedido vuelve a "Preparado" (sin factura);
  ///  - si fue parcial, el pedido sigue "Listo p/ despacho" con las cantidades que quedan.
  static Future<void> applyPedidoReturn({
    required int pedidoId,
    required String salePurchaseId,
    required double returnedAmount,
    required Map<int, int> returnedUnitsByProduct,
    required bool fullyReturned,
  }) async {
    final userId = currentUserId!;
    // cuenta por cobrar de esa venta (solo existe si fue a crédito)
    final cxc = await _client.from('cuentas_por_cobrar').select('id,total_amount,paid_amount').eq('user_id', userId).eq('purchase_id', salePurchaseId).limit(1);
    if ((cxc as List).isNotEmpty) {
      final row = cxc.first as Map<String, dynamic>;
      final total = (row['total_amount'] as num).toDouble();
      final paid = (row['paid_amount'] as num).toDouble();
      final newTotal = (total - returnedAmount).clamp(paid, double.infinity).toDouble();
      final status = newTotal <= 0.0001 || paid >= newTotal - 0.0001 ? 'pagado' : (paid > 0 ? 'parcial' : 'pendiente');
      await _client.from('cuentas_por_cobrar').update({'total_amount': newTotal, 'status': status}).eq('id', row['id']);
    }
    if (fullyReturned) {
      await _client.from('pedidos').update({
        'status': 'preparado',
        'invoiced_at': null,
        'invoiced_by': null,
        'sale_number': null,
        'sale_purchase_id': null,
      }).eq('id', pedidoId);
      return;
    }
    // parcial: se bajan las cantidades del pedido (en cajas si el producto viene en cajas) y su total
    final items = await _client.from('pedido_items').select('id,product_id,quantity').eq('pedido_id', pedidoId);
    final prods = await _client.from('products').select('id,units_per_box').inFilter('id', returnedUnitsByProduct.keys.toList());
    final boxOf = {for (final p in prods as List) (p['id'] as num).toInt(): ((p['units_per_box'] as num?)?.toInt() ?? 1)};
    for (final it in items as List) {
      final pid = (it['product_id'] as num?)?.toInt();
      final ret = pid == null ? 0 : (returnedUnitsByProduct[pid] ?? 0);
      if (ret <= 0) continue;
      final box = (boxOf[pid] ?? 1) > 1 ? boxOf[pid]! : 1;
      final soldUnits = (it['quantity'] as num).toInt() * box;
      final left = soldUnits - ret;
      final newQty = left <= 0 ? 0 : (left / box).ceil();
      if (newQty <= 0) {
        await _client.from('pedido_items').delete().eq('id', it['id']);
      } else {
        await _client.from('pedido_items').update({'quantity': newQty}).eq('id', it['id']);
      }
    }
    final ped = await _client.from('pedidos').select('total').eq('id', pedidoId).single();
    final newTotal = (((ped['total'] as num?)?.toDouble() ?? 0) - returnedAmount).clamp(0, double.infinity);
    await _client.from('pedidos').update({'total': newTotal}).eq('id', pedidoId);
  }

  static Future<List<RoleDriver>> getRoleDrivers() async {
    final rows = await _client.rpc('get_role_drivers');
    return (rows as List).map((r) => RoleDriver.fromJson(r as Map<String, dynamic>)).toList();
  }

  /// Con [warehouseId] la ruta se ordena sola: de la parada más cercana al almacén a la más lejana.
  static Future<int> createRoleRuta({
    String? driverAccountId, // con camión, el despachador es el del camión
    int? truckId,
    required DateTime fecha,
    required List<int> pedidoIds,
    int? warehouseId,
    bool autoOrder = true, // false: respeta el orden dado (ya calculado por calles)
    Map<String, dynamic>? routeInfo,
  }) async {
    final id = await _client.rpc('create_role_ruta', params: {
      'p_driver_account_id': driverAccountId,
      'p_fecha': fecha.toIso8601String().substring(0, 10),
      'p_pedido_ids': pedidoIds,
      'p_warehouse_id': warehouseId,
      'p_auto_order': autoOrder,
      'p_route_info': routeInfo,
      'p_truck_id': truckId,
    });
    return id as int;
  }

  /// Calcula el mejor orden de las paradas por calles (función optimize-route).
  static Future<RoutePlan> optimizeRoute({required int warehouseId, required List<int> pedidoIds}) async {
    final res = await _client.functions.invoke('optimize-route', body: {'warehouseId': warehouseId, 'pedidoIds': pedidoIds});
    final d = res.data;
    if (d is! Map || d['error'] != null) throw Exception(d is Map ? '${d['error']}' : 'respuesta inválida');
    return RoutePlan.fromJson(Map<String, dynamic>.from(d));
  }

  static Future<void> setRoleRutaOrder({
    required int rutaId,
    required List<int> ids,
    required int warehouseId,
    required Map<String, dynamic> routeInfo,
  }) async {
    await _client.rpc('set_role_ruta_order', params: {
      'p_ruta_id': rutaId,
      'p_ids': ids,
      'p_warehouse_id': warehouseId,
      'p_route_info': routeInfo,
    });
  }

  /// Recorrido calculado de la ruta (km y minutos por tramo), o null si se armó sin calcular.
  static Future<Map<String, dynamic>?> getRoleRutaPlan(int rutaId) async {
    final d = await _client.rpc('get_role_ruta_plan', params: {'p_ruta_id': rutaId});
    return d is Map ? Map<String, dynamic>.from(d) : null;
  }

  /// [includeInactive]: solo la pantalla de administración de almacenes ve también los inactivos.
  static Future<List<RoleWarehouse>> getRoleWarehouses({bool includeInactive = false}) async {
    final rows = await _client.rpc('get_role_warehouses');
    final all = (rows as List).map((r) => RoleWarehouse.fromJson(r as Map<String, dynamic>)).toList();
    return includeInactive ? all : all.where((w) => w.active).toList();
  }

  static Future<void> setRoleWarehouseActive(int id, bool active) async {
    await _client.rpc('set_role_warehouse_active', params: {'p_id': id, 'p_active': active});
  }

  static Future<void> saveRoleWarehouse({
    int? id,
    required String name,
    required double lat,
    required double lng,
    String? address,
    bool isDefault = false,
  }) async {
    await _client.rpc('save_role_warehouse', params: {
      'p_id': id,
      'p_name': name,
      'p_lat': lat,
      'p_lng': lng,
      'p_address': address,
      'p_default': isDefault,
    });
  }

  static Future<void> deleteRoleWarehouse(int id) async {
    await _client.rpc('delete_role_warehouse', params: {'p_id': id});
  }

  /// Almacén de salida de una ruta (null si la ruta se armó sin almacén).
  static Future<RoleWarehouse?> getRoleRutaWarehouse(int rutaId) async {
    final rows = await _client.rpc('get_role_ruta_warehouse', params: {'p_ruta_id': rutaId});
    final list = rows as List;
    if (list.isEmpty) return null;
    final m = Map<String, dynamic>.from(list.first as Map);
    m['is_default'] = false;
    return RoleWarehouse.fromJson(m);
  }

  static Future<void> reorderRoleRuta({required int rutaId, required int warehouseId}) async {
    await _client.rpc('reorder_role_ruta', params: {'p_ruta_id': rutaId, 'p_warehouse_id': warehouseId});
  }

  static Future<List<RoleRuta>> getRoleRutas() async {
    final rows = await OfflineStore.cachedRpc('get_role_rutas');
    return (rows as List).map((r) => RoleRuta.fromJson(r as Map<String, dynamic>)).toList();
  }

  static Future<List<RoleRutaStop>> getRoleRutaStops(int rutaId) async {
    final rows = await OfflineStore.cachedRpc('get_role_ruta_stops', params: {'p_ruta_id': rutaId});
    return (rows as List).map((r) => RoleRutaStop.fromJson(r as Map<String, dynamic>)).toList();
  }

  // ----- escaneo de productos (configurable por el administrador) -----

  /// ¿Hay que escanear los productos en Almacén y en la entrega? Si no, se escribe la cantidad a mano. Por defecto sí.
  static Future<bool> getPedidoScanRequired() async {
    try {
      return (await OfflineStore.cachedRpc('get_pedido_scan_required')) != false;
    } catch (_) {
      return true;
    }
  }

  /// Solo el administrador: el ajuste actual; null si quien llama no es administrador.
  static Future<bool?> adminGetPedidoScanRequired() async {
    try {
      return (await _client.rpc('admin_get_pedido_scan_required')) != false;
    } catch (_) {
      return null;
    }
  }

  static Future<void> adminSetPedidoScanRequired(bool on) async {
    await _client.rpc('admin_set_pedido_scan_required', params: {'p_on': on});
  }

  /// Almacén sin escaneo: cantidad preparada de un artículo.
  static Future<void> setRolePedidoItemQty({required int pedidoId, required int itemId, required int qty}) async {
    await _client.rpc('set_role_pedido_item_qty', params: {'p_pedido_id': pedidoId, 'p_item_id': itemId, 'p_qty': qty});
  }

  /// Entrega sin escaneo: cantidad entregada de un artículo.
  static Future<void> setRoleDeliveryItemQty({required int pedidoId, required int itemId, required int qty, String? reason}) async {
    await _client.rpc('set_role_delivery_item_qty', params: {'p_pedido_id': pedidoId, 'p_item_id': itemId, 'p_qty': qty, 'p_reason': reason});
  }

  static Future<List<RoleDeliveryItem>> getRoleDeliveryItems(int pedidoId) async {
    final rows = await OfflineStore.cachedRpc('get_role_delivery_items', params: {'p_pedido_id': pedidoId});
    return (rows as List).map((r) => RoleDeliveryItem.fromJson(r as Map<String, dynamic>)).toList();
  }

  static Future<({bool ok, String message, int deliveredQty})> scanRoleDeliveryItem({
    required int pedidoId,
    required int itemId,
    required String code,
  }) async {
    final rows = await _client.rpc('scan_role_delivery_item', params: {
      'p_pedido_id': pedidoId,
      'p_item_id': itemId,
      'p_code': code,
    });
    final r = (rows as List).first;
    return (
      ok: r['ok'] as bool,
      message: r['message'] as String,
      deliveredQty: (r['delivered_qty'] as num).toInt(),
    );
  }

  static Future<List<RoleDeliveryRecord>> getRoleDeliveryHistory() async {
    final rows = await _client.rpc('get_role_delivery_history');
    return (rows as List).map((r) => RoleDeliveryRecord.fromJson(r as Map<String, dynamic>)).toList();
  }

  static Future<void> deliverRolePedido({
    required int pedidoId,
    required String photoUrl,
    String? reference,
    required String signatureUrl,
    String? receivedBy,
  }) async {
    await _client.rpc('deliver_role_pedido', params: {
      'p_pedido_id': pedidoId,
      'p_photo_url': photoUrl,
      'p_reference': reference,
      'p_signature_url': signatureUrl,
      'p_received_by': receivedBy,
    });
  }

  // ---- cobranza (vendedor registra; Oficina confirma / recibe)
  static Future<CobranzaRates> getCobranzaRates() async {
    final rows = await OfflineStore.cachedRpc('get_cobranza_rates');
    final list = rows as List;
    if (list.isEmpty) return const CobranzaRates();
    final r = list.first as Map<String, dynamic>;
    return CobranzaRates(
      cop: (r['cop_rate'] as num?)?.toDouble(),
      ves: (r['ves_rate'] as num?)?.toDouble(),
      vesSource: r['ves_source'] as String? ?? '',
      vesFetchedAt: r['ves_fetched_at'] == null ? null : DateTime.parse(r['ves_fetched_at'] as String).toLocal(),
    );
  }

  /// [offlineOk]: sin internet la foto queda guardada en el teléfono ("local:ID") y se sube al enviar el cobro.
  static Future<String?> uploadCobranzaPhoto(XFile imageFile, {bool offlineOk = false}) async {
    try {
      final up = compressForUpload(await imageFile.readAsBytes(), imageFile.name.contains('.') ? imageFile.name.split('.').last : 'jpg');
      try {
        return await uploadCobranzaBytes(up.bytes, up.ext);
      } catch (e) {
        if (offlineOk && OfflineStore.isNetworkError(e)) return await OfflinePhotos.save(up.bytes, up.ext);
        rethrow;
      }
    } catch (e) {
      debugPrint('Error al subir foto de cobranza: $e');
      return null;
    }
  }

  /// Sube una foto de comprobante ya comprimida y devuelve su dirección. Lanza el error si falla.
  static Future<String> uploadCobranzaBytes(Uint8List bytes, String ext) async {
    final path = 'cobranzas/${currentUserId ?? 'shared'}/${DateTime.now().microsecondsSinceEpoch}.$ext';
    await _client.storage.from('payment-receipts').uploadBinary(
          path, bytes,
          fileOptions: FileOptions(contentType: (ext == 'png') ? 'image/png' : 'image/jpeg'),
        );
    return _client.storage.from('payment-receipts').getPublicUrl(path);
  }

  static Future<int> registerCobranza(int cuentaId, List<CobranzaDraftLine> pagos, {String? note}) async {
    final id = await _client.rpc('register_cobranza', params: {
      'p_cuenta_id': cuentaId,
      'p_pagos': [for (final p in pagos) p.toJson()],
      'p_note': note,
    });
    return (id as num).toInt();
  }

  /// Registra una cobranza que cubre una o varias facturas del mismo cliente.
  /// [immediate]: lo registra Oficina o el administrador, así que se acredita de inmediato (el efectivo entra a Caja y lo demás se confirma en Bancos).
  /// ¿Puede quien está en sesión anular pagos y abonos? (administrador o quien tenga el permiso). Lo responde el servidor.
  static Future<bool> canVoidPagos() async => (await _client.rpc('can_void_pagos')) == true;

  /// Anula un pago registrado por error: las facturas recuperan su saldo, en Caja el ingreso se compensa con un retiro y queda el registro de quién y por qué.
  static Future<void> voidCobranzaPago(int pagoId, String reason, {String? codeId}) async {
    await _client.rpc('void_cobranza_pago', params: {'p_pago_id': pagoId, 'p_reason': reason, 'p_code_id': codeId});
  }

  /// Quienes pueden autorizar (con código por correo) una anulación; vacío si no hace falta código.
  static Future<List<Map<String, dynamic>>> getVoidApprovers() async => _maps(await _client.rpc('get_void_approvers'));

  /// Comprueba el código que dio quien autoriza la anulación. reason: wrong | expired | locked | used | invalid.
  static Future<({bool ok, String reason, int left})> verifyVoidCode(String codeId, String code) async {
    final r = await _client.rpc('verify_void_code', params: {'p_code_id': codeId, 'p_code': code});
    final m = Map<String, dynamic>.from(r as Map);
    return (ok: m['ok'] == true, reason: '${m['reason'] ?? ''}', left: (m['left'] as num?)?.toInt() ?? 0);
  }

  /// Quienes pueden autorizar (con código por correo) aprobar un pedido con restricción de crédito; vacío si no hace falta código.
  /// Lista de precios con la que se factura por defecto (solo la ve el administrador; el resto: mayor1).
  static Future<String> getDefaultPriceList() async {
    try {
      final r = await _client.rpc('get_default_price_list');
      return const ['mayor1', 'mayor2', 'gran', 'pdv', 'deterioro'].contains(r) ? '$r' : 'mayor1';
    } catch (_) {
      return 'mayor1';
    }
  }

  static Future<void> setDefaultPriceList(String list) async {
    await _client.rpc('set_default_price_list', params: {'p_list': list});
  }

  // ==================== CIERRES (REPORTES DE CORTE) ====================

  static Future<List<Map<String, dynamic>>> getCierres() async => _maps(await _client.rpc('get_cierres'));

  static Future<Map<String, dynamic>?> getCierreData(int id) async {
    final r = await _client.rpc('get_cierre_data', params: {'p_id': id});
    return r == null ? null : Map<String, dynamic>.from(r as Map);
  }

  static Future<int> saveCierre(String label, DateTime cutDate, Map<String, dynamic> totals, Map<String, dynamic> data, {int? year, int? month}) async {
    final r = await _client.rpc('save_cierre', params: {
      'p_label': label,
      'p_cut_date': cutDate.toIso8601String().substring(0, 10),
      'p_totals': totals,
      'p_data': data,
      'p_year': year,
      'p_month': month,
    });
    return (r as num).toInt();
  }

  /// Quien puede autorizar cambios de lista de precios no necesita pedir código a otra persona.
  static Future<bool> precioSelfAuthorized() async {
    try {
      return (await _client.rpc('precio_self_authorized')) == true;
    } catch (_) {
      return false;
    }
  }

  /// Quiénes autorizan cambiar la lista de precios con la que se factura.
  static Future<List<Map<String, dynamic>>> getPrecioApprovers() async => _maps(await _client.rpc('get_precio_approvers'));

  /// Quiénes autorizan un descuento aplicado por Oficina a un pedido.
  static Future<List<Map<String, dynamic>>> getDescuentoApprovers() async => _maps(await _client.rpc('get_descuento_approvers'));

  /// Consume el código OTP de descuento ya verificado, para aplicarlo al facturar desde Ventas.
  static Future<void> consumeDescuentoCodeVenta({required String codeId, required int ref}) async {
    await _client.rpc('consume_descuento_code_venta', params: {'p_code_id': codeId, 'p_ref': ref});
  }

  static Future<List<Map<String, dynamic>>> getPedidoApprovers() async => _maps(await _client.rpc('get_pedido_approvers'));

  /// Comprueba el código que dio quien autoriza el pedido. reason: wrong | expired | locked | used | invalid.
  static Future<({bool ok, String reason, int left})> verifyPedidoCode(String codeId, String code) async {
    final r = await _client.rpc('verify_pedido_code', params: {'p_code_id': codeId, 'p_code': code});
    final m = Map<String, dynamic>.from(r as Map);
    return (ok: m['ok'] == true, reason: '${m['reason'] ?? ''}', left: (m['left'] as num?)?.toInt() ?? 0);
  }

  /// Quienes pueden autorizar (con código por correo) una devolución; vacío si no hace falta código.
  static Future<List<Map<String, dynamic>>> getDevolucionApprovers() async => _maps(await _client.rpc('get_devolucion_approvers'));

  /// Comprueba el código que dio quien autoriza la devolución. reason: wrong | expired | locked | used | invalid.
  static Future<({bool ok, String reason, int left})> verifyDevolucionCode(String codeId, String code) async {
    final r = await _client.rpc('verify_devolucion_code', params: {'p_code_id': codeId, 'p_code': code});
    final m = Map<String, dynamic>.from(r as Map);
    return (ok: m['ok'] == true, reason: '${m['reason'] ?? ''}', left: (m['left'] as num?)?.toInt() ?? 0);
  }

  /// Consume el código verificado para esta venta (sirve una sola vez). Falla si no hay autorización válida. Devuelve quién autorizó.
  static Future<({String? approverId, String? approverName})> devolucionUseCode(String? codeId, String ref) async {
    final r = Map<String, dynamic>.from(await _client.rpc('devolucion_use_code', params: {'p_code_id': codeId, 'p_ref': ref}) as Map);
    return (approverId: r['approver'] as String?, approverName: r['approver_name'] as String?);
  }

  static bool? _canEditCredit;

  /// ¿Puede quien está en sesión cambiar el límite y los días de crédito de un cliente? (administrador o Cobranza; Oficina no). Lo responde el servidor.
  static Future<bool> canEditClientCredit() async {
    if (_canEditCredit != null) return _canEditCredit!;
    try {
      _canEditCredit = (await _client.rpc('can_edit_client_credit')) == true;
    } catch (_) {
      return false;
    }
    return _canEditCredit!;
  }

  /// Anula un abono (si viene de un pago, se anula el pago completo).
  static Future<void> voidCpcAbono(int abonoId, String reason, {String? codeId}) async {
    await _client.rpc('void_cpc_abono', params: {'p_abono_id': abonoId, 'p_reason': reason, 'p_code_id': codeId});
  }

  /// ¿Puede quien está en sesión registrar un cobro ya confirmado? (Oficina, administrador o quien tenga ese permiso). Lo responde el servidor.
  static Future<bool> canConfirmCobros() async => (await OfflineStore.cachedRpc('can_confirm_cobros')) == true;

  static Future<int> registerCobranzaMulti(List<int> cuentaIds, List<CobranzaDraftLine> pagos, {String? note, bool immediate = false, int? clientId, String? ref}) async {
    if (ref != null) return registerCobranzaMultiFromDrafts(ref: ref, cuentaIds: cuentaIds, lines: [for (final p in pagos) p.toDraft()], note: note, immediate: immediate, clientId: clientId);
    final id = await _client.rpc(immediate ? 'register_cobranza_office' : 'register_cobranza_multi', params: {
      'p_cuenta_ids': cuentaIds,
      'p_pagos': [for (final p in pagos) p.toJson()],
      'p_note': note,
      if (clientId != null) 'p_client_id': clientId,
    });
    return (id as num).toInt();
  }

  /// Registra la cobranza con un identificador: el servidor la ejecuta una sola vez aunque se reintente (sin internet, se manda al volver).
  static Future<int> registerCobranzaMultiFromDrafts({required String ref, required List<int> cuentaIds, required List<Map<String, dynamic>> lines, String? note, bool immediate = false, int? clientId}) async {
    final id = await _client.rpc('register_cobranza_idem', params: {
      'p_ref': ref,
      'p_immediate': immediate,
      'p_cuenta_ids': cuentaIds,
      'p_pagos': [for (final l in lines) CobranzaDraftLine.fromDraft(l).toJson()],
      'p_note': note,
      if (clientId != null) 'p_client_id': clientId,
    });
    return (id as num).toInt();
  }

  /// Saldo a favor de un pedido: lo pagado con él (si ya está facturado), lo que se usará y lo que queda.
  static Future<Map<String, dynamic>?> getPedidoFavor(int pedidoId) async {
    final r = await _client.rpc('get_pedido_favor', params: {'p_pedido': pedidoId});
    return r == null ? null : Map<String, dynamic>.from(r as Map);
  }

  static Future<int?> getCuentaIdByPurchaseId(String purchaseId) async {
    final r = await _client.from('cuentas_por_cobrar').select('id').eq('purchase_id', purchaseId).limit(1);
    final l = r as List;
    return l.isEmpty ? null : (l.first['id'] as num).toInt();
  }

  /// Lo que falta por cobrar de una cuenta (total menos lo abonado).
  static Future<double> cuentaBalance(int cuentaId) async {
    final r = await _client.from('cuentas_por_cobrar').select('total_amount, paid_amount').eq('id', cuentaId).single();
    return ((r['total_amount'] as num).toDouble() - (r['paid_amount'] as num).toDouble());
  }

  /// Saldo a favor de cada cliente (en dólares).
  /// Clientes con saldo a favor (nombre, vendedor y monto), aparte de lo que deben.
  static Future<List<Map<String, dynamic>>> getClientCreditsList() async {
    final rows = await _client.rpc('get_client_credits_list') as List;
    return [for (final r in rows) Map<String, dynamic>.from(r as Map)];
  }

  static Future<Map<int, double>> getClientCredits() async {
    final rows = await OfflineStore.cachedRpc('get_client_credits') as List;
    return {for (final r in rows) (r['client_id'] as num).toInt(): (r['balance'] as num).toDouble()};
  }

  /// Cobros que esperan a Oficina (por confirmar y efectivo en tránsito). Solo Oficina/administrador.
  static Future<({int porConfirmar, int enTransito, int verificaciones})> getCobranzaPendingCount() async {
    final rows = await _client.rpc('get_cobranza_pending_count') as List;
    if (rows.isEmpty) return (porConfirmar: 0, enTransito: 0, verificaciones: 0);
    final r = rows.first as Map<String, dynamic>;
    return (
      porConfirmar: (r['por_confirmar'] as num?)?.toInt() ?? 0,
      enTransito: (r['en_transito'] as num?)?.toInt() ?? 0,
      // verificaciones de Zelle ya enviadas por la otra persona que esperan dar entrada
      verificaciones: (r['verificaciones'] as num?)?.toInt() ?? 0,
    );
  }

  // ─── Verificación de Zelle por una segunda persona (enlace + PIN) ───
  static Future<Map<String, dynamic>> zelleVerificationCreate({int hours = 72}) async =>
      Map<String, dynamic>.from(await _client.rpc('zelle_verification_create', params: {'p_hours': hours}) as Map);
  static Future<Map<String, dynamic>> zelleVerificationState() async =>
      Map<String, dynamic>.from(await _client.rpc('zelle_verification_state') as Map);
  static Future<void> zelleVerificationRevoke(int id) async => _client.rpc('zelle_verification_revoke', params: {'p_id': id});
  static Future<Map<String, dynamic>> zelleVerificationProcess(int id) async =>
      Map<String, dynamic>.from(await _client.rpc('zelle_verification_process', params: {'p_id': id}) as Map);
  /// Historial completo (cualquier estatus) de las verificaciones de Zelle, con el detalle de cada pago.
  static Future<List<Map<String, dynamic>>> zelleVerificationHistory({int days = 90}) async {
    final r = await _client.rpc('get_zelle_verification_history', params: {'p_days': days});
    return (r as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
  }

  /// Firma de los cobros visibles (un texto corto): si no cambió, no hace falta bajar la lista completa.
  static Future<String?> getCobranzaSig() async {
    try {
      final r = await _client.rpc('get_cobranza_sig');
      return r?.toString();
    } catch (_) {
      return null;
    }
  }

  static Future<List<CobranzaPago>> getRoleCobranzas() async {
    final rows = await OfflineStore.cachedRpc('get_role_cobranzas');
    return (rows as List).map((r) => CobranzaPago.fromJson(r as Map<String, dynamic>)).toList();
  }

  /// Como getRoleCobranzas(), pero sin el límite de 800 cobros más recientes: trae todos los de un rango de
  /// fechas. Se usa cuando Cobranza filtra por fecha y ese rango puede llegar más atrás de lo que ya está cargado.
  static Future<List<CobranzaPago>> getRoleCobranzasRange({required DateTime from, required DateTime to}) async {
    String ymd(DateTime d) => '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    final rows = await _client.rpc('get_role_cobranzas_range', params: {'p_from': ymd(from), 'p_to': ymd(to)});
    return (rows as List).map((r) => CobranzaPago.fromJson(r as Map<String, dynamic>)).toList();
  }

  /// Cambia el método de un pago que todavía está por confirmar (p. ej. se registró como Zelle y era Binance). Queda en el historial con su motivo.
  /// Cobranza cambia la tasa de un pago en bolívares o pesos que todavía está por confirmar; recalcula los dólares, la factura y el banco.
  static Future<Map<String, dynamic>> changeCobranzaPagoRate({required int pagoId, required double rate, required String reason}) async {
    final r = await _client.rpc('change_cobranza_pago_rate', params: {'p_pago_id': pagoId, 'p_rate': rate, 'p_reason': reason});
    return Map<String, dynamic>.from(r as Map);
  }

  static Future<void> changeCobranzaPagoMethod({required int pagoId, required int methodId, int? accountId, String? reference, required String reason}) async {
    await _client.rpc('change_cobranza_pago_method', params: {
      'p_pago_id': pagoId,
      'p_method_id': methodId,
      'p_account_id': accountId,
      'p_reference': reference,
      'p_reason': reason,
    });
  }

  /// Pagos de Binance Pay recibidos y sin asignar, con los cobros por confirmar que podrían ser el mismo pago (solo sugerencias).
  static Future<List<Map<String, dynamic>>> binanceMatchSuggestions() async {
    final r = await _client.rpc('binance_match_suggestions');
    return [for (final x in (r as List? ?? const [])) Map<String, dynamic>.from(x as Map)];
  }

  /// Vincula el pago de Binance con el cobro por confirmar: el cobro pasa a Binance Pay y queda conciliado.
  static Future<void> linkBinanceToPago(int inboxId, int pagoId) async {
    await _client.rpc('link_binance_to_pago', params: {'p_inbox_id': inboxId, 'p_pago_id': pagoId});
  }

  /// Avisos de posible pago duplicado de los cobros por confirmar: pago de cada cobro -> lista de avisos (solo Oficina / Cobranza).
  static Future<Map<int, List<String>>> getCobranzaPagoWarnings() async {
    final r = await _client.rpc('cobranza_pago_warnings');
    final m = r is Map ? r : const {};
    return {for (final e in m.entries) int.parse('${e.key}'): [for (final x in (e.value as List)) '$x']};
  }

  static Future<String> confirmCobranzaPago(int pagoId, {String? note}) async {
    final r = await _client.rpc('confirm_cobranza_pago', params: {'p_pago_id': pagoId, if (note != null) 'p_note': note});
    return '$r';
  }

  /// Comisión que cobró el banco (Bs) por este pago: se puede poner al confirmar o después, ya aprobado.
  static Future<void> setCobranzaCommission(int pagoId, double commission, {String? reason}) async {
    await _client.rpc('set_cobranza_commission', params: {'p_pago_id': pagoId, 'p_commission': commission, 'p_reason': reason});
  }

  /// Nota libre sobre un movimiento de Bancos ya registrado (p. ej. aclarar a qué mes pertenece).
  static Future<void> updateBankMovementNote(int movementId, String? note) async {
    await _client.rpc('update_bank_movement_note', params: {'p_id': movementId, 'p_note': note});
  }

  /// Avisa si la referencia o la imagen de un comprobante ya se usó (null = libre).
  static Future<String?> checkCobranzaProof(String method, String? reference, List<String> hashes) async {
    final r = await _client.rpc('check_cobranza_proof', params: {'p_method': method, 'p_reference': reference, 'p_hashes': hashes});
    return r as String?;
  }

  /// Corrige un pago ya registrado (nunca lo elimina). El servidor decide qué se puede cambiar según su estado.
  static Future<void> editCobranzaPago(int pagoId, {double? amount, String? reference, String? senderName, DateTime? proofDate, List<String>? photos, required String reason}) async {
    await _client.rpc('edit_cobranza_pago', params: {
      'p_pago_id': pagoId,
      if (amount != null) 'p_amount': amount,
      if (reference != null) 'p_reference': reference,
      if (senderName != null) 'p_sender_name': senderName,
      if (proofDate != null) 'p_proof_date': proofDate.toIso8601String().substring(0, 10),
      if (photos != null) 'p_photos': photos,
      'p_reason': reason,
    });
  }

  /// Correcciones hechas a pagos mientras estaban por confirmar o en tránsito (motivo, quién, cuándo y monto antes/después), por pago.
  static Future<Map<int, List<PagoEdit>>> getPagoEdits(List<int> pagoIds) async {
    if (pagoIds.isEmpty) return {};
    final rows = _maps(await _client.rpc('get_pago_edits', params: {'p_pago_ids': pagoIds}));
    final out = <int, List<PagoEdit>>{};
    for (final r in rows) {
      out.putIfAbsent((r['pago_id'] as num).toInt(), () => []).add(PagoEdit(
            reason: '${r['reason'] ?? ''}',
            by: '${r['edited_by_name'] ?? ''}',
            at: DateTime.parse('${r['edited_at']}').toLocal(),
            oldAmount: (r['old_amount'] as num?)?.toDouble(),
            newAmount: (r['new_amount'] as num?)?.toDouble(),
            currency: '${r['currency'] ?? 'USD'}',
          ));
    }
    return out;
  }

  static Future<void> rejectCobranzaPago(int pagoId, String reason) async {
    await _client.rpc('reject_cobranza_pago', params: {'p_pago_id': pagoId, 'p_reason': reason});
  }

  /// Datos del recibo de una entrega de efectivo (cliente, facturas, dólares, pesos, saldo e ingreso de Caja de cada cobro).
  static Future<Map<String, dynamic>> getEntregaReceipt(int entregaId) async =>
      Map<String, dynamic>.from(await _client.rpc('get_entrega_receipt', params: {'p_entrega_id': entregaId}) as Map);

  /// Últimas entregas de efectivo recibidas (para reimprimir su recibo).
  /// Recibos de entregas de efectivo por páginas, con filtros (fechas, vendedor, quién recibió, texto) y orden; todo lo resuelve el servidor.
  static Future<Map<String, dynamic>> getEntregasPage({DateTime? from, DateTime? to, int? sellerId, String? receiverId, String q = '', bool sortAsc = false, int limit = 20, int offset = 0}) async {
    String? d(DateTime? x) => x == null ? null : '${x.year.toString().padLeft(4, '0')}-${x.month.toString().padLeft(2, '0')}-${x.day.toString().padLeft(2, '0')}';
    final r = await _client.rpc('get_entregas_page', params: {
      'p_from': d(from),
      'p_to': d(to),
      'p_seller': sellerId,
      'p_receiver': receiverId,
      'p_q': q.isEmpty ? null : q,
      'p_sort': sortAsc ? 'asc' : 'desc',
      'p_limit': limit,
      'p_offset': offset,
    });
    return Map<String, dynamic>.from(r as Map);
  }

  static Future<List<Map<String, dynamic>>> getEntregasRecientes({int limit = 40}) async =>
      _maps(await _client.rpc('get_entregas_recientes', params: {'p_limit': limit}));

  static Future<Map<String, dynamic>> receiveCobranzaDelivery({
    required int sellerId,
    required List<int> pagoIds,
    required double countedUsd,
    required double countedCop,
    required Map<String, dynamic> breakdown, // billetes contados: {'USD': {'20': 5}, 'COP': {...}, 'vuelto': {'USD': {...}, 'COP': {...}}}
    String? note,
    bool acceptDifference = false,
    double? changeCop, // parte del vuelto en pesos (a la tasa de la empresa)
    double? changeUsd, // parte del vuelto en dólares enteros
  }) async {
    final res = await _client.rpc('receive_cobranza_delivery', params: {
      'p_seller_id': sellerId,
      'p_pago_ids': pagoIds,
      'p_counted': {'USD': countedUsd, 'COP': countedCop},
      'p_breakdown': breakdown,
      'p_note': note,
      'p_accept_difference': acceptDifference,
      'p_change_cop': changeCop,
      'p_change_usd': changeUsd,
    });
    return Map<String, dynamic>.from(res as Map);
  }

  /// Deudas de vendedores por entregas de efectivo incompletas (Oficina ve todas; cada vendedor, las suyas).
  static Future<List<Map<String, dynamic>>> getSellerCashDebts() async {
    final r = await _client.rpc('get_seller_cash_debts');
    return [for (final d in (r as List? ?? const [])) Map<String, dynamic>.from(d as Map)];
  }

  /// [amount]/[breakdown]: lo que entrega en la moneda de la deuda; [amountCop]/[breakdownCop]: la parte en pesos (deudas en dólares, a la tasa del día).
  static Future<void> settleSellerCashDebt({required int debtId, required double amount, required Map<String, int> breakdown, String? note, double? amountCop, Map<String, int>? breakdownCop}) async {
    await _client.rpc('settle_seller_cash_debt', params: {'p_debt_id': debtId, 'p_amount': amount, 'p_breakdown': breakdown, 'p_note': note, 'p_amount_cop': amountCop, 'p_breakdown_cop': breakdownCop});
  }

  /// Detalle de una entrega de efectivo: esperado, contado, billetes y quién la recibió.
  static Future<Map<String, dynamic>?> getCobranzaEntrega(int id) async {
    final r = await _client.rpc('get_cobranza_entrega', params: {'p_id': id});
    return r is Map ? Map<String, dynamic>.from(r) : null;
  }

  // ---- bultos del pedido (Almacén)
  static Future<List<PedidoBulto>> getRolePedidoBultos(int pedidoId) async {
    final rows = await OfflineStore.cachedRpc('get_role_pedido_bultos', params: {'p_pedido_id': pedidoId});
    return PedidoBulto.fromRows(rows as List);
  }

  /// Crea los bultos automáticos (cada caja completa, y cada unidad de lo que no es filtro). Idempotente.
  static Future<int> ensureCajaBultos(int pedidoId) async {
    final n = await _client.rpc('ensure_caja_bultos', params: {'p_pedido_id': pedidoId});
    return (n as num?)?.toInt() ?? 0;
  }

  /// Agrupa filtros en un paquete (un bulto); cada producto con su cantidad.
  static Future<void> packRolePedido(int pedidoId, List<({int itemId, int qty})> items) async {
    await _client.rpc('pack_role_pedido', params: {
      'p_pedido_id': pedidoId,
      'p_items': [for (final i in items) {'pedido_item_id': i.itemId, 'quantity': i.qty}],
    });
  }

  static Future<void> unpackRoleBulto(int bultoId) async {
    await _client.rpc('unpack_role_bulto', params: {'p_bulto_id': bultoId});
  }

  static Future<List<RolePedidoItem>> getRolePedidoItems(int pedidoId) async {
    final rows = await OfflineStore.cachedRpc('get_role_pedido_items', params: {'p_pedido_id': pedidoId});
    return (rows as List).map((r) => RolePedidoItem.fromJson(r as Map<String, dynamic>)).toList();
  }

  /// Devuelve (ok, mensaje, cantidad_ya_escaneada).
  static Future<({bool ok, String message, int scannedQty})> scanRolePedidoItem({
    required int pedidoId,
    required int itemId,
    required String code,
    int quantity = 1,
  }) async {
    final rows = await _client.rpc('scan_role_pedido_item', params: {
      'p_pedido_id': pedidoId,
      'p_item_id': itemId,
      'p_code': code,
      'p_quantity': quantity,
    });
    final r = (rows as List).first;
    return (
      ok: r['ok'] as bool,
      message: r['message'] as String,
      scannedQty: (r['scanned_qty'] as num).toInt(),
    );
  }

  static Future<RoleClientCredit?> getRoleClientCredit(int clientId, {double total = 0, bool isCredit = true}) async {
    dynamic rows;
    try {
      rows = await OfflineStore.cachedRpc('get_role_client_credit', params: {'p_client_id': clientId, 'p_total': total, 'p_is_credit': isCredit});
    } catch (e) {
      if (OfflineStore.isNetworkError(e)) return null; // sin internet no hay datos de crédito: Oficina lo decide al aprobar
      rethrow;
    }
    final list = rows as List;
    if (list.isEmpty) return null;
    final r = list.first as Map<String, dynamic>;
    return (
      creditLimit: (r['credit_limit'] as num?)?.toDouble(),
      pending: (r['pending'] as num?)?.toDouble() ?? 0,
      overdueCount: (r['overdue_count'] as num?)?.toInt() ?? 0,
      overdueAmount: (r['overdue_amount'] as num?)?.toDouble() ?? 0,
      creditDays: (r['credit_days'] as num?)?.toInt() ?? 30,
      openInvoices: (r['open_invoices'] as num?)?.toInt() ?? 0,
      maxOpenInvoices: (r['max_open_invoices'] as num?)?.toInt(),
      blocked: r['blocked'] as bool? ?? false,
      reasons: [for (final x in (r['reasons'] as List? ?? const [])) '$x'],
      canOverride: r['can_override'] as bool? ?? false,
      inTransit: (r['in_transit'] as num?)?.toDouble() ?? 0,
      porConfirmar: (r['por_confirmar'] as num?)?.toDouble() ?? 0,
      maxCover: (r['max_cover'] as num?)?.toDouble() ?? 0,
      covered: r['covered'] as bool? ?? false,
    );
  }

  // ---- reglas de crédito (globales; solo las edita el administrador)
  static Future<({int? maxOpenInvoices, bool blockOnOverdue, bool blockOverLimit, List<String> overrideRoles, bool oldInvoiceBlock, int oldInvoiceDays, String oldInvoiceBasis})?> getCreditRules() async {
    final rows = await _client.rpc('get_credit_rules');
    final list = rows as List;
    if (list.isEmpty) return null;
    final r = list.first as Map<String, dynamic>;
    return (
      maxOpenInvoices: (r['max_open_invoices'] as num?)?.toInt(),
      blockOnOverdue: r['block_on_overdue'] as bool? ?? true,
      blockOverLimit: r['block_over_limit'] as bool? ?? true,
      overrideRoles: [for (final x in (r['override_roles'] as List? ?? const [])) '$x'],
      oldInvoiceBlock: r['old_invoice_block'] as bool? ?? false,
      oldInvoiceDays: (r['old_invoice_days'] as num?)?.toInt() ?? 50,
      oldInvoiceBasis: r['old_invoice_basis'] as String? ?? 'emision',
    );
  }

  static Future<void> setCreditRules({
    int? maxOpenInvoices,
    required bool blockOnOverdue,
    required bool blockOverLimit,
    required List<String> overrideRoles,
    bool oldInvoiceBlock = false,
    int oldInvoiceDays = 50,
    String oldInvoiceBasis = 'emision',
  }) async {
    await _client.rpc('set_credit_rules', params: {
      'p_max': maxOpenInvoices,
      'p_overdue': blockOnOverdue,
      'p_limit': blockOverLimit,
      'p_roles': overrideRoles,
      'p_old_block': oldInvoiceBlock,
      'p_old_days': oldInvoiceDays,
      'p_old_basis': oldInvoiceBasis,
    });
  }

  /// Clientes exentos de TODAS las reglas de crédito (socios, etc.): nunca quedan bloqueados.
  static Future<List<({int id, String name, String? rif})>> getUnrestrictedCreditClients() async {
    final rows = await _client.rpc('get_unrestricted_credit_clients') as List;
    return rows.map((r) => (id: (r['id'] as num).toInt(), name: r['name'] as String, rif: r['rif'] as String?)).toList();
  }

  static Future<void> setClientCreditUnrestricted(int clientId, bool on) async {
    await _client.rpc('set_client_credit_unrestricted', params: {'p_client_id': clientId, 'p_on': on});
  }

  /// Regla de "factura antigua" vigente (para la columna Antigüedad de Cuentas por Cobrar).
  static Future<({bool enabled, int days, String basis})?> getCreditAgeRule() async {
    final rows = await _client.rpc('get_credit_age_rule');
    final list = rows as List;
    if (list.isEmpty) return null;
    final r = list.first as Map<String, dynamic>;
    return (enabled: r['enabled'] as bool? ?? false, days: (r['days'] as num?)?.toInt() ?? 50, basis: r['basis'] as String? ?? 'emision');
  }

  static Future<void> approveRolePedido({
    required int pedidoId,
    int? clientId,
    required String clientName,
    String? clientRif,
    String? clientPhone,
    String? clientAddress,
    double? creditLimit,
    bool override = false,
    String? overrideNote,
    String? codeId,
  }) async {
    await _client.rpc('approve_role_pedido', params: {
      'p_code_id': codeId,
      'p_override': override,
      'p_override_note': overrideNote,
      'p_pedido_id': pedidoId,
      'p_client_id': clientId,
      'p_client_name': clientName,
      'p_client_rif': clientRif,
      'p_client_phone': clientPhone,
      'p_client_address': clientAddress,
      'p_credit_limit': creditLimit,
    });
    // el cliente ya recibió la orden de pedido (con el enlace de seguimiento): no se envía un segundo correo
  }

  static Future<void> setPublicPedidoSeller(int pedidoId, int sellerId) async {
    await _client.rpc('set_public_pedido_seller',
        params: {'p_pedido': pedidoId, 'p_seller': sellerId});
  }

  static Future<Pedido> insertPublicPedido({
    required String userId,
    required String? clientName,
    required String? clientRif,
    required String? clientPhone,
    required String? clientEmail,
    required int? clientId,
    required double total,
    required String? notes,
    required List<PedidoItem> items,
  }) async {
    final response = await _client.functions.invoke('place-order', body: {
      'userId': userId,
      'clientName': clientName,
      'clientRif': clientRif,
      'clientPhone': clientPhone,
      'clientEmail': clientEmail,
      'clientId': clientId,
      'total': total,
      'notes': notes,
      'items': items.map((i) => {
        'productId': i.productId,
        'productName': i.productName,
        'productSku': i.productSku,
        'quantity': i.quantity,
        'unitPrice': i.unitPrice,
      }).toList(),
    });

    if (response.data == null) throw Exception('Error al crear pedido');
    final row = response.data as Map<String, dynamic>;
    if (row['error'] != null) throw Exception(row['error']);

    return Pedido.fromJson(row, items);
  }

  /// purchase_id de cada venta -> nombre del vendedor que la realizó.
  static Future<Map<String, String>> getSellerNameByPurchaseId() async {
    final userId = currentUserId;
    final rows = await _client
        .from('stock_movements')
        .select('purchase_id, sellers(name)')
        .eq('user_id', userId!)
        .eq('type', 'Salida')
        .not('seller_id', 'is', null)
        .not('purchase_id', 'is', null);
    final map = <String, String>{};
    for (final r in rows as List) {
      final name = r['sellers']?['name'] as String?;
      final pid = r['purchase_id'] as String?;
      if (name != null && pid != null) map[pid] = name;
    }
    return map;
  }

  /// [closedSince]: para no traer años de pedidos ya cerrados en cada carga, los Entregados/Facturados/
  /// Cancelados solo se traen si son de esa fecha en adelante -- los demás estados (Nuevo, Aprobado...)
  /// se traen siempre completos, sin importar la fecha, porque son trabajo pendiente real.
  /// [withItems]: false para quienes solo necesitan datos del pedido (lista, contador, totales) y no
  /// el detalle de productos -- evita traer pedido_items de cada pedido, que es la parte más pesada.
  static Future<List<Pedido>> getPedidos({DateTime? closedSince, bool withItems = true}) async {
    final userId = currentUserId;
    // los pedidos y quién/cuándo los preparó salen juntos (cada consulta cuesta ~0,4 s)
    var pedidosQuery = _client
        .from('pedidos')
        .select(withItems
            ? '*, pedido_items(*), sellers(name), clients(address, delivery_address, phone, email)'
            : '*, sellers(name), clients(address, delivery_address, phone, email)')
        .eq('user_id', userId!);
    if (closedSince != null) {
      pedidosQuery = pedidosQuery.or('status.not.in.(entregado,facturado,cancelado),created_at.gte.${closedSince.toIso8601String()}');
    }
    final res = await Future.wait<dynamic>([
      pedidosQuery.order('created_at', ascending: false),
      _client.from('products').select('id, weight_kg').eq('user_id', userId),
      _client.rpc('get_pedido_prep_info').then<dynamic>((v) => v, onError: (_) => <dynamic>[]),
    ]);
    // peso de cada producto: el pedido no lo guarda, se toma del producto
    final weights = <int, double>{
      for (final r in (res[1] as List))
        if (r['weight_kg'] != null) (r['id'] as num).toInt(): (r['weight_kg'] as num).toDouble(),
    };
    final prep = <int, Map<String, dynamic>>{
      for (final r in (res[2] as List)) (r['pedido_id'] as num).toInt(): Map<String, dynamic>.from(r as Map),
    };
    return (res[0] as List).map((row) {
      final itemList = (row['pedido_items'] as List? ?? [])
          .map((i) => PedidoItem.fromJson(i as Map<String, dynamic>, weights: weights))
          .toList();
      final p = prep[(row['id'] as num?)?.toInt()];
      return Pedido.fromJson(row as Map<String, dynamic>, itemList,
          preparedAt: p == null ? null : DateTime.tryParse('${p['prepared_at']}'), preparedBy: p?['prepared_by'] as String?);
    }).toList();
  }

  /// Un pedido puntual por su número, sin importar qué tan viejo o cerrado esté -- para cuando se
  /// busca uno específico que quedó fuera de la ventana de pedidos cerrados ya cargada en pantalla.
  static Future<Pedido?> getPedidoById(int id) async {
    final userId = currentUserId;
    final row = await _client
        .from('pedidos')
        .select('*, pedido_items(*), sellers(name), clients(address, delivery_address, phone, email)')
        .eq('id', id)
        .eq('user_id', userId!)
        .maybeSingle();
    if (row == null) return null;
    final itemsJson = (row['pedido_items'] as List? ?? []).cast<Map<String, dynamic>>();
    final productIds = itemsJson.map((i) => (i['product_id'] as num?)?.toInt()).whereType<int>().toSet();
    final weights = <int, double>{};
    if (productIds.isNotEmpty) {
      final prods = await _client.from('products').select('id, weight_kg').inFilter('id', productIds.toList());
      for (final r in (prods as List)) {
        if (r['weight_kg'] != null) weights[(r['id'] as num).toInt()] = (r['weight_kg'] as num).toDouble();
      }
    }
    final itemList = itemsJson.map((i) => PedidoItem.fromJson(i, weights: weights)).toList();
    return Pedido.fromJson(row, itemList);
  }

  static Future<void> updatePedidoStatus(int id, String status, {int? sellerId}) async {
    final data = <String, dynamic>{'status': status};
    if (sellerId != null) data['seller_id'] = sellerId;
    await _client.from('pedidos').update(data).eq('id', id);
  }

  /// Corrige la fecha/hora de entrega de un pedido ya entregado (p. ej. el despachador tuvo un corte
  /// de internet y lo marcó más tarde, o nunca, dejándolo con una fecha de vencimiento distinta a la
  /// de otro pedido del mismo cliente entregado el mismo día). Solo para el dueño o un administrador.
  static Future<void> updatePedidoDeliveredAt(int id, DateTime deliveredAt) async {
    await _client.from('pedidos').update({'delivered_at': deliveredAt.toUtc().toIso8601String()}).eq('id', id);
  }

  /// Asigna (o cambia) el vendedor de un pedido sin tocar su estado —
  /// permite marcarlo manualmente desde el listado, además de que quede
  /// asignado automáticamente al completarlo vía "Cargar en Ventas".
  static Future<void> updatePedidoSeller(int id, int sellerId) async {
    await _client.from('pedidos').update({'seller_id': sellerId}).eq('id', id);
  }

  /// Escucha en vivo (Supabase Realtime) cualquier cambio en los pedidos de
  /// esta cuenta (nuevo pedido, cambio de estado, vendedor, etc.). Devuelve
  /// el canal para poder cancelarlo con `channel.unsubscribe()`.
  static RealtimeChannel subscribeToPedidos(void Function() onChange) {
    final userId = currentUserId;
    final channel = _client.channel('pedidos-live-${userId ?? 'anon'}');
    channel
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'pedidos',
          filter: userId == null
              ? null
              : PostgresChangeFilter(
                  type: PostgresChangeFilterType.eq,
                  column: 'user_id',
                  value: userId,
                ),
          callback: (_) => onChange(),
        )
        .subscribe();
    return channel;
  }

  // ==================== USUARIOS Y ROLES (admin) ====================

  static Future<List<Map<String, dynamic>>> adminListStaff() async {
    final r = await _client.rpc('admin_list_staff');
    return (r as List).cast<Map<String, dynamic>>();
  }

  /// Crea un usuario SIN correo: entra con nombre de usuario y contraseña.
  static Future<void> adminCreateStaffUsername({
    required String username,
    required String password,
    required String role,
    required String displayName,
    int? sellerId,
    List<String>? modules,
  }) async {
    await _client.rpc('admin_create_staff_username', params: {
      'p_username': username,
      'p_password': password,
      'p_role': role,
      'p_display_name': displayName,
      'p_seller_id': sellerId,
      'p_modules': modules,
    });
  }

  static Future<void> adminCreateStaff({
    required String email,
    required String password,
    required String role,
    required String displayName,
    int? sellerId,
    List<String>? modules,
  }) async {
    await _client.rpc('admin_create_staff', params: {
      'p_email': email,
      'p_password': password,
      'p_role': role,
      'p_display_name': displayName,
      'p_seller_id': sellerId,
      'p_modules': modules,
    });
  }

  // ----- invitaciones: enlace por correo para que la persona cree su propio usuario -----

  static Future<List<Map<String, dynamic>>> adminListStaffInvites() async => _maps(await _client.rpc('admin_list_staff_invites'));

  /// Crea la invitación y envía el enlace desde el correo de administración. Devuelve el correo al que se envió.
  static Future<String> inviteStaff({
    required String email,
    required String displayName,
    required String role,
    int? sellerId,
    List<String>? modules,
    String? companyName,
  }) async {
    final r = await _client.rpc('admin_create_staff_invite', params: {
      'p_email': email,
      'p_display_name': displayName,
      'p_role': role,
      'p_seller_id': sellerId,
      'p_modules': modules,
    });
    await resendStaffInvite((r['id'] as num).toInt(), companyName: companyName);
    return email;
  }

  static Future<void> resendStaffInvite(int id, {String? companyName}) async {
    try {
      final res = await _client.functions.invoke('send-staff-invite', body: {'inviteId': id, 'companyName': companyName ?? ''});
      final d = res.data;
      if (d is Map && d['sent'] == true) return;
    } catch (_) {}
    throw Exception('No se pudo enviar el correo. Revisa el correo escrito; el enlace quedó creado y se puede reenviar.');
  }

  static Future<void> cancelStaffInvite(int id) async {
    await _client.rpc('admin_cancel_staff_invite', params: {'p_id': id});
  }

  /// Zonas de cada vendedor: id del vendedor → ids de zona.
  static Future<Map<int, List<int>>> getSellerZones() async {
    final rows = await _client.from('seller_zones').select('seller_id, zone_id');
    final out = <int, List<int>>{};
    for (final r in (rows as List)) {
      out.putIfAbsent((r['seller_id'] as num).toInt(), () => []).add((r['zone_id'] as num).toInt());
    }
    return out;
  }

  static Future<void> setSellerZones(int sellerId, List<int> zoneIds) async {
    await _client.from('seller_zones').delete().eq('seller_id', sellerId);
    if (zoneIds.isNotEmpty) {
      await _client.from('seller_zones').insert([for (final z in zoneIds) {'seller_id': sellerId, 'zone_id': z}]);
    }
  }

  /// Cambia el correo con el que entra un usuario (se equivocó o cambió de correo).
  static Future<void> adminUpdateStaffEmail(String accountId, String email) async {
    await _client.rpc('admin_update_staff_email', params: {'p_account_id': accountId, 'p_email': email});
  }

  static Future<void> adminUpdateStaff({
    required String accountId,
    required String role,
    required String displayName,
    int? sellerId,
    required bool active,
    List<String>? modules,
  }) async {
    await _client.rpc('admin_update_staff', params: {
      'p_account_id': accountId,
      'p_role': role,
      'p_display_name': displayName,
      'p_seller_id': sellerId,
      'p_active': active,
      'p_modules': modules,
    });
  }

  static Future<List<({String role, List<String> modules, String? label, bool custom})>>
      adminGetRoleTemplates() async {
    final r = await _client.rpc('admin_get_role_templates');
    return [
      for (final row in (r as List))
        (
          role: row['role'] as String,
          modules: ((row['modules'] as List?) ?? const []).cast<String>(),
          label: row['label'] as String?,
          custom: row['custom'] as bool? ?? false,
        ),
    ];
  }

  static Future<void> adminSetRoleTemplate(String role, List<String> modules) async {
    await _client.rpc('admin_set_role_template', params: {'p_role': role, 'p_modules': modules});
  }

  static Future<void> adminCreateRole(String label, List<String> modules) async {
    await _client.rpc('admin_create_role', params: {'p_label': label, 'p_modules': modules});
  }

  static Future<void> adminRenameRole(String role, String label) async {
    await _client.rpc('admin_rename_role', params: {'p_role': role, 'p_label': label});
  }

  static Future<void> adminDeleteRole(String role) async {
    await _client.rpc('admin_delete_role', params: {'p_role': role});
  }

  static Future<void> adminSetStaffPassword(String accountId, String password) async {
    await _client.rpc('admin_set_staff_password',
        params: {'p_account_id': accountId, 'p_password': password});
  }

  static Future<void> deletePedido(int id) async {
    await _client.from('pedido_items').delete().eq('pedido_id', id);
    await _client.from('pedidos').delete().eq('id', id);
  }

  /// Oficina revisa/ajusta un pedido "nuevo" (igual que al cargarlo en
  /// Ventas: puede cambiar artículos, cantidades, descuento, crédito) y
  /// en vez de facturarlo de una vez lo envía a Almacén para que lo
  /// preparen. La factura (Realizar Venta) se hace después, cuando
  /// Almacén lo deja "listo para despacho".
  static Future<void> sendPedidoToAlmacen({
    required int pedidoId,
    int? clientId,
    required String clientName,
    String? clientRif,
    String? clientPhone,
    required List<Map<String, dynamic>> items,
    required double discountPercent,
    required bool isCredit,
    int? creditDays,
    String? paymentMethod,
    String? receiptUrl,
    required double total,
  }) async {
    await _client.from('pedido_items').delete().eq('pedido_id', pedidoId);
    if (items.isNotEmpty) {
      await _client.from('pedido_items').insert(
          items.map((i) => {...i, 'pedido_id': pedidoId}).toList());
    }
    await _client.from('pedidos').update({
      'client_id': clientId,
      'client_name': clientName,
      'client_rif': clientRif,
      'client_phone': clientPhone,
      'discount_percent': discountPercent,
      'payment_type': isCredit ? 'credito' : 'contado',
      'credit_days': isCredit ? creditDays : null,
      'payment_method': isCredit ? null : paymentMethod,
      'payment_receipt_url': isCredit ? null : receiptUrl,
      'total': total,
      'status': 'aprobado',
    }).eq('id', pedidoId);
  }

  /// Pedido nuevo tomado desde el panel (Oficina / administrador), con o sin vendedor, que pasa directo a Almacén.
  /// Si hay vendedor, el cliente queda a su nombre. El crédito se revisa igual que siempre al pasar a "aprobado": si el cliente
  /// está bloqueado, el pedido queda guardado como "nuevo" (con sus artículos) para aprobarlo con excepción, y se devuelve el motivo.
  static Future<({int id, String? creditError})> createPedidoForAlmacen({
    required int clientId,
    required String clientName,
    String? clientRif,
    String? clientPhone,
    int? sellerId,
    String? notes,
    required List<Map<String, dynamic>> items,
    required double discountPercent,
    required bool isCredit,
    int? creditDays,
    String? paymentMethod,
    String? receiptUrl,
    required double total,
    bool approve = true, // false: solo se guarda como Nuevo (Oficina lo revisa y aprueba después)
  }) async {
    final row = await _client.from('pedidos').insert({
      'user_id': currentUserId,
      'client_id': clientId,
      'client_name': clientName,
      'client_rif': clientRif,
      'client_phone': clientPhone,
      'seller_id': sellerId,
      'status': 'nuevo',
      'total': total,
      'notes': notes,
      'discount_percent': discountPercent,
      'payment_type': isCredit ? 'credito' : 'contado',
      'credit_days': isCredit ? creditDays : null,
      'payment_method': isCredit ? null : paymentMethod,
      'payment_receipt_url': isCredit ? null : receiptUrl,
    }).select('id').single();
    final id = (row['id'] as num).toInt();
    if (items.isNotEmpty) {
      await _client.from('pedido_items').insert(items.map((i) => {...i, 'pedido_id': id}).toList());
    }
    if (sellerId != null) {
      await _client.from('clients').update({'seller_id': sellerId}).eq('id', clientId);
    }
    unawaited(sendPedidoEmail(id, 'orden')); // el cliente recibe la orden de pedido, como con los pedidos de los vendedores
    if (!approve) return (id: id, creditError: null);
    try {
      await _client.from('pedidos').update({'status': 'aprobado'}).eq('id', id);
      return (id: id, creditError: null);
    } on PostgrestException catch (e) {
      if (e.message.contains('Crédito bloqueado')) return (id: id, creditError: e.message);
      rethrow;
    }
  }

  /// Límite de crédito y saldo pendiente de un cliente del panel completo
  /// (no las cuentas de rol) — usado al revisar un pedido antes de
  /// enviarlo a Almacén, para avisar si el cliente ya no tiene cupo o
  /// tiene facturas vencidas.
  static Future<double?> getClientCreditLimit(int clientId) async {
    final row = await _client
        .from('clients')
        .select('credit_limit')
        .eq('id', clientId)
        .maybeSingle();
    return (row?['credit_limit'] as num?)?.toDouble();
  }

  // ==================== FCM TOKENS ====================

  /// Registra este navegador para recibir notificaciones push en la web (Web Push).
  static Future<void> saveWebPush(String endpoint, String p256dh, String auth, String? userAgent) async {
    if (realUserId == null) return;
    await _client.rpc('save_web_push', params: {'p_endpoint': endpoint, 'p_p256dh': p256dh, 'p_auth': auth, 'p_ua': userAgent});
  }

  static Future<void> deleteWebPush(String endpoint) async {
    await _client.rpc('delete_web_push', params: {'p_endpoint': endpoint});
  }

  static Future<void> saveFcmToken(String token) async {
    if (realUserId == null) return;
    // la función del servidor registra el teléfono a nombre de la cuenta actual, aunque antes estuviera con otra
    await _client.rpc('save_fcm_token', params: {'p_token': token});
  }

  /// Deja constancia de un error del teléfono que el usuario no ve (para poder revisarlo luego).
  static Future<void> logClientError(String area, String message) async {
    try {
      final uid = realUserId;
      if (uid == null) return;
      await _client.from('client_errors').insert({'user_id': uid, 'area': area, 'message': message.length > 500 ? message.substring(0, 500) : message});
    } catch (_) {}
  }

  static Future<void> deleteFcmToken(String token) async {
    await _client.from('fcm_tokens').delete().eq('token', token);
  }

  /// Elimina una imagen del bucket
  static Future<void> deleteProductImage(String imageUrl) async {
    try {
      final uri = Uri.parse(imageUrl);
      final pathSegments = uri.pathSegments;
      final idx = pathSegments.indexOf(_bucketName);
      if (idx == -1) return;
      final fileName = pathSegments[idx + 1];
      await _client.storage.from(_bucketName).remove([fileName]);
    } catch (e) {
      debugPrint('❌ Error al eliminar imagen: $e');
    }
  }

  // ==================== CUENTAS POR PAGAR ====================

  static Future<void> insertCuentaPorPagar(CuentaPorPagar c) async {
    await _client.from('cuentas_por_pagar').insert({
      'user_id': currentUserId!,
      'purchase_id': c.purchaseId,
      'invoice_number': c.invoiceNumber,
      'supplier_id': c.supplierId,
      'supplier_name': c.supplierName,
      'total_amount': c.totalAmount,
      'paid_amount': 0,
      'credit_days': c.creditDays,
      'issue_date': c.issueDate.toIso8601String(),
      'due_date': c.dueDate?.toIso8601String(),
      'status': 'pendiente',
    });
  }

  static Future<List<CuentaPorPagar>> getCuentasPorPagar() async {
    final rows = await _client
        .from('cuentas_por_pagar')
        .select('*, cpp_abonos(*)')
        .order('due_date', ascending: true);
    return (rows as List).map((r) {
      final abonos = (r['cpp_abonos'] as List? ?? [])
          .map((a) => CppAbono.fromJson(a as Map<String, dynamic>))
          .toList();
      return CuentaPorPagar(
        id: r['id'] as int?,
        userId: r['user_id'] as String?,
        purchaseId: r['purchase_id'] as String?,
        invoiceNumber: r['invoice_number'] as String?,
        supplierId: r['supplier_id'] as int?,
        supplierName: r['supplier_name'] as String?,
        totalAmount: (r['total_amount'] as num).toDouble(),
        paidAmount: (r['paid_amount'] as num).toDouble(),
        creditDays: r['credit_days'] as int,
        issueDate: DateTime.parse(r['issue_date'] as String),
        dueDate: r['due_date'] == null ? null : DateTime.parse(r['due_date'] as String),
        status: r['status'] as String? ?? 'pendiente',
        abonos: abonos,
      );
    }).toList();
  }

  /// Balance General: cifras que sí se calculan en vivo (caja, bancos, inventario, mercancía en
  /// tránsito, resultado del día) más las 4 que aún se llevan a mano (capital social, resultados
  /// acumulados, retenciones/IVA/comisiones y sueldos por pagar).
  static Future<Map<String, dynamic>> getBalanceGeneral() async => Map<String, dynamic>.from(await _client.rpc('get_balance_general') as Map);

  static Future<void> setBalanceGeneralManual(String key, double amount) async =>
      await _client.rpc('set_balance_general_manual', params: {'p_key': key, 'p_amount': amount});

  /// Pago a un proveedor que todavía no tiene factura: queda como saldo a favor suyo.
  static Future<int> registerCppAdvance({
    required int supplierId,
    required String kind,
    int? accountId,
    required String currency,
    required double amount,
    double? rate,
    String? note,
    String? receiptUrl,
  }) async {
    final r = await _client.rpc('register_cpp_advance', params: {
      'p_supplier_id': supplierId,
      'p_kind': kind,
      'p_account': accountId,
      'p_currency': currency,
      'p_amount': amount,
      'p_rate': rate,
      'p_date': null,
      'p_note': note,
      'p_receipt_url': receiptUrl,
    });
    return (r as num).toInt();
  }

  static Future<void> addCppAbono(int cuentaId, double amount, String? notes, {String? receiptUrl}) async {
    await _client.from('cpp_abonos').insert({
      'cuenta_id': cuentaId,
      'amount': amount,
      if (notes != null && notes.isNotEmpty) 'notes': notes,
      if (receiptUrl != null && receiptUrl.isNotEmpty) 'receipt_url': receiptUrl,
    });
    final abonos = await _client.from('cpp_abonos').select('amount').eq('cuenta_id', cuentaId);
    final totalPaid = (abonos as List).fold<double>(0.0, (s, a) => s + (a['amount'] as num).toDouble());
    final cuenta = await _client.from('cuentas_por_pagar').select('total_amount').eq('id', cuentaId).single();
    final totalAmount = (cuenta['total_amount'] as num).toDouble();
    final status = totalPaid >= totalAmount ? 'pagado' : 'parcial';
    await _client.from('cuentas_por_pagar').update({'paid_amount': totalPaid, 'status': status}).eq('id', cuentaId);
  }

  /// Detalle de cada abono de una cuenta por pagar: de qué cuenta salió, monto en su moneda y tasa, quién lo registró y comprobantes.
  static Future<List<Map<String, dynamic>>> getCppAbonoDetails(int cuentaId) async {
    final r = await _client.rpc('get_cpp_abono_details', params: {'p_cuenta': cuentaId});
    return [for (final x in (r as List? ?? const [])) Map<String, dynamic>.from(x as Map)];
  }

  /// Cambia el detalle (la nota) de un abono de una cuenta por pagar; no toca montos ni saldos.
  static Future<void> editCppAbonoNote(int abonoId, String? notes) async {
    await _client.rpc('edit_cpp_abono_note', params: {'p_abono': abonoId, 'p_notes': notes});
  }

  /// Anula un abono: quita también el retiro de Bancos o de Caja que lo pagó y recalcula la deuda.
  static Future<void> deleteCppAbono(int abonoId, int cuentaId) async {
    await _client.rpc('void_cpp_abono', params: {'p_abono': abonoId});
  }

  /// Paga una cuenta por pagar: el dinero sale de una cuenta de Bancos (o de Caja en efectivo) y queda registrado ahí.
  static Future<void> payCpp({
    required int cuentaId,
    required String kind, // bank | caja
    int? accountId,
    required String currency,
    required double amount,
    double? rate,
    String? note,
    String? receiptUrl,
  }) async {
    await _client.rpc('pay_cpp', params: {
      'p_cuenta': cuentaId,
      'p_kind': kind,
      'p_account': accountId,
      'p_currency': currency,
      'p_amount': amount,
      'p_rate': rate,
      'p_date': null,
      'p_note': note,
      'p_receipt_url': receiptUrl,
    });
  }

  static Future<void> extendCppDays(int cuentaId, int extraDays) async {
    final row = await _client.from('cuentas_por_pagar').select('due_date, credit_days').eq('id', cuentaId).single();
    final currentDue = DateTime.parse(row['due_date'] as String);
    final newDue = currentDue.add(Duration(days: extraDays));
    await _client.from('cuentas_por_pagar').update({
      'due_date': newDue.toIso8601String(),
      'credit_days': (row['credit_days'] as int) + extraDays,
    }).eq('id', cuentaId);
  }

  static Future<void> markCppPagada(int cuentaId) async {
    final row = await _client.from('cuentas_por_pagar').select('total_amount').eq('id', cuentaId).single();
    await _client.from('cuentas_por_pagar').update({
      'paid_amount': row['total_amount'],
      'status': 'pagado',
    }).eq('id', cuentaId);
  }

  // ==================== VENDEDORES ====================

  /// Nombre de quien tiene la sesión abierta (cuenta de rol, nombre del perfil o, si no hay, el correo).
  static Future<String> currentUserLabel() async {
    try {
      final rc = await getRoleContext();
      if (rc != null && rc.displayName.trim().isNotEmpty) return rc.displayName.trim();
    } catch (_) {}
    final u = _client.auth.currentUser;
    final meta = u?.userMetadata ?? const {};
    final n = (meta['full_name'] ?? meta['name'] ?? '').toString().trim();
    if (n.isNotEmpty) return n;
    try {
      final r = await _client.from('role_ctx').select('display_name').eq('account_id', u!.id).eq('active', true).limit(1);
      final d = (r as List).isEmpty ? '' : ((r.first['display_name'] as String?) ?? '').trim();
      if (d.isNotEmpty) return d;
    } catch (_) {}
    final email = u?.email ?? '';
    return email.contains('@') ? email.split('@').first : email;
  }

  // Conceptos de retiro de caja (configurables)
  static Future<List<Map<String, dynamic>>> getRetiroConcepts({bool onlyActive = false, String kind = 'retiro'}) async {
    var q = _client.from('petty_cash_concepts').select().eq('user_id', currentUserId!).eq('kind', kind);
    if (onlyActive) q = q.eq('active', true);
    final r = await q.order('sort').order('id');
    return List<Map<String, dynamic>>.from(r as List);
  }

  static Future<void> saveRetiroConcept({int? id, required String name, String kind = 'retiro'}) async {
    if (id == null) {
      await _client.from('petty_cash_concepts').insert({'user_id': currentUserId, 'name': name, 'sort': 50, 'kind': kind});
    } else {
      await _client.from('petty_cash_concepts').update({'name': name}).eq('id', id);
    }
  }

  static Future<void> setRetiroConceptActive(int id, bool active) async {
    await _client.from('petty_cash_concepts').update({'active': active}).eq('id', id);
  }

  static Future<void> deleteRetiroConcept(int id) async {
    await _client.from('petty_cash_concepts').delete().eq('id', id);
  }

  /// Camiones activos (los mismos del módulo de pedidos) para relacionar los gastos de flota.
  static Future<List<Map<String, dynamic>>> getFleetTrucks() async {
    final rows = await _client.rpc('get_fleet_trucks') as List;
    return [for (final r in rows) Map<String, dynamic>.from(r as Map)];
  }

  static Future<List<Map<String, dynamic>>> getFleetExpenses({DateTime? from, DateTime? to, int? truckId, String? type}) async {
    String? d(DateTime? x) => x == null ? null : x.toIso8601String().split('T').first;
    final r = await _client.rpc('get_fleet_expenses', params: {'p_from': d(from), 'p_to': d(to), 'p_truck': truckId, 'p_type': type});
    return [for (final x in (r as List? ?? const [])) Map<String, dynamic>.from(x as Map)];
  }

  /// Socios y empleados que pueden recibir dinero de caja chica (además de los vendedores).
  static Future<List<Map<String, dynamic>>> getCashPeople() async {
    final rows = await _client.rpc('get_cash_people') as List;
    return [for (final r in rows) Map<String, dynamic>.from(r as Map)];
  }

  static Future<void> saveCashPerson({int? id, required String name, required String kind, bool active = true}) async {
    await _client.rpc('save_cash_person', params: {'p_id': id, 'p_name': name, 'p_kind': kind, 'p_active': active});
  }

  static Future<List<Seller>> getSellers({bool onlyActive = false}) async {
    final userId = currentUserId;
    var query = _client.from('sellers').select().eq('user_id', userId!);
    if (onlyActive) query = query.eq('active', true);
    final response = await query.order('name', ascending: true);
    return (response as List)
        .map((json) => Seller.fromMap(json as Map<String, dynamic>))
        .toList();
  }

  static Future<Seller> insertSeller(Seller seller) async {
    final data = seller.toMap();
    data['user_id'] = currentUserId;
    final response = await _client.from('sellers').insert(data).select().single();
    return Seller.fromMap(response);
  }

  static Future<void> updateSeller(Seller seller) async {
    await _client.from('sellers').update(seller.toMap()).eq('id', seller.id!);
  }

  static Future<void> deleteSeller(int id) async {
    await _client.from('sellers').delete().eq('id', id);
  }

  /// Suma de ventas (todas, sin filtrar por método de pago) de un vendedor
  /// en una fecha específica — se usa como monto sugerido al registrar un
  /// ingreso de caja chica, editable por el usuario.
  static Future<double> getSellerSalesTotalForDate(int sellerId, DateTime date) async {
    final userId = currentUserId;
    final start = DateTime(date.year, date.month, date.day);
    final end = start.add(const Duration(days: 1));
    final response = await _client
        .from('stock_movements')
        .select('quantity_change, unit_price')
        .eq('user_id', userId!)
        .eq('seller_id', sellerId)
        .eq('type', 'Salida')
        .gte('timestamp', start.toIso8601String())
        .lt('timestamp', end.toIso8601String());
    double total = 0;
    for (final row in (response as List)) {
      final qty = (row['quantity_change'] as num?)?.abs() ?? 0;
      final price = (row['unit_price'] as num?)?.toDouble() ?? 0;
      total += qty * price;
    }
    return total;
  }

  // ==================== CAJA CHICA ====================

  static Future<List<PettyCashMovement>> getPettyCashMovements({
    DateTime? date,
    String? currency,
  }) async {
    final userId = currentUserId;
    var query = _client
        .from('petty_cash_movements')
        .select('*, sellers!petty_cash_movements_seller_id_fkey(name), '
            'received_seller:sellers!petty_cash_movements_received_by_seller_id_fkey(name), '
            'delivered_seller:sellers!petty_cash_movements_delivered_by_seller_id_fkey(name)')
        .eq('user_id', userId!);
    if (date != null) {
      final d = '${date.year.toString().padLeft(4, '0')}-'
          '${date.month.toString().padLeft(2, '0')}-'
          '${date.day.toString().padLeft(2, '0')}';
      query = query.eq('movement_date', d);
    }
    if (currency != null) query = query.eq('currency', currency);
    final response = await query.order('created_at', ascending: false);
    return (response as List)
        .map((json) => PettyCashMovement.fromMap(json as Map<String, dynamic>))
        .toList();
  }

  /// Saldo actual de caja chica por moneda (ingresos - retiros - depósitos
  /// a caja fuerte), calculado sobre todo el historial.
  static Future<Map<String, double>> getPettyCashBalances() async {
    final userId = currentUserId;
    final response = await _client
        .from('petty_cash_movements')
        .select('type, currency, amount')
        .eq('user_id', userId!);
    final balances = {'USD': 0.0, 'COP': 0.0};
    for (final row in (response as List)) {
      final currency = row['currency'] as String;
      final amount = (row['amount'] as num).toDouble();
      final type = row['type'] as String;
      final sign = type == 'ingreso' ? 1 : -1;
      balances[currency] = (balances[currency] ?? 0) + sign * amount;
    }
    return balances;
  }

  static Future<({String mode, List<({String start, String end})> windows, String tz, double? fixedRate})> getVesRateSettings() async {
    final rows = await _client.rpc('get_ves_rate_settings') as List;
    if (rows.isEmpty) return (mode: 'variable', windows: <({String start, String end})>[], tz: 'America/Bogota', fixedRate: null);
    final r = rows.first as Map<String, dynamic>;
    return (
      mode: r['mode'] as String? ?? 'variable',
      windows: [for (final w in (r['windows'] as List? ?? const [])) (start: '${w['start']}', end: '${w['end']}')],
      tz: r['tz'] as String? ?? 'America/Bogota',
      fixedRate: (r['fixed_rate'] as num?)?.toDouble(),
    );
  }

  /// Tasa en pesos de la empresa (COP por dólar). Solo administrador o quien tenga el permiso "tasas".
  static Future<void> setCopRate(double rate) async {
    await _client.rpc('set_cop_rate', params: {'p_rate': rate});
  }

  static Future<void> setVesRateSettings({
    required String mode,
    required List<({String start, String end})> windows,
    required String tz,
    double? fixedRate,
  }) async {
    await _client.rpc('set_ves_rate_settings', params: {
      'p_mode': mode,
      'p_windows': [for (final w in windows) {'start': w.start, 'end': w.end}],
      'p_tz': tz,
      'p_fixed': fixedRate,
    });
  }

  /// Cobro (de un vendedor) que originó un ingreso de Caja, si lo hay.
  static Future<int?> getCobranzaPagoIdByCajaMovement(int movementId) async {
    try {
      final r = await _client.from('cobranza_pagos').select('id').eq('caja_movement_id', movementId).maybeSingle();
      return (r?['id'] as num?)?.toInt();
    } catch (_) {
      return null;
    }
  }

  /// Saldo de Bancos por cuenta (bs, zelle, binance_pay, otro). [balance]/[usd] es lo confirmado; [disponible]/
  /// [disponibleUsd] le resta lo "recibido" que ya salió de verdad aunque no esté confirmado (p. ej. un pago
  /// enviado por Binance Pay sin asignar todavía): es el saldo real con el que se cuenta ahora mismo. [pending]
  /// es lo "recibido" que podría sumarse después (un ingreso aún sin confirmar).
  static Future<Map<String, ({double balance, double usd, double disponible, double disponibleUsd, double porConfirmar, double pending})>> getBankBalances() async {
    final rows = await _client.rpc('get_bank_balances') as List;
    final out = <String, ({double balance, double usd, double disponible, double disponibleUsd, double porConfirmar, double pending})>{};
    for (final r in rows) {
      out[r['account'] as String] = (
        balance: (r['balance'] as num).toDouble(),
        usd: (r['balance_usd'] as num).toDouble(),
        disponible: ((r['disponible'] as num?) ?? (r['balance'] as num)).toDouble(),
        disponibleUsd: ((r['disponible_usd'] as num?) ?? (r['balance_usd'] as num)).toDouble(),
        porConfirmar: ((r['por_confirmar'] as num?) ?? 0).toDouble(),
        pending: ((r['por_confirmar_usd'] as num?) ?? 0).toDouble(),
      );
    }
    return out;
  }

  /// Cuentas de Bancos activas (aunque no tengan movimientos), con su método y moneda: para el resumen de saldos.
  static Future<List<Map<String, dynamic>>> getActivePaymentAccounts() async {
    final rows = await _client.from('payment_accounts').select('id, label, active, payment_methods(label, base, currencies, cash)').eq('active', true);
    return [for (final r in (rows as List)) Map<String, dynamic>.from(r as Map)];
  }

  /// Saldos por cuenta de cada método (Zelle, Bs…), para desplegar la tarjeta del método.
  static Future<List<Map<String, dynamic>>> getBankBalancesByAccount() async {
    final rows = await _client.rpc('get_bank_balances_by_account') as List;
    return [for (final r in rows) Map<String, dynamic>.from(r as Map)];
  }

  /// Ajuste manual a una cuenta de Bancos (p. ej. interés que pagó el banco, o una comisión que cobró el banco):
  /// entra como un ingreso o egreso más de esa cuenta, según [type], así que afecta su saldo y aparece en
  /// Resumen Financiero bajo su propio concepto.
  static Future<void> registerBankAdjustment({
    required String account,
    required int paymentAccountId,
    required String currency,
    required double amount,
    double? rate,
    String concept = 'Interés bancario',
    required DateTime date,
    String? reference,
    String? notes,
    String type = 'ingreso',
  }) async {
    await _client.rpc('register_bank_adjustment', params: {
      'p_account': account,
      'p_payment_account_id': paymentAccountId,
      'p_currency': currency,
      'p_amount': amount,
      'p_rate': rate,
      'p_concept': concept,
      'p_date': date.toIso8601String().split('T').first,
      'p_reference': reference,
      'p_notes': notes,
      'p_type': type,
    });
  }

  // ==================== IMPORTACIONES ====================

  static List<Map<String, dynamic>> _maps(dynamic r) => [for (final x in (r as List? ?? const [])) Map<String, dynamic>.from(x as Map)];

  static Future<List<Map<String, dynamic>>> getImportExpenseTypes() async => _maps(await _client.rpc('get_import_expense_types'));

  static Future<void> saveImportExpenseType({int? id, required String name, bool? required}) async {
    await _client.rpc('save_import_expense_type', params: {'p_id': id, 'p_name': name, 'p_required': required});
  }

  /// A quién se paga por defecto cada tipo de gasto (null = se elige cada vez, como el flete).
  static Future<void> setImportExpenseTypePayee(int id, int? supplierId) async {
    await _client.rpc('set_import_expense_type_payee', params: {'p_id': id, 'p_supplier': supplierId});
  }

  static Future<void> setImportExpenseTypeActive(int id, bool active) async {
    await _client.rpc('set_import_expense_type_active', params: {'p_id': id, 'p_active': active});
  }

  static Future<void> deleteImportExpenseType(int id) async {
    await _client.rpc('delete_import_expense_type', params: {'p_id': id});
  }

  static Future<List<Map<String, dynamic>>> getImports() async => _maps(await _client.rpc('get_imports'));

  static Future<Map<String, dynamic>?> getImport(int id) async {
    final r = await _client.rpc('get_import', params: {'p_id': id});
    return r == null ? null : Map<String, dynamic>.from(r as Map);
  }

  static Future<int> saveImport({
    int? id,
    required int supplierId,
    String? invoiceNumber,
    String? trackingNumber,
    String? trackingCarrier,
    String? trackingUrl,
    DateTime? expectedDate,
    DateTime? invoiceDate,
    String? notes,
    List<Map<String, dynamic>>? items,
    List<Map<String, dynamic>>? expenses,
  }) async {
    final r = await _client.rpc('save_import', params: {
      'p_id': id,
      'p_supplier_id': supplierId,
      'p_invoice_number': invoiceNumber,
      'p_tracking_number': trackingNumber,
      'p_tracking_carrier': trackingCarrier,
      'p_tracking_url': trackingUrl,
      'p_expected_date': expectedDate?.toIso8601String().split('T').first,
      'p_invoice_date': invoiceDate?.toIso8601String().split('T').first,
      'p_notes': notes,
      'p_items': items,
      'p_expenses': expenses,
    });
    return (r as num).toInt();
  }

  static Future<void> setImportStatus(int id, String status, {String? note}) async {
    await _client.rpc('set_import_status', params: {'p_id': id, 'p_status': status, 'p_note': note});
  }

  /// Paga la factura (expenseId nulo) o un gasto, siempre desde una cuenta de Bancos.
  static Future<int?> payImport({
    required int importId,
    int? expenseId,
    int? accountId, // nulo: sale de caja chica (efectivo)
    required String currency,
    required double amount,
    double? rate,
    DateTime? date,
    String? note,
  }) async {
    if (accountId == null) {
      final c = await _client.rpc('pay_import_caja', params: {
        'p_import': importId,
        'p_expense': expenseId,
        'p_currency': currency,
        'p_amount': amount,
        'p_rate': rate,
        'p_date': date?.toIso8601String().split('T').first,
        'p_note': note,
      });
      return (c as num?)?.toInt();
    }
    final r = await _client.rpc('pay_import', params: {
      'p_import': importId,
      'p_expense': expenseId,
      'p_account': accountId,
      'p_currency': currency,
      'p_amount': amount,
      'p_rate': rate,
      'p_date': date?.toIso8601String().split('T').first,
      'p_note': note,
    });
    return (r as num?)?.toInt();
  }

  /// Comprobante de un pago de importación (imagen reducida o PDF) en el almacenamiento; devuelve su enlace.
  static Future<String?> uploadReceiptFile(Uint8List bytes, String ext) async {
    try {
      final e = ext.toLowerCase();
      final up = e == 'pdf' ? (bytes: bytes, ext: 'pdf', contentType: 'application/pdf') : compressForUpload(bytes, e.isEmpty ? 'jpg' : e);
      final path = 'imports/${currentUserId ?? 'shared'}/${DateTime.now().microsecondsSinceEpoch}.${up.ext}';
      await _client.storage.from('payment-receipts').uploadBinary(path, up.bytes, fileOptions: FileOptions(contentType: up.contentType));
      return _client.storage.from('payment-receipts').getPublicUrl(path);
    } catch (e) {
      debugPrint('Error al subir el comprobante: $e');
      return null;
    }
  }

  /// Relaciona un movimiento "Sin asignar" de Binance Pay (duplicado por la sincronización automática) con el
  /// Traspaso del que en realidad viene ese dinero: deja de contarse como pendiente sin borrar el registro.
  static Future<void> bankLinkDuplicateToCambio(int movementId, int cambioId) async {
    await _client.rpc('bank_link_duplicate_to_cambio', params: {'p_movement_id': movementId, 'p_cambio_id': cambioId});
  }

  /// Lo mismo, pero cuando el "Sin asignar" en realidad es un gasto que ya se pagó desde Caja chica (y esta vez
  /// salió por Binance Pay u otro método en vez de en efectivo).
  static Future<void> bankLinkDuplicateToCaja(int movementId, int cajaMovementId) async {
    await _client.rpc('bank_link_duplicate_to_caja', params: {'p_movement_id': movementId, 'p_caja_id': cajaMovementId});
  }

  /// Lo mismo, pero cuando el "Sin asignar" es en realidad otro movimiento bancario ya confirmado (mismo gasto
  /// o ingreso, registrado aparte -- ej. "Gastos operativos" con su propio ID de orden).
  static Future<void> bankLinkDuplicateToMovement(int movementId, int targetId) async {
    await _client.rpc('bank_link_duplicate_to_movement', params: {'p_movement_id': movementId, 'p_target_id': targetId});
  }

  /// Un "Sin asignar" que en realidad son VARIOS movimientos ya registrados aparte (la suma debe coincidir).
  static Future<void> bankLinkDuplicateToGroup(int movementId, List<int> targetIds) async {
    await _client.rpc('bank_link_duplicate_to_group', params: {'p_movement_id': movementId, 'p_target_ids': targetIds});
  }

  /// Dinero que entró y volvió a salir por Binance Pay (o el método que sea) el mismo monto, sin quedarse en la
  /// cuenta: se relacionan los dos "Sin asignar" entre sí (uno ingreso, uno egreso).
  static Future<void> bankLinkPassThrough(int ingresoId, int egresoId) async {
    await _client.rpc('bank_link_pass_through', params: {'p_ingreso_id': ingresoId, 'p_egreso_id': egresoId});
  }

  /// Cambia quién recibe en el comprobante de un movimiento de la Caja.
  static Future<void> setPettyCashReceivedBy(int id, String name) async {
    await _client.rpc('set_petty_cash_received_by', params: {'p_id': id, 'p_name': name});
  }

  /// Cambia a quién se le carga la deuda de un préstamo a socio/personal (el comprobante y su cuenta por cobrar).
  static Future<void> setPettyCashDebtorName(int id, String name) async {
    await _client.rpc('set_petty_cash_debtor_name', params: {'p_id': id, 'p_name': name});
  }

  /// Screenshots y comprobantes de un movimiento de Bancos ('bank') o de Caja ('caja').
  static Future<void> setMovementReceipts(String kind, int id, List<String> urls) async {
    await _client.rpc('set_movement_receipts', params: {'p_kind': kind, 'p_id': id, 'p_receipts': urls});
  }

  static Future<void> setImportPaymentReceipts(int paymentId, List<String> urls) async {
    await _client.rpc('set_import_payment_receipts', params: {'p_payment': paymentId, 'p_receipts': urls});
  }

  /// Saldo a favor que tiene un proveedor (lo abonado de más), en dólares.
  static Future<double> getSupplierCreditAvailable(int supplierId) async {
    final r = await _client.rpc('supplier_credit_available', params: {'p_supplier': supplierId});
    return (r as num?)?.toDouble() ?? 0;
  }

  /// Paga un gasto de la importación con el saldo a favor del proveedor al que se le paga (no mueve Bancos ni caja chica).
  static Future<int?> payImportExpenseWithCredit({required int importId, required int expenseId, required double amount, DateTime? date, String? note}) async {
    final r = await _client.rpc('pay_import_expense_with_credit', params: {
      'p_import': importId,
      'p_expense': expenseId,
      'p_amount': amount,
      'p_date': date?.toIso8601String().split('T').first,
      'p_note': note,
    });
    return (r as num?)?.toInt();
  }

  /// Comprobantes (URLs) adjuntos a un gasto de la importación; reemplaza la lista.
  static Future<void> setImportExpenseReceipts(int expenseId, List<String> urls) async {
    await _client.rpc('set_import_expense_receipts', params: {'p_expense': expenseId, 'p_receipts': urls});
  }

  /// Usa el saldo a favor de otra importación del mismo proveedor para pagar esta factura.
  static Future<void> applyImportCredit({required int importId, required int fromImport, required double amount}) async {
    await _client.rpc('apply_import_credit', params: {'p_import': importId, 'p_from': fromImport, 'p_amount': amount});
  }

  /// Corrige un pago o abono ya registrado: se revierte lo anterior (Bancos y cuenta por pagar) y se registra el nuevo, con constancia en el historial.
  /// Corrige de dónde salió un pago y/o lo divide en varias partes (monedas u orígenes distintos), en una sola operación.
  static Future<void> redoImportPayment({required int id, required List<Map<String, dynamic>> parts, required DateTime date, String? note, String? reason}) async {
    await _client.rpc('redo_import_payment', params: {'p_id': id, 'p_parts': parts, 'p_date': date.toIso8601String().split('T').first, 'p_note': note, 'p_reason': reason});
  }

  static Future<int> editImportPayment({required int id, required double amount, double? rate, required DateTime date, String? note, String? reason}) async {
    final r = await _client.rpc('edit_import_payment', params: {'p_id': id, 'p_amount': amount, 'p_rate': rate, 'p_date': date.toIso8601String().split('T').first, 'p_note': note, 'p_reason': reason});
    return (r as num).toInt();
  }

  static Future<void> voidImportPayment(int id, {String? reason}) async {
    await _client.rpc('void_import_payment', params: {'p_id': id, 'p_kind': 'Reverso', 'p_reason': reason});
  }

  /// Anota, solo como dato informativo (no cambia el pago en dólares), a cuántos pesos y a qué tasa equivalía
  /// un abono — útil cuando el proveedor lleva su cuenta en pesos aunque el pago haya salido en dólares.
  static Future<void> setImportPaymentCopNote({required int id, double? copAmount, double? copRate}) async {
    await _client.rpc('set_import_payment_cop_note', params: {'p_id': id, 'p_cop_amount': copAmount, 'p_cop_rate': copRate});
  }

  /// Marca la importación como recibida: entra al inventario con los gastos repartidos entre todas las unidades.
  /// Cómo se reparten los gastos de la importación: 'igual' (por unidad) o 'proporcional' (al valor de cada producto).
  static Future<void> setImportReparto(int id, String reparto) async {
    await _client.rpc('set_import_reparto', params: {'p_id': id, 'p_reparto': reparto});
  }

  /// Guarda los parámetros del análisis de costos (factor PDV, descuentos de mayor 2 y gran mayor, reparto) y deja un punto de restauración.
  static Future<void> saveImportAnalysis(int id, {required double pdv, required double pct2, required double pct3, required String reparto, double ganancia = 30, String? note, double p1Adj = 0, Map<String, Map<String, double>> overrides = const {}}) async {
    await _client.rpc('save_import_analysis', params: {'p_id': id, 'p_pdv': pdv, 'p_pct2': pct2, 'p_pct3': pct3, 'p_reparto': reparto, 'p_note': note, 'p_ganancia': ganancia, 'p_p1adj': p1Adj, 'p_overrides': overrides});
  }

  /// Vuelve a los parámetros de una versión anterior del análisis.
  static Future<void> restoreImportAnalysis(int id, int versionId) async {
    await _client.rpc('restore_import_analysis', params: {'p_id': id, 'p_version_id': versionId});
  }

  /// Costo unitario con que llegó cada producto en la factura anterior (producto → costo). Con [supplierId] solo cuentan facturas de ese proveedor.
  static Future<Map<int, double>> getImportPrevCosts({int? supplierId, int? before}) async {
    final rows = await _client.rpc('get_import_prev_costs', params: {'p_supplier_id': supplierId, 'p_before': before});
    return {for (final r in (rows as List)) (r['product_id'] as num).toInt(): (r['unit_cost'] as num).toDouble()};
  }

  /// Productos con sus listas de precio y costo promedio (para el ajuste de precios).
  /// Productos con todo lo necesario para imprimir la lista de precios (categoría, marca, existencia y las cuatro listas).
  static Future<List<Map<String, dynamic>>> getPriceListRows() async {
    final rows = await _client
        .from('products')
        .select('id, name, sku, marca, category, price, price_mayor2, price_gran_mayor, price_pdv, units_per_box, quantity, active')
        .eq('user_id', currentUserId!)
        .order('name', ascending: true)
        .limit(20000);
    return [for (final r in (rows as List)) Map<String, dynamic>.from(r as Map)];
  }

  static Future<List<Map<String, dynamic>>> getProductPrices() async {
    final rows = await _client
        .from('products')
        .select('id, name, sku, marca, category, price, price_mayor2, price_gran_mayor, price_pdv, price_deterioro, average_cost, units_per_box, active')
        .eq('user_id', currentUserId!)
        .order('name', ascending: true)
        .limit(20000);
    return [for (final r in (rows as List)) Map<String, dynamic>.from(r as Map)];
  }

  /// Precios alternos por producto (id → {mayor2, gran, pdv, deterioro}) por caja. Solo el administrador.
  static Future<Map<int, Map<String, double?>>> getTierPrices() async {
    double? d(dynamic v) => v is num ? v.toDouble() : null;
    final out = <int, Map<String, double?>>{};
    if (RoleSession.active) {
      final rows = _maps(await _client.rpc('get_product_tier_prices'));
      for (final r in rows) {
        out[(r['id'] as num).toInt()] = {'mayor2': d(r['mayor2']), 'gran': d(r['gran_mayor']), 'pdv': d(r['pdv']), 'deterioro': d(r['deterioro'])};
      }
    } else {
      for (final r in await getProductPrices()) {
        out[(r['id'] as num).toInt()] = {'mayor2': d(r['price_mayor2']), 'gran': d(r['price_gran_mayor']), 'pdv': d(r['price_pdv']), 'deterioro': d(r['price_deterioro'])};
      }
    }
    return out;
  }

  /// Aplica a los productos los precios de las listas (mayor 1 = precio, mayor 2, gran mayor y PDV) y deja el cambio en el historial.
  static Future<int> applyProductPrices(List<Map<String, dynamic>> rows, {String source = 'manual', int? importId}) async {
    final r = await _client.rpc('apply_product_prices', params: {'p_rows': rows, 'p_source': source, 'p_import_id': importId});
    return (r as num).toInt();
  }

  /// Tasa en pesos colombianos (COP por 1 USD) con la que se pagó la factura; null la borra.
  static Future<void> setImportCopRate(int id, double? rate) async {
    await _client.rpc('set_import_cop_rate', params: {'p_id': id, 'p_rate': rate});
  }

  /// Moneda en que viene la factura de importación ('USD' o 'COP') y, si es en pesos, la tasa (pesos por dólar) a la que queda anclada.
  static Future<void> setImportInvoiceCurrency(int id, String currency, double? rate) async {
    await _client.rpc('set_import_invoice_currency', params: {'p_id': id, 'p_currency': currency, 'p_rate': rate});
  }

  /// Tasa (pesos por dólar) de cada importación cuya factura viene en pesos: id de la importación → tasa.
  static Future<Map<int, double>> getImportCopRates() async {
    final rows = await _client.rpc('get_import_cop_rates');
    return {for (final r in (rows as List)) (r['import_id'] as num).toInt(): (r['rate'] as num).toDouble()};
  }

  static Future<Map<String, dynamic>> receiveImport(int id) async {
    final r = await _client.rpc('receive_import', params: {'p_id': id});
    return Map<String, dynamic>.from(r as Map);
  }

  // ==================== CAMBIOS ENTRE CUENTAS ====================

  static Future<List<Map<String, dynamic>>> getCambios() async {
    final r = await _client.rpc('get_cambios');
    return [for (final x in (r as List? ?? const [])) Map<String, dynamic>.from(x as Map)];
  }

  /// Registra un cambio: sale dinero de una cuenta (o de Caja) y entra a otra. Devuelve el número del cambio.
  static Future<int> createCambio({
    required String fromKind,
    int? fromAccount,
    required String fromCurrency,
    required double fromAmount,
    required String toKind,
    int? toAccount,
    required String toCurrency,
    required double toAmount,
    double? rate,
    double commission = 0,
    String? commissionSide,
    DateTime? date,
    String? note,
    String? deliveredBy,
    String? receivedBy,
    String? codeId,
  }) async {
    final r = await _client.rpc('create_cambio', params: {
      'p_from_kind': fromKind,
      'p_from_account': fromAccount,
      'p_from_currency': fromCurrency,
      'p_from_amount': fromAmount,
      'p_to_kind': toKind,
      'p_to_account': toAccount,
      'p_to_currency': toCurrency,
      'p_to_amount': toAmount,
      'p_rate': rate,
      'p_commission': commission,
      'p_commission_side': commissionSide,
      'p_date': date?.toIso8601String().split('T').first,
      'p_note': note,
      'p_delivered_by': deliveredBy,
      'p_received_by': receivedBy,
      'p_code_id': codeId,
    });
    return (r as num).toInt();
  }

  // ----- autorización de los cambios con código por correo -----

  /// Quienes autorizan los cambios (sin contar a quien está pidiendo uno).
  static Future<List<Map<String, dynamic>>> getCambioApprovers() async => _maps(await _client.rpc('get_cambio_approvers'));

  /// Solo el administrador: los autorizadores configurados; null si quien llama no es administrador.
  static Future<List<Map<String, dynamic>>?> adminGetCambioApprovers() async {
    try {
      return _maps(await _client.rpc('admin_get_cambio_approvers'));
    } catch (_) {
      return null;
    }
  }

  /// Solo el administrador: si los cambios piden código de autorización.
  static Future<bool> adminGetCambioRequired() async => (await _client.rpc('admin_get_cambio_required')) != false;

  /// Solo el administrador: si anular pagos/abonos pide código de autorización (interruptor aparte del de los cambios).
  static Future<bool> adminGetVoidRequired() async => (await _client.rpc('admin_get_void_required')) != false;

  static Future<void> adminSetVoidRequired(bool on) async {
    await _client.rpc('admin_set_void_required', params: {'p_on': on});
  }

  static Future<void> adminSetCambioRequired(bool on) async {
    await _client.rpc('admin_set_cambio_required', params: {'p_on': on});
  }

  static Future<void> adminSetCambioApprovers(List<String> ids) async {
    await _client.rpc('admin_set_cambio_approvers', params: {'p_ids': ids});
  }

  /// Solo el administrador: por cada criterio de autorización con código OTP (cambio, void, pedido_credito) si pide código y quiénes autorizan.
  /// Devuelve null si quien llama no es administrador.
  static Future<Map<String, ({bool require, List<String> approvers})>?> adminGetOtpConfig() async {
    try {
      final r = Map<String, dynamic>.from(await _client.rpc('admin_get_otp_config') as Map);
      lastOtpPush = r['push'] == true;
      lastOtpTtl = ((r['ttl'] as num?) ?? 3).toInt();
      return {
        for (final k in const ['cambio', 'void', 'pedido_credito', 'devolucion', 'precio', 'descuento', 'ajuste'])
          k: (
            require: (r[k] as Map?)?['require'] != false,
            approvers: [for (final x in ((r[k] as Map?)?['approvers'] as List? ?? const [])) '$x'],
          ),
      };
    } catch (_) {
      return null;
    }
  }

  /// Avisar también por push a quien autoriza (se lee junto con la configuración de los criterios).
  static bool lastOtpPush = false;

  /// Minutos que dura un código OTP antes de vencer (configurable por el administrador).
  static int lastOtpTtl = 3;

  static Future<void> adminSetOtpTtl(int minutes) async {
    await _client.rpc('admin_set_otp_ttl', params: {'p_minutes': minutes});
    lastOtpTtl = minutes;
  }

  static Future<void> adminSetOtpPush(bool on) async {
    await _client.rpc('admin_set_otp_push', params: {'p_on': on});
    lastOtpPush = on;
  }

  static Future<void> adminSetOtpRule(String criterion, bool require, List<String> approvers) async {
    await _client.rpc('admin_set_otp_rule', params: {'p_criterion': criterion, 'p_require': require, 'p_approvers': approvers});
  }

  /// Envía el código de 6 dígitos (vence a los minutos configurados) al correo de la persona que autoriza.
  static Future<({String codeId, DateTime expiresAt, String approverName})> requestCambioCode({
    required String approverId,
    required Map<String, dynamic> payload,
    required Map<String, String> summary,
    String? companyName,
  }) async {
    try {
      final res = await _client.functions.invoke('send-cambio-code', body: {'approverId': approverId, 'payload': payload, 'summary': summary, 'companyName': companyName ?? ''});
      final d = res.data;
      if (d is Map && d['sent'] == true) {
        return (codeId: '${d['codeId']}', expiresAt: DateTime.parse('${d['expiresAt']}'), approverName: '${d['approverName'] ?? ''}');
      }
    } catch (_) {}
    throw Exception('No se pudo enviar el código. Revisa que esa persona tenga un correo válido e intenta de nuevo.');
  }

  /// Comprueba el código que dio quien autoriza. reason: wrong | expired | locked | used | invalid.
  static Future<({bool ok, String reason, int left})> verifyCambioCode(String codeId, String code) async {
    final r = await _client.rpc('verify_cambio_code', params: {'p_code_id': codeId, 'p_code': code});
    final m = Map<String, dynamic>.from(r as Map);
    return (ok: m['ok'] == true, reason: '${m['reason'] ?? ''}', left: (m['left'] as num?)?.toInt() ?? 0);
  }

  /// Lo disponible de cada lado posible de un cambio (Caja por moneda y cada cuenta de Bancos).
  static Future<List<({String kind, int? accountId, String currency, double available})>> getCambioAvailable() async {
    final r = await _client.rpc('get_cambio_available');
    return [
      for (final x in (r as List? ?? const []))
        (kind: x['kind'] as String, accountId: (x['account_id'] as num?)?.toInt(), currency: x['currency'] as String, available: (x['available'] as num).toDouble()),
    ];
  }

  static Future<void> voidCambio(int id) async {
    await _client.rpc('void_cambio', params: {'p_id': id});
  }

  // ==================== MÉTODOS DE PAGO Y CUENTAS ====================

  // ---- Cuentas de Binance (cobro automático): las claves se guardan cifradas en el servidor y nunca vuelven a la app ----
  static Future<Map<String, dynamic>> adminListBinanceAccounts() async {
    final r = await _client.rpc('admin_list_binance_accounts');
    return Map<String, dynamic>.from(r as Map);
  }

  static Future<void> adminSaveBinanceAccount({int? id, required String label, String? apiKey, String? apiSecret, bool enabled = true}) async {
    await _client.rpc('admin_save_binance_account', params: {'p_id': id, 'p_label': label, 'p_api_key': apiKey, 'p_api_secret': apiSecret, 'p_enabled': enabled});
  }

  static Future<void> adminDeleteBinanceAccount(int id) async {
    await _client.rpc('admin_delete_binance_account', params: {'p_id': id});
  }

  static Future<PaymentSetup> getPaymentSetup() async {
    final r = await OfflineStore.cachedRpc('get_payment_setup');
    return PaymentSetup.fromJson(Map<String, dynamic>.from(r as Map));
  }

  static Future<void> savePaymentMethod({int? id, required String label, required List<String> currencies}) async {
    await _client.rpc('save_payment_method', params: {'p_id': id, 'p_label': label, 'p_currencies': currencies});
  }

  static Future<void> setPaymentMethodActive(int id, bool active) async {
    await _client.rpc('set_payment_method_active', params: {'p_id': id, 'p_active': active});
  }

  static Future<void> savePaymentAccount({int? id, required int methodId, required String label, String? detail, String? bank, String? docType, String? docNumber, String? notes, String? holder, String? kind}) async {
    await _client.rpc('save_payment_account', params: {
      'p_id': id,
      'p_method_id': methodId,
      'p_label': label,
      'p_detail': detail,
      'p_doc_type': docType,
      'p_doc_number': docNumber,
      'p_bank': bank,
      'p_notes': notes,
      'p_holder': holder,
      'p_kind': kind,
    });
  }

  static Future<void> setPaymentAccountActive(int id, bool active) async {
    await _client.rpc('set_payment_account_active', params: {'p_id': id, 'p_active': active});
  }

  /// Facturas del mismo cliente con saldo, para cruzar una nota de crédito.
  static Future<List<Map<String, dynamic>>> getFacturasParaNc(int ncCuentaId) async {
    final r = await _client.rpc('get_facturas_para_nc', params: {'p_nc': ncCuentaId});
    return [for (final x in (r as List? ?? const [])) Map<String, dynamic>.from(x as Map)];
  }

  /// Cruza una nota de crédito con la factura que afecta: ambas se reducen por el menor de sus saldos.
  static Future<Map<String, dynamic>> cruzarNotaCredito(int ncCuentaId, int facturaCuentaId) async {
    final r = await _client.rpc('cruzar_nota_credito', params: {'p_nc': ncCuentaId, 'p_factura': facturaCuentaId});
    return Map<String, dynamic>.from(r as Map);
  }

  /// Una cuenta desactivada puede seguir aceptando cobros (Cobranza y vendedores) sin mostrarse a los clientes.
  static Future<void> setPaymentAccountKeep(int id, bool keep) async {
    await _client.rpc('set_payment_account_keep', params: {'p_id': id, 'p_keep': keep});
  }

  // ==================== MOSTRARIO ====================
  /// ¿Puede ver el mostrario? (solo oficina y administrador)
  static Future<bool> canMostrario() async {
    try {
      return (await _client.rpc('can_mostrario')) == true;
    } catch (_) {
      return false;
    }
  }

  /// Productos de importaciones que todavía no llegan (prefactura, facturada y en tránsito), una fila por producto de cada importación.
  static Future<List<Map<String, dynamic>>> getInventarioEnTransito() async =>
      [for (final r in (await _client.rpc('get_inventario_en_transito') as List)) Map<String, dynamic>.from(r as Map)];

  /// Existencia apartada por producto (unidades en pedidos sin facturar). Solo Oficina, administradores y Almacén.
  static Future<Map<int, ({int reserved, int pedidos})>> getProductsReserved() async {
    final rows = await _client.rpc('get_products_reserved') as List;
    return {for (final r in rows) (r['product_id'] as num).toInt(): (reserved: (r['reserved'] as num).toInt(), pedidos: (r['pedidos'] as num).toInt())};
  }

  /// Qué pedidos tienen apartado un producto: pedido, estado, cliente, vendedor y cantidad.
  static Future<List<Map<String, dynamic>>> getProductReservations(int productId) async =>
      [for (final r in (await _client.rpc('get_product_reservations', params: {'p_product': productId}) as List)) Map<String, dynamic>.from(r as Map)];

  static Future<List<Map<String, dynamic>>> getMostrario({int? sellerId}) async =>
      [for (final r in (await _client.rpc('get_mostrario', params: {'p_seller_id': sellerId}) as List)) Map<String, dynamic>.from(r as Map)];

  /// Qué tiene cada vendedor en su mostrario (muestras entregadas), para hacerles seguimiento.
  static Future<List<Map<String, dynamic>>> getMostrarioPorVendedor() async =>
      [for (final r in (await _client.rpc('get_mostrario_por_vendedor') as List)) Map<String, dynamic>.from(r as Map)];

  /// Factura unidades del mostrario (contado o crédito). Devuelve {sale_number, purchase_id, total, lines}.
  /// [sellerId] es de quién se acredita la venta (comisión); [sourceSellerId] es de dónde sale el
  /// inventario (la muestra de ESE vendedor) solo cuando se factura lo que tenía un vendedor en la calle
  /// — si se omite, sale del mostrario general, como siempre.
  static Future<Map<String, dynamic>> mostrarioSale({required int clientId, required List<Map<String, dynamic>> items, required bool credit, int creditDays = 30, String? paymentMethod, int? sellerId, String? codeId, int? sourceSellerId}) async {
    final r = await _client.rpc('mostrario_sale', params: {
      'p_code_id': codeId,
      'p_client_id': clientId,
      'p_items': items,
      'p_credit': credit,
      'p_credit_days': creditDays,
      'p_payment_method': paymentMethod,
      'p_seller_id': sellerId,
      'p_source_seller_id': sourceSellerId,
    });
    return Map<String, dynamic>.from(r as Map);
  }

  static Future<void> mostrarioTransfer({required int productId, required int units, required bool toMostrario, String? note, int? sellerId}) async {
    await _client.rpc('mostrario_transfer', params: {'p_product': productId, 'p_units': units, 'p_dir': toMostrario ? 'to_mostrario' : 'to_principal', 'p_note': note, 'p_seller_id': sellerId});
  }

  // ==================== CAJA MAYOR ====================
  static Future<Map<String, dynamic>> getCajaMayor() async => Map<String, dynamic>.from(await _client.rpc('get_caja_mayor') as Map);

  static Future<void> cajaMayorAdd({required String type, required String currency, required double amount, double? rate, String? concept, String? person, required DateTime date, required bool withPrincipal}) async {
    await _client.rpc('caja_mayor_add', params: {
      'p_type': type,
      'p_currency': currency,
      'p_amount': amount,
      'p_rate': rate,
      'p_concept': concept,
      'p_person': person,
      'p_date': date.toIso8601String().split('T').first,
      'p_principal': withPrincipal,
    });
  }

  /// El movimiento de la Caja principal tiene su otra cara en la Caja mayor: la crea.
  static Future<void> cajaMayorLink(int pettyId) async => _client.rpc('caja_mayor_link', params: {'p_petty_id': pettyId});

  /// Cuánto hay en la Caja mayor en cada moneda.
  static Future<Map<String, double>> getCajaMayorBalances() async {
    final d = await getCajaMayor();
    return {'USD': (d['usd'] as num?)?.toDouble() ?? 0, 'COP': (d['cop'] as num?)?.toDouble() ?? 0};
  }

  static Future<void> cajaMayorDelete(int id) async => _client.rpc('caja_mayor_delete', params: {'p_id': id});

  /// Código (SKU) de cada producto por su id: para mostrarlo junto al nombre en presupuestos y devoluciones.
  static Future<Map<int?, String>> _skuByProductId(Iterable<int?> ids) async {
    final list = ids.whereType<int>().toSet().toList();
    if (list.isEmpty) return {};
    try {
      final rows = await _client.from('products').select('id, sku').inFilter('id', list);
      return {for (final r in (rows as List)) (r['id'] as num).toInt(): '${r['sku'] ?? ''}'};
    } catch (_) {
      return {};
    }
  }

  /// Gastos pagados en Bs desde una cuenta bancaria (registrados con el botón "Retiro" de
  /// la Caja principal, moneda Bs): viven en bank_movements (account='bs'), no en
  /// petty_cash_movements, porque salen del banco y no del efectivo de la caja.
  static Future<List<Map<String, dynamic>>> getBsGastoMovements({DateTime? date}) async {
    var query = _client
        .from('bank_movements')
        .select('*, payment_accounts(label)')
        .eq('account', 'bs')
        .eq('type', 'egreso');
    if (date != null) {
      final d = '${date.year.toString().padLeft(4, '0')}-'
          '${date.month.toString().padLeft(2, '0')}-'
          '${date.day.toString().padLeft(2, '0')}';
      query = query.eq('movement_date', d);
    }
    final rows = await query.order('created_at', ascending: false);
    return (rows as List).cast<Map<String, dynamic>>();
  }

  static Future<List<Map<String, dynamic>>> getBankMovements() async {
    try {
      // con la referencia y quién envía del pago que originó el movimiento
      final rows = await _client
          .from('bank_movements')
          .select('*, cobranza_pagos(reference, sender_name, proof_date, reject_reason, reviewed_at), payment_accounts(label)')
          .order('created_at', ascending: false)
          .limit(500);
      return (rows as List).cast<Map<String, dynamic>>();
    } catch (_) {
      // si el cruce con el pago no está disponible, igual se ven los movimientos
      final rows = await _client.from('bank_movements').select().order('created_at', ascending: false).limit(500);
      return (rows as List).cast<Map<String, dynamic>>();
    }
  }

  /// Como getBankMovements(), pero sin el límite de 500 más recientes: trae todos los de un rango de fechas.
  /// Se usa cuando se filtra por fecha y ese rango puede llegar más atrás de lo que ya está cargado.
  static Future<List<Map<String, dynamic>>> getBankMovementsRange({required DateTime from, required DateTime to}) async {
    // Se filtra por movement_date (la fecha real de la operación, la del comprobante), no por created_at: un
    // movimiento registrado días después de que ocurrió de verdad (ajuste de cierre, conciliación tardía) tiene
    // un created_at reciente aunque su fecha real caiga dentro del rango elegido, y con created_at desaparecía.
    String ymd(DateTime d) => '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    final fromYmd = ymd(from);
    final toYmd = ymd(to);
    // Sin .limit(), pero PostgREST igual tiene su propio tope de filas por consulta (por defecto 1000): si el
    // rango elegido trae más que eso (todas las cuentas juntas), hay que pedirlo por páginas o se corta igual,
    // solo que un poco más tarde -- paginamos hasta que una página vuelva con menos de lo pedido.
    const pageSize = 1000;
    final out = <Map<String, dynamic>>[];
    var offset = 0;
    while (true) {
      List<Map<String, dynamic>> page;
      try {
        final rows = await _client
            .from('bank_movements')
            .select('*, cobranza_pagos(reference, sender_name, proof_date, reject_reason, reviewed_at), payment_accounts(label)')
            .gte('movement_date', fromYmd)
            .lte('movement_date', toYmd)
            .order('movement_date', ascending: false)
            .range(offset, offset + pageSize - 1);
        page = (rows as List).cast<Map<String, dynamic>>();
      } catch (_) {
        final rows = await _client
            .from('bank_movements')
            .select()
            .gte('movement_date', fromYmd)
            .lte('movement_date', toYmd)
            .order('movement_date', ascending: false)
            .range(offset, offset + pageSize - 1);
        page = (rows as List).cast<Map<String, dynamic>>();
      }
      out.addAll(page);
      if (page.length < pageSize) break;
      offset += pageSize;
    }
    return out;
  }

  /// Todos los movimientos de banco que existan, sin límite de 500 ni de fecha: hace falta para el "saldo
  /// actual de la cuenta" del reporte de Imprimir/Exportar, que debe sumar todo el historial de la cuenta
  /// aunque el reporte esté filtrado a un rango corto -- con getBankMovements() (tope de 500, los más
  /// recientes de TODAS las cuentas juntas) una cuenta con mucho movimiento quedaba con su saldo de corte
  /// más bajo que el real, porque sus depósitos más viejos no entraban en esos 500.
  static Future<List<Map<String, dynamic>>> getAllBankMovements() async {
    const pageSize = 1000;
    final out = <Map<String, dynamic>>[];
    var offset = 0;
    while (true) {
      List<Map<String, dynamic>> page;
      try {
        final rows = await _client
            .from('bank_movements')
            .select('*, cobranza_pagos(reference, sender_name, proof_date, reject_reason, reviewed_at), payment_accounts(label)')
            .order('movement_date', ascending: false)
            .range(offset, offset + pageSize - 1);
        page = (rows as List).cast<Map<String, dynamic>>();
      } catch (_) {
        final rows = await _client.from('bank_movements').select().order('movement_date', ascending: false).range(offset, offset + pageSize - 1);
        page = (rows as List).cast<Map<String, dynamic>>();
      }
      out.addAll(page);
      if (page.length < pageSize) break;
      offset += pageSize;
    }
    return out;
  }

  static Future<int> _nextReceiptNumber() async {
    final userId = currentUserId!;
    final existing = await _client
        .from('petty_cash_receipt_counters')
        .select('last_number')
        .eq('user_id', userId)
        .maybeSingle();
    final next = ((existing?['last_number'] as int?) ?? 0) + 1;
    await _client.from('petty_cash_receipt_counters').upsert({
      'user_id': userId,
      'last_number': next,
    });
    return next;
  }

  static Future<PettyCashMovement> insertPettyCashIngreso({
    required String currency,
    required double amount,
    String? amountInWords,
    String? concept,
    String? notes,
    int? sellerId,
    String? deliveredBy,
    int? deliveredBySellerId,
    String? receivedBy,
    int? receivedBySellerId,
    double? exchangeRate,
    Map<int, int>? billBreakdown,
    required DateTime movementDate,
  }) async {
    final receiptNumber = await _nextReceiptNumber();
    final data = {
      if (notes != null && notes.isNotEmpty) 'notes': notes,
      'user_id': currentUserId,
      'type': 'ingreso',
      'currency': currency,
      'amount': amount,
      'amount_in_words': amountInWords,
      'concept': concept,
      'seller_id': sellerId,
      'delivered_by': deliveredBy,
      'delivered_by_seller_id': deliveredBySellerId,
      'received_by': receivedBy,
      'received_by_seller_id': receivedBySellerId,
      'exchange_rate': exchangeRate,
      'bill_breakdown': billBreakdown?.map((k, v) => MapEntry(k.toString(), v)),
      'receipt_number': receiptNumber,
      'movement_date': movementDate.toIso8601String().split('T').first,
    };
    final response = await _client.from('petty_cash_movements').insert(data).select().single();
    return PettyCashMovement.fromMap(response);
  }

  static Future<PettyCashMovement> insertPettyCashRetiro({
    required String currency,
    required double amount,
    required String amountInWords,
    String? concept,
    required String deliveredBy,
    int? deliveredBySellerId,
    String? receivedBy,
    int? receivedBySellerId,
    String? debtorName,
    double? exchangeRate,
    Map<int, int>? billBreakdown,
    required DateTime movementDate,
    int? truckId,
    String? expenseType,
    String? notes,
  }) async {
    final receiptNumber = await _nextReceiptNumber();
    final data = {
      'truck_id': truckId,
      'expense_type': expenseType,
      if (notes != null && notes.isNotEmpty) 'notes': notes,
      'user_id': currentUserId,
      'type': 'retiro',
      'currency': currency,
      'amount': amount,
      'amount_in_words': amountInWords,
      'concept': concept,
      'delivered_by': deliveredBy,
      'delivered_by_seller_id': deliveredBySellerId,
      'received_by': receivedBy,
      'received_by_seller_id': receivedBySellerId,
      if (debtorName != null && debtorName.isNotEmpty) 'debtor_name': debtorName,
      'exchange_rate': exchangeRate,
      'bill_breakdown': billBreakdown?.map((k, v) => MapEntry(k.toString(), v)),
      'receipt_number': receiptNumber,
      'movement_date': movementDate.toIso8601String().split('T').first,
    };
    final response = await _client.from('petty_cash_movements').insert(data).select().single();
    return PettyCashMovement.fromMap(response);
  }

  static Future<PettyCashMovement> insertPettyCashDeposito({
    required String currency,
    required double amount,
    String? concept,
    String? deliveredBy,
    String? receivedBy,
    Map<int, int>? billBreakdown,
    required DateTime movementDate,
  }) async {
    final data = {
      'user_id': currentUserId,
      'type': 'deposito_caja_fuerte',
      'bill_breakdown': billBreakdown?.map((k, v) => MapEntry(k.toString(), v)),
      'currency': currency,
      'amount': amount,
      'concept': concept ?? 'Entrega a caja mayor',
      'delivered_by': deliveredBy,
      'received_by': receivedBy,
      'movement_date': movementDate.toIso8601String().split('T').first,
    };
    final r = await _client.from('petty_cash_movements').insert(data).select().single();
    return PettyCashMovement.fromMap(r);
  }

  /// Cuadre guardado de un día y moneda (para el comprobante de entrega a caja mayor).
  static Future<Map<String, dynamic>?> getCashReconciliation(DateTime date, String currency) async {
    final d = '${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
    return await _client
        .from('cash_reconciliations')
        .select()
        .eq('user_id', currentUserId!)
        .eq('reconciliation_date', d)
        .eq('currency', currency)
        .maybeSingle();
  }

  /// Balance de caja chica hasta (y sin incluir) el inicio de [date], por
  /// moneda — se usa como saldo de apertura en el cuadre del día.
  static Future<Map<String, double>> getPettyCashBalanceBefore(DateTime date) async {
    final userId = currentUserId;
    final d = '${date.year.toString().padLeft(4, '0')}-'
        '${date.month.toString().padLeft(2, '0')}-'
        '${date.day.toString().padLeft(2, '0')}';
    final response = await _client
        .from('petty_cash_movements')
        .select('type, currency, amount')
        .eq('user_id', userId!)
        .lt('movement_date', d);
    final balances = {'USD': 0.0, 'COP': 0.0};
    for (final row in (response as List)) {
      final currency = row['currency'] as String;
      final amount = (row['amount'] as num).toDouble();
      final type = row['type'] as String;
      final sign = type == 'ingreso' ? 1 : -1;
      balances[currency] = (balances[currency] ?? 0) + sign * amount;
    }
    return balances;
  }

  // ==================== ALIADOS COMERCIALES · COMISIONES ====================

  static String _dateIso(DateTime d) => '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  /// Resumen del mes de todos los aliados (lo ya liquidado, tal como se liquidó).
  static Future<Map<String, dynamic>> getComisiones(DateTime periodo) async {
    final r = await _client.rpc('calcular_comisiones', params: {'p_periodo': _dateIso(periodo)});
    return Map<String, dynamic>.from(r as Map);
  }

  /// Detalle de un aliado en el mes. [cuotas]: en cuántas cuotas mensuales se carga cada factura nueva (cuenta_id → cuotas).
  /// [forzados]: ids de abono que se pagan aunque estén retenidos por mora (dinero en tránsito, etc.).
  static Future<Map<String, dynamic>> getComisionDetalle(int sellerId, DateTime periodo, {Map<String, int>? cuotas, Map<String, double>? montos, List<int>? forzados}) async {
    final r = await _client.rpc('detalle_comision_aliado', params: {'p_seller': sellerId, 'p_periodo': _dateIso(periodo), 'p_cuotas': cuotas ?? {}, 'p_montos': montos ?? {}, 'p_forzados': forzados ?? []});
    return Map<String, dynamic>.from(r as Map);
  }

  /// Todos los abonos de una factura (no solo los de este mes), para ver cómo se fue pagando.
  static Future<List<Map<String, dynamic>>> getComisionFacturaAbonos(int cuentaId) async =>
      _rows(await _client.rpc('get_comision_factura_abonos', params: {'p_cuenta_id': cuentaId}));

  // ───────── Nómina ─────────
  static List<Map<String, dynamic>> _rows(dynamic r) => [for (final x in (r as List? ?? const [])) Map<String, dynamic>.from(x as Map)];

  static Future<bool> getNominaModo() async => (await _client.rpc('get_nomina_modo')) == true;
  static Future<bool> setNominaModo(bool prueba) async => (await _client.rpc('set_nomina_modo', params: {'p_prueba': prueba})) == true;
  /// Tasas para pagar la nómina: la del día de la empresa, la de Binance en este momento y la de pesos.
  static Future<Map<String, dynamic>> getNominaTasas() async => Map<String, dynamic>.from(await _client.rpc('get_nomina_tasas') as Map);
  /// Conteo de horas extras: lo apuntado (pendiente y pagado), las horas pendientes por empleado y alta/baja de registros.
  static Future<List<Map<String, dynamic>>> getNominaHorasExtras({int? empleadoId, int? corridaId, bool todo = false}) async =>
      _rows(await _client.rpc('get_nomina_horas_extras', params: {'p_empleado': empleadoId, 'p_corrida': corridaId, 'p_todo': todo}));
  static Future<Map<int, double>> getNominaHorasPendientes({DateTime? from, DateTime? to, int? corridaId}) async {
    String? d(DateTime? x) => x?.toIso8601String().split('T').first;
    final r = Map<String, dynamic>.from(await _client.rpc('get_nomina_horas_pendientes', params: {'p_from': d(from), 'p_to': d(to), 'p_corrida': corridaId}) as Map);
    return {for (final e in r.entries) int.parse(e.key): (e.value as num).toDouble()};
  }
  static Future<int> addNominaHorasExtra({required int empleadoId, required DateTime fecha, required double horas, String? nota}) async =>
      ((await _client.rpc('add_nomina_horas_extra', params: {'p_empleado': empleadoId, 'p_fecha': fecha.toIso8601String().split('T').first, 'p_horas': horas, 'p_nota': nota})) as num).toInt();
  static Future<void> deleteNominaHorasExtra(int id) async => _client.rpc('delete_nomina_horas_extra', params: {'p_id': id});
  static Future<int> saveNominaCorrida(Map<String, dynamic> p) async => ((await _client.rpc('save_nomina_corrida', params: {'p': p})) as num).toInt();
  static Future<List<Map<String, dynamic>>> getNominaCorridas() async => _rows(await _client.rpc('get_nomina_corridas'));
  static Future<Map<String, dynamic>> getNominaCorrida(int id) async => Map<String, dynamic>.from(await _client.rpc('get_nomina_corrida', params: {'p_id': id}) as Map);
  static Future<void> markNominaCorridaPagada(int id) async => await _client.rpc('mark_nomina_corrida_pagada', params: {'p_id': id});
  static Future<List<Map<String, dynamic>>> getNominaCorridasDeEmpleado(int empleadoId) async => _rows(await _client.rpc('get_nomina_corridas_de_empleado', params: {'p_empleado': empleadoId}));

  /// Borrador de nómina COMPARTIDO por período (no por dispositivo): si Astrid y el admin abren la misma
  /// quincena, ambos ven y siguen escribiendo sobre el mismo borrador, no cada quien el suyo aparte.
  static Future<void> saveNominaBorrador(String periodo, String periodicidad, Map<String, dynamic> payload) async =>
      await _client.rpc('save_nomina_borrador', params: {'p_periodo': periodo, 'p_periodicidad': periodicidad, 'p_payload': payload});
  static Future<Map<String, dynamic>?> getNominaBorrador(String periodo, String periodicidad) async {
    final r = await _client.rpc('get_nomina_borrador', params: {'p_periodo': periodo, 'p_periodicidad': periodicidad});
    return r == null ? null : Map<String, dynamic>.from(r as Map);
  }
  static Future<void> clearNominaBorrador(String periodo, String periodicidad) async =>
      await _client.rpc('clear_nomina_borrador', params: {'p_periodo': periodo, 'p_periodicidad': periodicidad});
  static Future<List<Map<String, dynamic>>> getNominaEmpleados() async => _rows(await _client.rpc('get_nomina_empleados'));
  static Future<int> saveNominaEmpleado(Map<String, dynamic> p) async => ((await _client.rpc('save_nomina_empleado', params: {'p': p})) as num).toInt();
  static Future<void> deleteNominaEmpleado(int id) async => _client.rpc('delete_nomina_empleado', params: {'p_id': id});
  static Future<List<Map<String, dynamic>>> getNominaConceptos() async => _rows(await _client.rpc('get_nomina_conceptos'));
  static Future<int> saveNominaConcepto(Map<String, dynamic> p) async => ((await _client.rpc('save_nomina_concepto', params: {'p': p})) as num).toInt();
  static Future<void> deleteNominaConcepto(int id) async => _client.rpc('delete_nomina_concepto', params: {'p_id': id});
  static Future<int> sembrarPlantillasNomina() async => ((await _client.rpc('nomina_sembrar_plantillas')) as num).toInt();
  static Future<List<Map<String, dynamic>>> getNominaEmpleadoConceptos(int empleado) async => _rows(await _client.rpc('get_nomina_empleado_conceptos', params: {'p_empleado': empleado}));
  static Future<void> setNominaEmpleadoConcepto({required int empleado, required int concepto, required bool activo, double? valor, DateTime? desde, DateTime? hasta}) async {
    await _client.rpc('set_nomina_empleado_concepto', params: {'p_empleado': empleado, 'p_concepto': concepto, 'p_activo': activo, 'p_valor': valor, 'p_desde': desde == null ? null : _dateIso(desde), 'p_hasta': hasta == null ? null : _dateIso(hasta)});
  }
  static Future<List<Map<String, dynamic>>> getNominaCatalogo() async => _rows(await _client.rpc('get_nomina_catalogo'));
  static Future<int> saveNominaCatalogoItem(Map<String, dynamic> p) async => ((await _client.rpc('save_nomina_catalogo_item', params: {'p': p})) as num).toInt();
  static Future<void> deleteNominaCatalogoItem(int id) async => _client.rpc('delete_nomina_catalogo_item', params: {'p_id': id});
  static Future<List<Map<String, dynamic>>> getNominaParametros() async => _rows(await _client.rpc('get_nomina_parametros'));
  static Future<void> setNominaParametro(String clave, String valor) async => _client.rpc('set_nomina_parametro', params: {'p_clave': clave, 'p_valor': valor});

  /// Utilidades (bono de fin de año): cálculo anual por empleado, prorrateado por los días trabajados en el año.
  static Future<List<Map<String, dynamic>>> calcularNominaUtilidades(int anio) async => _rows(await _client.rpc('calcular_nomina_utilidades', params: {'p_anio': anio}));
  static Future<List<Map<String, dynamic>>> getNominaUtilidadesCorridas() async => _rows(await _client.rpc('get_nomina_utilidades_corridas'));
  static Future<int> saveNominaUtilidades({required int anio, required DateTime fechaPago, required List<Map<String, dynamic>> detalle, String? nota}) async =>
      ((await _client.rpc('save_nomina_utilidades', params: {'p_anio': anio, 'p_fecha_pago': _dateIso(fechaPago), 'p_detalle': detalle, 'p_nota': nota})) as num).toInt();
  static Future<void> markNominaUtilidadesPagada(int id) async => await _client.rpc('mark_nomina_utilidades_pagada', params: {'p_id': id});
  static Future<void> deleteNominaUtilidades(int id) async => await _client.rpc('delete_nomina_utilidades', params: {'p_id': id});

  /// Modo de prueba del módulo: usa datos ficticios aparte que no suman en cuentas por cobrar, inventario, cajas ni contabilidad.
  static Future<bool> getComisionModo() async => (await _client.rpc('get_comision_modo')) == true;

  static Future<bool> setComisionModo(bool prueba) async => (await _client.rpc('set_comision_modo', params: {'p_prueba': prueba})) == true;

  static Future<List<Map<String, dynamic>>> getComisionReglas() async {
    final r = await _client.rpc('get_comision_reglas') as Map;
    return [for (final x in (r['reglas'] as List? ?? const [])) Map<String, dynamic>.from(x as Map)];
  }

  static Future<void> saveComisionRegla({
    required DateTime vigenteDesde,
    required double porcentaje,
    int? diasSinComision,
    int? diasCargo,
    DateTime? cargosFacturasDesde,
    String? nota,
    int? sellerId,
    String criterioSinComision = 'entrega',
    String criterioCargo = 'entrega',
  }) async {
    await _client.rpc('save_comision_regla', params: {
      'p_vigente_desde': _dateIso(vigenteDesde),
      'p_porcentaje': porcentaje,
      'p_dias_sin': diasSinComision,
      'p_dias_cargo': diasCargo,
      'p_facturas_desde': cargosFacturasDesde == null ? null : _dateIso(cargosFacturasDesde),
      'p_nota': nota,
      'p_seller': sellerId,
      'p_criterio_sin': criterioSinComision,
      'p_criterio_cargo': criterioCargo,
    });
  }

  static Future<int> liquidarComision(DateTime periodo, int sellerId, {Map<String, int>? cuotas, Map<String, double>? montos, List<int>? forzados}) async {
    final r = await _client.rpc('liquidar_comision', params: {'p_periodo': _dateIso(periodo), 'p_seller': sellerId, 'p_cuotas': cuotas ?? {}, 'p_montos': montos ?? {}, 'p_forzados': forzados ?? []});
    return (r as num).toInt();
  }

  /// Borrador compartido del plan de cuotas de un aliado/mes (antes de liquidar): lo que se escribe queda
  /// guardado en el servidor, así Cobranza puede prepararse con esos montos aunque todavía no se liquide.
  static Future<Map<String, dynamic>?> getComisionBorrador(int sellerId, DateTime periodo) async {
    final r = await _client.rpc('get_comision_borrador', params: {'p_seller': sellerId, 'p_periodo': _dateIso(periodo)});
    return r == null ? null : Map<String, dynamic>.from(r as Map);
  }

  static Future<void> saveComisionBorrador(int sellerId, DateTime periodo, Map<String, dynamic> payload) async {
    await _client.rpc('save_comision_borrador', params: {'p_seller': sellerId, 'p_periodo': _dateIso(periodo), 'p_payload': payload});
  }

  /// Paga el neto de una liquidación desde una caja o cuenta. [kind]: caja | caja_mayor | bank.
  static Future<void> pagarComision({required int liquidacionId, required String kind, int? accountId, required String currency, double? rate, String? note}) async {
    await _client.rpc('pagar_comision', params: {'p_liq': liquidacionId, 'p_kind': kind, 'p_account': accountId, 'p_currency': currency, 'p_rate': rate, 'p_note': note});
  }

  /// Empareja los ingresos del estado de cuenta (con su línea de comisión) con los cobros registrados, y además
  /// devuelve en 'otros' todo movimiento del extracto que no quedó emparejado y que todavía no se había registrado.
  static Future<({List<Map<String, dynamic>> items, List<Map<String, dynamic>> otros})> previewComisionesExtracto({required String banco, required List<int> accounts, required List<Map<String, dynamic>> lines}) async {
    final r = await _client.rpc('conciliar_extracto_preview', params: {'p_banco': banco, 'p_accounts': accounts, 'p_lines': lines}) as Map;
    return (
      items: [for (final x in (r['items'] as List? ?? const [])) Map<String, dynamic>.from(x as Map)],
      otros: [for (final x in (r['otros'] as List? ?? const [])) Map<String, dynamic>.from(x as Map)],
    );
  }

  /// Guarda la comisión del banco en cada cobro y la descuenta del movimiento de Bancos. Devuelve {aplicadas, omitidas}.
  static Future<Map<String, dynamic>> aplicarComisionesExtracto({required String banco, required List<Map<String, dynamic>> items}) async {
    final r = await _client.rpc('aplicar_comisiones_extracto', params: {'p_banco': banco, 'p_items': items});
    return Map<String, dynamic>.from(r as Map);
  }

  /// Un ingreso del extracto con comisión que no corresponde a un cobro de cliente (p. ej. un interés que pagó
  /// el banco): registra el ingreso y la comisión como dos movimientos de Bancos de una sola vez, con la fecha
  /// real del extracto (aunque el mes ya esté cerrado en Contabilidad: se contabiliza solo en el mes actual
  /// al sincronizar, dejando la nota de la fecha original).
  static Future<void> aplicarAjusteExtracto({
    required String banco,
    required String account,
    required int paymentAccountId,
    required String currency,
    double? rate,
    required String ref,
    required String fecha,
    required String descripcion,
    required double importe,
    required String conceptoIngreso,
    required String comisionRef,
    required String comisionDesc,
    required double comision,
    String conceptoComision = 'Comisión bancaria',
  }) async {
    await _client.rpc('aplicar_ajuste_extracto', params: {
      'p_banco': banco,
      'p_account': account,
      'p_payment_account_id': paymentAccountId,
      'p_currency': currency,
      'p_rate': rate,
      'p_ref': ref,
      'p_fecha': fecha,
      'p_descripcion': descripcion,
      'p_importe': importe,
      'p_concepto_ingreso': conceptoIngreso,
      'p_comision_ref': comisionRef,
      'p_comision_desc': comisionDesc,
      'p_comision': comision,
      'p_concepto_comision': conceptoComision,
    });
  }

  /// Registra un movimiento suelto del extracto (sin comisión emparejada): un ingreso o un egreso por su cuenta.
  static Future<void> registrarMovimientoExtracto({
    required String banco,
    required String account,
    required int paymentAccountId,
    required String currency,
    double? rate,
    required String ref,
    required String fecha,
    required String descripcion,
    required double importe,
    required String tipo,
    required String concepto,
  }) async {
    await _client.rpc('registrar_movimiento_extracto', params: {
      'p_banco': banco,
      'p_account': account,
      'p_payment_account_id': paymentAccountId,
      'p_currency': currency,
      'p_rate': rate,
      'p_ref': ref,
      'p_fecha': fecha,
      'p_descripcion': descripcion,
      'p_importe': importe,
      'p_tipo': tipo,
      'p_concepto': concepto,
    });
  }

  /// Marca una línea del extracto como revisada sin crear ningún movimiento de banco, para que no se vuelva a
  /// ofrecer en la próxima importación (p. ej. un traspaso entre cuentas propias ya registrado por otro lado).
  static Future<void> marcarExtractoRevisado({required String banco, required String ref, required String fecha, required String descripcion, required double importe, required String tipo}) async {
    await _client.rpc('marcar_extracto_revisado', params: {'p_banco': banco, 'p_ref': ref, 'p_fecha': fecha, 'p_descripcion': descripcion, 'p_importe': importe, 'p_tipo': tipo});
  }

  static Future<void> updateComisionRegla({
    required int id,
    required DateTime vigenteDesde,
    required double porcentaje,
    int? diasSinComision,
    int? diasCargo,
    DateTime? cargosFacturasDesde,
    String? nota,
    String criterioSinComision = 'entrega',
    String criterioCargo = 'entrega',
  }) async {
    await _client.rpc('update_comision_regla', params: {
      'p_id': id,
      'p_vigente_desde': _dateIso(vigenteDesde),
      'p_porcentaje': porcentaje,
      'p_dias_sin': diasSinComision,
      'p_dias_cargo': diasCargo,
      'p_facturas_desde': cargosFacturasDesde == null ? null : _dateIso(cargosFacturasDesde),
      'p_nota': nota,
      'p_criterio_sin': criterioSinComision,
      'p_criterio_cargo': criterioCargo,
    });
  }

  /// Cambia lo que se descuenta cada mes de un cargo ya creado (plan de pago acordado con el aliado).
  static Future<void> updateComisionCargo(int id, double cuota) async {
    await _client.rpc('update_comision_cargo', params: {'p_id': id, 'p_cuota': cuota});
  }

  static Future<void> deleteComisionRegla(int id) async {
    await _client.rpc('delete_comision_regla', params: {'p_id': id});
  }

  static Future<List<Map<String, dynamic>>> getComisionCargos({int? sellerId}) async {
    final r = await _client.rpc('get_comision_cargos', params: {'p_seller': sellerId});
    return [for (final x in (r as List? ?? const [])) Map<String, dynamic>.from(x as Map)];
  }

  /// Cuentas bancarias en Bs con su saldo y la última tasa usada (para registrar gastos pagados desde el banco).
  static Future<Map<String, dynamic>> getBsAccounts() async {
    final r = await _client.rpc('get_bs_accounts');
    return Map<String, dynamic>.from(r as Map);
  }

  /// Gasto pagado en Bs desde una cuenta bancaria: el gasto y su comisión salen de la cuenta como dos egresos.
  static Future<void> registerBsGasto({
    required int accountId,
    required double amount,
    required double commission,
    required double rate,
    required String concept,
    int? truckId,
    String? expenseType,
    String? reference,
    String? notes,
  }) async {
    await _client.rpc('register_bs_gasto', params: {
      'p_account_id': accountId,
      'p_amount': amount,
      'p_commission': commission,
      'p_rate': rate,
      'p_concept': concept,
      'p_truck_id': truckId,
      'p_expense_type': expenseType,
      'p_reference': reference,
      'p_notes': notes,
    });
  }

  /// Cuentas de Bancolombia con su saldo y la última tasa usada (para registrar gastos pagados desde el banco).
  static Future<Map<String, dynamic>> getBancolombiaAccounts() async {
    final r = await _client.rpc('get_bancolombia_accounts');
    return Map<String, dynamic>.from(r as Map);
  }

  /// Gasto pagado en COP desde la cuenta de Bancolombia: sale del banco, no de la caja en efectivo.
  static Future<void> registerBancolombiaGasto({
    required int accountId,
    required double amount,
    required double rate,
    required String concept,
    int? truckId,
    String? expenseType,
    String? reference,
    String? notes,
  }) async {
    await _client.rpc('register_bancolombia_gasto', params: {
      'p_account_id': accountId,
      'p_amount': amount,
      'p_rate': rate,
      'p_concept': concept,
      'p_truck_id': truckId,
      'p_expense_type': expenseType,
      'p_reference': reference,
      'p_notes': notes,
    });
  }

  /// Todo el dinero recibido en efectivo (ingresos de Flujo de Caja) entre dos fechas, clasificado por origen.
  static Future<List<Map<String, dynamic>>> getIngresosEfectivo({DateTime? from, DateTime? to}) async {
    String? d(DateTime? x) => x == null ? null : '${x.year.toString().padLeft(4, '0')}-${x.month.toString().padLeft(2, '0')}-${x.day.toString().padLeft(2, '0')}';
    final r = await _client.rpc('get_ingresos_efectivo', params: {'p_from': d(from), 'p_to': d(to)});
    return [for (final e in (r as List)) Map<String, dynamic>.from(e as Map)];
  }

  static Future<PettyCashMovement?> insertCashReconciliation({
    required DateTime date,
    required String currency,
    required double openingBalance,
    required double totalIngresos,
    required double totalRetiros,
    required double closingBalance,
    required double amountToSafe,
    String? deliveredBy,
    String? receivedBy,
    Map<int, int>? billBreakdown,
    String? notes,
    double? countedAmount, // lo contado físicamente en la caja
    Map<int, int>? countedBreakdown,
    Map<String, double>? ingresosBreakdown, // ingresos del día por origen
  }) async {
    final d = '${date.year.toString().padLeft(4, '0')}-'
        '${date.month.toString().padLeft(2, '0')}-'
        '${date.day.toString().padLeft(2, '0')}';
    await _client.from('cash_reconciliations').upsert({
      'user_id': currentUserId,
      'reconciliation_date': d,
      'currency': currency,
      'opening_balance': openingBalance,
      'total_ingresos': totalIngresos,
      'total_retiros': totalRetiros,
      'closing_balance': closingBalance,
      'amount_to_safe': amountToSafe,
      'notes': notes,
      if (countedAmount != null) 'counted_amount': countedAmount,
      if (countedAmount != null) 'difference': countedAmount - closingBalance,
      if (countedBreakdown != null) 'counted_breakdown': countedBreakdown.map((k, v) => MapEntry(k.toString(), v)),
      if (ingresosBreakdown != null) 'ingresos_breakdown': ingresosBreakdown,
      'reconciled_by': deliveredBy,
    }, onConflict: 'user_id,reconciliation_date,currency');

    if (amountToSafe > 0) {
      return insertPettyCashDeposito(
        currency: currency,
        amount: amountToSafe,
        concept: 'Cuadre del $d — entrega a caja mayor',
        deliveredBy: deliveredBy,
        receivedBy: receivedBy,
        billBreakdown: billBreakdown,
        movementDate: date,
      );
    }
    return null;
  }

  static Future<List<Map<String, dynamic>>> getCashReconciliations() async {
    final userId = currentUserId;
    final response = await _client
        .from('cash_reconciliations')
        .select()
        .eq('user_id', userId!)
        .order('reconciliation_date', ascending: false);
    return (response as List).cast<Map<String, dynamic>>();
  }

  static Future<Map<String, dynamic>> getResumenFinanciero(int anio, int mes) async =>
      Map<String, dynamic>.from(await _client.rpc('get_resumen_financiero', params: {'p_anio': anio, 'p_mes': mes}) as Map);
  static Future<Map<String, dynamic>> getDiferencialCambiario({int? anio, int? mes}) async =>
      Map<String, dynamic>.from(await _client.rpc('get_diferencial_cambiario', params: {'p_anio': anio, 'p_mes': mes}) as Map);
  static Future<void> setResumenFinancieroSaldoInicial({required String cuenta, required String moneda, required DateTime fecha, required double saldo, String? nota}) async =>
      await _client.rpc('set_resumen_financiero_saldo_inicial', params: {
        'p_cuenta': cuenta,
        'p_moneda': moneda,
        'p_fecha': fecha.toIso8601String().split('T').first,
        'p_saldo': saldo,
        'p_nota': nota,
      });
}
