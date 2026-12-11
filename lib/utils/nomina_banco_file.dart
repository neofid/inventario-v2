import 'dart:convert';
import 'dart:typed_data';
import 'package:archive/archive.dart';

/// Pago de nómina por Bancamiga («A terceros Bancamiga y otros bancos nacionales»).
///
/// El banco entrega un libro con macro (Pago Nomina.xlsm): se llena la hoja PAGOS (tipo de documento, documento, cuenta de 20 dígitos,
/// nombre y monto neto en Bs) y la macro «Generar archivo» valida cada campo y escribe un .txt separado por «;», que es el que se sube al portal.
/// Aquí se hacen las dos cosas igual que el banco: el .txt con las mismas validaciones y el mismo libro (con su macro intacta) ya lleno.

class BancoPago {
  const BancoPago({required this.tipoDoc, required this.documento, required this.cuenta, required this.nombre, required this.monto});

  /// V, E, P, G, J o C
  final String tipoDoc;

  /// Solo dígitos, 4 a 12
  final String documento;

  /// 20 dígitos
  final String cuenta;
  final String nombre;

  /// Monto neto en bolívares
  final double monto;

  BancoPago copyWith({String? tipoDoc, String? documento, String? cuenta, String? nombre, double? monto}) => BancoPago(
        tipoDoc: tipoDoc ?? this.tipoDoc,
        documento: documento ?? this.documento,
        cuenta: cuenta ?? this.cuenta,
        nombre: nombre ?? this.nombre,
        monto: monto ?? this.monto,
      );
}

/// Cédula o RIF como la guarda el empleado («V-12.345.678», «v12345678», «E-84123456»…) -> el tipo y el número tal como van en el archivo del banco:
/// solo dígitos, sin puntos, guiones ni ceros a la izquierda (la hoja del banco guarda el documento como número, y la macro lo escribe así).
({String tipo, String documento}) cedulaABanco(String? c) {
  final t = (c ?? '').trim().toUpperCase();
  final m = RegExp(r'[VEPGJC]').firstMatch(t);
  return (tipo: m?.group(0) ?? 'V', documento: _sinCeros(t.replaceAll(RegExp(r'\D'), '')));
}

String _sinCeros(String d) => d.replaceFirst(RegExp(r'^0+(?=\d)'), '');

/// El documento como lo escribe la macro: el número sin ceros a la izquierda.
String _docBanco(String documento) {
  final d = documento.trim();
  return _soloDigitos.hasMatch(d) ? _sinCeros(d) : d;
}

const String kBancoCabecera = 'Tipo Documento;Nro Documento;Cuenta;Nombre Beneficiario;Monto';

final _soloDigitos = RegExp(r'^[0-9]+$');

/// Las mismas validaciones que hace la macro del banco, campo por campo. Devuelve el motivo del error o null si está bien.
String? validarBancoPago(BancoPago p) {
  final tipo = p.tipoDoc.trim().toUpperCase();
  if (!const {'G', 'P', 'V', 'E', 'J', 'C'}.contains(tipo)) return 'El tipo de documento solo puede ser G, P, V, J, C o E.';
  final doc = _docBanco(p.documento);
  if (!_soloDigitos.hasMatch(doc)) return 'El número de documento debe ser un valor numérico entero.';
  if (doc.length < 4 || doc.length > 12) return 'El número de documento debe tener entre 4 y 12 caracteres.';
  final cta = p.cuenta.trim();
  if (!_soloDigitos.hasMatch(cta)) return 'El número de cuenta debe ser un valor numérico entero.';
  if (cta.length != 20) return 'El número de cuenta debe tener exactamente 20 caracteres.';
  final nombre = p.nombre.trim();
  if (nombre.length < 5 || nombre.length > 50) return 'El nombre del beneficiario debe tener entre 5 y 50 caracteres.';
  if (!(tipo == 'G' || tipo == 'J' || tipo == 'C') && RegExp(r'[0-9]').hasMatch(nombre)) return 'El nombre del beneficiario no puede contener números.';
  if (p.monto.isNaN || p.monto.isInfinite) return 'El monto debe ser un valor numérico.';
  if (p.monto <= 0) return 'El monto debe ser mayor que cero.';
  return null;
}

/// Primer error de la lista, con el nombre de quien lo tiene (para mostrarlo antes de generar nada).
String? validarBancoPagos(List<BancoPago> pagos) {
  if (pagos.isEmpty) return 'No hay beneficiarios para pagar.';
  for (final p in pagos) {
    final e = validarBancoPago(p);
    if (e != null) return '${p.nombre.trim().isEmpty ? 'Sin nombre' : p.nombre.trim()}: $e';
  }
  return null;
}

