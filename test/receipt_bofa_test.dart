import 'package:flutter_test/flutter_test.dart';
import 'package:inventario/utils/receipt_reader.dart';

// Captura real de Bank of America en español: "Su pago fue enviado", "Número de confirmación fyaplwkek" (código SOLO con letras).
void main() {
  const cabecera = 'Éxito\n'
      'Su pago fue enviado\n'
      'Las fechas de transacción se basan en la hora del este.\n'
      'Imprimir o guardar\n'
      'A TRADING GROUP LLC\n'
      'tradingllccompany2@gmail.com\n'
      'Inscrito como TRADING GROUP LLC\n'
      'Desde Adv SafeBalance Banking -\n'
      '7482\n'
      'Cantidad \$600.00\n'
      'Fecha oct 19, 2026\n';
  final layouts = <String, String>{
    'valor en la línea de "Número de"': '${cabecera}Número de fyaplwkek\nconfirmación\nHECHO',
    'valor junto a "confirmación"': '${cabecera}Número de\nconfirmación fyaplwkek\nHECHO',
    'todo en una línea': '${cabecera}Número de confirmación fyaplwkek\nHECHO',
    'valor en la línea de abajo': '${cabecera}Número de\nconfirmación\nfyaplwkek\nHECHO',
    'etiqueta con dos puntos': '${cabecera}Número de confirmación: fyaplwkek\nHECHO',
  };
  for (final e in layouts.entries) {
    test('BoA en español (${e.key})', () {
      final r = parseReceiptText(e.value);
      expect(r.reference, 'FYAPLWKEK', reason: 'referencia leída: ${r.reference}');
      expect(r.method, 'zelle', reason: 'método detectado: ${r.method}');
      expect(r.amount, 600.0);
      expect(r.date, DateTime(2026, 10, 19));
    });
  }

  // no se debe tomar una palabra cualquiera como código
  test('una palabra suelta después de la etiqueta no es un código', () {
    final r = parseReceiptText('Su pago fue enviado\nNúmero de confirmación\nHECHO\nCantidad \$20.00');
    expect(r.reference, isNull, reason: 'referencia leída: ${r.reference}');
  });
}
