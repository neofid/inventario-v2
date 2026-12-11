import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:convert';
import 'supabase_service.dart';
import '../models/product.dart';
import '../models/supplier.dart';
import '../models/client.dart';
import '../models/stock_movement.dart';

/// Servicio de sincronización offline-first.
/// Guarda operaciones pendientes y las sube a Supabase cuando hay conexión.
class SyncService {
  static const _pendingOpsKey = 'pending_sync_operations';
  static StreamSubscription? _connectivitySubscription;
  static bool _isSyncing = false;

  /// Inicializa el listener de conectividad
  static void initialize() {
    // Escuchar cambios de conectividad
    _connectivitySubscription = Connectivity()
        .onConnectivityChanged
        .listen((List<ConnectivityResult> results) {
      if (results.any((r) => r != ConnectivityResult.none)) {
        // Hay internet, intentar sincronizar pendientes
        syncPending();
      }
    });

    // Intentar sincronizar al iniciar
    syncPending();
  }

  static void dispose() {
    _connectivitySubscription?.cancel();
  }

  /// Verifica si hay conexión a internet
  static Future<bool> hasConnection() async {
    try {
      final results = await Connectivity().checkConnectivity();
      return results.any((r) => r != ConnectivityResult.none);
    } catch (e) {
      return false;
    }
  }

  /// Agrega una operación pendiente a la cola
  static Future<void> _addPendingOperation(Map<String, dynamic> operation) async {
    final prefs = await SharedPreferences.getInstance();
    final pending = prefs.getStringList(_pendingOpsKey) ?? [];
    pending.add(jsonEncode(operation));
    await prefs.setStringList(_pendingOpsKey, pending);
  }

  /// Obtiene el número de operaciones pendientes
  static Future<int> getPendingCount() async {
    final prefs = await SharedPreferences.getInstance();
    final pending = prefs.getStringList(_pendingOpsKey) ?? [];
    return pending.length;
  }

  /// Sincroniza todas las operaciones pendientes con Supabase
  /// Prioriza: inserts antes que updates/deletes, productos antes que movimientos
  static Future<bool> syncPending() async {
    if (_isSyncing) return false;
    _isSyncing = true;

    try {
      final hasNet = await hasConnection();
      if (!hasNet) {
        _isSyncing = false;
        return false;
      }

      final prefs = await SharedPreferences.getInstance();
      final pending = prefs.getStringList(_pendingOpsKey) ?? [];

      if (pending.isEmpty) {
        _isSyncing = false;
        return true;
      }

      debugPrint('Sincronizando ${pending.length} operaciones pendientes...');

      // Decodificar todas las operaciones
      final operations = pending
          .map((opJson) => jsonDecode(opJson) as Map<String, dynamic>)
          .toList();

      // Ordenar por prioridad: inserts primero, luego updates, luego deletes
      // Dentro de cada tipo: productos primero, luego movimientos
      operations.sort((a, b) {
        final typeOrder = {'insert': 0, 'update': 1, 'delete': 2};
        final entityOrder = {'product': 0, 'supplier': 1, 'client': 2, 'category': 3, 'movement': 4};
        
        final aTypeOrder = typeOrder[a['type']] ?? 99;
        final bTypeOrder = typeOrder[b['type']] ?? 99;
        
        if (aTypeOrder != bTypeOrder) return aTypeOrder.compareTo(bTypeOrder);
        
        final aEntityOrder = entityOrder[a['entity']] ?? 99;
        final bEntityOrder = entityOrder[b['entity']] ?? 99;
        
        return aEntityOrder.compareTo(bEntityOrder);
      });

      final failed = <String>[];

      for (final op in operations) {
        try {
          await _executeSyncOperation(op);
        } catch (e) {
          debugPrint('Error sincronizando operación: $e');
          failed.add(jsonEncode(op));
        }
      }

      // Guardar solo las que fallaron
      await prefs.setStringList(_pendingOpsKey, failed);

      if (failed.isEmpty) {
        debugPrint('Sincronización completada exitosamente');
      } else {
        debugPrint('${failed.length} operaciones pendientes por reintentar');
      }

      _isSyncing = false;
      return failed.isEmpty;
    } catch (e) {
      debugPrint('Error en sincronización: $e');
      _isSyncing = false;
      return false;
    }
  }

