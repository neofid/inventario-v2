import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../utils/app_visible.dart';
import 'offline_despachador.dart';
import 'offline_store.dart';
import 'supabase_service.dart';

/// Fotos de comprobantes tomadas sin internet: quedan en el teléfono y se suben al sincronizar.
/// En la lista de fotos del pago se guardan como "local:ID" hasta que se suben.
class OfflinePhotos {
  OfflinePhotos._();
  static const prefix = 'local:';
  static bool isLocal(String url) => url.startsWith(prefix);

  static Future<String> save(Uint8List bytes, String ext) async {
    final id = OfflineStore.newId();
    final sp = await SharedPreferences.getInstance();
    await sp.setString('offline_photo|$id', '$ext|${base64Encode(bytes)}');
    return '$prefix$id';
  }

  static Future<({Uint8List bytes, String ext})?> read(String url) async {
    try {
      final raw = (await SharedPreferences.getInstance()).getString('offline_photo|${url.substring(prefix.length)}');
      if (raw == null) return null;
      final i = raw.indexOf('|');
      return (bytes: base64Decode(raw.substring(i + 1)), ext: raw.substring(0, i));
    } catch (_) {
      return null;
    }
  }

  static Future<void> remove(String url) async {
    try {
      await (await SharedPreferences.getInstance()).remove('offline_photo|${url.substring(prefix.length)}');
    } catch (_) {}
  }
}

/// Algo que el vendedor hizo sin internet y que todavía no llegó al servidor (un cobro o un cambio de clientes).
class PendingAction {
  final String ref; // identificador único: el servidor lo ejecuta una sola vez aunque se reintente
  final String userId;
  final String kind; // cobro | cliente_nuevo | cliente_edit
  final String label;
  final DateTime createdAt;
  final Map<String, dynamic> payload;
  String? error; // motivo si el servidor lo rechazó (no es falta de internet)

  PendingAction({required this.ref, required this.userId, required this.kind, required this.label, required this.createdAt, required this.payload, this.error});

  Map<String, dynamic> toJson() => {'ref': ref, 'userId': userId, 'kind': kind, 'label': label, 'createdAt': createdAt.toIso8601String(), 'payload': payload, 'error': error};

  factory PendingAction.fromJson(Map<String, dynamic> j) => PendingAction(
        ref: j['ref'] as String,
        userId: j['userId'] as String,
        kind: j['kind'] as String,
        label: j['label'] as String? ?? '',
        createdAt: DateTime.parse(j['createdAt'] as String),
        payload: Map<String, dynamic>.from(j['payload'] as Map),
        error: j['error'] as String?,
      );
}

/// Cola local de cobros y cambios de clientes hechos sin señal. Se envía sola, en orden, al volver internet.
class PendingActions extends ChangeNotifier {
  PendingActions._();
  static final PendingActions instance = PendingActions._();
  static const _prefsKey = 'pending_actions_v1';

  final List<PendingAction> _all = [];
  bool _loaded = false;
  bool _syncing = false;
  Timer? _timer;
  StreamSubscription<List<ConnectivityResult>>? _conn;

  String? get _uid => Supabase.instance.client.auth.currentUser?.id;
  List<PendingAction> get items => _all.where((p) => p.userId == _uid).toList();
  int get count => items.length;
  bool get syncing => _syncing;

