/// Fuera del navegador no hay Web Push (Android usa Firebase).
typedef PushSub = ({String endpoint, String p256dh, String auth});

bool pushSupported() => false;
String pushPermission() => 'unsupported';
bool isIos() => false;
bool isStandalone() => false;
String userAgent() => '';
Future<PushSub?> pushSubscribe(String vapidPublicKey, {required bool ask}) async => null;
Future<String?> pushUnsubscribe() async => null;
