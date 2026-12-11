import 'package:flutter/material.dart';

/// Cono monetario usado en el desglose de billetes de Caja Chica.
const List<int> usdDenominations = [100, 50, 20, 10, 5, 1];
/// Pesos colombianos: billetes de 2.000 a 100.000 y monedas de curso legal (Banco de la República): 20, 50, 100, 200, 500 y 1.000.
/// La de 1.000 existe como billete y como moneda: es un solo renglón, porque vale lo mismo.
const List<int> copDenominations = [100000, 50000, 20000, 10000, 5000, 2000, 1000, 500, 200, 100, 50, 20];

/// Nota que acompaña a la denominación: "moneda" (500 y menos) o "billete o moneda" (1.000). Vacía para los billetes.
String denominationNote(String currency, int denom) {
  if (currency != 'COP') return '';
  if (denom == 1000) return 'billete o moneda';
  if (denom < 1000) return 'moneda';
  return '';
}

List<int> denominationsFor(String currency) =>
    currency == 'COP' ? copDenominations : usdDenominations;

double breakdownTotal(Map<int, int> counts) {
  double total = 0;
  counts.forEach((denom, qty) => total += denom * qty);
  return total;
}

/// Color aproximado de cada billete, solo para identificarlo visualmente
/// en el desglose (no son fotos reales de los billetes).
const Map<int, Color> _usdColors = {
  100: Color(0xFF2E7D32),
  50: Color(0xFF8E24AA),
  20: Color(0xFFEF6C00),
  10: Color(0xFFC62828),
  5: Color(0xFF3949AB),
  1: Color(0xFF546E7A),
};

const Map<int, Color> _copColors = {
  100000: Color(0xFF6A1B9A),
  50000: Color(0xFFA0522D),
  20000: Color(0xFFD84315),
  10000: Color(0xFF1565C0),
  5000: Color(0xFF4527A0),
  2000: Color(0xFF558B2F),
  1000: Color(0xFFC62828),
  500: Color(0xFFB8860B),
  200: Color(0xFF8D6E63),
  100: Color(0xFF78909C),
  50: Color(0xFF607D8B),
  20: Color(0xFFA1887F),
};

Color colorForDenomination(String currency, int denom) {
  final map = currency == 'COP' ? _copColors : _usdColors;
  return map[denom] ?? const Color(0xFF757575);
}
