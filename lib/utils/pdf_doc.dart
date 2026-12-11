import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

// Fuente con alfabeto ampliado para todos los PDF: la fuente básica del PDF no dibuja letras como İ, Ş, Ü o ğ
// (nombres de proveedores turcos, etc.) y las muestra como cuadros. Se descarga una vez y queda en memoria.
pw.Font? _base;
pw.Font? _bold;
pw.Font? _italic;
pw.Font? _boldItalic;
Future<void>? _loading;

Future<void> preparePdfFonts() {
  return _loading ??= () async {
    try {
      _base = await PdfGoogleFonts.notoSansRegular();
      _bold = await PdfGoogleFonts.notoSansBold();
      _italic = await PdfGoogleFonts.notoSansItalic();
      _boldItalic = await PdfGoogleFonts.notoSansBoldItalic();
    } catch (_) {
      _loading = null; // sin conexión: se reintenta la próxima vez y mientras tanto se usa la fuente básica
    }
  }();
}

pw.Document newPdfDoc({String? title}) {
  // si aún no cargó, se pide para los siguientes PDF
  preparePdfFonts();
  final theme = _base == null ? null : pw.ThemeData.withFont(base: _base!, bold: _bold, italic: _italic, boldItalic: _boldItalic);
  return pw.Document(title: title, theme: theme);
}
