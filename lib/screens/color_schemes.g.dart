import 'package:flutter/material.dart';

// Paleta moderna con tonos más vibrantes y personalidad
const lightColorScheme = ColorScheme(
  brightness: Brightness.light,
  primary: Color(0xFF1565C0), // Azul profundo vibrante
  onPrimary: Color(0xFFFFFFFF),
  primaryContainer: Color(0xFFBBDEFB),
  onPrimaryContainer: Color(0xFF0D47A1),
  secondary: Color(0xFF00897B), // Teal vibrante
  onSecondary: Color(0xFFFFFFFF),
  secondaryContainer: Color(0xFFB2DFDB),
  onSecondaryContainer: Color(0xFF004D40),
  tertiary: Color(0xFFFF6F00), // Ámbar intenso para acentos
  onTertiary: Color(0xFFFFFFFF),
  tertiaryContainer: Color(0xFFFFE0B2),
  onTertiaryContainer: Color(0xFFE65100),
  error: Color(0xFFD32F2F),
  errorContainer: Color(0xFFFFCDD2),
  onError: Color(0xFFFFFFFF),
  onErrorContainer: Color(0xFFB71C1C),
  surface: Color(0xFFF8FAFE),
  onSurface: Color(0xFF1A1C1E),
  // ignore: deprecated_member_use
  surfaceVariant: Color(0xFFE8EDF5),
  onSurfaceVariant: Color(0xFF42474E),
  outline: Color(0xFF72787E),
  onInverseSurface: Color(0xFFF0F0F4),
  inverseSurface: Color(0xFF2F3033),
  inversePrimary: Color(0xFF90CAF9),
  shadow: Color(0xFF000000),
  surfaceTint: Color(0xFF1565C0),
  outlineVariant: Color(0xFFC2C7CE),
  scrim: Color(0xFF000000),
);

const darkColorScheme = ColorScheme(
  brightness: Brightness.dark,
  primary: Color(0xFF90CAF9), // Azul claro para dark mode
  onPrimary: Color(0xFF0D47A1),
  primaryContainer: Color(0xFF1565C0),
  onPrimaryContainer: Color(0xFFBBDEFB),
  secondary: Color(0xFF80CBC4), // Teal claro
  onSecondary: Color(0xFF00352F),
  secondaryContainer: Color(0xFF00695C),
  onSecondaryContainer: Color(0xFFB2DFDB),
  tertiary: Color(0xFFFFAD66), // Naranja cálido — acento visible sin amarillo
  onTertiary: Color(0xFF2D1200),
  tertiaryContainer: Color(0xFF3A1F00), // Contenedor oscuro para contraste
  onTertiaryContainer: Color(0xFFFFD5A8),
  error: Color(0xFFEF9A9A),
  errorContainer: Color(0xFF93000A),
  onError: Color(0xFF690005),
  onErrorContainer: Color(0xFFFFCDD2),
  surface: Color(0xFF121418),
  onSurface: Color(0xFFE2E2E6),
  // ignore: deprecated_member_use
  surfaceVariant: Color(0xFF42474E),
  onSurfaceVariant: Color(0xFFC2C7CE),
  outline: Color(0xFF8C9198),
  onInverseSurface: Color(0xFF1A1C1E),
  inverseSurface: Color(0xFFE2E2E6),
  inversePrimary: Color(0xFF1565C0),
  shadow: Color(0xFF000000),
  surfaceTint: Color(0xFF90CAF9),
  outlineVariant: Color(0xFF42474E),
  scrim: Color(0xFF000000),
);
