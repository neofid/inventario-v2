import 'package:flutter_test/flutter_test.dart';
import 'package:inventario/utils/receipt_reader.dart';

// Captura real de Chase en español (no dice "Zelle"): "Dinero Enviado", "Número de transacción JPM99d0cqp0h".
void main() {
  const chase = 'Dinero Enviado Cancelar\n'
      'Enviada a TRADING GROUP LLC\n'
      'tradingllccompany2@gmail.com\n'
      'En instantes\n'
      '\$1,175.00\n'
      'Número de transacción JPM99d0cqp0h\n'
      'Paga de TOTAL CHECKING (...3111)\n'
      'Envía en oct 19, 2026\n'
      'Estado Entregado\n'
      'Mensaje al destinatario p';
  const chaseAbajo = 'Dinero Enviado\n'
      'Enviada a TRADING GROUP LLC\n'
      '\$1,175.00\n'
      'Número de transacción\n'
      'JPM99d0cqp0h\n'
      'Paga de\n'
      'TOTAL CHECKING (...3111)\n'
      'Envía en\n'
      'oct 19, 2026\n'
      'Estado\n'
      'Entregado';
  // el OCR a veces cambia letras parecidas o parte la línea: la lectura debe seguir encontrando el código
  const chaseRuido = 'Dinero Enviado\n'
      'Enviada a TRADING GROUP LLC\n'
      '\$1,175.00\n'
      'Numero de transaccion JPM99d0cqp0h\n'
      'Paga de TOTAL CHECKING (..3111)\n'
      'Envia en oct 19, 2026';

  for (final e in {'misma línea': chase, 'valor abajo': chaseAbajo, 'sin acentos': chaseRuido}.entries) {
    test('Chase en español (${e.key})', () {
      final r = parseReceiptText(e.value);
      expect(r.reference, 'JPM99D0CQP0H', reason: 'referencia leída: ${r.reference}');
      expect(r.method, 'zelle', reason: 'método detectado: ${r.method}');
      expect(r.amount, 1175.0);
      expect(r.date, DateTime(2026, 10, 19));
    });
  }
}
