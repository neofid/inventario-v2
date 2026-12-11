import '../utils/app_visible.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'supabase_service.dart';
import '../widgets/cached_photo.dart';

/// Trabajo sin conexión de las cuentas de rol (vendedor, etc.):
///  - Lecturas: cada consulta exitosa se guarda en el dispositivo; si no hay internet se usa la última copia.
///  - Escrituras: los pedidos creados sin conexión quedan en una cola local ([PendingPedidos]) y se envían solos
///    al volver internet, sin duplicarse (cada pedido lleva un identificador propio).
class OfflineStore {
  OfflineStore._();

  /// true cuando la última lectura salió de la copia local (no hay internet).
  static final ValueNotifier<bool> offline = ValueNotifier(false);

  /// Última vez que se leyeron datos del servidor (para decir "datos de hoy 8:15 a. m." cuando no hay señal).
  static final ValueNotifier<DateTime?> lastSync = ValueNotifier(null);
  static DateTime? _lastSyncSaved;

  static Future<void> _markSynced() async {
    final now = DateTime.now();
    lastSync.value = now;
    if (_lastSyncSaved != null && now.difference(_lastSyncSaved!).inSeconds < 60) return;
    _lastSyncSaved = now;
    try {
      (await SharedPreferences.getInstance()).setString('last_sync|$_uid', now.toIso8601String());
    } catch (_) {}
  }

  static Future<void> loadLastSync() async {
    try {
      final raw = (await SharedPreferences.getInstance()).getString('last_sync|$_uid');
      if (raw != null && lastSync.value == null) lastSync.value = DateTime.tryParse(raw);
    } catch (_) {}
  }

  /// Un error de red es cualquier fallo que NO viene de la base de datos ni del inicio de sesión
  /// (esos son respuestas reales del servidor: permisos, reglas, datos inválidos).
  static bool isNetworkError(Object e) => e is! PostgrestException && e is! AuthException && e is! FormatException && e is! ArgumentError;

  /// Copia propia de la sesión: si la app se abre sin internet con la sesión vencida, Supabase no puede renovarla y la
  /// descarta (mandaría a iniciar sesión, algo imposible sin señal). Con esta copia la sesión se conserva y se renueva sola
  /// al volver internet. Solo se borra al cerrar sesión o si el servidor la rechaza.
  static const _sessKey = 'offline_session_v1';

  static Future<void> keepSession() async {
    final auth = Supabase.instance.client.auth;
    try {
      final sp = await SharedPreferences.getInstance();
      final s = auth.currentSession;
      if (s != null) await sp.setString(_sessKey, jsonEncode(s.toJson()));
      auth.onAuthStateChange.listen((d) async {
        try {
          final sp2 = await SharedPreferences.getInstance();
          if (d.event == AuthChangeEvent.signedOut) {
            await sp2.remove(_sessKey);
          } else if (d.session != null) {
            await sp2.setString(_sessKey, jsonEncode(d.session!.toJson()));
          }
        } catch (_) {}
      });
      if (auth.currentSession == null) {
        final raw = sp.getString(_sessKey);
        if (raw != null) {
          await auth.setInitialSession(raw);
          unawaited(auth.refreshSession().then((_) {}, onError: (_) {})); // si el servidor la rechaza, se cierra sola
        }
      }
    } catch (_) {}
  }

  static Timer? _warmTimer;
  static StreamSubscription<List<ConnectivityResult>>? _warmConn;
  static bool _warming = false;

