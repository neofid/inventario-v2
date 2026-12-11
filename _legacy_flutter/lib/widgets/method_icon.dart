import 'package:flutter/material.dart';

/// Icono de un método de pago: Zelle usa su logo; los demás, su icono de siempre.
class MethodIcon extends StatelessWidget {
  final String key_; // clave del método ("zelle") o su nombre
  final IconData icon;
  final double size;
  final Color? color;
  const MethodIcon(this.key_, this.icon, {super.key, this.size = 18, this.color});

  static bool isZelle(String s) => s.toLowerCase().contains('zelle');
  static bool isBinance(String s) => s.toLowerCase().contains('binance');
  static bool isBancolombia(String s) => s.toLowerCase().contains('bancolombia');

  @override
  Widget build(BuildContext context) {
    if (isZelle(key_)) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(size * 0.24),
        child: Image.asset('assets/zelle_logo.png', width: size, height: size, fit: BoxFit.cover),
      );
    }
    if (isBinance(key_)) {
      return ClipOval(child: Image.asset('assets/binance_logo.png', width: size, height: size, fit: BoxFit.cover));
    }
    if (isBancolombia(key_)) {
      return Image.asset('assets/bancolombia_logo.png', width: size, height: size, fit: BoxFit.contain);
    }
    return Icon(icon, size: size, color: color);
  }
}