  Future<void> _load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final raw = (await SharedPreferences.getInstance()).getString(_prefsKey);
      if (raw != null) _all.addAll((jsonDecode(raw) as List).map((e) => PendingAction.fromJson(Map<String, dynamic>.from(e as Map))));
    } catch (_) {}
  }

  Future<void> _persist() async {
    try {
      final p = await SharedPreferences.getInstance();
      if (_all.isEmpty) {
        await p.remove(_prefsKey);
      } else {
        await p.setString(_prefsKey, jsonEncode(_all.map((e) => e.toJson()).toList()));
      }
    } catch (_) {}
  }

  Future<void> start() async {
    await _load();
    notifyListeners();
    _timer ??= Timer.periodic(const Duration(seconds: 30), (_) {
      if (appIsVisible()) sync();
    });
    _conn ??= Connectivity().onConnectivityChanged.listen((r) {
      if (r.any((x) => x != ConnectivityResult.none)) sync();
    });
    unawaited(sync());
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
    _conn?.cancel();
    _conn = null;
  }

  /// Guarda una acción. [replaceKey]: si ya hay una igual sin enviar (p. ej. otra edición del mismo cliente), la reemplaza: gana la última.
  Future<void> add(PendingAction a, {String? replaceKey}) async {
    await _load();
    if (replaceKey != null) _all.removeWhere((x) => x.userId == a.userId && x.kind == a.kind && x.payload['_key'] == replaceKey);
    if (replaceKey != null) a.payload['_key'] = replaceKey;
    _all.add(a);
    await _persist();
    notifyListeners();
    unawaited(start());
  }

  Future<void> remove(String ref) async {
    final gone = _all.where((p) => p.ref == ref).toList();
    _all.removeWhere((p) => p.ref == ref);
    await _persist();
    for (final g in gone) {
      for (final v in ((g.payload['params'] as Map?)?.values ?? const [])) {
        if (v is String && OfflinePhotos.isLocal(v)) await OfflinePhotos.remove(v);
      }
      for (final l in (g.payload['lines'] as List? ?? const [])) {
        for (final ph in ((l as Map)['photos'] as List? ?? const [])) {
          if (OfflinePhotos.isLocal('$ph')) await OfflinePhotos.remove('$ph');
        }
      }
      for (final k in const ['localPhoto', 'localSignature']) {
        final v = g.payload[k];
        if (v is String && OfflinePhotos.isLocal(v)) await OfflinePhotos.remove(v);
      }
    }
    notifyListeners();
  }

  Future<void> sync() async {
    if (_syncing) return;
    await _load();
    if (items.isEmpty) return;
    _syncing = true;
    notifyListeners();
    final done = <String>[];
    try {
      if (!await OfflineStore.ensureSession()) return; // sin internet o sin sesión válida todavía: se reintenta luego
      for (final a in items) {
        if (a.error != null) continue; // lo rechazó el servidor: espera a que el vendedor lo revise o elimine
        try {
          await _send(a);
          await remove(a.ref);
          done.add(a.label);
          unawaited(AppNotifications.instance.add('ok', 'Enviado: ${a.label}', 'Sincronizado'));
        } catch (e) {
          final rejected = e is PostgrestException || e is AuthException || (e is StorageException && e.statusCode != null && e.statusCode != '0');
          if (!rejected && OfflineStore.isNetworkError(e)) break;
          a.error = e is PostgrestException ? e.message : (e is StorageException ? e.message : '$e');
          unawaited(AppNotifications.instance.add('error', 'No se pudo enviar: ${a.label}', '${a.error}'));
          await _persist();
          notifyListeners();
        }
      }
    } finally {
      _syncing = false;
      notifyListeners();
    }
  }

  static const _fileKeys = {'photo_url': 'foto', 'rif_doc_url': 'rif', 'commercial_ref': 'refcom', 'p_photo_url': 'foto', 'p_rif_doc_url': 'rif', 'p_commercial_ref': 'refcom'};

  /// Sube los archivos del cliente que se guardaron en el teléfono (foto del local, RIF, referencia comercial) y los cambia por su dirección.
  Future<void> _uploadClientFiles(PendingAction a) async {
    final params = Map<String, dynamic>.from(a.payload['params'] as Map);
    var changed = false;
    for (final e in _fileKeys.entries) {
      final v = params[e.key];
      if (v is! String || !OfflinePhotos.isLocal(v)) continue;
      final ph = await OfflinePhotos.read(v);
      if (ph == null) {
        params[e.key] = null; // el archivo ya no está en el teléfono: el cliente se envía sin él
      } else {
        params[e.key] = await SupabaseService.uploadClientFile(ph.bytes, ph.ext, prefix: e.value);
        await OfflinePhotos.remove(v);
      }
      changed = true;
    }
    if (changed) {
      a.payload['params'] = params;
      await _persist();
    }
  }

  Future<void> _send(PendingAction a) async {
    final p = a.payload;
    switch (a.kind) {
      case 'cobro':
        // primero se suben las fotos guardadas en el teléfono y se cambian por su dirección
        final lines = [for (final l in (p['lines'] as List)) Map<String, dynamic>.from(l as Map)];
        for (final l in lines) {
          final photos = [for (final x in (l['photos'] as List? ?? const [])) '$x'];
          for (var i = 0; i < photos.length; i++) {
            if (!OfflinePhotos.isLocal(photos[i])) continue;
            final ph = await OfflinePhotos.read(photos[i]);
            if (ph == null) throw 'No se encontró en el teléfono una foto del comprobante. Elimina este cobro y regístralo de nuevo.';
            photos[i] = await SupabaseService.uploadCobranzaBytes(ph.bytes, ph.ext);
          }
          l['photos'] = photos;
        }
        p['lines'] = lines; // si falla más adelante, no se vuelven a subir
        await _persist();
        await SupabaseService.registerCobranzaMultiFromDrafts(
          ref: a.ref,
          cuentaIds: [for (final x in (p['cuentaIds'] as List)) (x as num).toInt()],
          lines: lines,
          note: p['note'] as String?,
          immediate: p['immediate'] == true,
          clientId: (p['clientId'] as num?)?.toInt(),
        );
        break;
      case 'cliente_edit':
        await _uploadClientFiles(a);
        await SupabaseService.sendClientUpdate(Map<String, dynamic>.from(p['params'] as Map));
        break;
      case 'cliente_nuevo':
        await _uploadClientFiles(a);
        await SupabaseService.sendClientCreate(a.ref, Map<String, dynamic>.from(p['params'] as Map));
        break;
      case 'pedido_en_ruta':
        await SupabaseService.advanceRolePedido((p['pedidoId'] as num).toInt(), 'en_ruta');
        await DeliveryOverrides.clearStatus((p['pedidoId'] as num).toInt());
        break;
      case 'delivery_item_qty':
        await SupabaseService.setRoleDeliveryItemQty(
          pedidoId: (p['pedidoId'] as num).toInt(),
          itemId: (p['itemId'] as num).toInt(),
          qty: (p['qty'] as num).toInt(),
          reason: p['reason'] as String?,
        );
        await DeliveryOverrides.clearItem((p['pedidoId'] as num).toInt(), (p['itemId'] as num).toInt());
        break;
      case 'entrega':
        final pedidoId = (p['pedidoId'] as num).toInt();
        var photoUrl = p['photoUrl'] as String?;
        var signatureUrl = p['signatureUrl'] as String?;
        final localPhoto = p['localPhoto'] as String?;
        final localSignature = p['localSignature'] as String?;
        if (photoUrl == null && localPhoto != null) {
          final ph = await OfflinePhotos.read(localPhoto);
          if (ph == null) throw 'No se encontró en el teléfono la foto de la entrega. Elimina este pendiente y márcala de nuevo.';
          photoUrl = await SupabaseService.uploadDeliveryPhotoBytes(ph.bytes, ph.ext, pedidoId);
          if (photoUrl == null) throw 'No se pudo subir la foto de la entrega';
          p['photoUrl'] = photoUrl;
          await _persist();
        }
        if (signatureUrl == null && localSignature != null) {
          final sig = await OfflinePhotos.read(localSignature);
          if (sig == null) throw 'No se encontró en el teléfono la firma de la entrega. Elimina este pendiente y márcala de nuevo.';
          signatureUrl = await SupabaseService.uploadDeliverySignature(sig.bytes, pedidoId);
          if (signatureUrl == null) throw 'No se pudo subir la firma de la entrega';
          p['signatureUrl'] = signatureUrl;
          await _persist();
        }
        await SupabaseService.deliverRolePedido(
          pedidoId: pedidoId,
          photoUrl: photoUrl!,
          signatureUrl: signatureUrl!,
          receivedBy: p['receivedBy'] as String?,
          reference: p['reference'] as String?,
        );
        if (localPhoto != null) await OfflinePhotos.remove(localPhoto);
        if (localSignature != null) await OfflinePhotos.remove(localSignature);
        await DeliveryOverrides.clear(pedidoId);
        break;
      default:
        throw 'Acción desconocida: ${a.kind}';
    }
  }
}