  /// Deja guardado en el teléfono todo lo que el vendedor necesita para trabajar sin señal (clientes, productos, pedidos,
  /// cuentas por cobrar, cobros, créditos, métodos de pago y tasas). Se repite cada 10 minutos y cada vez que vuelve internet.
  static void startWarming() {
    unawaited(loadLastSync());
    unawaited(AppNotifications.instance.load());
    // sin prisa: los primeros segundos son de la pantalla que el vendedor acaba de abrir (productos, clientes, pedidos)
    Future.delayed(const Duration(seconds: 25), warmVendor);
    _warmTimer ??= Timer.periodic(const Duration(minutes: 10), (_) {
      if (appIsVisible()) warmVendor();
    });
    _warmConn ??= Connectivity().onConnectivityChanged.listen((r) {
      final on = r.any((x) => x != ConnectivityResult.none);
      if (!on) offline.value = true; // se perdió la señal: la franja lo avisa enseguida
      if (on) warmVendor();
    });
    Connectivity().checkConnectivity().then((r) {
      if (!r.any((x) => x != ConnectivityResult.none)) offline.value = true;
    }).catchError((_) {});
  }

  static void stopWarming() {
    _warmTimer?.cancel();
    _warmTimer = null;
    _warmConn?.cancel();
    _warmConn = null;
  }

  static Timer? _warmTimerD;
  static StreamSubscription<List<ConnectivityResult>>? _warmConnD;
  static bool _warmingD = false;

  /// Avance de la descarga para el despachador (null = no está descargando). Para mostrar un "72%" en vez de
  /// dejarlo adivinar si ya terminó o si falta.
  static final ValueNotifier<({int done, int total})?> warmProgress = ValueNotifier(null);

  /// Despachador: deja guardado en el teléfono todo lo de sus rutas activas (paradas, datos del pedido,
  /// artículos a entregar, bultos) para que pueda ver y despachar cualquier pedido sin señal, aunque no lo
  /// haya abierto antes. Arranca de inmediato al abrir la app, se repite cada 30 minutos y cada vez que vuelve internet.
  static void startWarmingDespachador() {
    unawaited(loadLastSync());
    unawaited(warmDespachador());
    _warmTimerD ??= Timer.periodic(const Duration(minutes: 30), (_) {
      if (appIsVisible()) warmDespachador();
    });
    _warmConnD ??= Connectivity().onConnectivityChanged.listen((r) {
      final on = r.any((x) => x != ConnectivityResult.none);
      if (!on) offline.value = true;
      if (on) warmDespachador();
    });
    Connectivity().checkConnectivity().then((r) {
      if (!r.any((x) => x != ConnectivityResult.none)) offline.value = true;
    }).catchError((_) {});
  }

  static Future<void> warmDespachador() async {
    if (_warmingD || _uid == null) return;
    _warmingD = true;
    try {
      try {
        await SupabaseService.getPedidoScanRequired();
      } catch (_) {}
      final rutas = <dynamic>[];
      try {
        rutas.addAll(await SupabaseService.getRoleRutas());
      } catch (_) {
        return;
      }
      // solo las rutas que todavía tienen algo por entregar; no tiene sentido precargar una ruta ya terminada
      final activas = rutas.where((r) => !r.allDone).take(5).toList();
      if (activas.isEmpty) return;
      // primero se piden las paradas de cada ruta (para saber cuánto falta en total) y luego se descarga cada
      // pedido, avisando el avance real en vez de dejar al despachador sin saber si ya terminó o sigue a medias.
      final stopsByRuta = <dynamic, List<int>>{};
      for (final ruta in activas) {
        try {
          final stops = await SupabaseService.getRoleRutaStops(ruta.id);
          stopsByRuta[ruta] = [for (final s in stops) if (!s.isRemoved && !s.isDelivered) s.pedidoId];
        } catch (_) {
          stopsByRuta[ruta] = const [];
        }
      }
      final total = activas.length * 2 + stopsByRuta.values.fold<int>(0, (s, l) => s + l.length);
      if (total == 0) return;
      var done = 0;
      warmProgress.value = (done: 0, total: total);
      for (final ruta in activas) {
        if (offline.value) break;
        try {
          await SupabaseService.getRoleRutaWarehouse(ruta.id);
        } catch (_) {}
        try {
          await SupabaseService.getRoleRutaPlan(ruta.id);
        } catch (_) {}
        done += 2;
        warmProgress.value = (done: done, total: total);
        final pendientes = stopsByRuta[ruta] ?? const [];
        for (var i = 0; i < pendientes.length; i += 2) {
          if (offline.value) break;
          await Future.wait([
            for (final id in pendientes.skip(i).take(2))
              () async {
                try {
                  await SupabaseService.getRolePedidoDelivery(id);
                  await SupabaseService.getRoleDeliveryItems(id);
                  await SupabaseService.getRolePedidoBultos(id);
                } catch (_) {}
                done++;
                warmProgress.value = (done: done, total: total);
              }(),
          ]);
        }
      }
      if (!offline.value) {
        unawaited(AppNotifications.instance.add('ok', 'Rutas listas para trabajar sin señal', '${activas.length} ruta${activas.length == 1 ? '' : 's'} descargada${activas.length == 1 ? '' : 's'}'));
      }
    } finally {
      _warmingD = false;
      // se deja ver el 100% un momento antes de ocultar la barra
      Future.delayed(const Duration(seconds: 2), () {
        if (!_warmingD) warmProgress.value = null;
      });
    }
  }

