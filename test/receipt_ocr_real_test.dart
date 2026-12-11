import 'package:flutter_test/flutter_test.dart';
import 'package:inventario/utils/receipt_reader.dart';

// Texto TAL COMO LO DEVUELVE el OCR (Tesseract, idioma "eng") sobre capturas reales: con sus errores de lectura (5→S, ó→é, etc.).
void main() {
  // Zelle de Chase/otro banco en español: "CÓDIGO DE CONFIRMACIÓN USB5DXvsNRkm" (el OCR leyó USBSDXvsNRkm)
  const zelleCodigo = 'DETALLES DE TRANSACCIONES DE ZELLE®\n'
      'Pago enviado.\n'
      'Estos detalles son de las oct. 16, 2026, 11:11 a.m.\n'
      'hora central.\n'
      '\n'
      'Consulta tu actividad de Zelle® para ver el estado actual.\n'
      'A Trading Group Local\n'
      '(<] tradingllccompany2@gamil.c8m\n'
      'MONTO \$439.22\n'
      'DESDE Checking ...3087\n'
      'ENVIADAS Friday, October 16\n'
      'CODIGO DE\n'
      '\n'
      'CONFIRMACION USBSDXvsNRkm\n';

  // Bank of America en español: "Número de confirmación fyaplwkek" (el OCR leyó "confirmacién")
  const boa = 'Exito\n'
      'Su pago fue enviado\n'
      'Las fechas de transaccion se basan en la hora del este.\n'
      '\n'
      'Imprimir 0 guardar\n'
      '\n'
      'A TRADING GROUP LLC\n'
      '\n'
      'wadinglccompany2@gmailcom\n'
      'Inserito como TRADING GROUP LLC 2\n'
      'Desde Adv SafeBalance Banking -\n'
      '7482\n'
      'Cantidad \$600.00\n'
      'Fecha oct 19, 2026\n'
      'Numero de fyaplwkek\n'
      '\n'
      'confirmacién\n';

  test('Zelle: código de confirmación mezclado, leído sin dígitos (USBSDXvsNRkm)', () {
    final r = parseReceiptText(zelleCodigo);
    expect(r.reference, 'USBSDXVSNRKM', reason: 'referencia leída: ${r.reference}');
    expect(r.method, 'zelle');
    expect(r.amount, 439.22);
    expect(r.date, DateTime(2026, 10, 16));
  });

  test('Bank of America: "confirmacién" con é', () {
    final r = parseReceiptText(boa);
    expect(r.reference, 'FYAPLWKEK', reason: 'referencia leída: ${r.reference}');
    expect(r.method, 'zelle', reason: 'método: ${r.method}');
    expect(r.amount, 600.0);
    expect(r.date, DateTime(2026, 10, 19));
  });

  // una palabra normal después de la etiqueta no debe tomarse como código
  test('palabras comunes no son un código', () {
    expect(parseReceiptText('CODIGO DE CONFIRMACION Cantidad\nMONTO \$10.00').reference, isNull);
    expect(parseReceiptText('Numero de confirmacion Entregado\nMONTO \$10.00').reference, isNull);
    expect(parseReceiptText('Confirmation number Completed\nAmount \$10.00').reference, isNull);
  });
}
