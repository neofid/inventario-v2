import 'package:inventario/utils/pdf_doc.dart';
import '../utils/sku_label.dart';
import '../utils/document_email.dart';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../utils/whatsapp_pdf.dart';
import '../utils/file_download.dart';
import '../models/presupuesto.dart';
import '../providers/currency_provider.dart';
import '../utils/format_utils.dart';

class PresupuestoInvoiceScreen extends StatelessWidget {
  final Presupuesto presupuesto;
  final GlobalKey _cardKey = GlobalKey();

  PresupuestoInvoiceScreen({super.key, required this.presupuesto});

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final saleDate = DateFormat('dd/MM/yyyy').format(presupuesto.timestamp);
    final saleTime = DateFormat('hh:mm a', 'es').format(presupuesto.timestamp);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Cotización'),
        actions: [
          Tooltip(
            message: 'Enviar por WhatsApp',
            child: PopupMenuButton<String>(
              icon: SvgPicture.string(_kWhatsAppSvg, width: 22, height: 22),
              onSelected: (v) => v == 'pdf' ? _shareWhatsApp(context) : _shareWhatsAppImage(context),
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'pdf', child: Row(children: [Icon(Icons.picture_as_pdf_outlined, size: 18), SizedBox(width: 10), Text('Como PDF')])),
                PopupMenuItem(value: 'imagen', child: Row(children: [Icon(Icons.image_outlined, size: 18), SizedBox(width: 10), Text('Como imagen')])),
              ],
            ),
          ),
          Tooltip(
            message: 'Descargar PDF',
            child: IconButton(
              onPressed: () => _downloadPdf(context),
              icon: const Icon(Icons.download_rounded),
              style: IconButton.styleFrom(
                foregroundColor: colorScheme.tertiary,
              ),
            ),
          ),
          Tooltip(
            message: 'Enviar por correo',
            child: IconButton(
              onPressed: () => _emailPdf(context),
              icon: const Icon(Icons.mail_outline_rounded),
              style: IconButton.styleFrom(foregroundColor: colorScheme.tertiary),
            ),
          ),
          Tooltip(
            message: 'Imprimir',
            child: IconButton(
              onPressed: () => _printPdf(context),
              icon: const Icon(Icons.print_rounded),
              style: IconButton.styleFrom(foregroundColor: colorScheme.tertiary),
            ),
          ),
          const SizedBox(width: 8),
        ],
      ),
      backgroundColor: colorScheme.surfaceContainerLow,
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(10),
            child: RepaintBoundary(
              key: _cardKey,
              child: _buildInvoiceCard(context, colorScheme, isDark, saleDate, saleTime),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildInvoiceCard(
    BuildContext context,
    ColorScheme colorScheme,
    bool isDark,
    String saleDate,
    String saleTime,
  ) {
    final cp = Provider.of<CurrencyProvider>(context, listen: false);
    final headerTitle = cp.companyName.isNotEmpty
        ? cp.companyName.toUpperCase()
        : 'SISTEMA DE INVENTARIO';
    final numStr =
        presupuesto.presupuestoNumber.toString().padLeft(4, '0');

    return Card(
      elevation: 4,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Encabezado
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (cp.companyLogoUrl == null)
                Container(
                  width: cp.companyLogoUrl != null ? 170 : 56,
                  height: 56,
                  padding: cp.companyLogoUrl == null
                      ? const EdgeInsets.all(12)
                      : EdgeInsets.zero,
                  decoration: BoxDecoration(
                    color: cp.companyLogoUrl != null ? Colors.transparent : (isDark ? colorScheme.surfaceVariant : colorScheme.tertiaryContainer),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: cp.companyLogoUrl != null
                      ? ClipRRect(
                          borderRadius: BorderRadius.circular(14),
                          child: Image.network(
                            cp.companyLogoUrl!,
                            fit: BoxFit.contain,
                            errorBuilder: (_, __, ___) => Icon(
                                Icons.description_rounded,
                                color: colorScheme.tertiary,
                                size: 32),
                          ),
                        )
                      : Icon(Icons.description_rounded,
                          color: colorScheme.tertiary, size: 32),
                ),
                if (cp.companyLogoUrl == null) const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (cp.companyLogoUrl != null)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: Image.network(cp.companyLogoUrl!,
                              height: 60,
                              fit: BoxFit.contain,
                              alignment: Alignment.centerLeft,
                              errorBuilder: (_, __, ___) => const SizedBox.shrink()),
                        ),
                      // con logo no se repite el nombre (el logo ya lo trae)
                      if (cp.companyLogoUrl == null)
                      Text(
                        headerTitle,
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w900,
                          color: colorScheme.tertiary,
                          letterSpacing: 1.2,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (cp.companyRif.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          'RIF: ${cp.companyRif}',
                          style: TextStyle(
                              fontSize: 11,
                              color: colorScheme.onSurfaceVariant),
                        ),
                      ],
                    ],
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: isDark ? colorScheme.surfaceVariant : colorScheme.tertiary,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        'COTIZACIÓN',
                        style: TextStyle(
                          color: isDark ? colorScheme.tertiary : Colors.white70,
                          fontWeight: FontWeight.w600,
                          fontSize: 10,
                          letterSpacing: 0.5,
                        ),
                      ),
                      Text(
                        'N° $numStr',
                        style: TextStyle(
                          color: isDark ? colorScheme.onSurface : Colors.white,
                          fontWeight: FontWeight.w900,
                          fontSize: 15,
                          letterSpacing: 0.5,
                        ),
                      ),
                      Text(
                        saleDate,
                        style: TextStyle(
                            color: isDark ? colorScheme.onSurfaceVariant : Colors.white70,
                            fontSize: 10),
                      ),
                    ],
                  ),
                ),
              ],
            ),

            // Contacto de empresa
            if (cp.companyPhone.isNotEmpty && cp.showPhone ||
                cp.companyEmail.isNotEmpty && cp.showEmail ||
                cp.companyAddress.isNotEmpty && cp.showAddress) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 16,
                runSpacing: 2,
                children: [
                  if (cp.companyPhone.isNotEmpty && cp.showPhone)
                    _contactChip(colorScheme, Icons.phone_outlined,
                        cp.companyPhone),
                  if (cp.companyEmail.isNotEmpty && cp.showEmail)
                    _contactChip(colorScheme, Icons.email_outlined,
                        cp.companyEmail),
                  if (cp.companyAddress.isNotEmpty && cp.showAddress)
                    _contactChip(colorScheme, Icons.location_on_outlined,
                        cp.companyAddress),
                ],
              ),
            ],

            const SizedBox(height: 28),
            Divider(color: colorScheme.outlineVariant),
            const SizedBox(height: 20),

            // Datos del presupuesto
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: _infoBlock(
                    colorScheme,
                    'CLIENTE',
                    presupuesto.clientName ?? 'Sin cliente',
                    Icons.person_outline_rounded,
                    subtitle: presupuesto.clientRif,
                  ),
                ),
                const SizedBox(width: 24),
                Expanded(
                  child: _infoBlock(
                    colorScheme,
                    'FECHA Y HORA',
                    '$saleDate  $saleTime',
                    Icons.calendar_today_outlined,
                  ),
                ),
              ],
            ),

            const SizedBox(height: 28),

            // Tabla de productos
            Container(
              decoration: BoxDecoration(
                border: Border.all(color: colorScheme.outlineVariant),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Column(
                children: [
                  Container(
                    decoration: BoxDecoration(
                      color: isDark ? colorScheme.surfaceVariant : colorScheme.tertiaryContainer.withAlpha(180),
                      borderRadius: const BorderRadius.vertical(
                          top: Radius.circular(11)),
                    ),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 16, vertical: 12),
                    child: Row(
                      children: [
                        SizedBox(width: 84, child: Text('CÓDIGO', style: _headerStyle(colorScheme))),
                        Expanded(
                            flex: 4,
                            child: Text('PRODUCTO',
                                style: _headerStyle(colorScheme))),
                        Expanded(
                            flex: 2,
                            child: Text('CANT.',
                                textAlign: TextAlign.center,
                                style: _headerStyle(colorScheme))),
                        Expanded(
                            flex: 3,
                            child: Text('P. VENTA',
                                textAlign: TextAlign.right,
                                style: _headerStyle(colorScheme))),
                        Expanded(
                            flex: 4,
                            child: Text('SUBTOTAL',
                                textAlign: TextAlign.right,
                                style: _headerStyle(colorScheme)
                                    .copyWith(fontSize: 9, letterSpacing: 0))),
                      ],
                    ),
                  ),
                  ...presupuesto.items.asMap().entries.map((entry) {
                    final i = entry.key;
                    final item = entry.value;
                    final isLast = i == presupuesto.items.length - 1;
                    final cp = Provider.of<CurrencyProvider>(context,
                        listen: false);
                    return Container(
                      decoration: BoxDecoration(
                        color: i.isOdd
                            ? colorScheme.surfaceContainerHighest
                                .withAlpha(60)
                            : null,
                        borderRadius: isLast
                            ? const BorderRadius.vertical(
                                bottom: Radius.circular(11))
                            : null,
                        border: !isLast
                            ? Border(
                                bottom: BorderSide(
                                    color: colorScheme.outlineVariant
                                        .withAlpha(80)))
                            : null,
                      ),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 16, vertical: 11),
                      child: Row(
                        children: [
                          SizedBox(width: 84, child: Text(skuOfProduct(item.productId) ?? '', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12))),
                          Expanded(
                            flex: 4,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(skuName(item.productSku, item.productName),
                                    style: const TextStyle(
                                        fontWeight: FontWeight.w600,
                                        fontSize: 13)),
                                if (item.itemDiscount > 0)
                                  Text(
                                    '${item.itemDiscount.toStringAsFixed(0)}% desc.',
                                    style: TextStyle(
                                        fontSize: 11,
                                        color: colorScheme.error),
                                  ),
                              ],
                            ),
                          ),
                          Expanded(
                            flex: 2,
                            child: Text(fmtQty(item.quantity),
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                    fontSize: 13,
                                    color: colorScheme.onSurfaceVariant)),
                          ),
                          Expanded(
                            flex: 3,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                if (item.itemDiscount > 0)
                                  Text(
                                    cp.formatFixed(item.unitPrice, decimals: 2),
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: colorScheme.onSurfaceVariant,
                                      decoration: TextDecoration.lineThrough,
                                    ),
                                  ),
                                Text(
                                  cp.formatFixed(item.effectivePrice, decimals: 2),
                                  style: TextStyle(
                                      fontSize: 13,
                                      color: colorScheme.onSurfaceVariant),
                                ),
                              ],
                            ),
                          ),
                          Expanded(
                            flex: 4,
                            child: Align(
                              alignment: Alignment.centerRight,
                              child: Text(cp.formatFixed(item.subtotal, decimals: 2),
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w700,
                                      fontSize: 13)),
                            ),
                          ),
                        ],
                      ),
                    );
                  }),
                ],
              ),
            ),

            const SizedBox(height: 20),

            // Total
            Align(
              alignment: Alignment.centerRight,
              child: Container(
                padding: const EdgeInsets.symmetric(
                    horizontal: 24, vertical: 14),
                decoration: BoxDecoration(
                  color: isDark ? colorScheme.surfaceVariant : colorScheme.tertiary,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('TOTAL',
                        style: TextStyle(
                          color: isDark ? colorScheme.tertiary : Colors.white,
                          fontWeight: FontWeight.w700,
                          fontSize: 14,
                          letterSpacing: 1,
                        )),
                    const SizedBox(width: 20),
                    Text(
                      Provider.of<CurrencyProvider>(context, listen: false)
                          .formatFixed(presupuesto.total, decimals: 2),
                      style: TextStyle(
                        color: isDark ? colorScheme.onSurface : Colors.white,
                        fontWeight: FontWeight.w900,
                        fontSize: 22,
                      ),
                    ),
                  ],
                ),
              ),
            ),

            const SizedBox(height: 28),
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
    );
  }

  Widget _contactChip(ColorScheme cs, IconData icon, String text) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 12, color: cs.onSurfaceVariant),
        const SizedBox(width: 4),
        Text(text,
            style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
      ],
    );
  }

  Widget _infoBlock(
      ColorScheme cs, String label, String value, IconData icon,
      {String? subtitle}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(icon, size: 13, color: cs.onSurfaceVariant),
            const SizedBox(width: 5),
            Text(label,
                style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    color: cs.onSurfaceVariant,
                    letterSpacing: 0.8)),
          ],
        ),
        const SizedBox(height: 4),
        Text(value,
            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
        if (subtitle != null && subtitle.isNotEmpty) ...[
          const SizedBox(height: 2),
          Row(
            children: [
              Icon(Icons.fingerprint_rounded, size: 12, color: cs.primary),
              const SizedBox(width: 4),
              Text(subtitle,
                  style: TextStyle(
                      fontSize: 11,
                      color: cs.primary,
                      fontWeight: FontWeight.w500)),
            ],
          ),
        ],
      ],
    );
  }

  TextStyle _headerStyle(ColorScheme cs) => TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.w800,
        color: cs.tertiary,
        letterSpacing: 0.6,
      );

  // PDF

  Future<pw.Document> _buildPdfDocument(
      String Function(double) fmt, String companyName, String? logoUrl,
      {String rif = '', String phone = '', String email = '', String address = ''}) async {
    final saleDate =
        DateFormat('dd/MM/yyyy').format(presupuesto.timestamp);
    final saleTime = DateFormat('hh:mm a', 'es').format(presupuesto.timestamp);

    pw.ImageProvider? logoImage;
    if (logoUrl != null) {
      try {
        logoImage = await networkImage(logoUrl);
      } catch (_) {}
    }

    final pdf = newPdfDoc();
    pdf.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.letter,
        margin: const pw.EdgeInsets.all(40),
        build: (_) => _buildPdfPage(saleDate, saleTime, fmt, companyName,
            logoImage,
            rif: rif, phone: phone, email: email, address: address),
      ),
    );
    return pdf;
  }

  /// Envía la cotización en PDF por correo (se escribe el correo; también el propio).
  Future<void> _emailPdf(BuildContext context) {
    final cp = Provider.of<CurrencyProvider>(context, listen: false);
    final numStr = presupuesto.presupuestoNumber.toString().padLeft(4, '0');
    final bytes = _buildPdfDocument((v) => cp.formatFixed(v, decimals: 2), cp.companyName, cp.companyLogoUrl,
            rif: cp.companyRif,
            phone: cp.showPhone ? cp.companyPhone : '',
            email: cp.showEmail ? cp.companyEmail : '',
            address: cp.showAddress ? cp.companyAddress : '')
        .then((d) => d.save())
      ..ignore();
    return showEmailPdf(context, docTitle: 'Cotización N° $numStr', pdf: bytes, filename: 'cotizacion_$numStr.pdf');
  }

  Future<void> _printPdf(BuildContext context) async {
    final cp = Provider.of<CurrencyProvider>(context, listen: false);
    final pdf = await _buildPdfDocument(
        (v) => cp.formatFixed(v, decimals: 2), cp.companyName,
        cp.companyLogoUrl,
        rif: cp.companyRif,
        phone: cp.showPhone ? cp.companyPhone : '',
        email: cp.showEmail ? cp.companyEmail : '',
        address: cp.showAddress ? cp.companyAddress : '');
    await Printing.layoutPdf(onLayout: (_) => pdf.save());
  }

  Future<void> _downloadPdf(BuildContext context) async {
    final cp = Provider.of<CurrencyProvider>(context, listen: false);
    final pdf = await _buildPdfDocument(
        (v) => cp.formatFixed(v, decimals: 2), cp.companyName,
        cp.companyLogoUrl,
        rif: cp.companyRif,
        phone: cp.showPhone ? cp.companyPhone : '',
        email: cp.showEmail ? cp.companyEmail : '',
        address: cp.showAddress ? cp.companyAddress : '');
    final bytes = await pdf.save();

    final numStr =
        presupuesto.presupuestoNumber.toString().padLeft(4, '0');
    final fileName =
        'presupuesto_${numStr}_${DateFormat('yyyyMMdd').format(presupuesto.timestamp)}.pdf';

    if (kIsWeb) {
      await Printing.sharePdf(bytes: bytes, filename: fileName);
      return;
    }

    Directory? dir;
    try {
      dir = await getDownloadsDirectory();
    } catch (_) {}
    dir ??= await getApplicationDocumentsDirectory();

    final file = File('${dir.path}/$fileName');
    await file.writeAsBytes(bytes);

    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('PDF guardado en: ${file.path}'),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 5),
          action: SnackBarAction(label: 'Entendido', onPressed: () {}),
        ),
      );
    }
  }

  Future<void> _shareWhatsApp(BuildContext context) async {
    final cp = Provider.of<CurrencyProvider>(context, listen: false);
    final pdf = await _buildPdfDocument(
        (v) => cp.formatFixed(v, decimals: 2), cp.companyName,
        cp.companyLogoUrl,
        rif: cp.companyRif,
        phone: cp.showPhone ? cp.companyPhone : '',
        email: cp.showEmail ? cp.companyEmail : '',
        address: cp.showAddress ? cp.companyAddress : '');
    final bytes = await pdf.save();
    if (!context.mounted) return;
    final numStr = presupuesto.presupuestoNumber.toString().padLeft(4, '0');
    await shareWhatsAppPdf(
      context,
      bytes: bytes,
      filename: 'presupuesto_${numStr}_${DateFormat('yyyyMMdd').format(presupuesto.timestamp)}.pdf',
      message: 'Cotización N° $numStr${cp.companyName.isNotEmpty ? ' - ${cp.companyName}' : ''}',
    );
  }

  /// Envía la cotización como imagen (captura de la tarjeta tal como se ve en pantalla) por
  /// WhatsApp, para quien prefiera no mandar un PDF.
  Future<void> _shareWhatsAppImage(BuildContext context) async {
    final cp = Provider.of<CurrencyProvider>(context, listen: false);
    final numStr = presupuesto.presupuestoNumber.toString().padLeft(4, '0');
    final messenger = ScaffoldMessenger.of(context);
    try {
      final boundary = _cardKey.currentContext!.findRenderObject() as RenderRepaintBoundary;
      final img = await boundary.toImage(pixelRatio: 3);
      final data = await img.toByteData(format: ui.ImageByteFormat.png);
      final bytes = data!.buffer.asUint8List();
      final name = 'cotizacion_$numStr.png';
      final message = 'Cotización N° $numStr${cp.companyName.isNotEmpty ? ' - ${cp.companyName}' : ''}';
      try {
        await Share.shareXFiles([XFile.fromData(bytes, mimeType: 'image/png', name: name)], text: message, fileNameOverrides: [name]);
      } catch (_) {
        await saveBytes(bytes, name, 'image/png');
        messenger.showSnackBar(const SnackBar(duration: Duration(seconds: 8), content: Text('Se descargó la imagen. En WhatsApp adjúntala con el clip (Galería) y envíala.')));
      }
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('No se pudo generar la imagen: $e')));
    }
  }

  pw.Widget _buildPdfPage(
      String saleDate, String saleTime,
      String Function(double) fmt, String companyName,
      pw.ImageProvider? logoImage,
      {String rif = '', String phone = '', String email = '', String address = ''}) {
    const tertiary = PdfColor.fromInt(0xFF00796B);
    const tertiaryLight = PdfColor.fromInt(0xFFE0F2F1);
    const textGrey = PdfColor.fromInt(0xFF757575);
    const divider = PdfColor.fromInt(0xFFE0E0E0);

    final headerTitle =
        companyName.isNotEmpty ? companyName.toUpperCase() : 'SISTEMA DE INVENTARIO';
    final numStr =
        presupuesto.presupuestoNumber.toString().padLeft(4, '0');

    final contactParts = [
      if (phone.isNotEmpty) phone,
      if (email.isNotEmpty) email,
      if (address.isNotEmpty) address,
    ];

    return pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          children: [
            pw.Row(
              children: [
                pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    if (logoImage != null) ...[
                      pw.Image(logoImage, width: 190, height: 62, fit: pw.BoxFit.contain, alignment: pw.Alignment.centerLeft),
                      pw.SizedBox(height: 4),
                    ],
                    if (logoImage == null)
                    pw.Text(headerTitle,
                        style: pw.TextStyle(
                            fontSize: 18,
                            fontWeight: pw.FontWeight.bold,
                            color: PdfColors.black)),
                    if (rif.isNotEmpty) ...[
                      pw.SizedBox(height: 2),
                      pw.Text('RIF: $rif',
                          style: const pw.TextStyle(
                              fontSize: 10, color: textGrey)),
                    ],
                    if (contactParts.isNotEmpty) ...[
                      pw.SizedBox(height: 3),
                      pw.Text(contactParts.join('   |   '),
                          style: const pw.TextStyle(
                              fontSize: 9, color: textGrey)),
                    ],
                  ],
                ),
              ],
            ),
            pw.Container(
              padding: const pw.EdgeInsets.symmetric(
                  horizontal: 16, vertical: 10),
              decoration: pw.BoxDecoration(
                border: pw.Border.all(width: 1.2),
                borderRadius: pw.BorderRadius.circular(8),
              ),
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.end,
                children: [
                  pw.Text(
                    'COTIZACIÓN N° $numStr',
                    style: pw.TextStyle(
                        fontWeight: pw.FontWeight.bold,
                        fontSize: 12),
                  ),
                  pw.SizedBox(height: 2),
                  pw.Text(saleDate,
                      style: pw.TextStyle(
                          fontSize: 10)),
                ],
              ),
            ),
          ],
        ),
        pw.SizedBox(height: 20),
        pw.Divider(color: divider),
        pw.SizedBox(height: 14),
        pw.Row(
          children: [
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
                  pw.Text(presupuesto.clientName ?? 'Sin cliente',
                      style: pw.TextStyle(
                          fontWeight: pw.FontWeight.bold, fontSize: 13)),
                  if (presupuesto.clientRif != null &&
                      presupuesto.clientRif!.isNotEmpty) ...[
                    pw.SizedBox(height: 2),
                    pw.Text('RIF: ${presupuesto.clientRif!}',
                        style: const pw.TextStyle(
                            fontSize: 10, color: textGrey)),
                  ],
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
                  pw.Text('$saleDate  $saleTime',
                      style: pw.TextStyle(
                          fontWeight: pw.FontWeight.bold, fontSize: 13)),
                ],
              ),
            ),
          ],
        ),
        pw.SizedBox(height: 24),
        pw.Table(
          border: pw.TableBorder.all(color: divider, width: 0.5),
          columnWidths: const {
            0: pw.FixedColumnWidth(64),
            1: pw.FlexColumnWidth(4),
            2: pw.FlexColumnWidth(2),
            3: pw.FlexColumnWidth(3),
            4: pw.FlexColumnWidth(4),
          },
          children: [
            pw.TableRow(
              decoration: const pw.BoxDecoration(),
              children: [
                _pdfHeader('CÓDIGO'),
                _pdfHeader('PRODUCTO'),
                _pdfHeader('CANTIDAD', align: pw.TextAlign.center),
                _pdfHeader('P. VENTA', align: pw.TextAlign.right),
                _pdfHeader('SUBTOTAL', align: pw.TextAlign.right),
              ],
            ),
            ...presupuesto.items.asMap().entries.map((entry) {
              final i = entry.key;
              final item = entry.value;
              final bg = i.isOdd
                  ? PdfColors.white
                  : PdfColors.white;
              return pw.TableRow(
                decoration: pw.BoxDecoration(color: bg),
                children: [
                  _pdfCell(skuOfProduct(item.productId) ?? ''),
                  pw.Padding(
                    padding: const pw.EdgeInsets.symmetric(
                        horizontal: 8, vertical: 6),
                    child: pw.Column(
                      crossAxisAlignment: pw.CrossAxisAlignment.start,
                      children: [
                        pw.Text(skuName(item.productSku, item.productName),
                            style: pw.TextStyle(
                                fontSize: 10,
                                fontWeight: pw.FontWeight.bold)),
                        if (item.itemDiscount > 0)
                          pw.Text(
                              '${item.itemDiscount.toStringAsFixed(0)}% desc.',
                              style: const pw.TextStyle(
                                  fontSize: 8,
                                  color: PdfColor.fromInt(0xFFD32F2F))),
                      ],
                    ),
                  ),
                  _pdfCell(fmtQty(item.quantity),
                      align: pw.TextAlign.center),
                  pw.Padding(
                    padding: const pw.EdgeInsets.symmetric(
                        horizontal: 8, vertical: 6),
                    child: pw.Column(
                      crossAxisAlignment: pw.CrossAxisAlignment.end,
                      children: [
                        if (item.itemDiscount > 0)
                          pw.Text(fmt(item.unitPrice),
                              textAlign: pw.TextAlign.right,
                              style: pw.TextStyle(
                                  fontSize: 8,
                                  color: textGrey,
                                  decoration:
                                      pw.TextDecoration.lineThrough)),
                        pw.Text(fmt(item.effectivePrice),
                            textAlign: pw.TextAlign.right,
                            style:
                                const pw.TextStyle(fontSize: 10)),
                      ],
                    ),
                  ),
                  _pdfCell(fmt(item.subtotal),
                      bold: true, align: pw.TextAlign.right),
                ],
              );
            }),
          ],
        ),
        pw.SizedBox(height: 16),
        pw.Align(
          alignment: pw.Alignment.centerRight,
          child: pw.Container(
            padding: const pw.EdgeInsets.symmetric(
                horizontal: 24, vertical: 12),
            decoration: pw.BoxDecoration(
              border: pw.Border.all(width: 1.2),
              borderRadius: pw.BorderRadius.circular(8),
            ),
            child: pw.Row(
              mainAxisSize: pw.MainAxisSize.min,
              children: [
                pw.Text('TOTAL',
                    style: pw.TextStyle(
                        fontWeight: pw.FontWeight.bold,
                        fontSize: 13)),
                pw.SizedBox(width: 20),
                pw.Text(fmt(presupuesto.total),
                    style: pw.TextStyle(
                        fontWeight: pw.FontWeight.bold,
                        fontSize: 18)),
              ],
            ),
          ),
        ),
        pw.SizedBox(height: 30),
        pw.Divider(color: divider),
        pw.SizedBox(height: 8),
        pw.Center(
          child: pw.Text(
            'Documento generado el ${DateFormat('dd/MM/yyyy hh:mm a', 'es').format(DateTime.now())}',
            style: const pw.TextStyle(fontSize: 9, color: textGrey),
          ),
        ),
      ],
    );
  }

  pw.Widget _pdfHeader(String text,
      {pw.TextAlign align = pw.TextAlign.left}) {
    return pw.Padding(
      padding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 7),
      child: pw.Text(text,
          textAlign: align,
          style: pw.TextStyle(
              fontSize: 9,
              fontWeight: pw.FontWeight.bold,
              color: const PdfColor.fromInt(0xFF00796B))),
    );
  }

  pw.Widget _pdfCell(String text,
      {pw.TextAlign align = pw.TextAlign.left, bool bold = false}) {
    return pw.Padding(
      padding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      child: pw.Text(text,
          textAlign: align,
          style: pw.TextStyle(
              fontSize: 10,
              fontWeight:
                  bold ? pw.FontWeight.bold : pw.FontWeight.normal)),
    );
  }
}

