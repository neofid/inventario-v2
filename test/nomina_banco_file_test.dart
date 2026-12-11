import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inventario/utils/nomina_banco_file.dart';

/// Celdas de una hoja: referencia -> texto (resuelve cadenas compartidas y en línea).
Map<String, String> celdas(String sheetXml, List<String> shared) {
  final out = <String, String>{};
  for (final m in RegExp(r'<c r="([A-Z]+\d+)"([^>]*?)(?:/>|>(.*?)</c>)', dotAll: true).allMatches(sheetXml)) {
    final inner = m.group(3);
    if (inner == null) continue;
    final attrs = m.group(2)!;
    String? v;
    if (attrs.contains('t="inlineStr"')) {
      v = RegExp(r'<t[^>]*>(.*?)</t>', dotAll: true).firstMatch(inner)?.group(1);
    } else {
      v = RegExp(r'<v>(.*?)</v>', dotAll: true).firstMatch(inner)?.group(1);
      if (v != null && attrs.contains('t="s"')) v = shared[int.parse(v)];
    }
    if (v != null) out[m.group(1)!] = v;
  }
  return out;
}

List<String> sharedOf(Archive a) => RegExp(r'<si>(.*?)</si>', dotAll: true)
    .allMatches(utf8.decode(a.findFile('xl/sharedStrings.xml')!.content as List<int>))
    .map((x) => RegExp(r'<t[^>]*>(.*?)</t>', dotAll: true).allMatches(x.group(1)!).map((t) => t.group(1)!).join())
    .toList();

String sheet(Archive a, int n) => utf8.decode(a.findFile('xl/worksheets/sheet$n.xml')!.content as List<int>);

/// Beneficiarios inventados (la plantilla del banco no trae ningún dato real).
List<BancoPago> inventados(int n, {int desde = 0}) => [
      for (var i = desde; i < desde + n; i++)
        BancoPago(
          tipoDoc: i == 3 ? 'e' : 'V',
          documento: '${10000000 + i * 111}',
          cuenta: '0172000000000000${(1000 + i).toString().padLeft(4, '0')}',
          nombre: 'Empleado ${String.fromCharCode(65 + i % 26)}ejemplo Prueba',
          monto: 1000.5 + i * 133.337,
        ),
    ];