  static bool _photosBusy = false;

  /// Descarga al teléfono la primera foto de cada producto, de a 4 a la vez (no se repite si ya están guardadas).
  static Future<void> warmPhotos(List<dynamic> products) async {
    if (_photosBusy || offline.value) return;
    _photosBusy = true;
    try {
      final urls = <String>{for (final p in products) if (p.imageUrls.isNotEmpty) p.imageUrls.first as String}.toList();
      for (var i = 0; i < urls.length; i += 4) {
        if (offline.value) break;
        await Future.wait([for (final u in urls.skip(i).take(4)) PhotoCache.prefetch(u)]);
      }
    } finally {
      _photosBusy = false;
    }
  }

  static Future<void> warmVendor() async {
    if (_warming || _uid == null) return;
    _warming = true;
    try {
      Future<void> go(Future<dynamic> Function() f) async {
        try {
          await f();
        } catch (_) {}
      }

      // de a pocas consultas a la vez, para no frenar lo que el vendedor está haciendo en ese momento
      final steps = <Future<dynamic> Function()>[
        SupabaseService.getRoleProducts,
        SupabaseService.getRoleClients,
        SupabaseService.getRolePedidos,
        SupabaseService.getRoleCxc,
        SupabaseService.getRoleCobranzas,
        SupabaseService.getClientCredits,
        SupabaseService.getCobranzaRates,
        SupabaseService.getPaymentSetup,
        SupabaseService.canConfirmCobros,
        SupabaseService.getRoleZones,
        SupabaseService.getRoleSellers,
      ];
      for (var i = 0; i < steps.length; i += 2) {
        await Future.wait([for (final f in steps.skip(i).take(2)) go(f)]);
      }
      // Fotos de todos los productos (la primera de cada uno): así el catálogo completo se ve sin internet.
      try {
        await warmPhotos(await SupabaseService.getRoleProducts());
      } catch (_) {}
      // Productos de los pedidos recientes del vendedor, para ver su detalle sin señal.
      try {
        final peds = await SupabaseService.getRolePedidos();
        final pids = [for (final p in peds.take(60)) p.id];
        for (var i = 0; i < pids.length; i += 2) {
          if (offline.value) break;
          await Future.wait([for (final id in pids.skip(i).take(2)) go(() => SupabaseService.getRolePedidoItems(id))]);
        }
      } catch (_) {}
      // Abonos de cada factura con pagos (primero las abiertas), para ver el detalle sin señal; de a pocas a la vez.
      try {
        final cxc = await SupabaseService.getRoleCxc();
        final withPays = [for (final c in cxc) if (c.abonosCount > 0) c]..sort((x, y) => (x.status == 'pagado' ? 1 : 0).compareTo(y.status == 'pagado' ? 1 : 0));
        final ids = [for (final c in withPays.take(200)) c.id];
        for (var i = 0; i < ids.length; i += 2) {
          if (offline.value) break; // se perdió la señal: no tiene sentido seguir
          await Future.wait([for (final id in ids.skip(i).take(2)) go(() => SupabaseService.getRoleCxcAbonos(id))]);
        }
      } catch (_) {}
    } finally {
      _warming = false;
    }
  }

