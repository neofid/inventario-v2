import '../services/offline_store.dart';
import 'package:flutter/foundation.dart';
import '../services/supabase_service.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../utils/brand.dart';

enum AppCurrency { usd, cop, ves }

enum CatalogOosMode { show, hide, badge }

/// Tamaño de letra de toda la app: cada uno trae su propio factor de escala
/// de texto Y de espaciados/paddings clave (tarjetas, tablas, títulos), para
/// que se vea proporcionado en vez de solo texto más grande apretado en el
/// mismo espacio.
enum AppTextSize {
  normal(textScale: 1.0, spaceScale: 1.0, label: 'Normal'),
  medium(textScale: 1.1, spaceScale: 1.08, label: 'Mediano'),
  large(textScale: 1.22, spaceScale: 1.18, label: 'Grande');

  final double textScale;
  final double spaceScale;
  final String label;
  const AppTextSize({required this.textScale, required this.spaceScale, required this.label});
}

class CurrencyProvider extends ChangeNotifier {
  static const _keyCode        = 'currency_code';
  static const _keyCopRate     = 'currency_cop_rate';
  static const _keyVesRate     = 'currency_ves_rate';
  static const _keyCompanyName = 'company_name';
  static const _keyLogoUrl     = 'company_logo_url';
  static const _keyDisplayName = 'display_name';
  static const _keyRif         = 'company_rif';
  static const _keyPhone       = 'company_phone';
  static const _keyEmail       = 'company_email';
  static const _keyAddress     = 'company_address';
  static const _keyShowPhone   = 'show_phone';
  static const _keyShowEmail   = 'show_email';
  static const _keyShowAddress      = 'show_address';
  static const _keyThemeMode        = 'theme_mode';
  static const _keyAccentColor      = 'accent_color';
  static const _keyCatalogOosMode   = 'catalog_oos_mode';
  static const _keyGlobalMargin     = 'global_margin_pct';
  static const _keyTextSize         = 'app_text_size';

  AppCurrency _currency    = AppCurrency.usd;
  double _copRate          = 4000.0;
  double _vesRate          = 36.0;
  String _companyName      = '';
  String? _companyLogoUrl;
  String _displayName      = '';
  String _companyRif       = '';
  String _companyPhone     = '';
  String _companyEmail     = '';
  String _companyAddress   = '';
  bool _showPhone              = true;
  bool _showEmail              = true;
  bool _showAddress            = true;
  ThemeMode _themeMode         = ThemeMode.light; // usuario nuevo: tema claro (fondo blanco) por defecto
  Color? _accentColor;
  CatalogOosMode _catalogOosMode = CatalogOosMode.badge;
  double _globalMarginPct      = 0.0;
  // "Mediano" queda como el tamaño por defecto (antes todo se veía chico).
  AppTextSize _textSize         = AppTextSize.medium;
  List<String> _paymentMethods = ['Efectivo', 'Transferencia', 'Pago Móvil', 'Punto de Venta', 'Zelle', 'Dólares'];

  AppTextSize get textSize       => _textSize;
  AppCurrency get currency       => _currency;
  double get copRate             => _copRate;
  double get vesRate             => _vesRate;
  String get companyName         => _companyName;
  String? get companyLogoUrl     => _companyLogoUrl;
  String get displayName         => _displayName;
  String get companyRif          => _companyRif;
  String get companyPhone        => _companyPhone;
  String get companyEmail        => _companyEmail;
  String get companyAddress      => _companyAddress;
  bool get showPhone               => _showPhone;
  bool get showEmail               => _showEmail;
  bool get showAddress             => _showAddress;
  ThemeMode get themeMode          => _themeMode;
  /// Color de acento elegido por el usuario en Configuración. Si es null,
  /// la app usa la paleta azul por defecto (`color_schemes.g.dart`).
  Color? get accentColor          => _accentColor;
  CatalogOosMode get catalogOosMode => _catalogOosMode;
  double get globalMarginPct        => _globalMarginPct;
  List<String> get paymentMethods   => List.unmodifiable(_paymentMethods);

  String get symbol {
    switch (_currency) {
      case AppCurrency.usd: return '\$';
      case AppCurrency.cop: return 'COP \$';
      case AppCurrency.ves: return 'Bs.';
    }
  }

