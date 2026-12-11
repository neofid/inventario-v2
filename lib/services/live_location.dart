import 'dart:async';
import 'dart:convert';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb, TargetPlatform;
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show RealtimeChannel;
import 'package:wakelock_plus/wakelock_plus.dart';
import '../models/role_ruta.dart';
import 'role_session.dart';
import 'supabase_service.dart';

/// Ubicación en vivo del despachador (obligatoria mientras la app esté abierta).
///
/// - Vive fuera de las pantallas (singleton): sigue enviando aunque cambie de pantalla.
/// - Sin internet no se pierde nada: los puntos se guardan en el dispositivo (también si se cierra o recarga la
///   app) y se envían en lote, con su hora real, apenas vuelve la conexión.
/// - El permiso del navegador solo se pide desde un botón (gesto del usuario): [askAndStart].
class LiveLocation extends ChangeNotifier with WidgetsBindingObserver {
  LiveLocation._();
  static final LiveLocation instance = LiveLocation._();

  /// Al volver la app al primer plano se reactiva todo: el sistema pudo haber pausado el envío mientras estaba oculta.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed || !sharing) return;
    unawaited(_applyWakeLock(_live));
    _restartStream();
    _enqueue(force: true);
    _flush();
  }

  /// Modo que eligió Oficina: 'vivo' (cada pocos segundos) o un envío cada 2, 5 o 10 minutos (ahorra batería y datos).
  String mode = 'vivo';
  bool get _live => mode == 'vivo';
  int get _intervalSec => switch (mode) { '2m' => 120, '5m' => 300, '10m' => 600, _ => 5 };
  Timer? _poll;
  RealtimeChannel? _modeChannel; // aviso inmediato de Oficina cuando cambia el modo

  /// Aplica un cambio de modo (llega con la respuesta de cada envío): reinicia el GPS, el latido y la pantalla.
  void _applyMode(String? m) {
    if (m == null || m == mode || !const ['vivo', '2m', '5m', '10m'].contains(m)) return;
    mode = m;
    if (!sharing) return;
    unawaited(_applyWakeLock(_live));
    _listenPositions();
    _restartBeat();
    // el cambio se nota de inmediato: se manda un punto nuevo ahora mismo (aunque el modo anterior fuera cada 10 min)
    _enqueue(force: true);
    notifyListeners();
  }

  void _restartBeat() {
    _beat?.cancel();
    // latido: aunque el camión esté detenido, Oficina sigue viendo "en vivo"; también reintenta envíos pendientes
    _beat = Timer.periodic(Duration(seconds: _live ? 15 : _intervalSec), (_) {
      _enqueue(force: true);
      _flush();
    });
  }

  Future<void> _applyWakeLock(bool on) async {
    // pantalla encendida solo en modo "en vivo": es lo que más batería gasta. En los otros modos se apaga normalmente
    try {
      if (on) {
        await WakelockPlus.enable();
      } else {
        await WakelockPlus.disable();
      }
    } catch (_) {}
  }

  /// En Android (APK) el seguimiento corre como servicio en primer plano con notificación fija: sigue enviando
  /// aunque se apague la pantalla o se cambie de app. En la web se usa la configuración estándar.
  LocationSettings get _settings {
    if (!_live) {
      // ahorro: precisión media, solo si se movió 25 m y con el intervalo del modo elegido
      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
        return AndroidSettings(
          accuracy: LocationAccuracy.medium,
          distanceFilter: 25,
          intervalDuration: Duration(seconds: _intervalSec),
          foregroundNotificationConfig: const ForegroundNotificationConfig(
            notificationTitle: 'Ubicación activa',
            notificationText: 'Compartiendo la ubicación del camión con Oficina',
            setOngoing: true,
          ),
        );
      }
      return const LocationSettings(accuracy: LocationAccuracy.medium, distanceFilter: 25);
    }
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      return AndroidSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: 5,
        intervalDuration: const Duration(seconds: 5),
        foregroundNotificationConfig: const ForegroundNotificationConfig(
          notificationTitle: 'Ubicación en vivo activa',
          notificationText: 'Compartiendo la ubicación del camión con Oficina',
          enableWakeLock: true,
          setOngoing: true,
        ),
      );
    }
    return const LocationSettings(accuracy: LocationAccuracy.high, distanceFilter: 5);
  }

  void _listenPositions() {
    _sub?.cancel();
    _poll?.cancel();
    _poll = null;
    if (!_live && kIsWeb) {
      // en el navegador no se puede espaciar el GPS: se lee la posición solo cada N minutos (no queda el GPS encendido)
      _sub = null;
      _poll = Timer.periodic(Duration(seconds: _intervalSec), (_) async {
        try {
          _pos = await Geolocator.getCurrentPosition(locationSettings: const LocationSettings(accuracy: LocationAccuracy.medium));
          _enqueue(force: true);
        } catch (_) {}
      });
      return;
    }
    _sub = Geolocator.getPositionStream(locationSettings: _settings).listen(
      (p) {
        _pos = p;
        _enqueue();
      },
      onError: (_) {
        // el permiso se retiró o el GPS se apagó: se vuelve a exigir
        message = 'Se perdió el acceso a la ubicación. Actívala de nuevo para continuar.';
        stop();
      },
    );
  }

  void _restartStream() {
    if (_sub != null || _poll != null) _listenPositions();
  }

  static const _prefsKey = 'live_location_queue_v1';
  static const _maxQueue = 1500; // ~ 6 h a un punto cada 15 s

  bool sharing = false;
  String? message; // por qué no se está compartiendo
  bool offline = false; // hay puntos sin enviar por falta de conexión
  RutaPosition? last; // última posición leída (para el mapa propio)
  DateTime? lastSentOk; // último envío exitoso

  final List<Map<String, dynamic>> _queue = [];
  int get pending => _queue.length;

  StreamSubscription<Position>? _sub;
  StreamSubscription<List<ConnectivityResult>>? _conn;
  Timer? _beat;
  Position? _pos;
  DateTime _lastEnqueued = DateTime.fromMillisecondsSinceEpoch(0);
  bool _starting = false;
  bool _flushing = false;
  bool _queueLoaded = false;

  Future<void> _loadQueue() async {
    if (_queueLoaded) return;
    _queueLoaded = true;
    try {
      final raw = (await SharedPreferences.getInstance()).getString(_prefsKey);
      if (raw != null) {
        final list = (jsonDecode(raw) as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
        _queue.insertAll(0, list);
      }
    } catch (_) {}
  }

  Future<void> _saveQueue() async {
    try {
      final p = await SharedPreferences.getInstance();
      if (_queue.isEmpty) {
        await p.remove(_prefsKey);
      } else {
        await p.setString(_prefsKey, jsonEncode(_queue));
      }
    } catch (_) {}
  }

  /// Arranca si ya hay permiso; con [ask] también lo pide (solo llamar desde un toque del usuario).
  Future<void> start({bool ask = false}) async {
    if (_starting || sharing) return;
    _starting = true;
    try {
      await _loadQueue();
      if (!await Geolocator.isLocationServiceEnabled()) {
        message = 'Activa la ubicación (GPS) del dispositivo.';
        return;
      }
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) {
        if (!ask) {
          message = 'La ubicación es obligatoria: permite el acceso para continuar.';
          return;
        }
        perm = await Geolocator.requestPermission();
      }
      if (perm == LocationPermission.denied || perm == LocationPermission.deniedForever) {
        message = 'Sin permiso de ubicación: permítelo en el candado del navegador (o en los ajustes del teléfono) y vuelve a intentar.';
        return;
      }
      try {
        mode = await SupabaseService.getDriverLocationMode(); // lo que configuró Oficina
      } catch (_) {/* sin conexión: se usa el último modo conocido */}
      _listenPositions();
      WidgetsBinding.instance.addObserver(this);
      unawaited(_applyWakeLock(_live));
      _restartBeat();
      // Oficina cambia el modo y todos los que comparten lo aplican al instante (sin esperar al próximo envío)
      SupabaseService.listenDriverLocationMode(_applyMode).then((ch) {
        if (!sharing) {
          if (ch != null) SupabaseService.removeRealtimeChannel(ch);
        } else {
          _modeChannel = ch;
        }
      }).catchError((_) {});
      // al volver la conexión se envía de inmediato lo acumulado
      _conn = Connectivity().onConnectivityChanged.listen((r) {
        if (r.any((x) => x != ConnectivityResult.none)) _flush();
      });
      sharing = true;
      message = null;
      notifyListeners();
      try {
        _pos = await Geolocator.getCurrentPosition();
        _enqueue(force: true);
      } catch (_) {}
      _flush();
    } catch (e) {
      message = 'No se pudo compartir la ubicación: $e';
    } finally {
      _starting = false;
      notifyListeners();
    }
  }

  void stop() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_applyWakeLock(false));
    _sub?.cancel();
    _sub = null;
    _poll?.cancel();
    _poll = null;
    final mc = _modeChannel;
    _modeChannel = null;
    if (mc != null) unawaited(SupabaseService.removeRealtimeChannel(mc));
    _beat?.cancel();
    _beat = null;
    _conn?.cancel();
    _conn = null;
    sharing = false;
    last = null;
    notifyListeners();
  }

  void _enqueue({bool force = false}) {
    final p = _pos;
    if (p == null) return;
    final now = DateTime.now();
    if (!force && now.difference(_lastEnqueued).inSeconds < (_live ? 4 : (_intervalSec - 5))) return;
    _lastEnqueued = now;
    // en la web la velocidad/rumbo pueden venir como NaN o negativos: se guardan solo si son válidos (NaN rompe el JSON)
    double? ok(double v) => v.isFinite && v >= 0 ? v : null;
    _queue.add({'lat': p.latitude, 'lng': p.longitude, 'speed': ok(p.speed), 'heading': ok(p.heading), 'at': now.toUtc().toIso8601String()});
    if (_queue.length > _maxQueue) _queue.removeRange(0, _queue.length - _maxQueue);
    last = RutaPosition(rutaId: 0, lat: p.latitude, lng: p.longitude, speed: ok(p.speed), heading: ok(p.heading), updatedAt: now.toUtc());
    notifyListeners();
    _flush();
  }

  /// Envía lo acumulado en lotes. Si falla (sin internet), se conserva en el dispositivo y se reintenta.
  Future<void> _flush() async {
    if (_flushing || _queue.isEmpty) return;
    _flushing = true;
    try {
      while (_queue.isNotEmpty) {
        final batch = _queue.take(200).toList();
        try {
          _applyMode(await SupabaseService.reportDriverPositions(batch));
        } catch (_) {
          offline = true;
          await _saveQueue();
          notifyListeners();
          return;
        }
        _queue.removeRange(0, batch.length);
        offline = false;
        lastSentOk = DateTime.now();
      }
      await _saveQueue();
      notifyListeners();
    } finally {
      _flushing = false;
    }
  }

  /// Si no está compartiendo, explica para qué se usa y pide el permiso del navegador. true si quedó compartiendo.
  static Future<bool> askAndStart(BuildContext context) async {
    final me = instance;
    if (me.sharing) return true;
    final accept = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: Icon(Icons.my_location_rounded, size: 36, color: Theme.of(ctx).colorScheme.primary),
        title: const Text('Ubicación obligatoria', textAlign: TextAlign.center),
        content: const Text(
          'Oficina ve en el mapa, en vivo, por dónde va el camión. Tu navegador te va a pedir permiso: elige "Permitir".',
          textAlign: TextAlign.center,
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton.icon(onPressed: () => Navigator.pop(ctx, true), icon: const Icon(Icons.location_on_rounded), label: const Text('Permitir ubicación')),
        ],
      ),
    );
    if (accept != true) return false;
    await me.start(ask: true);
    return me.sharing;
  }
}