  /// Renueva la sesión si venció. false = todavía no hay internet (o no hay sesión): se reintenta más tarde.
  static Future<bool> ensureSession() async {
    final auth = Supabase.instance.client.auth;
    final s = auth.currentSession;
    if (s == null) return false;
    if (!s.isExpired) return true;
    try {
      await auth.refreshSession();
      return auth.currentSession != null;
    } catch (_) {
      return false;
    }
  }

  static String? get _uid => Supabase.instance.client.auth.currentUser?.id;

  static String _key(String fn, Map<String, dynamic>? params) => 'offline_cache_v1|$_uid|$fn|${params == null ? '' : jsonEncode(params)}';

  /// Llama a la función RPC; si hay internet guarda la respuesta, y si no, devuelve la última guardada.
  /// [paged]: la función devuelve una lista que puede pasar de 1.000 filas (el servidor corta ahí): se pide por páginas.
  static Future<dynamic> cachedRpc(String fn, {Map<String, dynamic>? params, bool paged = false}) async {
    final key = _key(fn, params);
    try {
      final data = paged ? await _rpcAll(fn, params) : await Supabase.instance.client.rpc(fn, params: params);
      offline.value = false;
      unawaited(_markSynced());
      unawaited(_save(key, data));
      return data;
    } catch (e) {
      if (isNetworkError(e)) {
        final cached = await _read(key);
        if (cached != null) {
          offline.value = true;
          return cached;
        }
      }
      rethrow;
    }
  }

  static Future<List<dynamic>> _rpcAll(String fn, Map<String, dynamic>? params) async {
    const page = 1000;
    final out = <dynamic>[];
    for (var from = 0;; from += page) {
      final rows = await Supabase.instance.client.rpc(fn, params: params).range(from, from + page - 1) as List;
      out.addAll(rows);
      if (rows.length < page) break;
    }
    return out;
  }

  static Future<void> _save(String key, dynamic data) async {
    try {
      (await SharedPreferences.getInstance()).setString(key, jsonEncode(data));
    } catch (_) {}
  }

  static Future<dynamic> _read(String key) async {
    try {
      final raw = (await SharedPreferences.getInstance()).getString(key);
      return raw == null ? null : jsonDecode(raw);
    } catch (_) {
      return null;
    }
  }

  /// Identificador único para que un reintento no duplique el pedido (UUID v4).
  static String newId() {
    final r = Random.secure();
    final b = List<int>.generate(16, (_) => r.nextInt(256));
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    String h(int i) => b[i].toRadixString(16).padLeft(2, '0');
    return '${h(0)}${h(1)}${h(2)}${h(3)}-${h(4)}${h(5)}-${h(6)}${h(7)}-${h(8)}${h(9)}-${h(10)}${h(11)}${h(12)}${h(13)}${h(14)}${h(15)}';
  }
}

/// Un aviso para el vendedor: algo se envió, algo cambió de precio o algo no se pudo enviar. Queda en la campanita/panel.
class AppNote {
  final String kind; // ok | price | error
  final String title;
  final String sub;
  final DateTime at;
  AppNote(this.kind, this.title, this.sub, this.at);
  Map<String, dynamic> toJson() => {'k': kind, 't': title, 's': sub, 'a': at.toIso8601String()};
  factory AppNote.fromJson(Map<String, dynamic> j) => AppNote(j['k'] as String, j['t'] as String, j['s'] as String? ?? '', DateTime.parse(j['a'] as String));
}

