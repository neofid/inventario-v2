import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class AuthService {
  static SupabaseClient get _client => Supabase.instance.client;

  // ── Supabase Auth ──────────────────────────────────────────
  static User? get currentUser => _client.auth.currentUser;
  static bool get isLoggedIn => _client.auth.currentUser != null;
  static Stream<AuthState> get authStateChanges => _client.auth.onAuthStateChange;

  static Future<AuthResponse> signUp({
    required String email,
    required String password,
  }) async {
    return await _client.auth.signUp(email: email, password: password);
  }

  static Future<AuthResponse> signIn({
    required String email,
    required String password,
  }) async {
    return await _client.auth.signInWithPassword(email: email, password: password);
  }

  static Future<void> signOut() async {
    await _client.auth.signOut();
  }

  static Future<void> resetPassword(String email) async {
    await _client.auth.resetPasswordForEmail(
      email,
      redirectTo: 'https://app.diservenca.com/?type=recovery',
    );
  }

  // ── PIN local (bloqueo de pantalla opcional) ───────────────
  static const _pinKey = 'app_pin';
  static const _authEnabledKey = 'auth_enabled';

  static Future<bool> isAuthEnabled() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_authEnabledKey) ?? false;
  }

  static Future<void> setAuthEnabled(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_authEnabledKey, enabled);
  }

  static Future<void> setPin(String pin) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_pinKey, pin);
  }

  static Future<String?> getPin() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_pinKey);
  }

  static Future<bool> verifyPin(String pin) async {
    final savedPin = await getPin();
    return savedPin == pin;
  }

  // Face ID: identificador de la llave de acceso creada en este dispositivo (el PIN sigue siendo el respaldo)
  static const _faceIdKey = 'faceid_credential';

  static Future<String?> getFaceIdCredential() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_faceIdKey);
  }

  static Future<void> setFaceIdCredential(String? id) async {
    final prefs = await SharedPreferences.getInstance();
    if (id == null) {
      await prefs.remove(_faceIdKey);
    } else {
      await prefs.setString(_faceIdKey, id);
    }
  }

  static Future<void> clearAuth() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_faceIdKey);
    await prefs.remove(_pinKey);
    await prefs.setBool(_authEnabledKey, false);
  }
}