/// Franja con el estado de la ubicación: en vivo / sin conexión (con los puntos guardados) / apagada.
class LiveLocationStatus extends StatelessWidget {
  const LiveLocationStatus({super.key});

  @override
  Widget build(BuildContext context) {
    final live = LiveLocation.instance;
    return ListenableBuilder(
      listenable: live,
      builder: (context, _) {
        final cs = Theme.of(context).colorScheme;
        late Color color;
        late IconData icon;
        late String text;
        if (!live.sharing) {
          color = cs.error;
          icon = Icons.location_off_rounded;
          text = live.message ?? 'Ubicación apagada: es obligatoria';
        } else if (live.offline) {
          color = const Color(0xFFD97706);
          icon = Icons.cloud_off_rounded;
          text = 'Sin conexión · ${live.pending} ${live.pending == 1 ? 'punto guardado' : 'puntos guardados'}: se envían solos al volver internet';
        } else {
          color = const Color(0xFF10B981);
          icon = Icons.sensors_rounded;
          text = 'Ubicación en vivo activa${live.lastSentOk == null ? '' : ' · enviada ${RutaPosition(rutaId: 0, lat: 0, lng: 0, updatedAt: live.lastSentOk!.toUtc()).ageLabel}'}';
        }
        return Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(color: color.withAlpha(28), borderRadius: BorderRadius.circular(12)),
          child: Row(children: [
            Icon(icon, size: 18, color: color),
            const SizedBox(width: 8),
            Expanded(child: Text(text, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: color))),
          ]),
        );
      },
    );
  }
}