class AppNotifications extends ChangeNotifier {
  AppNotifications._();
  static final AppNotifications instance = AppNotifications._();
  final List<AppNote> items = [];
  String? _loadedFor;

  String? get _uid => Supabase.instance.client.auth.currentUser?.id;

  Future<void> load() async {
    if (_uid == null || _loadedFor == _uid) return;
    _loadedFor = _uid;
    items.clear();
    try {
      final raw = (await SharedPreferences.getInstance()).getString('app_notes_v1|$_uid');
      if (raw != null) items.addAll((jsonDecode(raw) as List).map((e) => AppNote.fromJson(Map<String, dynamic>.from(e as Map))));
    } catch (_) {}
    notifyListeners();
  }

  Future<void> add(String kind, String title, [String sub = '']) async {
    items.insert(0, AppNote(kind, title, sub, DateTime.now()));
    if (items.length > 40) items.removeRange(40, items.length);
    notifyListeners();
    try {
      (await SharedPreferences.getInstance()).setString('app_notes_v1|$_uid', jsonEncode(items.map((e) => e.toJson()).toList()));
    } catch (_) {}
  }

  /// Último aviso de "enviado" de los últimos [seconds] segundos (para la franja verde de "Sincronizado").
  AppNote? recentOk({int seconds = 8}) {
    for (final n in items) {
      if (n.kind == 'ok' && DateTime.now().difference(n.at).inSeconds < seconds) return n;
    }
    return null;
  }
}

/// Pedido creado por un vendedor que todavía no llegó a Oficina.
class PendingPedido {
  final String ref; // client_ref: evita duplicados al reintentar
  final String userId;
  final DateTime createdAt;
  final int clientId;
  final String clientName;
  final String? clientRif;
  final String? clientPhone;
  final String? notes;
  final List<Map<String, dynamic>> items;
  final String paymentType;
  final int? creditDays;
  String? error; // motivo si el servidor lo rechazó (no es falta de internet)

  PendingPedido({
    required this.ref,
    required this.userId,
    required this.createdAt,
    required this.clientId,
    required this.clientName,
    this.clientRif,
    this.clientPhone,
    this.notes,
    required this.items,
    required this.paymentType,
    this.creditDays,
    this.error,
  });

  double get total => items.fold(0.0, (s, i) => s + (i['quantity'] as num) * (i['unit_price'] as num));

  Map<String, dynamic> toJson() => {
        'ref': ref,
        'userId': userId,
        'createdAt': createdAt.toIso8601String(),
        'clientId': clientId,
        'clientName': clientName,
        'clientRif': clientRif,
        'clientPhone': clientPhone,
        'notes': notes,
        'items': items,
        'paymentType': paymentType,
        'creditDays': creditDays,
        'error': error,
      };

  factory PendingPedido.fromJson(Map<String, dynamic> j) => PendingPedido(
        ref: j['ref'] as String,
        userId: j['userId'] as String,
        createdAt: DateTime.parse(j['createdAt'] as String),
        clientId: (j['clientId'] as num).toInt(),
        clientName: j['clientName'] as String? ?? '',
        clientRif: j['clientRif'] as String?,
        clientPhone: j['clientPhone'] as String?,
        notes: j['notes'] as String?,
        items: (j['items'] as List).map((e) => Map<String, dynamic>.from(e as Map)).toList(),
        paymentType: j['paymentType'] as String? ?? 'credito',
        creditDays: (j['creditDays'] as num?)?.toInt(),
        error: j['error'] as String?,
      );
}

/// Cola local de pedidos por enviar. Se sincroniza sola: al volver la conexión, cada 30 s y al abrir la app.
class PendingPedidos extends ChangeNotifier {
  PendingPedidos._();
  static final PendingPedidos instance = PendingPedidos._();
  static const _prefsKey = 'pending_pedidos_v1';

