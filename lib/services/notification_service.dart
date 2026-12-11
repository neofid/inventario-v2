import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'supabase_service.dart';

// Handler en background (top-level function requerida por Firebase)
@pragma('vm:entry-point')
Future<void> firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  // Firebase ya está inicializado antes de llegar aquí
}

class NotificationService {
  static final _messaging = FirebaseMessaging.instance;
  static final _localNotifications = FlutterLocalNotificationsPlugin();

  static const _channelId      = 'pedidos_channel';
  static const _channelName    = 'Nuevos Pedidos';
  static const _channelDesc    = 'Notificaciones de pedidos recibidos';

  static Future<void> init() async {
    if (kIsWeb) return; // Solo mobile

    // Registrar handler de background
    FirebaseMessaging.onBackgroundMessage(firebaseMessagingBackgroundHandler);

    // Pedir permiso
    await _messaging.requestPermission(
      alert: true,
      badge: true,
      sound: true,
    );

    // Configurar canal Android
    const androidChannel = AndroidNotificationChannel(
      _channelId,
      _channelName,
      description: _channelDesc,
      importance: Importance.high,
    );

    await _localNotifications
        .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
        ?.createNotificationChannel(androidChannel);

    // Inicializar plugin local
    const initSettings = InitializationSettings(
      android: AndroidInitializationSettings('@mipmap/ic_launcher'),
    );
    await _localNotifications.initialize(initSettings);

    // Escuchar mensajes en primer plano
    FirebaseMessaging.onMessage.listen((message) {
      final notification = message.notification;
      final android = message.notification?.android;
      if (notification != null && android != null) {
        _localNotifications.show(
          notification.hashCode,
          notification.title,
          notification.body,
          NotificationDetails(
            android: AndroidNotificationDetails(
              _channelId,
              _channelName,
              channelDescription: _channelDesc,
              importance: Importance.high,
              priority: Priority.high,
              icon: '@mipmap/ic_launcher',
            ),
          ),
        );
      }
    });

    // Guardar token en Supabase
    await _saveToken();

    // Actualizar token cuando se renueve
    _messaging.onTokenRefresh.listen(_onTokenRefresh);
  }

  static Future<void> _saveToken() => saveTokenAfterLogin();

  /// Registra este teléfono para recibir avisos. Reintenta unas veces (el token puede tardar en estar listo) y, si no lo logra,
  /// deja el motivo en la base para poder revisarlo (antes el fallo se ocultaba por completo).
  static Future<void> saveTokenAfterLogin() async {
    if (SupabaseService.realUserId == null) return;
    for (var i = 0; i < 3; i++) {
      try {
        final token = await _messaging.getToken();
        if (token == null || token.isEmpty) throw 'getToken devolvió vacío';
        await SupabaseService.saveFcmToken(token);
        return;
      } catch (e) {
        if (i == 2) {
          await SupabaseService.logClientError('fcm', '$e');
        } else {
          await Future.delayed(Duration(seconds: 2 * (i + 1)));
        }
      }
    }
  }

  static Future<void> _onTokenRefresh(String token) async {
    try {
      await SupabaseService.saveFcmToken(token);
    } catch (_) {}
  }

  static Future<void> deleteToken() async {
    try {
      final token = await _messaging.getToken();
      if (token != null) await SupabaseService.deleteFcmToken(token);
      await _messaging.deleteToken();
    } catch (_) {}
  }
}