  String get code {
    switch (_currency) {
      case AppCurrency.usd: return 'USD';
      case AppCurrency.cop: return 'COP';
      case AppCurrency.ves: return 'VES';
    }
  }

  String get name {
    switch (_currency) {
      case AppCurrency.usd: return 'Dólar (USD)';
      case AppCurrency.cop: return 'Peso Colombiano (COP)';
      case AppCurrency.ves: return 'Bolívar (VES)';
    }
  }

  double get rate {
    switch (_currency) {
      case AppCurrency.usd: return 1.0;
      case AppCurrency.cop: return _copRate;
      case AppCurrency.ves: return _vesRate;
    }
  }

  NumberFormat get _fmt {
    return NumberFormat('#,##0', 'es');
  }

  // Formatea con punto para miles y coma para decimales (formato venezolano/español)
  String _spanishFormat(double value, int decimals) {
    final isNegative = value < 0;
    final abs = value.abs();
    final fixed = abs.toStringAsFixed(decimals);
    final parts = fixed.split('.');
    final intStr = parts[0];
    final decStr = parts.length > 1 ? parts[1] : '';
    final buf = StringBuffer();
    for (int i = 0; i < intStr.length; i++) {
      if (i > 0 && (intStr.length - i) % 3 == 0) buf.write('.');
      buf.write(intStr[i]);
    }
    final result = decimals > 0 ? '${buf.toString()},$decStr' : buf.toString();
    return isNegative ? '-$result' : result;
  }

  String format(double usdAmount) {
    final converted = usdAmount * rate;
    if (_currency == AppCurrency.usd) {
      // Diservenca pidió no ver los 2 decimales extra (mostraban ruido de
      // redondio de sus costos, ej. "$25,0500"); el resto de cuentas
      // conserva los 4 decimales de precisión para precios unitarios.
      final decimals = isDiservenca(_companyName) ? 2 : 4;
      return '$symbol${_spanishFormat(converted, decimals)}';
    }
    return '$symbol${_fmt.format(converted)}';
  }

  /// Igual que [format] pero permite fijar la cantidad de decimales
  /// (solo aplica cuando la moneda activa es USD).
  String formatFixed(double usdAmount, {int decimals = 4}) {
    final converted = usdAmount * rate;
    if (_currency == AppCurrency.usd) {
      return '$symbol${_spanishFormat(converted, decimals)}';
    }
    return '$symbol${_fmt.format(converted)}';
  }

  String formatRaw(double usdAmount) {
    final converted = usdAmount * rate;
    if (_currency == AppCurrency.usd) {
      return _spanishFormat(converted, 4);
    }
    return _fmt.format(converted);
  }

  String formatCompact(double usdAmount) {
    final converted = usdAmount * rate;
    if (converted >= 1000000) {
      return '$symbol${(converted / 1000000).toStringAsFixed(1)}M';
    } else if (converted >= 1000) {
      return '$symbol${(converted / 1000).toStringAsFixed(1)}K';
    }
    // Por debajo de 1.000, igual que el resto de totales de la app: dos
    // decimales (no los 4 de [format], pensados para precios unitarios).
    return formatFixed(usdAmount, decimals: 2);
  }

  CurrencyProvider() {
    // Carga el tema guardado inmediatamente, sin esperar al login
    _loadThemeFromPrefs();
  }