  final List<PendingPedido> _all = [];
  bool _loaded = false;
  bool _syncing = false;
  Timer? _timer;
  StreamSubscription<List<ConnectivityResult>>? _conn;

  String? get _uid => Supabase.instance.client.auth.currentUser?.id;

  /// Los pendientes de la cuenta que tiene la sesión abierta.
  List<PendingPedido> get items => _all.where((p) => p.userId == _uid).toList();
  int get count => items.length;
  bool get syncing => _syncing;

  Future<void> _load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final raw = (await SharedPreferences.getInstance()).getString(_prefsKey);
      if (raw != null) {
        _all.addAll((jsonDecode(raw) as List).map((e) => PendingPedido.fromJson(Map<String, dynamic>.from(e as Map))));
      }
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

  /// Arranca la sincronización automática (idempotente).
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

  Future<void> add(PendingPedido p) async {
    await _load();
    _all.add(p);
    await _persist();
    notifyListeners();
  }

  Future<void> remove(String ref) async {
    _all.removeWhere((p) => p.ref == ref);
    await _persist();
    notifyListeners();
  }

  /// Envía los pendientes en orden. Se detiene al primer fallo de red; un rechazo del servidor queda anotado en ese pedido.
  Future<void> sync() async {
    if (_syncing) return;
    await _load();
    if (items.isEmpty) return;
    _syncing = true;
    notifyListeners();
    try {
      if (!await OfflineStore.ensureSession()) return; // todavía sin internet: se reintenta luego
      // Precios de hoy: si algún producto cambió mientras el vendedor estaba sin señal, se avisa y queda anotado en el pedido para Oficina.
      final fresh = <int, ({String name, double price})>{};
      try {
        for (final r in await SupabaseService.getRoleProducts()) {
          fresh[r.id] = (name: r.name, price: r.price);
        }
        if (OfflineStore.offline.value) fresh.clear(); // salió de la copia guardada, no sirve para comparar
      } catch (_) {}
      for (final p in items) {
        try {
          final changes = <String>[];
          for (final i in p.items) {
            final f = fresh[(i['product_id'] as num?)?.toInt()];
            final old = (i['unit_price'] as num?)?.toDouble();
            if (f != null && old != null && (f.price - old).abs() > 0.004) {
              changes.add('${f.name}: \$${old.toStringAsFixed(2)} → \$${f.price.toStringAsFixed(2)}');
            }
          }
          var notes = p.notes;
          if (changes.isNotEmpty && !(notes ?? '').contains('PRECIO CAMBIÓ')) {
            notes = '${(notes ?? '').isEmpty ? '' : '$notes\n'}⚠ Hecho sin señal; PRECIO CAMBIÓ desde entonces (precio con que se hizo → precio de hoy): ${changes.join('; ')}';
          }
          final sentId = await SupabaseService.createRolePedido(
            clientId: p.clientId,
            clientName: p.clientName,
            clientRif: p.clientRif,
            clientPhone: p.clientPhone,
            notes: notes,
            items: p.items,
            paymentType: p.paymentType,
            creditDays: p.creditDays,
            clientRef: p.ref,
          );
          unawaited(AppNotifications.instance.add('ok', 'Pedido #$sentId enviado', '${p.clientName} · Sincronizado'));
          for (final c in changes) {
            unawaited(AppNotifications.instance.add('price', 'Precio cambió: $c', 'Pedido #$sentId · ${p.clientName} · Oficina ya lo ve anotado'));
          }
          _all.removeWhere((x) => x.ref == p.ref);
          await _persist();
          notifyListeners();
        } catch (e) {
          if (OfflineStore.isNetworkError(e)) break; // sin internet: se reintenta luego
          p.error = e is PostgrestException ? e.message : '$e';
          await _persist();
          notifyListeners();
        }
      }
    } finally {
      _syncing = false;
      notifyListeners();
    }
  }
}
