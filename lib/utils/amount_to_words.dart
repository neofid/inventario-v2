// Convierte un monto a su representación en letras, en español, al estilo
// de un cheque (ej: "CIENTO VEINTICINCO DÓLARES CON 50/100").
// Soporta hasta 999.999.999 de la parte entera.

const _unidades = [
  '', 'UN', 'DOS', 'TRES', 'CUATRO', 'CINCO', 'SEIS', 'SIETE', 'OCHO', 'NUEVE',
  'DIEZ', 'ONCE', 'DOCE', 'TRECE', 'CATORCE', 'QUINCE', 'DIECISÉIS',
  'DIECISIETE', 'DIECIOCHO', 'DIECINUEVE', 'VEINTE',
];

const _decenas = [
  '', '', 'VEINTI', 'TREINTA', 'CUARENTA', 'CINCUENTA', 'SESENTA', 'SETENTA',
  'OCHENTA', 'NOVENTA',
];

const _centenas = [
  '', 'CIENTO', 'DOSCIENTOS', 'TRESCIENTOS', 'CUATROCIENTOS', 'QUINIENTOS',
  'SEISCIENTOS', 'SETECIENTOS', 'OCHOCIENTOS', 'NOVECIENTOS',
];

String _tresDigitos(int n) {
  if (n == 0) return '';
  if (n == 100) return 'CIEN';
  final c = n ~/ 100;
  final resto = n % 100;
  final buf = StringBuffer();
  if (c > 0) buf.write(_centenas[c]);
  if (resto > 0) {
    if (c > 0) buf.write(' ');
    if (resto <= 20) {
      buf.write(_unidades[resto]);
    } else {
      final d = resto ~/ 10;
      final u = resto % 10;
      if (d == 2) {
        buf.write(u == 0 ? 'VEINTE' : '${_decenas[2]}${_unidades[u]}');
      } else {
        buf.write(_decenas[d]);
        if (u > 0) buf.write(' Y ${_unidades[u]}');
      }
    }
  }
  return buf.toString();
}

String _enteroEnLetras(int n) {
  if (n == 0) return 'CERO';
  final millones = n ~/ 1000000;
  final miles = (n ~/ 1000) % 1000;
  final resto = n % 1000;

  final partes = <String>[];
  if (millones > 0) {
    partes.add(millones == 1
        ? 'UN MILLÓN'
        : '${_tresDigitos(millones)} MILLONES');
  }
  if (miles > 0) {
    partes.add(miles == 1 ? 'MIL' : '${_tresDigitos(miles)} MIL');
  }
  if (resto > 0) {
    partes.add(_tresDigitos(resto));
  }
  return partes.join(' ');
}

/// [currencyLabel] ej. "DÓLARES" o "PESOS COLOMBIANOS".
String amountToWords(double amount, String currencyLabel) {
  final isNegative = amount < 0;
  final abs = amount.abs();
  final entero = abs.floor();
  final centavos = ((abs - entero) * 100).round();
  final enteroTxt = _enteroEnLetras(entero);
  final centavosTxt = centavos.toString().padLeft(2, '0');
  final signo = isNegative ? 'MENOS ' : '';
  return '$signo$enteroTxt $currencyLabel CON $centavosTxt/100';
}

/// Etiqueta en letras según el código de moneda usado en Caja Chica.
String currencyLabelForWords(String currencyCode) {
  switch (currencyCode) {
    case 'COP':
      return 'PESOS COLOMBIANOS';
    case 'USD':
    default:
      return 'DÓLARES';
  }
}