void main() {
  final template = Uint8List.fromList(File('assets/nomina/Pago_Nomina_Bancamiga.xlsm').readAsBytesSync());
  final orig = ZipDecoder().decodeBytes(template);

  test('la plantilla es la del banco pero sin ningún empleado', () {
    final c = celdas(sheet(orig, 1), sharedOf(orig));
    expect(c['E2'], 'PAGO DE NÓMINA ');
    expect(c['F11'], 'Monto Neto');
    expect(c['B9'], '0');
    expect(c['C9'], '0');
    expect(c.keys.any((k) => RegExp(r'^[B-F](1[2-9]|[2-9]\d)$').hasMatch(k)), isFalse);
    expect(orig.findFile('xl/vbaProject.bin'), isNotNull);
    expect(celdas(sheet(orig, 2), sharedOf(orig)).keys.any((k) => RegExp(r'^[A-D]([3-9]|1[01])$').hasMatch(k)), isFalse);
  });

  test('el .txt sale igual que el de la macro: cabecera, «;», monto con dos decimales y punto, saltos de Windows', () {
    final p = inventados(3);
    final t = buildBancamigaTxt(p);
    final lineas = t.split('\r\n');
    expect(lineas.first, 'Tipo Documento;Nro Documento;Cuenta;Nombre Beneficiario;Monto');
    expect(lineas[1], 'V;10000000;01720000000000001000;Empleado Aejemplo Prueba;1000.50');
    expect(lineas[2], 'V;10000111;01720000000000001001;Empleado Bejemplo Prueba;1133.84'); // 1000.5 + 133.337 -> 1133.837
    expect(lineas.length, 5); // cabecera + 3 + el salto final
    expect(lineas.last, '');
    expect(t.replaceAll('\r\n', '').contains('\n'), isFalse);
    expect(buildBancamigaTxt(inventados(4)).split('\r\n')[4].startsWith('E;'), isTrue); // la «e» minúscula sale en mayúscula, como lo hace la macro
    expect(bancamigaTxtName(DateTime(2026, 11, 10)), 'Nomina-10-nov-2026.txt');
  });

  test('el .txt escribe la ñ y las tildes en ANSI, como la macro', () {
    final b = buildBancamigaTxtBytes([const BancoPago(tipoDoc: 'V', documento: '12345678', cuenta: '01720000000000001234', nombre: 'José Peña Núñez', monto: 5)]);
    expect(b.contains(0xF1), isTrue); // ñ
    expect(b.contains(0xE9), isTrue); // é
    expect(b.any((x) => x > 0xFF), isFalse);
  });

  test('el .xlsm se genera con el mismo formato del banco y solo cambia lo que debe cambiar', () {
    final pagos = inventados(9);
    final bytes = buildBancamigaXlsm(template, pagos);
    final nuevo = ZipDecoder().decodeBytes(bytes);
    // mismas piezas y en el mismo orden
    expect(nuevo.files.map((f) => f.name).toList(), orig.files.map((f) => f.name).toList());
    // la macro, los estilos, las imágenes y el instructivo quedan byte por byte iguales
    const cambian = {'xl/worksheets/sheet1.xml', 'xl/worksheets/sheet2.xml', 'xl/workbook.xml'};
    for (final f in orig.files) {
      if (cambian.contains(f.name)) continue;
      expect(nuevo.findFile(f.name)!.content, f.content, reason: 'cambió ${f.name}');
    }
    // hoja PAGOS: tipo, documento, cuenta, nombre y Monto Neto en las filas 12 en adelante
    final c = celdas(sheet(nuevo, 1), sharedOf(nuevo));
    for (var i = 0; i < 9; i++) {
      final r = 12 + i;
      expect(c['B$r'], pagos[i].tipoDoc.toUpperCase());
      expect(c['C$r'], pagos[i].documento);
      expect(c['D$r'], pagos[i].cuenta);
      expect(c['E$r'], pagos[i].nombre);
      expect(double.parse(c['F$r']!), closeTo(double.parse(pagos[i].monto.toStringAsFixed(2)), 1e-9));
    }
    expect(c['B9'], '9');
    expect(double.parse(c['C9']!), closeTo(pagos.fold<double>(0, (s, p) => s + double.parse(p.monto.toStringAsFixed(2))), 0.001));
    expect(c.containsKey('B21'), isFalse);
    // cada fila lleva los mismos estilos que el banco (texto, número y moneda Bs) y las mismas columnas
    final fila12 = RegExp(r'<row r="12".*?</row>', dotAll: true).firstMatch(sheet(nuevo, 1))!.group(0)!;
    expect(RegExp(r'<c r="([B-F])12" s="(\d+)"').allMatches(fila12).map((m) => '${m.group(1)}${m.group(2)}').toList(), ['B5', 'C5', 'D5', 'E5', 'F6']);
    expect(sheet(nuevo, 1).contains('<dimension ref="B1:L20"/>'), isTrue);
    // se pide recalcular al abrir y se mantienen la protección de la hoja y la macro
    expect(utf8.decode(nuevo.findFile('xl/workbook.xml')!.content as List<int>).contains('fullCalcOnLoad="1"'), isTrue);
    expect(sheet(nuevo, 1).contains('<sheetProtection'), isTrue);
    // los beneficiarios quedan también en REGISTRO NÓMINA, la lista que ofrece el libro
    final reg = celdas(sheet(nuevo, 2), sharedOf(nuevo));
    for (var i = 0; i < 9; i++) {
      expect(reg['A${3 + i}'], pagos[i].nombre);
      expect(reg['D${3 + i}'], pagos[i].cuenta);
    }
    // es un libro válido que se puede volver a abrir
    expect(ZipDecoder().decodeBytes(bytes).files.length, orig.files.length);
  });

  test('más o menos filas, y los beneficiarios que ya estaban en el registro no se duplican', () {
    final doce = inventados(12);
    final a = ZipDecoder().decodeBytes(buildBancamigaXlsm(template, doce));
    final c = celdas(sheet(a, 1), sharedOf(a));
    expect(c['B9'], '12');
    expect(c['B23'], 'V');
    expect(c.containsKey('B24'), isFalse);
    expect(sheet(a, 1).contains('<dimension ref="B1:L23"/>'), isTrue);
    // un segundo libro generado sobre ese mismo registro: los repetidos no se vuelven a agregar
    final segundo = ZipDecoder().decodeBytes(buildBancamigaXlsm(Uint8List.fromList(ZipEncoder().encode(a)!), doce.take(2).toList()));
    final reg = celdas(sheet(segundo, 2), sharedOf(segundo));
    expect(reg['D3'], doce[0].cuenta);
    expect(reg.containsKey('D14'), isTrue); // los 12 siguen y no se agregaron 2 más
    expect(reg.containsKey('D15'), isFalse);
    // menos filas: las que sobran no aparecen
    final tres = ZipDecoder().decodeBytes(buildBancamigaXlsm(template, inventados(3)));
    final c3 = celdas(sheet(tres, 1), sharedOf(tres));
    expect(c3['B9'], '3');
    expect(c3.containsKey('B15'), isFalse);
  });

  test('la cédula guardada con puntos, guion o ceros sale como la escribe el banco: letra y solo el número', () {
    expect(cedulaABanco('V-12.345.678'), (tipo: 'V', documento: '12345678'));
    expect(cedulaABanco('V-12345678'), (tipo: 'V', documento: '12345678'));
    expect(cedulaABanco('v12345678'), (tipo: 'V', documento: '12345678'));
    expect(cedulaABanco('12345678'), (tipo: 'V', documento: '12345678')); // sin letra: V
    expect(cedulaABanco('E-84123456'), (tipo: 'E', documento: '84123456'));
    expect(cedulaABanco('J-12345678-9'), (tipo: 'J', documento: '123456789'));
    expect(cedulaABanco('V-07.654.321'), (tipo: 'V', documento: '7654321')); // sin ceros a la izquierda, como la hoja del banco
    expect(cedulaABanco(null), (tipo: 'V', documento: ''));
    // y en el archivo el número va igual, aunque venga con ceros
    final linea = buildBancamigaTxt([const BancoPago(tipoDoc: 'V', documento: '07654321', cuenta: '01720000000000001234', nombre: 'Maria Prueba Lopez', monto: 10)]).split('\r\n')[1];
    expect(linea, 'V;7654321;01720000000000001234;Maria Prueba Lopez;10.00');
    final c = celdas(sheet(ZipDecoder().decodeBytes(buildBancamigaXlsm(template, [const BancoPago(tipoDoc: 'V', documento: '07654321', cuenta: '01720000000000001234', nombre: 'Maria Prueba Lopez', monto: 10)])), 1), sharedOf(orig));
    expect(c['C12'], '7654321');
  });

  test('las validaciones son las de la macro', () {
    BancoPago ok() => const BancoPago(tipoDoc: 'V', documento: '12345678', cuenta: '01720000000000001234', nombre: 'Maria Prueba Lopez', monto: 100);
    expect(validarBancoPago(ok()), isNull);
    expect(validarBancoPago(ok().copyWith(tipoDoc: 'X')), contains('tipo de documento'));
    expect(validarBancoPago(ok().copyWith(tipoDoc: 'v')), isNull); // la macro acepta minúscula
    expect(validarBancoPago(ok().copyWith(documento: '123')), contains('entre 4 y 12'));
    expect(validarBancoPago(ok().copyWith(documento: '12.345.678')), contains('numérico entero'));
    expect(validarBancoPago(ok().copyWith(cuenta: '0172000000000000123')), contains('20 caracteres'));
    expect(validarBancoPago(ok().copyWith(cuenta: '0172000000000000123A')), contains('numérico entero'));
    expect(validarBancoPago(ok().copyWith(nombre: 'Ana')), contains('entre 5 y 50'));
    expect(validarBancoPago(ok().copyWith(nombre: 'Ana Maria 2')), contains('no puede contener números'));
    expect(validarBancoPago(ok().copyWith(tipoDoc: 'J', nombre: 'Empresa 2 C.A.')), isNull); // las empresas sí pueden llevar números
    expect(validarBancoPago(ok().copyWith(monto: 0)), contains('mayor que cero'));
    expect(() => buildBancamigaTxt([ok().copyWith(cuenta: '123')]), throwsFormatException);
    expect(() => buildBancamigaXlsm(template, []), throwsFormatException);
  });
}
