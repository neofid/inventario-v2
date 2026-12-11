import 'dart:convert';
import 'package:file_picker/file_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'invoice_import_service.dart' show InvoiceImportService, InvoiceImportException;
import '../utils/pdf_text_stub.dart' if (dart.library.js_interop) '../utils/pdf_text_web.dart';
import '../utils/sale_text_parser.dart';

/// Un renglón leído del archivo de venta (tal como viene escrito).
typedef SaleLine = ({String code, String name, double qty, double price, double amount});

class SaleRead {
  final List<SaleLine> lines;
  final String number;
  final String client;
  final String rif;
  final String seller;
  final String payment; // 'contado' | 'credito' | ''
  final DateTime? date; // fecha del documento, si aparece
  final int creditDays;
  final double creditLimit;
  final double discountPct;
  final bool truncated;
  final String fileName;
  final bool localRead; // se leyó sin IA (por columnas del archivo): conviene revisar con más cuidado
  const SaleRead({
    required this.lines,
    required this.number,
    required this.client,
    required this.rif,
    required this.seller,
    required this.payment,
    this.date,
    required this.creditDays,
    required this.creditLimit,
    required this.discountPct,
    required this.truncated,
    required this.fileName,
    this.localRead = false,
  });
}

/// Lee una venta desde un Excel, CSV, TXT o PDF: el Excel y los textos se pasan a texto en el equipo, el PDF se envía tal cual,
/// y la función `extract-sale` devuelve cliente, vendedor, forma de pago, crédito y los renglones. No guarda nada.
class SaleImportService {
  /// [onProgress] avisa en qué paso va la lectura (0 a 1 y un texto) para mostrárselo a la persona.
  static Future<SaleRead?> pickAndRead({void Function(double? progress, String message)? onProgress}) async {
    onProgress?.call(null, 'Importando');
    final r = await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: const ['xlsx', 'csv', 'txt', 'pdf'], withData: true);
    if (r == null || r.files.isEmpty) return null;
    final f = r.files.first;
    onProgress?.call(0.08, 'Importando');
    final bytes = f.bytes;
    if (bytes == null) throw const InvoiceImportException('No se pudo abrir el archivo.');
    final ext = (f.extension ?? '').toLowerCase();
    final Map<String, dynamic> body;
    String? plain; // texto del archivo para la lectura de respaldo
    var pdfLines = false;
    if (ext == 'pdf') {
      if (bytes.length > 6 * 1024 * 1024) throw const InvoiceImportException('El PDF pesa más de 6 MB.');
      body = {'data': base64Encode(bytes), 'mediaType': 'application/pdf'};
      final l = await pdfTextLines(bytes);
      if (l != null) {
        plain = l.join('\n');
        pdfLines = true;
      }
    } else {
      String text;
      if (ext == 'xlsx') {
        try {
          text = InvoiceImportService.excelText(bytes);
        } catch (_) {
          throw const InvoiceImportException('No se pudo leer el Excel. Guárdalo como .xlsx (no .xls) o como CSV.');
        }
      } else {
        text = InvoiceImportService.plainText(bytes);
      }
      if (text.trim().isEmpty) throw const InvoiceImportException('El archivo está vacío.');
      body = {'text': text};
      plain = text;
    }
    onProgress?.call(0.2, 'Importando');
    final Object? d;
    onProgress?.call(0.3, 'Importando');
    try {
      d = (await Supabase.instance.client.functions.invoke('extract-sale', body: body)).data;
    } catch (_) {
      // el lector con IA no está disponible: se intenta leer por las columnas del archivo
      final local = plain == null ? null : SaleTextParser.parse(plain, f.name, pdfLines: pdfLines);
      if (local != null) return local;
      throw const InvoiceImportException('No se pudo leer el archivo ahora. Intenta de nuevo o usa un Excel con columnas Código, Descripción, Cantidad y Precio.');
    }
    onProgress?.call(0.95, 'Importando');
    if (d is! Map) throw const InvoiceImportException('No se pudo leer el archivo.');
    if (d['es_venta'] != true) throw const InvoiceImportException('No encontré una lista de productos con cantidades en ese archivo.');
    double n(Object? v) => (v as num?)?.toDouble() ?? 0;
    String s(Object? v) => '${v ?? ''}'.trim();
    final lines = <SaleLine>[
      for (final x in (d['items'] as List))
        (
          code: s((x as Map)['codigo']),
          name: s(x['nombre']),
          qty: n(x['cantidad']),
          price: n(x['precio']),
          amount: n(x['monto']),
        ),
    ];
    return SaleRead(
      lines: lines,
      number: s(d['numero']),
      client: s(d['cliente']),
      rif: s(d['rif']),
      seller: s(d['vendedor']),
      payment: s(d['forma_pago']),
      date: DateTime.tryParse(s(d['fecha'])),
      creditDays: n(d['dias_credito']).round(),
      creditLimit: n(d['limite_credito']),
      discountPct: n(d['descuento_pct']),
      truncated: d['truncated'] == true,
      fileName: f.name,
    );
  }
}