  /// Ejecuta una operación de sincronización individual
  static Future<void> _executeSyncOperation(Map<String, dynamic> op) async {
    final type = op['type'] as String;
    final entity = op['entity'] as String;
    final data = op['data'] as Map<String, dynamic>;

    switch ('$entity:$type') {
      case 'product:insert':
        await SupabaseService.insertProduct(Product.fromMap(data));
        break;
      case 'product:update':
        await SupabaseService.updateProduct(Product.fromMap(data));
        break;
      case 'product:delete':
        await SupabaseService.deleteProduct(data['id']);
        break;
      case 'supplier:insert':
        await SupabaseService.insertSupplier(Supplier.fromMap(data));
        break;
      case 'supplier:update':
        await SupabaseService.updateSupplier(Supplier.fromMap(data));
        break;
      case 'supplier:delete':
        await SupabaseService.deleteSupplier(data['id']);
        break;
      case 'client:insert':
        await SupabaseService.insertClient(Client.fromMap(data));
        break;
      case 'client:update':
        await SupabaseService.updateClient(Client.fromMap(data));
        break;
      case 'client:delete':
        await SupabaseService.deleteClient(data['id']);
        break;
      case 'category:insert':
        await SupabaseService.insertCategory(data['name']);
        break;
      case 'movement:insert':
        final movement = StockMovement.fromMap(data);
        final newAverageCost = data['new_average_cost'] as double?;
        await SupabaseService.recordStockMovement(movement,
            newAverageCost: newAverageCost);
        break;
    }
  }

  // ==================== MÉTODOS PÚBLICOS PARA EL PROVIDER ====================

  /// Guarda localmente y encola para Supabase
  static Future<void> enqueueProductInsert(Product product) async {
    await _addPendingOperation({
      'type': 'insert',
      'entity': 'product',
      'data': product.toMap(),
    });
    _trySyncNow();
  }

  static Future<void> enqueueProductUpdate(Product product) async {
    await _addPendingOperation({
      'type': 'update',
      'entity': 'product',
      'data': product.toMap(),
    });
    _trySyncNow();
  }

  static Future<void> enqueueProductDelete(int id) async {
    await _addPendingOperation({
      'type': 'delete',
      'entity': 'product',
      'data': {'id': id},
    });
    _trySyncNow();
  }

  static Future<void> enqueueSupplierInsert(Supplier supplier) async {
    await _addPendingOperation({
      'type': 'insert',
      'entity': 'supplier',
      'data': supplier.toMap(),
    });
    _trySyncNow();
  }

  static Future<void> enqueueSupplierUpdate(Supplier supplier) async {
    await _addPendingOperation({
      'type': 'update',
      'entity': 'supplier',
      'data': supplier.toMap(),
    });
    _trySyncNow();
  }

  static Future<void> enqueueSupplierDelete(int id) async {
    await _addPendingOperation({
      'type': 'delete',
      'entity': 'supplier',
      'data': {'id': id},
    });
    _trySyncNow();
  }

  static Future<void> enqueueClientInsert(Client client) async {
    await _addPendingOperation({
      'type': 'insert',
      'entity': 'client',
      'data': client.toMap(),
    });
    _trySyncNow();
  }

  static Future<void> enqueueClientUpdate(Client client) async {
    await _addPendingOperation({
      'type': 'update',
      'entity': 'client',
      'data': client.toMap(),
    });
    _trySyncNow();
  }

  static Future<void> enqueueClientDelete(int id) async {
    await _addPendingOperation({
      'type': 'delete',
      'entity': 'client',
      'data': {'id': id},
    });
    _trySyncNow();
  }

  static Future<void> enqueueCategoryInsert(String name) async {
    await _addPendingOperation({
      'type': 'insert',
      'entity': 'category',
      'data': {'name': name},
    });
    _trySyncNow();
  }

  static Future<void> enqueueMovementInsert(
      StockMovement movement, double? newAverageCost) async {
    final data = movement.toMap();
    data['new_average_cost'] = newAverageCost;
    await _addPendingOperation({
      'type': 'insert',
      'entity': 'movement',
      'data': data,
    });
    _trySyncNow();
  }

  /// Intenta sincronizar inmediatamente en segundo plano
  static void _trySyncNow() {
    Future.delayed(const Duration(milliseconds: 500), () => syncPending());
  }
}