/// Monto como lo escribe el banco: dos decimales y punto («149752.50»).
String bancoMonto(double v) => v.toStringAsFixed(2);

/// Contenido del .txt: la cabecera y una línea por beneficiario, separadas por «;» y con salto de línea de Windows (como lo escribe la macro).
String buildBancamigaTxt(List<BancoPago> pagos) {
  final err = validarBancoPagos(pagos);
  if (err != null) throw FormatException(err);
  final b = StringBuffer()..write('$kBancoCabecera\r\n');
  for (final p in pagos) {
    b.write('${p.tipoDoc.trim().toUpperCase()};${_docBanco(p.documento)};${p.cuenta.trim()};${p.nombre.trim()};${bancoMonto(p.monto)}\r\n');
  }
  return b.toString();
}

/// El .txt en la codificación que escribe la macro (ANSI de Windows): la ñ y las tildes quedan como en el archivo original.
Uint8List buildBancamigaTxtBytes(List<BancoPago> pagos) {
  final t = buildBancamigaTxt(pagos);
  return Uint8List.fromList([for (final r in t.runes) r < 256 ? r : 0x3F]);
}

/// Nombre del archivo como lo propone la macro: Nomina-10-nov-2026.txt
String bancamigaTxtName(DateTime d) {
  const meses = ['ene', 'feb', 'mar', 'abr', 'may', 'jun', 'jul', 'ago', 'sep', 'oct', 'nov', 'dic'];
  return 'Nomina-${d.day.toString().padLeft(2, '0')}-${meses[d.month - 1]}-${d.year}.txt';
}

String _esc(String s) => s.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;');

String _num(double v) {
  final s = v.toStringAsFixed(2);
  return s.contains('.') ? s.replaceFirst(RegExp(r'\.?0+$'), '') : s;
}

String _inline(String ref, String style, String text) => '<c r="$ref" s="$style" t="inlineStr"><is><t xml:space="preserve">${_esc(text)}</t></is></c>';

/// El libro del banco ya lleno: se usa el mismo archivo (con su macro, estilos, imágenes y protección) y solo cambian las filas de la hoja PAGOS
/// (tipo, documento, cuenta, nombre y Monto Neto en Bs) y, si hace falta, los beneficiarios nuevos en REGISTRO NÓMINA. Todo lo demás queda byte por byte igual.
Uint8List buildBancamigaXlsm(Uint8List template, List<BancoPago> pagos) {
  final err = validarBancoPagos(pagos);
  if (err != null) throw FormatException(err);
  final src = ZipDecoder().decodeBytes(template);
  final out = Archive();
  for (final f in src.files) {
    if (!f.isFile) continue;
    var data = f.content as List<int>;
    if (f.name == 'xl/worksheets/sheet1.xml') {
      data = utf8.encode(_patchPagos(utf8.decode(data), pagos));
    } else if (f.name == 'xl/worksheets/sheet2.xml') {
      data = utf8.encode(_patchRegistro(utf8.decode(data), utf8.decode(src.files.firstWhere((x) => x.name == 'xl/sharedStrings.xml').content as List<int>), pagos));
    } else if (f.name == 'xl/workbook.xml') {
      // que Excel recalcule la cantidad y el total al abrir
      data = utf8.encode(utf8.decode(data).replaceFirst('<calcPr calcId="191029"/>', '<calcPr calcId="191029" fullCalcOnLoad="1"/>'));
    }
    out.addFile(ArchiveFile(f.name, data.length, data));
  }
  final bytes = ZipEncoder().encode(out);
  return Uint8List.fromList(bytes!);
}

