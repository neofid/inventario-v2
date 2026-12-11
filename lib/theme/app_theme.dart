import 'package:flutter/material.dart';
import '../screens/color_schemes.g.dart' as generated;

class AppTheme {
  /// Avisos emergentes: en pantalla ancha (escritorio) quedan centrados y angostos en lugar de ocupar
  /// todo el ancho como en celular; en celular siguen a lo ancho.
  static SnackBarThemeData _snackBarTheme() {
    final views = WidgetsBinding.instance.platformDispatcher.views;
    final wide = views.isNotEmpty && views.first.physicalSize.width / views.first.devicePixelRatio >= 700;
    return SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      width: wide ? 440 : null,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    );
  }

  // Gradientes reutilizables
  static const primaryGradient = LinearGradient(
    colors: [Color(0xFF1565C0), Color(0xFF0D47A1)],
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
  );

  static const secondaryGradient = LinearGradient(
    colors: [Color(0xFF00897B), Color(0xFF004D40)],
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
  );

  static const accentGradient = LinearGradient(
    colors: [Color(0xFFFF8F00), Color(0xFFFF6F00)],
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
  );

  static const darkPrimaryGradient = LinearGradient(
    colors: [Color(0xFF1E88E5), Color(0xFF1565C0)],
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
  );

  /// [ColorScheme.fromSeed] no usa el color semilla tal cual para `primary`:
  /// lo pasa por su algoritmo de tonos (M3), que para naranjas y rojos casi
  /// siempre lo apaga hacia marrón. Forzamos `primary`/`onPrimary` (y sus
  /// contenedores) al color exacto que el usuario eligió, y dejamos que el
  /// resto de la paleta (secondary, surfaces, etc.) siga viniendo del
  /// algoritmo de M3 — así todo lo que lee `colorScheme.primary` en la app
  /// (botones, FAB, chips, bordes de foco) muestra el color real elegido.
  static ColorScheme _withExactPrimary(ColorScheme base, Color seed) {
    final onSeed =
        ThemeData.estimateBrightnessForColor(seed) == Brightness.dark ? Colors.white : Colors.black;
    final hsl = HSLColor.fromColor(seed);
    final isDark = base.brightness == Brightness.dark;
    final container = hsl.withLightness(isDark ? 0.24 : 0.88).toColor();
    final onContainer = hsl.withLightness(isDark ? 0.88 : 0.24).toColor();
    return base.copyWith(
      primary: seed,
      onPrimary: onSeed,
      primaryContainer: container,
      onPrimaryContainer: onContainer,
    );
  }

  /// Genera el tema claro. Si el usuario eligió un color de acento en
  /// Configuración, la paleta completa se deriva de ese color con
  /// [ColorScheme.fromSeed]; si no, se usa la paleta azul generada
  /// (`color_schemes.g.dart`), igual que antes de que existiera esta opción.
  static ThemeData light([Color? seed]) {
    var lightColorScheme = seed != null
        ? ColorScheme.fromSeed(seedColor: seed)
        : generated.lightColorScheme;
    if (seed != null) lightColorScheme = _withExactPrimary(lightColorScheme, seed);
    // fondo blanco siempre en modo claro (antes la superficie se teñía con el color de acento)
    lightColorScheme = lightColorScheme.copyWith(surface: Colors.white, surfaceContainerLowest: Colors.white, surfaceContainerLow: Colors.white);
    // paleta Diservenca: los tonos rosados que genera M3 a partir del naranja se cambian por durazno suave y neutros
    if (seed != null && seed.toARGB32() == 0xFFF2600C) {
      lightColorScheme = lightColorScheme.copyWith(
        primaryContainer: const Color(0xFFFFE9DA),
        onPrimaryContainer: const Color(0xFFB34A00),
        secondaryContainer: const Color(0xFFFFE9DA),
        onSecondaryContainer: const Color(0xFFB34A00),
        tertiaryContainer: const Color(0xFFFFE9DA),
        surfaceContainer: const Color(0xFFFAFAF8),
        surfaceContainerHigh: const Color(0xFFF6F6F3),
        surfaceContainerHighest: const Color(0xFFF1F1EE),
        outlineVariant: const Color(0xFFFFD2A8),
      );
    }
    return ThemeData(
        useMaterial3: true,
        colorScheme: lightColorScheme,
        drawerTheme: const DrawerThemeData(backgroundColor: Colors.white, surfaceTintColor: Colors.transparent),
        scaffoldBackgroundColor: Colors.white, // fondo blanco siempre (modo claro)
        fontFamily: 'Roboto',
        focusColor: Colors.transparent,
        hoverColor: Colors.transparent,
        highlightColor: Colors.transparent,
        splashColor: Colors.transparent,
        appBarTheme: AppBarTheme(
          backgroundColor: Colors.transparent,
          foregroundColor: lightColorScheme.onSurface,
          elevation: 0,
          centerTitle: false,
          titleSpacing: 6,
          titleTextStyle: TextStyle(
            color: lightColorScheme.onSurface,
            fontSize: 18,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.5,
          ),
        ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: lightColorScheme.surfaceContainerHighest.withAlpha(80),
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide.none,
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide:
                BorderSide(color: lightColorScheme.outline.withAlpha(40)),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide:
                BorderSide(color: lightColorScheme.primary, width: 2),
          ),
          floatingLabelStyle: TextStyle(
            color: lightColorScheme.primary,
            fontWeight: FontWeight.w600,
          ),
        ),
        cardTheme: CardThemeData(
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: BorderSide(
                color: lightColorScheme.outlineVariant.withAlpha(80)),
          ),
          clipBehavior: Clip.antiAlias,
          color: Colors.white,
          surfaceTintColor: Colors.transparent,
        ),
        elevatedButtonTheme: ElevatedButtonThemeData(
          style: ElevatedButton.styleFrom(
            backgroundColor: lightColorScheme.primary,
            foregroundColor: lightColorScheme.onPrimary,
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14)),
            padding:
                const EdgeInsets.symmetric(vertical: 16, horizontal: 28),
            elevation: 2,
            shadowColor: lightColorScheme.primary.withAlpha(80),
            textStyle: const TextStyle(
              fontWeight: FontWeight.w600,
              fontSize: 15,
              letterSpacing: 0.3,
            ),
          ),
        ),
        floatingActionButtonTheme: FloatingActionButtonThemeData(
          backgroundColor: lightColorScheme.primary,
          foregroundColor: lightColorScheme.onPrimary,
          elevation: 4,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
          ),
        ),
        chipTheme: ChipThemeData(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
          side: BorderSide.none,
        ),
        dialogTheme: DialogThemeData(
          constraints: const BoxConstraints(minWidth: 280, maxWidth: 480), // en pantalla ancha no se estiran de lado a lado
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(24),
          ),
          elevation: 8,
        ),
        snackBarTheme: _snackBarTheme(),
        dividerTheme: DividerThemeData(
          color: lightColorScheme.outlineVariant.withAlpha(60),
          thickness: 1,
        ),
      );
  }

  static ThemeData get lightTheme => light();

  /// Genera el tema oscuro; misma lógica de acento que [light].
  static ThemeData dark([Color? seed]) {
    var darkColorScheme = seed != null
        ? ColorScheme.fromSeed(seedColor: seed, brightness: Brightness.dark)
        : generated.darkColorScheme;
    if (seed != null) darkColorScheme = _withExactPrimary(darkColorScheme, seed);
    final buttonColor = seed != null ? darkColorScheme.primary : const Color(0xFF1E88E5);
    return ThemeData(
        useMaterial3: true,
        colorScheme: darkColorScheme,
        scaffoldBackgroundColor: darkColorScheme.surface,
        fontFamily: 'Roboto',
        focusColor: Colors.transparent,
        hoverColor: Colors.transparent,
        highlightColor: Colors.transparent,
        splashColor: Colors.transparent,
        appBarTheme: AppBarTheme(
          backgroundColor: Colors.transparent,
          foregroundColor: darkColorScheme.onSurface,
          elevation: 0,
          centerTitle: false,
          titleSpacing: 6,
          titleTextStyle: TextStyle(
            color: darkColorScheme.onSurface,
            fontSize: 18,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.5,
          ),
        ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: darkColorScheme.surfaceContainerHighest.withAlpha(80),
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide.none,
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide:
                BorderSide(color: darkColorScheme.outline.withAlpha(40)),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide:
                BorderSide(color: darkColorScheme.primary, width: 2),
          ),
          floatingLabelStyle: TextStyle(
            color: darkColorScheme.primary,
            fontWeight: FontWeight.w600,
          ),
        ),
        cardTheme: CardThemeData(
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: BorderSide(
                color: darkColorScheme.outlineVariant.withAlpha(80)),
          ),
          clipBehavior: Clip.antiAlias,
          color: const Color(0xFF1E2128),
          surfaceTintColor: Colors.transparent,
        ),
        elevatedButtonTheme: ElevatedButtonThemeData(
          style: ElevatedButton.styleFrom(
            backgroundColor: buttonColor,
            foregroundColor: Colors.white,
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14)),
            padding:
                const EdgeInsets.symmetric(vertical: 16, horizontal: 28),
            elevation: 2,
            shadowColor: buttonColor.withAlpha(80),
            textStyle: const TextStyle(
              fontWeight: FontWeight.w600,
              fontSize: 15,
              letterSpacing: 0.3,
            ),
          ),
        ),
        textButtonTheme: TextButtonThemeData(
          style: TextButton.styleFrom(
            foregroundColor: seed != null ? darkColorScheme.primary : const Color(0xFF90CAF9),
          ),
        ),
        floatingActionButtonTheme: FloatingActionButtonThemeData(
          backgroundColor: buttonColor,
          foregroundColor: Colors.white,
          elevation: 4,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
          ),
        ),
        chipTheme: ChipThemeData(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
          side: BorderSide.none,
          selectedColor: buttonColor,
          labelStyle: const TextStyle(color: Colors.white),
          secondaryLabelStyle: const TextStyle(color: Colors.white),
        ),
        dialogTheme: DialogThemeData(
          constraints: const BoxConstraints(minWidth: 280, maxWidth: 480), // en pantalla ancha no se estiran de lado a lado
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(24),
          ),
          elevation: 8,
        ),
        snackBarTheme: _snackBarTheme(),
        dividerTheme: DividerThemeData(
          color: darkColorScheme.outlineVariant.withAlpha(60),
          thickness: 1,
        ),
      );
  }

  static ThemeData get darkTheme => dark();
}
