import 'package:flutter_test/flutter_test.dart';
import 'package:inventario/utils/receipt_reader.dart';

void main() {
  realCaptures();
  usdtOnly();
  destino();
  cuentaPorNombre();
  test('Binance Pay en inglés', () {
    final r = parseReceiptText('Payment Successful\n10.00 USDT\nStatus Completed\nOrder ID 312345678901234567\nPayment Method Funding Wallet\nTime 2026-10-19 10:22:31\nPay to Diservenca');
    expect(r.method, 'binance_pay');
    expect(r.amount, 10.0);
    expect(r.reference, '312345678901234567');
  });
  test('Binance Pay en español', () {
    final r = parseReceiptText('Pago exitoso\n25.50 USDT\nEstado Completado\nID de la orden\n312345678901234567\nFecha 19/10/2026 10:22\nMétodo de pago Billetera de fondos');
    expect(r.method, 'binance_pay');
    expect(r.amount, 25.5);
    expect(r.reference, '312345678901234567');
  });
  test('Binance con OCR sucio', () {
    final r = parseReceiptText('Binance Pay\n- 12.00 USDT\nOrder ID\n312345678901234567\n');
    expect(r.method, 'binance_pay');
    expect(r.reference, '312345678901234567');
  });
}

void realCaptures() {
  test('captura real de Binance (modo oscuro, OCR sin invertir)', () {
    final r = parseReceiptText('11:58 8 w=\n« Detalles del pago\nporte\n© Completado\n\nA saaszms2t |\nNota =\nHora 2026-10-09 20:00:51\n1d. de orden 459032470621937664 (3)\nMétodo de pago Cuenta de spoty de fondos\npaged con Ver detalles');
    expect(r.method, 'binance_pay');
    expect(r.reference, '459032470621937664');
  });
  test('captura real de Binance (OCR con preproceso)', () {
    final r = parseReceiptText('11:58 A TRE 01]\n= Detalles del pago\nImporte\n-11.08 USDT\n© Completado\nA 532923521 |\nknow me20\nNota -—\nHora 2026-10-09 20:00:51\nId. de orden 459032470621937664 [J\nMétodo de pago Cuenta de spot y de fondos\nPagado con Ver detalles');
    expect(r.method, 'binance_pay');
    expect(r.amount, 11.08);
    expect(r.reference, '459032470621937664');
  });
}

void usdtOnly() {
  test('solo dice USDT, sin monto legible', () {
    expect(parseReceiptText('Detalles del pago\nImporte\n-- USDT\nCompletado').method, 'binance_pay');
  });
}

void destino() {
  test('destino del comprobante: exacto, y se avisa si es otra cuenta', () {
    final cuentas = [
      (id: 1, keys: ['tradingllccompany2@gmail.com']),
      (id: 2, keys: ['otracuenta@gmail.com']),
    ];
    // la captura real: "gamil" en vez de "gmail" = otra cuenta
    final mal = checkDestination('A Trading Group Local\ntradingllccompany2@gamil.com\nNota', cuentas);
    expect(mal.mismatch, isTrue);
    expect(mal.matchedId, isNull);
    expect(mal.read, 'tradingllccompany2@gamil.com');
    final bien = checkDestination('A Trading Group Local\nTradingLLCCompany2@gmail.com\nNota', cuentas);
    expect(bien.matchedId, 1);
    expect(bien.mismatch, isFalse);
    // no muestra destino: no se valida nada
    final nada = checkDestination('Importe -11.08 USDT\nNota --', cuentas);
    expect(nada.mismatch, isFalse);
    expect(nada.matchedId, isNull);
    // Binance: ID numérico en la línea "A"
    final ids = [(id: 3, keys: ['532923521'])];
    expect(checkDestination('A 532923521 >\nknow me20', ids).matchedId, 3);
    expect(checkDestination('A 111222333 >\nknow me20', ids).mismatch, isTrue);
    // cuentas sin correo configurado: no hay con qué comparar
    expect(checkDestination('A x@y.com', [(id: 4, keys: ['Cuenta 1'])]).mismatch, isFalse);
  });
}

void cuentaPorNombre() {
  const cuentas = [
    (id: 3, label: 'Trading Group LLC', detail: 'tradingllccompany2@gmail.com'),
    (id: 30, label: 'Vc import International LLC', detail: 'Vcimportca07@gmail.com'),
  ];
  test('la cuenta de Zelle se elige por el nombre que muestra el comprobante', () {
    expect(inferDestinationByName('Enviado a\nTrading Group LLC\n(…3111)\n\$120.00', cuentas), 3);
    expect(inferDestinationByName('To: VC IMPORT INTERNATIONAL LLC\nAmount \$50', cuentas), 30);
    expect(inferDestinationByName('Para Tradlng Group\nMonto 80', cuentas), 3); // una letra mal leída
    expect(inferDestinationByName('Enviada a t****@gmail.com', cuentas), 3); // correo enmascarado
    expect(inferDestinationByName('Enviada a v*****@gmail.com', cuentas), 30);
    expect(inferDestinationByName('Enviado a Juan Pérez\n\$20', cuentas), isNull); // no es ninguna de las cuentas: no se adivina
    expect(inferDestinationByName('Trading Group y Vc Import International', cuentas), isNull); // dudoso: no se elige
    expect(inferDestinationByName('', cuentas), isNull);
  });
}
