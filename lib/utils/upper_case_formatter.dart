import 'package:flutter/services.dart';

/// Pasa a MAYÚSCULAS lo que se escribe o se pega (por ejemplo, la referencia de un Zelle), sin mover el cursor.
class UpperCaseTextFormatter extends TextInputFormatter {
  const UpperCaseTextFormatter();

  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) {
    final up = newValue.text.toUpperCase();
    if (up == newValue.text) return newValue;
    return newValue.copyWith(text: up, selection: newValue.selection, composing: TextRange.empty);
  }
}