  Future<void> _loadThemeFromPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    final themeName = prefs.getString(_keyThemeMode) ?? 'light';
    _themeMode = _themeModeFromString(themeName);
    final accentValue = prefs.getInt(_keyAccentColor);
    if (accentValue != null) _accentColor = Color(accentValue);
    final sizeName = prefs.getString(_keyTextSize);
    if (sizeName != null) {
      _textSize = AppTextSize.values.firstWhere((s) => s.name == sizeName, orElse: () => AppTextSize.medium);
    }
    notifyListeners();
  }

  Future<void> load() async {
    await _loadFromPrefs();
    await _loadFromSupabase();
  }

  /// Para una cuenta viewer (solo lectura, sin Configuración propia):
  /// aplica la misma tasa/moneda/color/logo de la empresa que está
  /// viendo, y fuerza tema claro y tamaño de letra normal, sin importar
  /// las preferencias del dispositivo (nunca guarda nada, ni local ni
  /// remoto — es de solo lectura).
  Future<void> loadForViewer() async {
    // Por defecto dólares: si la consulta falla o no trae fila (RLS, cuenta
    // nueva, error de red), no debe quedar la moneda de una cuenta anterior
    // que haya quedado en memoria (este provider es compartido en la app).
    _currency = AppCurrency.usd;
    _copRate = 4000.0;
    _vesRate = 36.0;
    try {
      final response = await Supabase.instance.client.rpc('get_viewer_settings');
      final row = (response as List?)?.isNotEmpty == true ? response!.first : null;
      if (row != null) {
        final code = row['currency_code'] as String? ?? 'usd';
        _currency = AppCurrency.values.firstWhere((c) => c.name == code, orElse: () => AppCurrency.usd);
        _copRate = (row['cop_rate'] as num?)?.toDouble() ?? 4000.0;
        _vesRate = (row['ves_rate'] as num?)?.toDouble() ?? 36.0;
        _companyName = row['company_name'] as String? ?? '';
        _companyLogoUrl = row['company_logo_url'] as String?;
        final accentValue = (row['accent_color'] as num?)?.toInt();
        if (accentValue != null) _accentColor = Color(accentValue);
      }
    } catch (e) {
      debugPrint('Error loading viewer settings: $e');
    }
    _themeMode = ThemeMode.light;
    _textSize = AppTextSize.medium;
    notifyListeners();
  }

  /// Para una cuenta de rol (Vendedor/Oficina/Almacén/Despachador): mismo
  /// patrón que loadForViewer, aplica la marca de la empresa a la que
  /// pertenece en vez del tema oscuro por defecto.
  Future<void> loadForRole({Future<dynamic>? preloaded}) async {
    // Igual que en loadForViewer: si falla o no trae fila, queda en dólares
    // por defecto, nunca en la moneda que haya quedado de una cuenta anterior.
    _currency = AppCurrency.usd;
    _copRate = 4000.0;
    _vesRate = 36.0;
    try {
      final response = await (preloaded ?? OfflineStore.cachedRpc('get_role_settings'));
      final row = (response as List?)?.isNotEmpty == true ? response!.first : null;
      if (row != null) {
        final code = row['currency_code'] as String? ?? 'usd';
        _currency = AppCurrency.values.firstWhere((c) => c.name == code, orElse: () => AppCurrency.usd);
        _copRate = (row['cop_rate'] as num?)?.toDouble() ?? 4000.0;
        _vesRate = (row['ves_rate'] as num?)?.toDouble() ?? 36.0;
        _companyName = row['company_name'] as String? ?? '';
        _companyLogoUrl = row['company_logo_url'] as String?;
        final accentValue = (row['accent_color'] as num?)?.toInt();
        if (accentValue != null) _accentColor = Color(accentValue);
      }
    } catch (e) {
      debugPrint('Error loading role settings: $e');
    }
    _themeMode = ThemeMode.light;
    _textSize = AppTextSize.medium;
    notifyListeners();
  }

  Future<void> _loadFromPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    final code = prefs.getString(_keyCode) ?? 'usd';
    _currency       = AppCurrency.values.firstWhere((c) => c.name == code, orElse: () => AppCurrency.usd);
    _copRate        = prefs.getDouble(_keyCopRate) ?? 4000.0;
    _vesRate        = prefs.getDouble(_keyVesRate) ?? 36.0;
    _companyName    = prefs.getString(_keyCompanyName) ?? '';
    _companyLogoUrl = prefs.getString(_keyLogoUrl);
    _displayName    = prefs.getString(_keyDisplayName) ?? '';
    _companyRif     = prefs.getString(_keyRif) ?? '';
    _companyPhone   = prefs.getString(_keyPhone) ?? '';
    _companyEmail   = prefs.getString(_keyEmail) ?? '';
    _companyAddress = prefs.getString(_keyAddress) ?? '';
    _showPhone      = prefs.getBool(_keyShowPhone) ?? true;
    _showEmail      = prefs.getBool(_keyShowEmail) ?? true;
    _showAddress    = prefs.getBool(_keyShowAddress) ?? true;
    final themeName = prefs.getString(_keyThemeMode) ?? 'light';
    _themeMode      = _themeModeFromString(themeName);
    final accentValue = prefs.getInt(_keyAccentColor);
    if (accentValue != null) _accentColor = Color(accentValue);
    _catalogOosMode = _oosModeFromString(prefs.getString(_keyCatalogOosMode) ?? 'badge');
    _globalMarginPct = prefs.getDouble(_keyGlobalMargin) ?? 0.0;
    final sizeName = prefs.getString(_keyTextSize);
    if (sizeName != null) {
      _textSize = AppTextSize.values.firstWhere((s) => s.name == sizeName, orElse: () => AppTextSize.medium);
    }
    notifyListeners();
  }

  /// El tamaño de letra es una preferencia del dispositivo (no se sincroniza
  /// entre equipos), así que se guarda solo localmente.
  Future<void> setTextSize(AppTextSize size) async {
    _textSize = size;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyTextSize, size.name);
    notifyListeners();
  }

  Future<void> _loadFromSupabase() async {
    try {
      final user = Supabase.instance.client.auth.currentUser;
      if (user == null) return;

      final response = await Supabase.instance.client
          .from('user_settings')
          .select()
          .eq('user_id', SupabaseService.currentUserId ?? user.id)
          .maybeSingle();

      if (response != null) {
        final code = response['currency_code'] as String? ?? 'usd';
        _currency       = AppCurrency.values.firstWhere((c) => c.name == code, orElse: () => AppCurrency.usd);
        _copRate        = (response['cop_rate'] as num?)?.toDouble() ?? 4000.0;
        _vesRate        = (response['ves_rate'] as num?)?.toDouble() ?? 36.0;
        _companyName    = response['company_name'] as String? ?? '';
        _companyLogoUrl = response['company_logo_url'] as String?;
        _displayName    = response['display_name'] as String? ?? '';
        _companyRif     = response['company_rif'] as String? ?? '';
        _companyPhone   = response['company_phone'] as String? ?? '';
        _companyEmail   = response['company_email'] as String? ?? '';
        _companyAddress = response['company_address'] as String? ?? '';
        _showPhone      = response['show_phone'] as bool? ?? true;
        _showEmail      = response['show_email'] as bool? ?? true;
        _showAddress    = response['show_address'] as bool? ?? true;
        final accentValue = response['accent_color'] as int?;
        if (accentValue != null) _accentColor = Color(accentValue);
        final rawMethods = response['payment_methods'];
        if (rawMethods != null) {
          _paymentMethods = List<String>.from(rawMethods as List);
        }
      }

      final prefs = await SharedPreferences.getInstance();
      final pending = prefs.getString('pending_display_name');
      if (pending != null && pending.isNotEmpty && _displayName.isEmpty) {
        _displayName = pending;
        await prefs.remove('pending_display_name');
        await _saveToSupabase();
      }

      final pendingPhone = prefs.getString('pending_whatsapp_phone');
      if (pendingPhone != null && pendingPhone.isNotEmpty) {
        _companyPhone = pendingPhone;
        await prefs.remove('pending_whatsapp_phone');
        await _saveToSupabase();
        await _syncBotPhoneMapping(user.id);
      } else if (_companyPhone.isEmpty) {
        final botPhone = await _fetchBotPhone(user.id);
        if (botPhone != null && botPhone.isNotEmpty) {
          _companyPhone = botPhone;
          await _saveToSupabase();
        }
      } else {
        await _syncBotPhoneMapping(user.id);
      }

      final prefs2 = await SharedPreferences.getInstance();
      await prefs2.setString(_keyCode, _currency.name);
      await prefs2.setDouble(_keyCopRate, _copRate);
      await prefs2.setDouble(_keyVesRate, _vesRate);
      await prefs2.setString(_keyCompanyName, _companyName);
      if (_companyLogoUrl != null) await prefs2.setString(_keyLogoUrl, _companyLogoUrl!);
      await prefs2.setString(_keyDisplayName, _displayName);
      await prefs2.setString(_keyRif, _companyRif);
      await prefs2.setString(_keyPhone, _companyPhone);
      await prefs2.setString(_keyEmail, _companyEmail);
      await prefs2.setString(_keyAddress, _companyAddress);
      await prefs2.setBool(_keyShowPhone, _showPhone);
      await prefs2.setBool(_keyShowEmail, _showEmail);
      await prefs2.setBool(_keyShowAddress, _showAddress);
      if (_accentColor != null) {
        await prefs2.setInt(_keyAccentColor, _accentColor!.toARGB32());
      }

      notifyListeners();
    } catch (e) {
      debugPrint('Error loading settings from Supabase: $e');
    }
  }

  Future<void> _saveToSupabase() async {
    try {
      final user = Supabase.instance.client.auth.currentUser;
      if (user == null) return;
      await Supabase.instance.client.from('user_settings').upsert({
        'user_id': SupabaseService.currentUserId ?? user.id,
        'currency_code': _currency.name,
        'cop_rate': _copRate,
        'ves_rate': _vesRate,
        'company_name': _companyName,
        'company_logo_url': _companyLogoUrl,
        'display_name': _displayName,
        'company_rif': _companyRif,
        'company_phone': _companyPhone,
        'company_email': _companyEmail,
        'company_address': _companyAddress,
        'show_phone': _showPhone,
        'show_email': _showEmail,
        'show_address': _showAddress,
        'accent_color': _accentColor?.toARGB32(),
        'catalog_oos_mode': _oosModeToString(_catalogOosMode),
        'payment_methods': _paymentMethods,
        'updated_at': DateTime.now().toIso8601String(),
      });
    } catch (e) {
      debugPrint('Error saving settings to Supabase: $e');
    }
  }

  Future<void> setCurrency(AppCurrency c) async {
    _currency = c;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyCode, c.name);
    await _saveToSupabase();
    notifyListeners();
  }

  Future<void> setCopRate(double r) async {
    _copRate = r;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_keyCopRate, r);
    await _saveToSupabase();
    notifyListeners();
  }

  Future<void> setVesRate(double r) async {
    _vesRate = r;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_keyVesRate, r);
    await _saveToSupabase();
    notifyListeners();
  }

  Future<void> setCompanyName(String n) async {
    _companyName = n;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyCompanyName, n);
    await _saveToSupabase();
    final user = Supabase.instance.client.auth.currentUser;
    if (user != null) await _syncBotPhoneMapping(user.id);
    notifyListeners();
  }

  Future<void> setCompanyLogoUrl(String? url) async {
    _companyLogoUrl = url;
    final prefs = await SharedPreferences.getInstance();
    if (url != null) {
      await prefs.setString(_keyLogoUrl, url);
    } else {
      await prefs.remove(_keyLogoUrl);
    }
    await _saveToSupabase();
    notifyListeners();
  }

  Future<void> setDisplayName(String n) async {
    _displayName = n;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyDisplayName, n);
    await _saveToSupabase();
    notifyListeners();
  }

  Future<void> setCompanyRif(String v) async {
    _companyRif = v;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyRif, v);
    await _saveToSupabase();
    notifyListeners();
  }

  Future<void> setCompanyPhone(String v) async {
    _companyPhone = v;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyPhone, v);
    await _saveToSupabase();
    final user = Supabase.instance.client.auth.currentUser;
    if (user != null) await _syncBotPhoneMapping(user.id);
    notifyListeners();
  }

  /// Normaliza un número venezolano al formato usado por el bot de WhatsApp (ej: 584147064211).
  static String? _normalizeWhatsappPhone(String raw) {
    final digits = raw.replaceAll(RegExp(r'[^0-9]'), '');
    if (digits.isEmpty) return null;
    if (digits.startsWith('58')) return digits;
    if (digits.startsWith('0')) return '58${digits.substring(1)}';
    return '58$digits';
  }

  /// Asocia el teléfono de contacto de la empresa con la tabla del bot de WhatsApp.
  Future<void> _syncBotPhoneMapping(String userId) async {
    final normalized = _normalizeWhatsappPhone(_companyPhone);
    if (normalized == null) return;
    try {
      await Supabase.instance.client.from('bot_phone_mapping').upsert({
        'whatsapp_phone': normalized,
        'user_id': userId,
        'company_name': _companyName,
        'active': true,
      });
    } catch (e) {
      debugPrint('Error sincronizando bot_phone_mapping: $e');
    }
  }

  /// Busca un número ya asociado a este usuario en la tabla del bot de WhatsApp.
  Future<String?> _fetchBotPhone(String userId) async {
    try {
      final response = await Supabase.instance.client
          .from('bot_phone_mapping')
          .select('whatsapp_phone')
          .eq('user_id', userId)
          .eq('active', true)
          .limit(1)
          .maybeSingle();
      return response?['whatsapp_phone'] as String?;
    } catch (e) {
      debugPrint('Error obteniendo teléfono del bot: $e');
      return null;
    }
  }

  Future<void> setCompanyEmail(String v) async {
    _companyEmail = v;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyEmail, v);
    await _saveToSupabase();
    notifyListeners();
  }

  Future<void> setCompanyAddress(String v) async {
    _companyAddress = v;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyAddress, v);
    await _saveToSupabase();
    notifyListeners();
  }

  Future<void> setShowPhone(bool v) async {
    _showPhone = v;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_keyShowPhone, v);
    await _saveToSupabase();
    notifyListeners();
  }

  Future<void> setShowEmail(bool v) async {
    _showEmail = v;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_keyShowEmail, v);
    await _saveToSupabase();
    notifyListeners();
  }

  Future<void> setShowAddress(bool v) async {
    _showAddress = v;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_keyShowAddress, v);
    await _saveToSupabase();
    notifyListeners();
  }

  /// Cambia el color de acento de la app. Pasa `null` para volver a la
  /// paleta azul por defecto.
  Future<void> setAccentColor(Color? color) async {
    _accentColor = color;
    final prefs = await SharedPreferences.getInstance();
    if (color != null) {
      await prefs.setInt(_keyAccentColor, color.toARGB32());
    } else {
      await prefs.remove(_keyAccentColor);
    }
    await _saveToSupabase();
    notifyListeners();
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    _themeMode = mode;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyThemeMode, _themeModeToString(mode));
    notifyListeners();
  }

  Future<void> setCatalogOosMode(CatalogOosMode mode) async {
    _catalogOosMode = mode;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyCatalogOosMode, _oosModeToString(mode));
    notifyListeners();
  }

  Future<void> addPaymentMethod(String name) async {
    if (name.isEmpty || _paymentMethods.contains(name)) return;
    _paymentMethods.add(name);
    await _saveToSupabase();
    notifyListeners();
  }

  Future<void> renamePaymentMethod(String old, String newName) async {
    final i = _paymentMethods.indexOf(old);
    if (i == -1 || newName.isEmpty || _paymentMethods.contains(newName)) return;
    _paymentMethods[i] = newName;
    await _saveToSupabase();
    notifyListeners();
  }

  Future<void> removePaymentMethod(String name) async {
    _paymentMethods.remove(name);
    await _saveToSupabase();
    notifyListeners();
  }

  Future<void> setGlobalMarginPct(double pct) async {
    _globalMarginPct = pct;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_keyGlobalMargin, pct);
    notifyListeners();
  }

  static CatalogOosMode _oosModeFromString(String s) {
    switch (s) {
      case 'show':  return CatalogOosMode.show;
      case 'hide':  return CatalogOosMode.hide;
      default:      return CatalogOosMode.badge;
    }
  }

  static String _oosModeToString(CatalogOosMode m) {
    switch (m) {
      case CatalogOosMode.show:  return 'show';
      case CatalogOosMode.hide:  return 'hide';
      case CatalogOosMode.badge: return 'badge';
    }
  }

  static ThemeMode _themeModeFromString(String s) {
    switch (s) {
      case 'light': return ThemeMode.light;
      case 'dark':  return ThemeMode.dark;
      default:      return ThemeMode.system;
    }
  }

  static String _themeModeToString(ThemeMode m) {
    switch (m) {
      case ThemeMode.light:  return 'light';
      case ThemeMode.dark:   return 'dark';
      case ThemeMode.system: return 'system';
    }
  }

  Future<void> reset() async {
    _currency       = AppCurrency.usd;
    _copRate        = 4000.0;
    _vesRate        = 36.0;
    _companyName    = '';
    _companyLogoUrl = null;
    _displayName    = '';
    _companyRif     = '';
    _companyPhone   = '';
    _companyEmail   = '';
    _companyAddress = '';
    _showPhone      = true;
    _showEmail      = true;
    _showAddress    = true;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    for (final k in [_keyCode, _keyCopRate, _keyVesRate, _keyCompanyName,
        _keyLogoUrl, _keyDisplayName, _keyRif, _keyPhone, _keyEmail, _keyAddress,
        _keyShowPhone, _keyShowEmail, _keyShowAddress]) {
      await prefs.remove(k);
    }
  }
}
