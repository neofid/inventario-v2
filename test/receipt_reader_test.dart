import 'package:flutter_test/flutter_test.dart';
import 'package:inventario/utils/receipt_reader.dart';

void main() {
  test('Zelle en inglés', () {
    final r = parseReceiptText('Zelle\nYou sent \$100.00\nTo: JOHN DOE\nOct 4, 2026\nConfirmation number: BAC123456789\n');
    expect(r.amount, 100.0);
    expect(r.currency, 'USD');
    expect(r.date, DateTime(2026, 10, 4));
    expect(r.reference, 'BAC123456789');
  });

  test('Zelle con coma de miles', () {
    final r = parseReceiptText('Amount \$1,250.50\nDate 10/04/2026\nConfirmation 77AB99221');
    expect(r.amount, 1250.50);
    expect(r.date, DateTime(2026, 4, 10)); // día/mes: formato local
  });

  test('Transferencia en Bs', () {
    final r = parseReceiptText('Transferencia realizada\nMonto: Bs. 50.000,00\nFecha: 04/10/2026\nNúmero de referencia: 0012345678');
    expect(r.amount, 50000.0);
    expect(r.currency, 'VES');
    expect(r.date, DateTime(2026, 10, 4));
    expect(r.reference, '0012345678');
  });

  test('Binance Pay con fecha ISO', () {
    final r = parseReceiptText('Binance Pay\nAmount 80.00 USDT\n2026-10-03 14:22:10\nOrder ID: 402938475610293847');
    expect(r.amount, 80.0);
    expect(r.currency, 'USDT');
    expect(r.date, DateTime(2026, 10, 3));
    expect(r.reference, '402938475610293847');
  });

  test('Fecha en español', () {
    final r = parseReceiptText('Pagaste \$45,00\n4 de octubre de 2026\nReferencia 889900112');
    expect(r.amount, 45.0);
    expect(r.date, DateTime(2026, 10, 4));
  });

  test('Referencia con distintos nombres', () {
    expect(parseReceiptText('Zelle\nYou sent \$50.00\nMemo: ZL99887766').reference, 'ZL99887766');
    expect(parseReceiptText('Transaction ID\n  A1B2C3D4E5F6\n\$20.00').reference, 'A1B2C3D4E5F6');
    expect(parseReceiptText('Nro. de operación 0045678123\nBs 1.000,00').reference, '0045678123');
    expect(parseReceiptText('ID de transacción: 77889900AA').reference, '77889900AA');
  });

  test('Referencia sin palabra clave: el código más largo con varios dígitos', () {
    final r = parseReceiptText('Pago móvil\nBs. 3.500,00\n04/10/2026\n0012398745612');
    expect(r.reference, '0012398745612');
  });

  test('Sin referencia (ej. Chase): no inventa nada', () {
    final r = parseReceiptText('Zelle\nYou sent \$100.00\nTo: MARIA\nOct 4, 2026');
    expect(r.reference, isNull);
  });

  test('Quién envía', () {
    expect(parseReceiptText('Zelle\nFrom: JOHN DOE\nAmount \$10.00').sender, 'JOHN DOE');
    expect(parseReceiptText('Enviado por: Maria Perez\nMonto \$10.00').sender, 'Maria Perez');
    expect(parseReceiptText('You sent \$10.00\nTo: JUAN').sender, isNull);
  });

  test('Captura real de Zelle (Bank of America en español)', () {
    final r = parseReceiptText('12:41 wl 56+ ©)\nExito\nSu pago fue enviado\nLas fechas de transaccion se basan en la hora del este.\n'
        'Imprimir o guardar\nA EDWIN MOGOLLON\nayuverchacon@gmail.com (]\nInscrito como EDWIN MOGOLLON z\nDesde Adv Plus Banking - 0720\n'
        'Cantidad \$60.00\nFecha oct 02, 2026\nNumero de i4efe8gok\nconfirmacion\nInformacion y divulgaciones legales\n');
    expect(r.amount, 60.0);
    expect(r.date, DateTime(2026, 10, 2));
    expect(r.reference, 'I4EFE8GOK');
  });

  test('Clasifica la moneda del comprobante: Bs, USDT o \$', () {
    expect(parseReceiptText('Transferencia\nMonto Bs. 45.402,00\nRef 9876543210').currency, 'VES');
    expect(parseReceiptText('Binance Pay\nAmount 80.00 USDT\nOrder ID 402938475610293847').currency, 'USDT');
    expect(parseReceiptText('Zelle\nYou sent \$100.00\nConfirmation BAC123456789').currency, 'USD');
    expect(parseReceiptText('Cantidad USDT 25.50').currency, 'USDT');
  });

  test('Sin datos legibles', () {
    final r = parseReceiptText('hola mundo');
    expect(r.ocrRan, true);
    expect(r.foundAnything, false);
  });

  group('detección del método de pago', () {
    test('Zelle por la marca', () {
      expect(parseReceiptText('Zelle\nYou sent \$100.00\nConfirmation number: BAC123456789').method, 'zelle');
    });
    test('Zelle de Bank of America en español, sin la palabra Zelle', () {
      final r = parseReceiptText('Éxito\nSu pago fue enviado\nDesde Adv Plus Banking - 0720\nCantidad \$60.00\nFecha oct 02, 2026\nNúmero de i4efe8gok confirmación');
      expect(r.method, 'zelle');
      expect(r.amount, 60.0);
    });
    test('Binance Pay', () {
      expect(parseReceiptText('Binance Pay\nAmount 80.00 USDT\nOrder ID: 402938475610293847').method, 'binance_pay');
    });
    test('USDT sin la marca también es Binance', () {
      expect(parseReceiptText('Enviaste 25.00 USDT\nID de pago 123456789').method, 'binance_pay');
    });
    test('Transferencia en bolívares', () {
      expect(parseReceiptText('Transferencia realizada\nMonto: Bs. 50.000,00\nNúmero de referencia: 0012345678').method, 'transferencia_ves');
    });
    test('Banco venezolano aunque no diga Bs', () {
      expect(parseReceiptText('Banesco\nOperación exitosa\nReferencia 99887766').method, 'transferencia_ves');
    });
    test('Bancolombia en pesos', () {
      final r = parseReceiptText('Bancolombia\nTransferencia exitosa\nValor \$ 200.000\nNúmero de aprobación 4455667');
      expect(r.method, 'bancolombia');
      expect(r.amount, 200000.0);
    });
    test('un texto sin pistas no adivina', () {
      expect(parseReceiptText('Pago recibido\nMonto 10.00').method, isNull);
    });
  });
}
