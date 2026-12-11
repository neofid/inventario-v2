import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

final _intGroupFmt = NumberFormat('#,##0', 'es');

/// Formatea en vivo lo que el usuario escribe con separador de miles (.)
/// y, si [allowDecimal] es true, separador decimal (,) con hasta 2 decimales.
class ThousandsInputFormatter extends TextInputFormatter {
  final bool allowDecimal;
  ThousandsInputFormatter({this.allowDecimal = true});

  @override
  TextEditingValue formatEditUpdate(
      TextEditingValue oldValue, TextEditingValue newValue) {
    var text = newValue.text;
    if (text.isEmpty) return newValue;

    // el punto del teclado numérico (como en Venezuela) funciona como coma decimal: si lo que se acaba de escribir es un punto, se toma como coma
    if (allowDecimal && text.length == oldValue.text.length + 1) {
      final i = newValue.selection.baseOffset - 1;
      if (i >= 0 && i < text.length && text[i] == '.') {
        text = oldValue.text.contains(',') ? text.replaceRange(i, i + 1, '') : text.replaceRange(i, i + 1, ',');
      }
    }

    if (!allowDecimal) {
      final digits = text.replaceAll(RegExp(r'[^0-9]'), '');
      if (digits.isEmpty) return const TextEditingValue(text: '');
      final formatted = _intGroupFmt.format(int.parse(digits));
      return TextEditingValue(
          text: formatted, selection: TextSelection.collapsed(offset: formatted.length));
    }

    final hasComma = text.contains(',');
    final parts = text.split(',');
    final intDigits = parts[0].replaceAll(RegExp(r'[^0-9]'), '');
    String decDigits =
        parts.length > 1 ? parts.sublist(1).join().replaceAll(RegExp(r'[^0-9]'), '') : '';
    if (decDigits.length > 2) decDigits = decDigits.substring(0, 2);

    final formattedInt = intDigits.isEmpty ? '' : _intGroupFmt.format(int.parse(intDigits));
    final result = hasComma ? '$formattedInt,$decDigits' : formattedInt;

    return TextEditingValue(
        text: result, selection: TextSelection.collapsed(offset: result.length));
  }
}

/// Convierte un texto formateado ("1.550,00" o "1.550") a un double válido.
double? parseFormattedNumber(String text) {
  if (text.trim().isEmpty) return null;
  return double.tryParse(text.replaceAll('.', '').replaceAll(',', '.'));
}

/// Formatea un double para mostrarlo en un campo de texto con separador de
/// miles y coma decimal (solo si tiene decimales distintos de cero).
String formatNumberForInput(double value) {
  if (value == value.roundToDouble()) {
    return _intGroupFmt.format(value);
  }
  return NumberFormat('#,##0.##', 'es').format(value);
}