/// Ventana que no se puede cerrar mientras el despachador no comparta su ubicación.
class LiveLocationGateDialog extends StatelessWidget {
  const LiveLocationGateDialog({super.key});

  @override
  Widget build(BuildContext context) {
    final live = LiveLocation.instance;
    return PopScope(
      canPop: false,
      child: ListenableBuilder(
        listenable: live,
        builder: (context, _) {
          if (live.sharing) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (context.mounted && Navigator.of(context).canPop()) Navigator.of(context).pop();
            });
          }
          final cs = Theme.of(context).colorScheme;
          return AlertDialog(
            icon: Icon(Icons.location_off_rounded, size: 40, color: cs.error),
            title: const Text('Activa tu ubicación', textAlign: TextAlign.center),
            content: SizedBox(
              width: 380,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                const Text(
                  'Para trabajar como despachador la ubicación es obligatoria: Oficina sigue el camión en vivo mientras la app esté abierta.',
                  textAlign: TextAlign.center,
                ),
                if (live.message != null) ...[
                  const SizedBox(height: 12),
                  Text(live.message!, textAlign: TextAlign.center, style: TextStyle(fontSize: 12.5, color: cs.error, fontWeight: FontWeight.w600)),
                ],
              ]),
            ),
            actions: [
              TextButton(onPressed: RoleSession.logout, child: const Text('Cerrar sesión')),
              FilledButton.icon(
                onPressed: () => live.start(ask: true),
                icon: const Icon(Icons.location_on_rounded),
                label: const Text('Permitir ubicación'),
              ),
            ],
          );
        },
      ),
    );
  }
}
