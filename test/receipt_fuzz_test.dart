import 'dart:math';
import 'package:flutter_test/flutter_test.dart';
import 'package:inventario/utils/receipt_reader.dart';

// El lector nunca debe lanzar un error, con cualquier texto que devuelva el OCR (incluso basura): si falla, el comprobante no autocompleta nada.
void main() {
  test('el lector no falla con textos al azar', () {
    final rnd = Random(7);
    const words = [
      'Numero', 'de', 'confirmacion', 'confirmación', 'Confirmation', 'number', 'Reference', 'ID', 'Transaction', 'Memo', 'Conf', '#', ':', '-', '\$', '120.50', '1,175.00',
      'Bs', 'USDT', 'Binance', 'Pay', 'Zelle', 'oct', '19,', '2026', 'Cantidad', 'Fecha', 'Desde', 'JPM99d0cqp0h', 'fyaplwkek', 'USBSDXvsNRkm', 'A1', 'x', '', '...', '(…3111)',
      'Orden', 'orden', 'Order', 'ID:', 'Transferencia', 'Pago', 'recibido', 'Bancolombia', 'Nequi', 'COP', '\$', '12', '1/2/3', '10-10-2026', 'ref.', 'Ref', 'REF', 'código', 'Código',
    ];
    for (var n = 0; n < 4000; n++) {
      final lines = List.generate(1 + rnd.nextInt(12), (_) => List.generate(rnd.nextInt(7), (_) => words[rnd.nextInt(words.length)]).join(rnd.nextBool() ? ' ' : '  '));
      final text = lines.join(rnd.nextBool() ? '\n' : '\n\n');
      try {
        parseReceiptText(text);
      } catch (e, st) {
        fail('falló con el texto:\n$text\n\n$e\n$st');
      }
    }
  });
}
