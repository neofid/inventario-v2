import 'dart:convert';
import 'dart:typed_data';
import 'package:excel/excel.dart';
import 'package:file_picker/file_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Un renglón leído de la factura del proveedor (tal como viene en el archivo).
typedef InvoiceLine = ({String code, String name, int qty, double cost});

class InvoiceRead {
  final List<InvoiceLine> lines;
  final String number;
  final String supplier;
  final bool truncated;
  final String fileName;
  const InvoiceRead(this.lines, this.number, this.supplier, this.truncated, this.fileName);
}

class InvoiceImportException implements Exception {
  final String message;
  const InvoiceImportException(this.message);
  @override
  String toString() => message;
}

/// Carga una factura desde un Excel, CSV, TXT o PDF: el Excel y los textos se pasan a texto en el equipo,
/// el PDF se envía tal cual, y la función `extract-invoice` devuelve código, nombre, cantidad y costo de cada renglón.
class InvoiceImportService {
  static String _cell(CellValue? v) {
    if (v == null || v is FormulaCellValue) return '';
    if (v is TextCellValue) return v.value.text ?? '';
    if (v is DoubleCellValue) return v.value == v.value.roundToDouble() ? v.value.toInt().toString() : v.value.toString();
    return v.toString();
  }

  static String excelText(Uint8List bytes) {
    final book = Excel.decodeBytes(bytes);
    final out = StringBuffer();
    for (final name in book.tables.keys) {
      final sheet = book.tables[name]!;
      if (sheet.maxRows == 0) continue;
      if (book.tables.length > 1) out.writeln('--- Hoja: $name ---');
      for (final row in sheet.rows) {
        final cells = [for (final c in row) _cell(c?.value).replaceAll(RegExp(r'[\t\r\n]+'), ' ').trim()];
        while (cells.isNotEmpty && cells.last.isEmpty) {
          cells.removeLast();
        }
        if (cells.isNotEmpty) out.writeln(cells.join('\t'));
      }
    }
    return out.toString();
  }

  static String plainText(Uint8List bytes) {
    try {
      return utf8.decode(bytes);
    } catch (_) {
      return latin1.decode(bytes);
    }
  }

  /// Pide el archivo y lo lee. Devuelve null si se cancela; lanza [InvoiceImportException] con un mensaje claro si falla.
  static Future<InvoiceRead?> pickAndRead() async {
    final r = await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: const ['xlsx', 'csv', 'txt', 'pdf'], withData: true);
    if (r == null || r.files.isEmpty) return null;
    final f = r.files.first;
    final bytes = f.bytes;
    if (bytes == null) throw const InvoiceImportException('No se pudo abrir el archivo.');
    final ext = (f.extension ?? '').toLowerCase();
    final Map<String, dynamic> body;
    if (ext == 'pdf') {
      if (bytes.length > 6 * 1024 * 1024) throw const InvoiceImportException('El PDF pesa más de 6 MB.');
      body = {'data': base64Encode(bytes), 'mediaType': 'application/pdf'};
    } else {
      String text;
      if (ext == 'xlsx') {
        try {
          text = excelText(bytes);
        } catch (_) {
          throw const InvoiceImportException('No se pudo leer el Excel. Guárdalo como .xlsx (no .xls) o como CSV.');
        }
      } else {
        text = plainText(bytes);
      }
      if (text.trim().isEmpty) throw const InvoiceImportException('El archivo está vacío.');
      body = {'text': text};
    }
    final Object? d;
    try {
      d = (await Supabase.instance.client.functions.invoke('extract-invoice', body: body)).data;
    } catch (_) {
      throw const InvoiceImportException('No se pudo leer la factura ahora. Intenta de nuevo.');
    }
    if (d is! Map) throw const InvoiceImportException('No se pudo leer la factura.');
    if (d['es_factura'] != true) throw const InvoiceImportException('No encontré una lista de productos con cantidades en ese archivo.');
    final lines = <InvoiceLine>[
      for (final x in (d['items'] as List))
        (
          code: '${(x as Map)['codigo'] ?? ''}'.trim(),
          name: '${x['nombre'] ?? ''}'.trim(),
          qty: ((x['cantidad'] as num?) ?? 0).round(),
          cost: ((x['costo'] as num?) ?? 0).toDouble(),
        ),
    ];
    return InvoiceRead(lines, '${d['numero_factura'] ?? ''}'.trim(), '${d['proveedor'] ?? ''}'.trim(), d['truncated'] == true, f.name);
  }
}
