import 'utils/pdf_doc.dart';
import 'widgets/update_banner.dart';
import 'widgets/push_prompt.dart';
import 'widgets/keyboard_inset_guard.dart';
import 'widgets/tap_to_focus_fix.dart';
import 'services/web_push_service.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'providers/inventory_provider.dart';
import 'providers/currency_provider.dart';
import 'providers/cart_provider.dart';
import 'providers/purchase_draft_provider.dart';
import 'services/supabase_service.dart';
import 'services/notification_service.dart';
import 'utils/notification_helper.dart' as notif_helper; // Force inclusion
import 'theme/app_theme.dart';
import 'screens/dashboard_screen.dart';
import 'screens/login_screen.dart';
import 'screens/lock_screen.dart';
import 'services/auth_service.dart';
import 'screens/public_catalog_screen.dart';
import 'screens/demo_screen.dart';
import 'services/viewer_session.dart';
import 'services/role_session.dart';
import 'widgets/role_sidebar_shell.dart' show RoleRoutes;
import 'services/dashboard_access.dart';
import 'services/admin_mode.dart';
import 'screens/role_board_screen.dart';
import 'screens/reset_password_screen.dart';
import 'services/catalog_url_web.dart' if (dart.library.io) 'services/catalog_url_stub.dart' as catalog_url;
import 'utils/brand.dart';
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Errores del framework (por ejemplo al seleccionar, cortar o pegar) al registro de errores, para poder ver qué los causa (máx. 8 por sesión).
  var reported = 0;
  final prevOnError = FlutterError.onError;
  FlutterError.onError = (details) {
    prevOnError?.call(details);
    if (reported++ < 8) {
      final trace = details.stack.toString().split(RegExp(r'[\r\n]+')).take(4).join(' / ');
      SupabaseService.logClientError('flutter', '${details.exceptionAsString()} | $trace');
    }
  };
  // Nota: la configuración del escáner de Almacén (mobile_scanner) NO
  // se hace aquí — acceder a MobileScannerPlatform.instance esta
  // temprano en main(), antes de que Flutter Web termine de registrar
  // los plugins, hacía que el escáner usara el canal nativo
  // (Android/iOS) en vez de la implementación web, rompiendo la cámara
  // por completo (MissingPluginException). Se configura justo antes de
  // usarse, en almacen_pedido_detail_screen.dart.
  // Necesario para que DateFormat(..., 'es') (fechas/horas en español, ej.
  // "hh:mm a" -> "a. m."/"p. m.") no lance LocaleDataException al usarse.
  await initializeDateFormatting('es', null);
  await SupabaseService.initialize();
  if (!kIsWeb) {
    await Firebase.initializeApp();
    await NotificationService.init();
  }
  RoleRoutes.pending = catalog_url.getRoleRoute(); // pantalla de rol abierta antes de refrescar la página
  // Solo se vuelve a esa pantalla al recargar con la sesión abierta; si hay que iniciar sesión, se entra por el inicio
  // (la dirección con #/r/... pudo quedar guardada de antes).
  // Lo mismo para las pantallas del panel de administrador (#/m/...).
  if ((RoleRoutes.pending != null || catalog_url.getModuleKey() != null) && Supabase.instance.client.auth.currentSession == null) {
    RoleRoutes.pending = null;
    catalog_url.clearModuleHash();
  }
  preparePdfFonts();
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  /// Ajustes propios para los campos de texto en el celular. Para diagnosticar problemas de copiar/pegar se pueden apagar con la dirección
  /// (?sin=foco, ?sin=teclado o ?sin=todo); sin ese parámetro la app funciona igual que siempre.
  static Widget _withFieldFixes(Widget w) {
    final sin = Uri.base.queryParameters['sin'] ?? '';
    // El ajuste del teclado/tamaño de pantalla del iPhone solo actúa cuando la persona lleva un rato sin tocar (ver KeyboardInsetGuard).
    if (sin != 'teclado' && sin != 'todo') w = KeyboardInsetGuard(child: w);
    if (sin != 'foco' && sin != 'todo') w = TapToFocusFix(child: w);
    return w;
  }

  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    final rawHash = catalog_url.getRawHash();
    final catalogUserId = catalog_url.getCatalogUserId();
    final registerMode = catalog_url.getRegisterMode();
    final registerPhone = catalog_url.getRegisterPhone();
    final demoToken = catalog_url.getDemoToken();
    final moduleKey = catalog_url.getModuleKey();
    final roleRoute = catalog_url.getRoleRoute();

    // Flutter reescribe la URL a "/" apenas monta su Navigator, lo cual
    // rompe estos enlaces si el usuario recarga la página. La reimponemos
    // varias veces en el primer segundo (el momento exacto en que Flutter
    // hace ese reset varía) para asegurarnos de que la nuestra sea la
    // última en aplicarse y sobreviva a un F5. Esto también aplica al
    // hash de módulo (#/m/cxc, etc.): sin esto, DashboardScreen puede leer
    // el hash ya borrado si el login (AuthGate) tarda en resolver, y por
    // eso el F5 manda siempre a Inicio en vez de quedarse en el módulo.
    if (catalogUserId != null || registerMode || demoToken != null || moduleKey != null || roleRoute != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        for (final delayMs in [0, 50, 150, 300, 600, 1000, 1500]) {
          Future.delayed(Duration(milliseconds: delayMs), () {
            catalog_url.preserveHash(rawHash);
          });
        }
      });
    }

    return MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => InventoryProvider()),
        ChangeNotifierProvider(create: (_) => CurrencyProvider()),
        ChangeNotifierProvider(create: (_) => CartProvider()),
        ChangeNotifierProvider(create: (_) => PurchaseDraftProvider()),
      ],
      child: Consumer<CurrencyProvider>(
        builder: (_, cp, __) => MaterialApp(
          title: cp.companyName.trim().isEmpty ? 'Diservenca App' : '${cp.companyName.trim()} App',
          // el módulo del vendedor usa siempre la paleta de Diservenca (naranja del logo), no el color guardado en la cuenta
          theme: RoleSession.active && RoleSession.role == 'vendedor'
              ? AppTheme.light(const Color(0xFFF2600C))
              : AppTheme.light(cp.accentColor ?? const Color(0xFFF2600C)),
          darkTheme: AppTheme.dark(RoleSession.active && RoleSession.role == 'vendedor' ? const Color(0xFFF2600C) : (cp.accentColor ?? const Color(0xFFF2600C))),
          themeMode: cp.themeMode,
          scrollBehavior: const _AppScrollBehavior(),
          // Traduce al español los textos propios de Flutter que no pasan
          // por el código de la app (tooltips de menús, botón atrás,
          // "Copiar/Pegar", etc. — antes se veían en inglés porque nunca se
          // había fijado el locale).
          locale: const Locale('es'),
          supportedLocales: const [Locale('es')],
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          // Tamaño de letra elegido en Configuración: escala el texto de
          // toda la app (el resto de los tamaños que dependen de la letra
          // se ajustan por su cuenta en cada pantalla vía cp.textSize).
          builder: (context, child) => Theme(
            // avisos emergentes: angostos y centrados en pantalla ancha, a lo ancho en celular
            data: Theme.of(context).copyWith(
              snackBarTheme: SnackBarThemeData(
                behavior: SnackBarBehavior.floating,
                width: MediaQuery.of(context).size.width >= 700 ? 440 : null,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
            ),
            child: MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(cp.textSize.textScale),
            ),
            // Sin SelectionArea global: competía con los campos de texto y estorbaba al copiar, cortar y pegar dentro de ellos.
            // Las pantallas donde hace falta copiar texto fijo (Bancos, cuentas, productos) tienen su propio SelectionArea.
            child: _withFieldFixes(Stack(children: [
              Overlay(
                initialEntries: [OverlayEntry(builder: (_) => child!)],
              ),
              // aviso de versión nueva (solo en la web publicada)
              const Positioned(left: 0, right: 0, top: 0, child: UpdateBanner()),
              // invitación a activar las notificaciones en la web
              const Positioned(left: 0, right: 0, top: 0, child: PushPrompt()),
            ])),
          ),
          ),
          home: catalogUserId != null
              ? PublicCatalogScreen(userId: catalogUserId)
              : demoToken != null
                  ? DemoScreen(token: demoToken)
                  : registerMode
                      ? LoginScreen(initialRegister: true, whatsappPhone: registerPhone)
                      : const AuthGate(),
          debugShowCheckedModeBanner: false,
        ),
      ),
    );
  }
}