String _patchPagos(String xml, List<BancoPago> pagos) {
  final m = RegExp(r'<sheetData>(.*)</sheetData>', dotAll: true).firstMatch(xml)!;
  final rows = RegExp(r'<row .*?</row>', dotAll: true).allMatches(m.group(1)!).map((x) => x.group(0)!).toList();
  // se conservan el encabezado y los títulos (filas 1 a 11) y se reescribe lo que va desde la fila 12
  final head = <String>[];
  for (final r in rows) {
    final n = int.parse(RegExp(r'r="(\d+)"').firstMatch(r)!.group(1)!);
    if (n <= 11) head.add(r);
  }
  var total = 0.0;
  final body = StringBuffer();
  for (var i = 0; i < pagos.length; i++) {
    final r = 12 + i;
    final p = pagos[i];
    total += double.parse(bancoMonto(p.monto));
    body.write('<row r="$r" spans="2:12" x14ac:dyDescent="0.25">'
        '${_inline('B$r', '5', p.tipoDoc.trim().toUpperCase())}'
        '<c r="C$r" s="5"><v>${int.parse(p.documento.trim())}</v></c>'
        '${_inline('D$r', '5', p.cuenta.trim())}'
        '${_inline('E$r', '5', p.nombre.trim())}'
        '<c r="F$r" s="6"><v>${_num(double.parse(bancoMonto(p.monto)))}</v></c>'
        '</row>');
  }
  final headXml = head.join().replaceFirstMapped(RegExp(r'(<c r="B9"[^>]*><f>[^<]*</f><v>)[^<]*(</v>)'), (x) => '${x.group(1)}${pagos.length}${x.group(2)}').replaceFirstMapped(
      RegExp(r'(<c r="C9"[^>]*><f>[^<]*</f><v>)[^<]*(</v>)'), (x) => '${x.group(1)}${_num(total)}${x.group(2)}');
  var out = xml.replaceRange(m.start, m.end, '<sheetData>$headXml$body</sheetData>');
  final last = 11 + pagos.length;
  out = out.replaceFirst(RegExp(r'<dimension ref="[^"]*"/>'), '<dimension ref="B1:L${last < 11 ? 11 : last}"/>');
  return out;
}

List<String> _sharedStrings(String xml) =>
    RegExp(r'<si>(.*?)</si>', dotAll: true).allMatches(xml).map((x) => RegExp(r'<t[^>]*>(.*?)</t>', dotAll: true).allMatches(x.group(1)!).map((t) => t.group(1)!).join()).toList();

/// REGISTRO NÓMINA es la lista de beneficiarios que ofrece el libro: si alguien no está (por su cuenta), se agrega al final.
String _patchRegistro(String xml, String sharedXml, List<BancoPago> pagos) {
  final ss = _sharedStrings(sharedXml);
  final m = RegExp(r'<sheetData>(.*)</sheetData>', dotAll: true).firstMatch(xml)!;
  final rows = RegExp(r'<row .*?</row>', dotAll: true).allMatches(m.group(1)!).map((x) => x.group(0)!).toList();
  int rowNum(String r) => int.parse(RegExp(r'r="(\d+)"').firstMatch(r)!.group(1)!);
  bool hasValue(String r) => r.contains('<v>') || r.contains('<is>');
  final cuentas = <String>{};
  var lastData = 2; // última fila con datos (las filas que solo traen formato no cuentan)
  for (final r in rows) {
    final n = rowNum(r);
    if (n < 3 || !hasValue(r)) continue;
    if (n > lastData) lastData = n;
    final d = RegExp(r'<c r="D\d+"([^>]*)>(.*?)</c>', dotAll: true).firstMatch(r);
    if (d != null) {
      final inner = d.group(2)!;
      final enLinea = RegExp(r'<t[^>]*>(.*?)</t>', dotAll: true).firstMatch(inner)?.group(1); // texto escrito directamente en la celda
      final v = RegExp(r'<v>(.*?)</v>').firstMatch(inner)?.group(1);
      if (enLinea != null) {
        cuentas.add(enLinea);
      } else if (v != null) {
        cuentas.add(d.group(1)!.contains('t="s"') ? ss[int.parse(v)] : v);
      }
    }
  }
  final nuevos = <String>[];
  var r = lastData;
  for (final p in pagos) {
    if (cuentas.contains(p.cuenta.trim())) continue;
    r++;
    nuevos.add('<row r="$r" spans="1:10" ht="15.75" x14ac:dyDescent="0.25">'
        '${_inline('A$r', '36', p.nombre.trim())}${_inline('B$r', '36', p.tipoDoc.trim().toUpperCase())}'
        '<c r="C$r" s="36"><v>${int.parse(p.documento.trim())}</v></c>${_inline('D$r', '39', p.cuenta.trim())}</row>');
    cuentas.add(p.cuenta.trim());
  }
  if (nuevos.isEmpty) return xml;
  // las filas vacías que solo traen formato y quedarían debajo de los nuevos se descartan, para no repetir números de fila
  final keep = [for (final x in rows) if (rowNum(x) < 3 || hasValue(x) || rowNum(x) > r) x];
  final todas = [...keep, ...nuevos]..sort((a, b) => rowNum(a).compareTo(rowNum(b)));
  var out = xml.replaceRange(m.start, m.end, '<sheetData>${todas.join()}</sheetData>');
  out = out.replaceFirst(RegExp(r'<dimension ref="[^"]*"/>'), '<dimension ref="A1:J$r"/>');
  return out;
}
