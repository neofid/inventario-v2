import 'package:inventario/utils/pdf_doc.dart';
import '../utils/sku_label.dart';
import '../utils/document_email.dart';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../utils/whatsapp_pdf.dart';
import '../models/devolucion.dart';
import '../providers/currency_provider.dart';
import '../utils/format_utils.dart';

String _fmt4Inv(CurrencyProvider cp, double price) =>
    cp.formatFixed(price, decimals: 2);

class DevolucionInvoiceScreen extends StatelessWidget {
  final Devolucion devolucion;
  const DevolucionInvoiceScreen({super.key, required this.devolucion});

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final cp = Provider.of<CurrencyProvider>(context);
    final d = devolucion;
    final dateStr = DateFormat('dd/MM/yyyy').format(d.createdAt);
    final timeStr = DateFormat('hh:mm a', 'es').format(d.createdAt);
    final numStr = d.devolucionNumber.toString().padLeft(4, '0');

    return Scaffold(
      backgroundColor: colorScheme.surfaceContainerLowest,
      appBar: AppBar(
        title: Text('Devolución N° $numStr'),
        actions: [
          IconButton(
            icon: const Icon(Icons.picture_as_pdf_outlined),
            tooltip: 'Descargar PDF',
            onPressed: () => _downloadPdf(context),
          ),
          IconButton(
            icon: const Icon(Icons.mail_outline_rounded),
            tooltip: 'Enviar por correo',
            onPressed: () => _emailPdf(context),
          ),
          IconButton(
            icon: const Icon(Icons.print_rounded),
            tooltip: 'Imprimir',
            onPressed: () => _printPdf(context),
          ),
          IconButton(
            icon: const Icon(Icons.share_outlined),
            tooltip: 'Compartir WhatsApp',
            onPressed: () => _shareWhatsApp(context),
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 816),
            child: Container(
              padding: const EdgeInsets.all(28),
              decoration: BoxDecoration(
                color: colorScheme.surface,
                borderRadius: BorderRadius.circular(20),
                boxShadow: [
                  BoxShadow(
                      color: Colors.black.withAlpha(10),
                      blurRadius: 20,
                      offset: const Offset(0, 4)),
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Header empresa
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            // con logo se muestra el logo (ya trae el nombre); sin logo, el nombre
                            if (cp.companyLogoUrl != null)
                              Image.network(cp.companyLogoUrl!,
                                  width: 170,
                                  height: 56,
                                  fit: BoxFit.contain,
                                  alignment: Alignment.centerLeft,
                                  errorBuilder: (_, __, ___) => const SizedBox.shrink())
                            else
                            Text(
                              cp.companyName.isNotEmpty
                                  ? cp.companyName.toUpperCase()
                                  : 'MI EMPRESA',
                              style: TextStyle(
                                  fontWeight: FontWeight.w900,
                                  fontSize: 18,
                                  color: colorScheme.onSurface),
                            ),
                            if (cp.companyRif.isNotEmpty) ...[
                              const SizedBox(height: 2),
                              Text('RIF: ${cp.companyRif}',
                                  style: TextStyle(
                                      fontSize: 12,
                                      color: colorScheme.onSurfaceVariant)),
                            ],
                          ],
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 8),
                        decoration: BoxDecoration(
                          color: const Color(0xFFD32F2F),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            const Text('NOTA DE DEVOLUCIÓN',
                                style: TextStyle(
                                    color: Colors.white70,
                                    fontWeight: FontWeight.w600,
                                    fontSize: 10,
                                    letterSpacing: 0.5)),
                            Text('N° $numStr',
                                style: const TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.w900,
                                    fontSize: 15)),
                            Text(dateStr,
                                style: const TextStyle(
                                    color: Colors.white70, fontSize: 10)),
                          ],
                        ),
                      ),
                    ],
                  ),

                  const SizedBox(height: 24),
                  Divider(color: colorScheme.outlineVariant),
                  const SizedBox(height: 16),

                  // Cliente y venta original
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: _infoBlock(colorScheme, 'CLIENTE',
                            d.clientName ?? 'Sin cliente',
                            Icons.person_outline_rounded,
                            subtitle: d.clientRif),
                      ),
                      const SizedBox(width: 24),
                      Expanded(
                        child: _infoBlock(colorScheme, 'FECHA Y HORA',
                            '$dateStr  $timeStr',
                            Icons.calendar_today_outlined),
                      ),
                    ],
                  ),
                  if (d.saleNumber != null) ...[
                    const SizedBox(height: 12),
                    _infoBlock(colorScheme, 'VENTA ORIGINAL',
                        'N° ${d.saleNumber!.toString().padLeft(4, '0')}',
                        Icons.receipt_outlined),
                  ],
                  if (d.notes != null && d.notes!.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    _infoBlock(colorScheme, 'MOTIVO / NOTAS', d.notes!,
                        Icons.notes_outlined),
                  ],

                  const SizedBox(height: 24),

                  // Tabla de ítems
                  Container(
                    decoration: BoxDecoration(
                      border: Border.all(color: colorScheme.outlineVariant),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Column(
                      children: [
                        Container(
                          decoration: BoxDecoration(
                            color: const Color(0xFFFFEBEE),
                            borderRadius: const BorderRadius.vertical(
                                top: Radius.circular(11)),
                          ),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 16, vertical: 12),
                          child: Row(
                            children: [
                              SizedBox(width: 84, child: Text('CÓDIGO', style: _headerStyle(colorScheme))),
                              Expanded(
                                  flex: 8,
                                  child: Text('PRODUCTO',
                                      style: _headerStyle(colorScheme))),
                              Expanded(
                                  flex: 2,
                                  child: Text('CANT.',
                                      textAlign: TextAlign.center,
                                      style: _headerStyle(colorScheme))),
                              Expanded(
                                  flex: 3,
                                  child: Text('PRECIO',
                                      textAlign: TextAlign.right,
                                      style: _headerStyle(colorScheme))),
                              Expanded(
                                  flex: 4,
                                  child: Text('SUBTOTAL',
                                      textAlign: TextAlign.right,
                                      style: _headerStyle(colorScheme))),
                            ],
                          ),
                        ),
                        ...d.items.asMap().entries.map((entry) {
                          final i = entry.key;
                          final item = entry.value;
                          final isLast = i == d.items.length - 1;
                          return Container(
                            decoration: BoxDecoration(
                              border: isLast
                                  ? null
                                  : Border(
                                      bottom: BorderSide(
                                          color: colorScheme.outlineVariant
                                              .withAlpha(100))),
                            ),
                            padding: const EdgeInsets.symmetric(
                                horizontal: 16, vertical: 10),
                            child: Row(
                              children: [
                                SizedBox(width: 84, child: Text(skuOfProduct(item.productId) ?? '', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12))),
                                Expanded(
                                    flex: 8,
                                    child: Text(item.productName,
                                        style: const TextStyle(fontSize: 13))),
                                Expanded(
                                    flex: 2,
                                    child: Text(fmtQty(item.quantity),
                                        textAlign: TextAlign.center,
                                        style: const TextStyle(fontSize: 13))),
                                Expanded(
                                    flex: 3,
                                    child: Text(
                                        _fmt4Inv(cp, item.unitPrice),
                                        textAlign: TextAlign.right,
                                        style: const TextStyle(fontSize: 13))),
                                Expanded(
                                    flex: 4,
                                    child: Text(
                                        _fmt4Inv(cp, item.subtotal),
                                        textAlign: TextAlign.right,
                                        style: const TextStyle(
                                            fontWeight: FontWeight.w600,
                                            fontSize: 13))),
                              ],
                            ),
                          );
                        }),
                      ],
                    ),
                  ),

                  const SizedBox(height: 16),

                  // Total
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 20, vertical: 14),
                    decoration: BoxDecoration(
                      color: const Color(0xFFD32F2F),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text('TOTAL DEVUELTO',
                            style: TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.w700,
                                fontSize: 14,
                                letterSpacing: 1)),
                        Text(_fmt4Inv(cp, d.totalAmount),
                            style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.w900,
                                fontSize: 22)),
                      ],
                    ),
                  ),

                  const SizedBox(height: 24),
                  Divider(color: colorScheme.outlineVariant),
                  const SizedBox(height: 12),

                  Center(
                    child: Text(
                      'Documento generado el ${DateFormat('dd/MM/yyyy hh:mm a', 'es').format(DateTime.now())}',
                      style: TextStyle(
                          fontSize: 11, color: colorScheme.onSurfaceVariant),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  TextStyle _headerStyle(ColorScheme cs) => TextStyle(
      fontSize: 10,
      fontWeight: FontWeight.w700,
      color: const Color(0xFFD32F2F),
      letterSpacing: 0.8);

  Widget _infoBlock(ColorScheme cs, String label, String value, IconData icon,
      {String? subtitle}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(children: [
          Icon(icon, size: 13, color: cs.onSurfaceVariant),
          const SizedBox(width: 5),
          Text(label,
              style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                  color: cs.onSurfaceVariant,
                  letterSpacing: 0.8)),
        ]),
        const SizedBox(height: 4),
        Text(value,
            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
        if (subtitle != null && subtitle.isNotEmpty) ...[
          const SizedBox(height: 2),
          Text(subtitle,
              style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
        ],
      ],
    );
  }

  // ─── PDF ──────────────────────────────────────────────────────────────────

  Future<pw.Document> _buildPdf(String Function(double) fmt,
      String companyName, String rif, {String? logoUrl}) async {
    final d = devolucion;
    pw.ImageProvider? logoImage;
    if (logoUrl != null) {
      try {
        logoImage = await networkImage(logoUrl);
      } catch (_) {}
    }
    final numStr = d.devolucionNumber.toString().padLeft(4, '0');
    final dateStr = DateFormat('dd/MM/yyyy').format(d.createdAt);
    final timeStr = DateFormat('hh:mm a', 'es').format(d.createdAt);

    const red = PdfColor.fromInt(0xFFD32F2F);
    const redLight = PdfColor.fromInt(0xFFFFEBEE);
    const textGrey = PdfColor.fromInt(0xFF757575);
    const divider = PdfColor.fromInt(0xFFE0E0E0);

    final pdf = newPdfDoc();
    pdf.addPage(pw.Page(
      pageFormat: PdfPageFormat.letter,
      margin: const pw.EdgeInsets.all(40),
      build: (_) => pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          // Header
          pw.Row(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Expanded(
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    if (logoImage != null)
                      pw.Image(logoImage, width: 150, height: 50, fit: pw.BoxFit.contain, alignment: pw.Alignment.centerLeft)
                    else
                    pw.Text(
                        companyName.isNotEmpty
                            ? companyName.toUpperCase()
                            : 'MI EMPRESA',
                        style: pw.TextStyle(
                            fontWeight: pw.FontWeight.bold, fontSize: 16)),
                    if (rif.isNotEmpty)
                      pw.Text('RIF: $rif',
                          style: const pw.TextStyle(
                              fontSize: 10, color: textGrey)),
                  ],
                ),
              ),
              pw.Container(
                padding: const pw.EdgeInsets.symmetric(
                    horizontal: 12, vertical: 8),
                decoration: pw.BoxDecoration(
                    border: pw.Border.all(width: 1.2),
                    borderRadius: pw.BorderRadius.circular(8)),
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.end,
                  children: [
                    pw.Text('NOTA DE DEVOLUCIÓN',
                        style: pw.TextStyle(
                            fontWeight: pw.FontWeight.bold,
                            fontSize: 9)),
                    pw.Text('N° $numStr',
                        style: pw.TextStyle(
                            fontWeight: pw.FontWeight.bold,
                            fontSize: 14)),
                    pw.Text(dateStr,
                        style: const pw.TextStyle(
                            fontSize: 9)),
                  ],
                ),
              ),
            ],
          ),
          pw.SizedBox(height: 16),
          pw.Divider(color: divider),
          pw.SizedBox(height: 12),

          // Cliente / fecha
          pw.Row(children: [
            pw.Expanded(
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Text('CLIENTE',
                      style: pw.TextStyle(
                          fontSize: 9,
                          fontWeight: pw.FontWeight.bold,
                          color: textGrey)),
                  pw.SizedBox(height: 3),
                  pw.Text(d.clientName ?? 'Sin cliente',
                      style: pw.TextStyle(
                          fontWeight: pw.FontWeight.bold, fontSize: 12)),
                  if (d.clientRif != null && d.clientRif!.isNotEmpty)
                    pw.Text(d.clientRif!,
                        style:
                            const pw.TextStyle(fontSize: 10, color: textGrey)),
                ],
              ),
            ),
            pw.Expanded(
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Text('FECHA Y HORA',
                      style: pw.TextStyle(
                          fontSize: 9,
                          fontWeight: pw.FontWeight.bold,
                          color: textGrey)),
                  pw.SizedBox(height: 3),
                  pw.Text('$dateStr  $timeStr',
                      style: pw.TextStyle(
                          fontWeight: pw.FontWeight.bold, fontSize: 12)),
                ],
              ),
            ),
          ]),

          if (d.saleNumber != null) ...[
            pw.SizedBox(height: 10),
            pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
              pw.Text('VENTA ORIGINAL',
                  style: pw.TextStyle(
                      fontSize: 9,
                      fontWeight: pw.FontWeight.bold,
                      color: textGrey)),
              pw.SizedBox(height: 3),
              pw.Text('N° ${d.saleNumber!.toString().padLeft(4, '0')}',
                  style: pw.TextStyle(
                      fontWeight: pw.FontWeight.bold, fontSize: 12)),
            ]),
          ],

          if (d.notes != null && d.notes!.isNotEmpty) ...[
            pw.SizedBox(height: 10),
            pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
              pw.Text('MOTIVO',
                  style: pw.TextStyle(
                      fontSize: 9,
                      fontWeight: pw.FontWeight.bold,
                      color: textGrey)),
              pw.SizedBox(height: 3),
              pw.Text(d.notes!,
                  style: const pw.TextStyle(fontSize: 11)),
            ]),
          ],

          pw.SizedBox(height: 20),

          // Tabla
          pw.Table(
            border: pw.TableBorder.all(color: divider, width: 0.5),
            columnWidths: const {
              0: pw.FixedColumnWidth(64),
              1: pw.FlexColumnWidth(4),
              2: pw.FlexColumnWidth(2),
              3: pw.FlexColumnWidth(3),
              4: pw.FlexColumnWidth(3),
            },
            children: [
              pw.TableRow(
                decoration: const pw.BoxDecoration(),
                children: [
                  _pdfCell('CÓDIGO', header: true),
                  _pdfCell('PRODUCTO', header: true),
                  _pdfCell('CANT.', header: true, align: pw.TextAlign.center),
                  _pdfCell('PRECIO', header: true, align: pw.TextAlign.right),
                  _pdfCell('SUBTOTAL', header: true, align: pw.TextAlign.right),
                ],
              ),
              ...d.items.map((item) => pw.TableRow(children: [
                    _pdfCell(skuOfProduct(item.productId) ?? ''),
                    _pdfCell(item.productName),
                    _pdfCell(fmtQty(item.quantity),
                        align: pw.TextAlign.center),
                    _pdfCell(fmt(item.unitPrice),
                        align: pw.TextAlign.right),
                    _pdfCell(fmt(item.subtotal),
                        bold: true, align: pw.TextAlign.right),
                  ])),
            ],
          ),

          pw.SizedBox(height: 16),

          // Total
          pw.Container(
            padding:
                const pw.EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            decoration: pw.BoxDecoration(
                border: pw.Border.all(width: 1.2), borderRadius: pw.BorderRadius.circular(8)),
            child: pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Text('TOTAL DEVUELTO',
                    style: pw.TextStyle(
                        fontWeight: pw.FontWeight.bold,
                        fontSize: 12,
                        letterSpacing: 1)),
                pw.Text(fmt(d.totalAmount),
                    style: pw.TextStyle(
                        fontWeight: pw.FontWeight.bold,
                        fontSize: 18)),
              ],
            ),
          ),

          pw.SizedBox(height: 20),
          pw.Divider(color: divider),
          pw.SizedBox(height: 8),
          pw.Center(
            child: pw.Text(
              'Generado el ${DateFormat('dd/MM/yyyy hh:mm a', 'es').format(DateTime.now())}',
              style: const pw.TextStyle(fontSize: 9, color: textGrey),
            ),
          ),
        ],
      ),
    ));
    return pdf;
  }

  pw.Widget _pdfCell(String text,
      {bool header = false,
      bool bold = false,
      pw.TextAlign align = pw.TextAlign.left}) {
    return pw.Padding(
      padding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      child: pw.Text(
        text,
        textAlign: align,
        style: pw.TextStyle(
          fontSize: header ? 9 : 11,
          fontWeight:
              (header || bold) ? pw.FontWeight.bold : pw.FontWeight.normal,
          color: header
              ? const PdfColor.fromInt(0xFFD32F2F)
              : PdfColors.black,
          letterSpacing: header ? 0.5 : 0,
        ),
      ),
    );
  }

  /// Envía la nota de devolución en PDF por correo (se escribe el correo; también el propio).
  Future<void> _emailPdf(BuildContext context) {
    final cp = Provider.of<CurrencyProvider>(context, listen: false);
    final numStr = devolucion.devolucionNumber.toString().padLeft(4, '0');
    final bytes = _buildPdf((v) => _fmt4Inv(cp, v), cp.companyName, cp.companyRif, logoUrl: cp.companyLogoUrl).then((d) => d.save())..ignore();
    return showEmailPdf(context, docTitle: 'Nota de devolución N° $numStr', pdf: bytes, filename: 'devolucion_$numStr.pdf');
  }

  Future<void> _printPdf(BuildContext context) async {
    final cp = Provider.of<CurrencyProvider>(context, listen: false);
    final pdf = await _buildPdf((v) => _fmt4Inv(cp, v), cp.companyName, cp.companyRif, logoUrl: cp.companyLogoUrl);
    await Printing.layoutPdf(onLayout: (_) async => pdf.save());
  }

  Future<void> _downloadPdf(BuildContext context) async {
    final cp = Provider.of<CurrencyProvider>(context, listen: false);
    final pdf = await _buildPdf((v) => _fmt4Inv(cp, v), cp.companyName, cp.companyRif, logoUrl: cp.companyLogoUrl);
    final bytes = await pdf.save();
    final numStr =
        devolucion.devolucionNumber.toString().padLeft(4, '0');

    if (kIsWeb) {
      await Printing.layoutPdf(onLayout: (_) async => bytes);
      return;
    }
    final dir = await getApplicationDocumentsDirectory();
    final file = File('${dir.path}/devolucion_$numStr.pdf');
    await file.writeAsBytes(bytes);
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('PDF guardado en ${file.path}')),
    );
  }

  Future<void> _shareWhatsApp(BuildContext context) async {
    final cp = Provider.of<CurrencyProvider>(context, listen: false);
    final pdf = await _buildPdf((v) => _fmt4Inv(cp, v), cp.companyName, cp.companyRif, logoUrl: cp.companyLogoUrl);
    final bytes = await pdf.save();
    if (!context.mounted) return;
    final numStr = devolucion.devolucionNumber.toString().padLeft(4, '0');
    await shareWhatsAppPdf(
      context,
      bytes: bytes,
      filename: 'devolucion_$numStr.pdf',
      message: 'Nota de devolución N° $numStr${cp.companyName.isNotEmpty ? ' - ${cp.companyName}' : ''}',
    );
  }
}