/// Permite arrastrar con el dedo/trackpad para hacer scroll (y así poder
/// disparar el gesto de "pull to refresh") en web y desktop, donde Flutter
/// por defecto solo habilita el arrastre para touch/stylus.
class _AppScrollBehavior extends MaterialScrollBehavior {
  const _AppScrollBehavior();

  // las listas siempre se pueden jalar hacia abajo para refrescar, aunque quepan completas en la pantalla
  @override
  ScrollPhysics getScrollPhysics(BuildContext context) => AlwaysScrollableScrollPhysics(parent: super.getScrollPhysics(context));

  @override
  Set<PointerDeviceKind> get dragDevices => {
        PointerDeviceKind.touch,
        // sin el mouse: con el mouse en esta lista, arrastrar dentro de un campo de texto se interpretaba como scroll y no dejaba seleccionar texto
        PointerDeviceKind.stylus,
        PointerDeviceKind.trackpad,
      };
}

class AuthGate extends StatefulWidget {
  const AuthGate({super.key});

  @override
  State<AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<AuthGate> with WidgetsBindingObserver {
  // Bloqueo con PIN / Face ID (se activa en Configuración > Seguridad): se pide al abrir la app y al volver después de un rato
  bool _locked = false;
  bool _lockReady = false;
  DateTime? _hiddenAt;

  // Se detecta de forma síncrona desde la URL porque el evento
  // `passwordRecovery` del stream de Supabase se dispara durante
  // `Supabase.initialize()`, antes de que este listener llegue a
  // suscribirse, y ese evento se pierde (broadcast sin buffer).
  late bool _recovering = catalog_url.hasRecoveryCode();

  // null = todavía no se sabe (o no está logueado); '' = no es viewer
  // (cuenta normal); cualquier otro texto = es viewer, nombre de la
  // empresa que está viendo de solo lectura.
  String? _viewerCompanyName;
  bool _roleChecked = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _checkLock();
    // Listen to auth changes to load/clear data
    Supabase.instance.client.auth.onAuthStateChange.listen((data) {
      if (!mounted) return;
      final event = data.event;
      if (event == AuthChangeEvent.passwordRecovery) {
        setState(() => _recovering = true);
      } else if (event == AuthChangeEvent.signedIn) {
        _onSignedIn();
      } else if (event == AuthChangeEvent.signedOut) {
        setState(() => _recovering = false);
        // al cerrar sesión desde cualquier módulo, se cierran las pantallas abiertas para que se vea el inicio de sesión
        Navigator.of(context).popUntil((route) => route.isFirst);
        // cualquier cierre de sesión (botón, sesión vencida, otro módulo): la dirección de la última pantalla se borra para que
        // al volver a entrar se empiece por el inicio. Se repite un momento después porque las pantallas que se acaban de cerrar
        // restauran la dirección anterior al terminar de cerrarse.
        for (final ms in [0, 150, 500, 1200]) {
          Future.delayed(Duration(milliseconds: ms), catalog_url.clearModuleHash);
        }
        _onSignedOut();
      }
    });

    AdminMode.reroute = _reroute;
    // If already logged in at startup, load data
    if (Supabase.instance.client.auth.currentUser != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _onSignedIn());
    }
  }

  Future<void> _saveKindHint(String kind) async {
    try {
      final uid = Supabase.instance.client.auth.currentUser?.id;
      if (uid != null) (await SharedPreferences.getInstance()).setString('acct_kind|$uid', kind);
    } catch (_) {}
  }

  Future<void> _onSignedIn() async {
    // Cuenta de staff (Vendedor/Oficina/Almacén/Despachador): va directo
    // al tablero de pedidos de su rol, no al panel completo.
    // Cada viaje a la base de datos cuesta ~0,4 s, así que todo lo que se puede pedir sin saber aún el tipo de cuenta
    // sale a la vez que las consultas de contexto (si no aplica, simplemente se ignora):
    final settingsEarly = SupabaseService.getRoleSettingsRaw()..ignore(); // configuración de la empresa (cuentas de rol)
    final pedidosEarly = SupabaseService.getRolePedidos()..ignore(); // lista de pedidos (vendedor, oficina, almacén)
    // Un administrador normal necesita productos y configuración propia: se recuerda qué tipo de cuenta fue la última vez
    // para pedirlos desde el primer momento, sin esperar a confirmar el rol.
    String? hint;
    try {
      final uid = Supabase.instance.client.auth.currentUser?.id;
      if (uid != null) hint = (await SharedPreferences.getInstance()).getString('acct_kind|$uid');
    } catch (_) {}
    Future<void>? ownerProductsEarly;
    Future<void>? ownerSettingsEarly;
    if (hint == 'owner' && mounted) {
      final ip0 = Provider.of<InventoryProvider>(context, listen: false);
      final cp0 = Provider.of<CurrencyProvider>(context, listen: false);
      ownerProductsEarly = ip0.loadProducts();
      ownerSettingsEarly = cp0.load();
    }
    final (roleCtx, viewerCtx) = await (
      SupabaseService.getRoleContext(),
      _orNull(SupabaseService.getViewerContext()),
    ).wait;
    if (!mounted) return;
    if (roleCtx != null && roleCtx.modules != null && roleCtx.modules!.isNotEmpty) {
      // Usuario con módulos asignados: ve el panel completo, pero solo
      // esos módulos, trabajando sobre los datos de la empresa.
      RoleSession.reset();
      ViewerSession.active = false;
      DashboardAccess.allowed = roleCtx.modules!.toSet();
      SupabaseService.setEffectiveUserId(roleCtx.targetUserId);
      if (!kIsWeb) { NotificationService.saveTokenAfterLogin(); } else { WebPushService.refresh(); } // el teléfono queda registrado para recibir avisos
      final cp = Provider.of<CurrencyProvider>(context, listen: false);
      final ip = Provider.of<InventoryProvider>(context, listen: false);
      final productsFuture = ip.loadProducts(); // en paralelo con la configuración
      await cp.loadForRole(preloaded: settingsEarly);
      if (!mounted) return;
      setState(() {
        _viewerCompanyName = '';
        _roleChecked = true;
      });
      await productsFuture;
      return;
    }
    if (roleCtx != null) {
      // sin esto, currentUserId caía al id de ESTA cuenta de rol (no el del dueño de los datos): rompía
      // cualquier pantalla que arme algo con currentUserId directo, como el enlace del catálogo del vendedor.
      SupabaseService.setEffectiveUserId(roleCtx.targetUserId);
      if (roleCtx.role == 'vendedor') AdminMode.refresh(); // si es un administrador en modo vendedor, podrá volver
      RoleSession.active = true;
      RoleSession.role = roleCtx.role;
      RoleSession.displayName = roleCtx.displayName;
      RoleSession.sellerId = roleCtx.sellerId;
      RoleSession.companyName = roleCtx.companyName.isNotEmpty ? roleCtx.companyName : 'Inventario';
      // La lista de pedidos (o de rutas) se pide ya, junto con la configuración de la empresa.
      _saveKindHint('role');
      if (!kIsWeb) { NotificationService.saveTokenAfterLogin(); } else { WebPushService.refresh(); } // el teléfono queda registrado para recibir avisos
      RoleSession.prefetch(roleCtx.role == 'despachador' ? SupabaseService.getRoleRutas() : pedidosEarly);
      final cp = Provider.of<CurrencyProvider>(context, listen: false);
      await cp.loadForRole(preloaded: settingsEarly);
      if (!mounted) return;
      catalog_url.setFavicon(
          isDiservenca(cp.companyName) ? diservencaFaviconDataUri : '');
      setState(() {
        _viewerCompanyName = '';
        _roleChecked = true;
      });
      return;
    }
    RoleSession.active = false;
    setState(() => _roleChecked = true);

    if (!mounted) return;
    if (viewerCtx != null && await SupabaseService.getViewerFullAccess()) {
      // Viewer con acceso total: trabaja como administrador sobre los
      // datos de la empresa (las reglas de la base de datos se lo permiten).
      ViewerSession.active = false;
      DashboardAccess.reset();
      AdminMode.refresh(); // si tiene ficha de vendedor, podrá pasar a modo vendedor
      SupabaseService.setEffectiveUserId(viewerCtx.targetUserId);
      if (!kIsWeb) { NotificationService.saveTokenAfterLogin(); } else { WebPushService.refresh(); }
      final cp = Provider.of<CurrencyProvider>(context, listen: false);
      final ip = Provider.of<InventoryProvider>(context, listen: false);
      final productsFuture = ip.loadProducts(); // en paralelo con la configuración
      await cp.loadForViewer();
      if (!mounted) return;
      setState(() => _viewerCompanyName = '');
      await productsFuture;
      return;
    }
    if (viewerCtx != null) {
      // Cuenta de solo lectura: no tiene inventario propio (eso lo
      // carga cada pantalla via getViewerProducts/CuentasPorCobrar),
      // pero sí aplica la moneda/tasa/color de la empresa que está
      // viendo, y fuerza tema claro (no depende del modo del sistema).
      ViewerSession.active = true;
      final cp = Provider.of<CurrencyProvider>(context, listen: false);
      await cp.loadForViewer();
      if (!mounted) return;
      setState(() => _viewerCompanyName = viewerCtx.companyName.isNotEmpty
          ? viewerCtx.companyName
          : 'Inventario');
      return;
    }
    ViewerSession.active = false;
    setState(() => _viewerCompanyName = '');
    _saveKindHint('owner');
    final cp = Provider.of<CurrencyProvider>(context, listen: false);
    final ip = Provider.of<InventoryProvider>(context, listen: false);
    // si ya salieron al comienzo (cuenta de administrador conocida), no se piden otra vez
    final productsFuture = ownerProductsEarly ?? ip.loadProducts(); // en paralelo con la configuración
    await (ownerSettingsEarly ?? cp.load());
    // Favicon de marca lo antes posible, para que se vea desde el primer
    // frame en cualquier pantalla y no solo en el panel principal.
    catalog_url.setFavicon(
        isDiservenca(cp.companyName) ? diservencaFaviconDataUri : '');
    await productsFuture;
    if (!kIsWeb) { NotificationService.saveTokenAfterLogin(); } else { WebPushService.refresh(); }
  }

  /// Una consulta opcional: si falla, se trata como "no aplica".
  static Future<T?> _orNull<T>(Future<T?> f) async {
    try {
      return await f;
    } catch (_) {
      return null;
    }
  }

  Future<void> _checkLock() async {
    var locked = false;
    try {
      final enabled = await AuthService.isAuthEnabled();
      final hasPin = (await AuthService.getPin()) != null;
      locked = enabled && hasPin && Supabase.instance.client.auth.currentSession != null;
    } catch (_) {}
    if (mounted) {
      setState(() {
        _locked = locked;
        _lockReady = true;
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden || state == AppLifecycleState.paused) {
      _hiddenAt ??= DateTime.now();
    } else if (state == AppLifecycleState.resumed) {
      final at = _hiddenAt;
      _hiddenAt = null;
      // al volver a la pestaña después de un rato, se refrescan los productos para no mostrar nombres o precios viejos
      if (at != null && DateTime.now().difference(at) > const Duration(seconds: 20) && Supabase.instance.client.auth.currentSession != null) {
        try {
          Provider.of<InventoryProvider>(context, listen: false).refreshProducts();
        } catch (_) {}
      }
      // si estuvo más de un minuto fuera de la app, vuelve a pedir PIN / Face ID
      if (at != null && DateTime.now().difference(at) > const Duration(minutes: 1) && Supabase.instance.client.auth.currentSession != null) {
        _checkLock();
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// Cambio de modo (administrador <-> vendedor): se vuelve a decidir la pantalla sin cerrar sesión.
  Future<void> _reroute() async {
    if (!mounted) return;
    Navigator.of(context).popUntil((r) => r.isFirst);
    catalog_url.clearModuleHash();
    setState(() {
      _roleChecked = false;
      _viewerCompanyName = null;
    });
    RoleSession.reset();
    ViewerSession.reset();
    DashboardAccess.reset();
    await _onSignedIn();
  }

  Future<void> _onSignedOut() async {
    AdminMode.reset();
    _locked = false;
    _viewerCompanyName = null;
    _roleChecked = false;
    ViewerSession.reset();
    RoleSession.reset();
    DashboardAccess.reset();
    SupabaseService.setEffectiveUserId(null);
    Provider.of<InventoryProvider>(context, listen: false).clear();
    await Provider.of<CurrencyProvider>(context, listen: false).reset();
    catalog_url.setFavicon('');
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<AuthState>(
      stream: Supabase.instance.client.auth.onAuthStateChange,
      builder: (context, snapshot) {
        // While connecting
        if (snapshot.connectionState == ConnectionState.waiting &&
            Supabase.instance.client.auth.currentUser == null) {
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        }

        final session = Supabase.instance.client.auth.currentSession;
        if (session == null) {
          // en la web el inicio de sesión es el formulario nativo de la página (ver web/index.html); la APK usa su propia pantalla
          if (kIsWeb && catalog_url.showNativeLogin()) return const Scaffold(backgroundColor: Colors.white);
          return const LoginScreen();
        }
        if (kIsWeb) catalog_url.hideNativeLogin();

        if (!_lockReady) {
          return const Scaffold(body: Center(child: CircularProgressIndicator()));
        }
        if (_locked) {
          return LockScreen(onUnlocked: () => setState(() => _locked = false));
        }

        if (_recovering) {
          return ResetPasswordScreen(
            isRecovery: true,
            onDone: () {
              setState(() => _recovering = false);
              _onSignedIn();
            },
          );
        }

        // Todavía verificando si es una cuenta de rol o viewer (justo
        // después de iniciar sesión); evita parpadear el panel completo.
        if (!_roleChecked || _viewerCompanyName == null) {
          return const Scaffold(body: Center(child: CircularProgressIndicator()));
        }

        // Cuenta de staff (Vendedor/Oficina/Almacén/Despachador): va a su
        // tablero de pedidos, no al panel completo.
        if (RoleSession.active) {
          return const RoleBoardScreen();
        }

        // Cuenta viewer: mismo panel de siempre (DashboardScreen), para
        // que se vea idéntico al de una cuenta normal; ViewerSession.active
        // hace que Inventario y Cuentas x Cobrar carguen los datos de la
        // empresa vista, y bloquea las acciones de escritura.
        return const DashboardScreen();
      },
    );
  }
}
