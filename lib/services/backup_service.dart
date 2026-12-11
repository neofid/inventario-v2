import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:share_plus/share_plus.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'supabase_service.dart';

// Importaciones condicionales para evitar errores de compilación web/móvil
import 'backup_service_web.dart' if (dart.library.io) 'backup_service_io.dart'
    as platform;

class BackupService {
  static SupabaseClient get _client => Supabase.instance.client;
  static String? get _userId => _client.auth.currentUser?.id;

  static Future<bool> createBackup() async {
    try {
      final userId = _userId;
      if (userId == null) return false;

      final results = await Future.wait([
        _client.from('products').select().eq('user_id', userId),
        _client.from('categories').select().eq('user_id', userId),
        _client.from('suppliers').select().eq('user_id', userId),
        _client.from('clients').select().eq('user_id', userId),
        _client.from('stock_movements').select().eq('user_id', userId),
      ]);

      final backupData = {
        'version': 9,
        'timestamp': DateTime.now().toIso8601String(),
        'user_id': userId,
        'data': {
          'products': results[0],
          'categories': results[1],
          'suppliers': results[2],
          'clients': results[3],
          'stock_movements': results[4],
        },
      };

      final jsonString = const JsonEncoder.withIndent('  ').convert(backupData);

      if (kIsWeb) {
        platform.downloadFile('backup_inventario.json', jsonString);
        return true;
      }

      await Share.share(jsonString, subject: 'backup_inventario.json');
      return true;
    } catch (e) {
      debugPrint('Error al crear backup: $e');
      return false;
    }
  }

  static Future<String> restoreBackup() async {
    try {
      final userId = _userId;
      if (userId == null) return 'Error: No hay sesión activa';

      final Uint8List? bytes = await platform.pickJsonFile();
      if (bytes == null) return 'Operación cancelada';

      final jsonString = utf8.decode(bytes);
      final backupData = jsonDecode(jsonString) as Map<String, dynamic>;

      if (!backupData.containsKey('data') || !backupData.containsKey('version')) {
        return 'Error: El archivo no es un backup válido';
      }

      final data = backupData['data'] as Map<String, dynamic>;

      if (data['categories'] != null) {
        for (final row in data['categories'] as List) {
          final name = (row as Map<String, dynamic>)['name'] as String?;
          if (name != null) await SupabaseService.insertCategory(name);
        }
      }
      if (data['suppliers'] != null) {
        for (final row in data['suppliers'] as List) {
          final m = Map<String, dynamic>.from(row as Map)
            ..['user_id'] = userId
            ..remove('id');
          await _client.from('suppliers').insert(m);
        }
      }
      if (data['clients'] != null) {
        for (final row in data['clients'] as List) {
          final m = Map<String, dynamic>.from(row as Map)
            ..['user_id'] = userId
            ..remove('id');
          await _client.from('clients').insert(m);
        }
      }
      if (data['products'] != null) {
        for (final row in data['products'] as List) {
          final m = Map<String, dynamic>.from(row as Map)
            ..['user_id'] = userId
            ..remove('id');
          await _client.from('products').insert(m);
        }
      }
      if (data['stock_movements'] != null) {
        for (final row in data['stock_movements'] as List) {
          final m = Map<String, dynamic>.from(row as Map)
            ..['user_id'] = userId
            ..remove('id');
          await _client.from('stock_movements').insert(m);
        }
      }

      final productCount = (data['products'] as List?)?.length ?? 0;
      final movementCount = (data['stock_movements'] as List?)?.length ?? 0;
      return 'Restauración exitosa: $productCount productos, $movementCount movimientos';
    } catch (e) {
      debugPrint('Error al restaurar backup: $e');
      return 'Error al restaurar: $e';
    }
  }
}