const String _kWhatsAppSvg = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">
  <path fill="#25D366" d="M17.472 14.382c-.297-.149-1.758-.867-2.03-.967-.273-.099-.471-.148-.67.15-.197.297-.767.966-.94 1.164-.173.199-.347.223-.644.075-.297-.15-1.255-.463-2.39-1.475-.883-.788-1.48-1.761-1.653-2.059-.173-.297-.018-.458.13-.606.134-.133.298-.347.446-.52.149-.174.198-.298.298-.497.099-.198.05-.371-.025-.52-.075-.149-.669-1.612-.916-2.207-.242-.579-.487-.5-.669-.51-.173-.008-.371-.01-.57-.01-.198 0-.52.074-.792.372-.272.297-1.04 1.016-1.04 2.479 0 1.462 1.065 2.875 1.213 3.074.149.198 2.096 3.2 5.077 4.487.709.306 1.262.489 1.694.625.712.227 1.36.195 1.871.118.571-.085 1.758-.719 2.006-1.413.248-.694.248-1.289.173-1.413-.074-.124-.272-.198-.57-.347m-5.421 7.403h-.004a9.87 9.87 0 01-5.031-1.378l-.361-.214-3.741.982.998-3.648-.235-.374a9.86 9.86 0 01-1.51-5.26c.001-5.45 4.436-9.884 9.888-9.884 2.64 0 5.122 1.03 6.988 2.898a9.825 9.825 0 012.893 6.994c-.003 5.45-4.437 9.884-9.885 9.884m8.413-18.297A11.815 11.815 0 0012.05 0C5.495 0 .16 5.335.157 11.892c0 2.096.547 4.142 1.588 5.945L.057 24l6.305-1.654a11.882 11.882 0 005.683 1.448h.005c6.554 0 11.89-5.335 11.893-11.893a11.821 11.821 0 00-3.48-8.413z"/>
</svg>
''';
