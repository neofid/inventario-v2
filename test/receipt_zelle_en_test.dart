import 'package:flutter_test/flutter_test.dart';
import 'package:inventario/utils/receipt_reader.dart';

// Textos como los devuelve el OCR en comprobantes Zelle en inglés y en español (varios bancos, con ruido típico).
void main() {
  final cases = <String, String>{
    // inglés: etiqueta y valor en la misma línea
    'Chase 1': 'Zelle®\nYou sent \$300.00\nTo: Maria Gomez\nDate: Oct 17, 2026\nConfirmation number: 25892849173\nMemo: pago',
    'Wells Fargo': 'Zelle payment sent\n\$125.50 to John Smith\nConfirmation #: 4tcopfq7a\nOct 17, 2026',
    // inglés: valor en la línea de abajo
    'BoA valor abajo': 'Sent\n\$300.00\nTo: Carlos Perez\nConfirmation number\nfdx2ee5ud\nDate: 10/17/2026',
    'BoA valor abajo con espacio': 'Zelle\nYou sent \$80.00\nConfirmation number\nfdx2ee 5ud\nOct 17, 2026',
    // inglés: código alfanumérico con pocos dígitos
    'Citi': 'Zelle Transfer\nAmount \$45.00\nReference ID ds4pwr1ke\nSent to Ana',
    'Capital One': 'You sent \$60.00 with Zelle\nConfirmation code: JPM99a4o9\nMemo: invoice 18',
    'PNC': 'Payment sent\n\$200.00\nTransaction ID\nPNC8d3kq2a\nDate Oct 17, 2026',
    'TD': 'Zelle sent \$90.00\nConfirmation\nTDB7q2x9m1\nOct 17 2026',
    'Memo solo': 'You sent \$55.00\nMemo\nINV-20481\nOct 17, 2026',
    'Number sign': 'Zelle \$70.00 sent. Conf #  b4h9xk2m1  Oct 17, 2026',
    // español: no deben cambiar con lo agregado para el inglés
    'ES confirmación con dos puntos': 'Zelle\nEnviaste \$100.00\nPara: Maria Gomez\nNúmero de confirmación: 8472910345\nFecha: 17/10/2026',
    'ES Bank of America partido': 'Enviaste \$250.00\nNúmero de i4efe8gok\nconfirmación\n17 oct 2026',
    'ES referencia': 'Transferencia Zelle\nMonto \$60.00\nReferencia 5521877340\nFecha 17/10/2026',
    'ES confirmación en línea siguiente': 'Zelle\nMonto enviado \$75.00\nConfirmación\nAB12CD34EF\n18/10/2026',
    // español con el encabezado "Comprobante de transacción"
    'ES encabezado + valor abajo': 'Comprobante de transacción\nZelle®\nEnviaste \$100.00\na María Gómez\nFecha 17 de octubre de 2026\nNúmero de confirmación\nfdx2ee5ud\nNota: pago',
    'ES encabezado + misma línea': 'Comprobante de transacción\nEnviaste \$100.00 a María Gómez\nNúmero de confirmación: 4tcopfq7a\n17/10/2026',
    'ES ID de transacción': 'Comprobante de transacción\nMonto \$220.00\nID de transacción\n25892849173\nFecha 17/10/2026',
    'ES número de transacción': 'Comprobante de transacción\nMonto \$220.00\nNúmero de transacción: 9981234567\nFecha 17/10/2026',
    'ES confirmación con espacio': 'Comprobante de transacción\nEnviaste \$40.00\nConfirmación: fdx2ee 5ud\n17/10/2026',
    'ES código': 'Comprobante de transacción\nEnviaste \$40.00\nCódigo de confirmación\nJPM99a4o9\n17/10/2026',
  };
  final expected = {
    'Chase 1': '25892849173', 'Wells Fargo': '4TCOPFQ7A', 'BoA valor abajo': 'FDX2EE5UD', 'BoA valor abajo con espacio': 'FDX2EE5UD',
    'Citi': 'DS4PWR1KE', 'Capital One': 'JPM99A4O9', 'PNC': 'PNC8D3KQ2A', 'TD': 'TDB7Q2X9M1', 'Memo solo': 'INV-20481', 'Number sign': 'B4H9XK2M1',
    'ES confirmación con dos puntos': '8472910345', 'ES Bank of America partido': 'I4EFE8GOK', 'ES referencia': '5521877340',
    'ES confirmación en línea siguiente': 'AB12CD34EF',
    'ES encabezado + valor abajo': 'FDX2EE5UD', 'ES encabezado + misma línea': '4TCOPFQ7A', 'ES ID de transacción': '25892849173',
    'ES número de transacción': '9981234567', 'ES confirmación con espacio': 'FDX2EE5UD', 'ES código': 'JPM99A4O9',
  };
  cases.forEach((name, text) {
    test(name, () {
      final r = parseReceiptText(text);
      expect(r.reference, expected[name], reason: 'referencia leída para "$name": ${r.reference}');
    });
  });
}
