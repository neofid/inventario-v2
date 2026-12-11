import 'package:inventario/utils/pdf_doc.dart';
import 'dart:io';

import 'package:flutter/foundation.dart';
import '../utils/whatsapp_pdf.dart';
import '../utils/document_email.dart';
import '../widgets/send_email_dialog.dart';
import '../utils/notification_helper.dart';
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/stock_movement_detail.dart';
import '../providers/currency_provider.dart';
import '../utils/format_utils.dart';
import '../utils/sku_label.dart';


class SaleInvoiceScreen extends StatelessWidget {
  final List<StockMovementDetail> items;
  final bool isCredit;
  final int? creditDays;

  const SaleInvoiceScreen({
    super.key,
    required this.items,
    this.isCredit = false,
    this.creditDays,
  });

  double get _total => items.fold(
      0, (sum, m) => sum + (m.unitPrice ?? 0) * m.quantityChange.abs());

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final first = items.first;
    final saleDate = DateFormat('dd/MM/yyyy').format(first.timestamp);
    final saleTime = DateFormat('hh:mm a', 'es').format(first.timestamp);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Comprobante de Venta'),
        actions: [
          // ── WhatsApp ──────────────────────────────────────
          Tooltip(
            message: 'Enviar por WhatsApp',
            child: IconButton(
              onPressed: () => _shareWhatsApp(context),
              icon: SvgPicture.string(_kWhatsAppSvg, width: 22, height: 22),
              style: IconButton.styleFrom(
                foregroundColor: const Color(0xFF25D366),
              ),
            ),
          ),
          // ── Correo (cliente, vendedor u otro) ─────────────
          Tooltip(
            message: 'Enviar por correo',
            child: IconButton(
              onPressed: () => _sendEmail(context),
              icon: const Icon(Icons.mail_outline_rounded),
              style: IconButton.styleFrom(foregroundColor: colorScheme.tertiary),
            ),
          ),
          // ── Descargar PDF ─────────────────────────────────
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
          // ── Imprimir ──────────────────────────────────────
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
          constraints: const BoxConstraints(maxWidth: 816),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(10),
            child: _buildInvoiceCard(
                context, colorScheme, isDark, first, saleDate, saleTime),
          ),
        ),
      ),
    );
  }

  Widget _buildInvoiceCard(
    BuildContext context,
    ColorScheme colorScheme,
    bool isDark,
    StockMovementDetail first,
    String saleDate,
    String saleTime,
  ) {
    final wide = MediaQuery.of(context).size.width >= 700;
    final cp = Provider.of<CurrencyProvider>(context, listen: false);
    final headerTitle = cp.companyName.isNotEmpty ? cp.companyName.toUpperCase() : 'SISTEMA DE INVENTARIO';

    return Card(
      elevation: 4,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // ── Encabezado ──────────────────────────────────
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Logo o ícono por defecto
                if (cp.companyLogoUrl == null)
                Container(
                  width: cp.companyLogoUrl != null ? 170 : 56,
                  height: 56,
                  padding: cp.companyLogoUrl == null ? const EdgeInsets.all(12) : EdgeInsets.zero,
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
                                Icons.point_of_sale_rounded,
                                color: colorScheme.tertiary, size: 32),
                          ),
                        )
                      : Icon(Icons.point_of_sale_rounded,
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
                        'NOTA DE ENTREGA',
                        style: TextStyle(
                          color: isDark ? colorScheme.tertiary : Colors.white70,
                          fontWeight: FontWeight.w600,
                          fontSize: 10,
                          letterSpacing: 0.5,
                        ),
                      ),
                      if (first.saleNumber != null)
                        Text(
                          'N° ${first.saleNumber!.toString().padLeft(4, '0')}',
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

            // ── Contacto de empresa ──────────────────────────
            if (cp.companyPhone.isNotEmpty && cp.showPhone ||
                cp.companyEmail.isNotEmpty && cp.showEmail ||
                cp.companyAddress.isNotEmpty && cp.showAddress) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 16,
                runSpacing: 2,
                children: [
                  if (cp.companyPhone.isNotEmpty && cp.showPhone)
                    _contactChip(colorScheme, Icons.phone_outlined, cp.companyPhone),
                  if (cp.companyEmail.isNotEmpty && cp.showEmail)
                    _contactChip(colorScheme, Icons.email_outlined, cp.companyEmail),
                  if (cp.companyAddress.isNotEmpty && cp.showAddress)
                    _contactChip(colorScheme, Icons.location_on_outlined, cp.companyAddress),
                ],
              ),
            ],

            const SizedBox(height: 28),
            Divider(color: colorScheme.outlineVariant),
            const SizedBox(height: 20),

            // ── Datos de la venta ────────────────────────────
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: _infoBlock(
                    colorScheme,
                    'CLIENTE',
                    first.clientName ?? 'Sin cliente',
                    Icons.person_outline_rounded,
                    subtitle: first.clientRif,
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

            const SizedBox(height: 16),

            // ── Tipo de pago ─────────────────────────────────
            Row(
              children: [
                _infoBlock(
                  colorScheme,
                  'TIPO DE PAGO',
                  isCredit
                      ? 'Crédito${creditDays != null ? ' — $creditDays días' : ''}'
                      : 'Contado',
                  isCredit ? Icons.schedule_outlined : Icons.payments_outlined,
                ),
              ],
            ),

            const SizedBox(height: 28),

            // ── Tabla de productos ───────────────────────────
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
                        if (wide)
                          Expanded(
                              flex: 2,
                              child: Text('CÓDIGO', style: _headerStyle(colorScheme))),
                        Expanded(
                            flex: wide ? 9 : 7,
                            child: Text('DESCRIPCIÓN DEL PRODUCTO',
                                style: _headerStyle(colorScheme))),
                        Expanded(
                            flex: wide ? 2 : 2,
                            child: Text('CANT.',
                                textAlign: TextAlign.center,
                                style: _headerStyle(colorScheme))),
                        Expanded(
                            flex: wide ? 2 : 3,
                            child: Text('PRECIO U.',
                                textAlign: TextAlign.right,
                                style: _headerStyle(colorScheme))),
                        Expanded(
                            flex: wide ? 2 : 4,
                            child: Text('TOTAL',
                                textAlign: TextAlign.right,
                                style: _headerStyle(colorScheme))),
                      ],
                    ),
                  ),
                  ...items.asMap().entries.map((entry) {
                    final i = entry.key;
                    final item = entry.value;
                    final subtotal =
                        (item.unitPrice ?? 0) * item.quantityChange.abs();
                    final isLast = i == items.length - 1;
                    final cp = Provider.of<CurrencyProvider>(context, listen: true);
                    final disc = _parseDiscount(item);
                    return Container(
                      decoration: BoxDecoration(
                        color: i.isOdd
                            ? colorScheme.surfaceContainerHighest.withAlpha(60)
                            : null,
                        borderRadius: isLast
                            ? const BorderRadius.vertical(bottom: Radius.circular(11))
                            : null,
                        border: !isLast
                            ? Border(bottom: BorderSide(color: colorScheme.outlineVariant.withAlpha(80)))
                            : null,
                      ),
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
                      child: Row(
                        children: [
                          if (wide)
                            Expanded(
                              flex: 2,
                              child: Text(item.productSku ?? '',
                                  style: TextStyle(fontSize: 12.5, color: colorScheme.onSurfaceVariant)),
                            ),
                          Expanded(
                            flex: wide ? 9 : 7,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(_displayName(item),
                                    style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                                if (disc != null)
                                  Text(
                                    '${disc.discPct.toStringAsFixed(0)}% desc.',
                                    style: TextStyle(fontSize: 11, color: colorScheme.error),
                                  ),
                              ],
                            ),
                          ),
                          Expanded(
                            flex: wide ? 2 : 2,
                            child: Text(_dispQty(item),
                                textAlign: TextAlign.center,
                                style: TextStyle(fontSize: 13, color: colorScheme.onSurfaceVariant)),
                          ),
                          Expanded(
                            flex: wide ? 2 : 3,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                if (disc != null)
                                  Text(
                                    cp.formatFixed(disc.origPrice, decimals: 2),
                                    textAlign: TextAlign.right,
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: colorScheme.onSurfaceVariant,
                                      decoration: TextDecoration.lineThrough,
                                    ),
                                  ),
                                Text(
                                  item.unitPrice != null
                                      ? cp.formatFixed(item.unitPrice! * _boxOf(item), decimals: 2)
                                      : '—',
                                  textAlign: TextAlign.right,
                                  style: TextStyle(fontSize: 13, color: colorScheme.onSurfaceVariant),
                                ),
                              ],
                            ),
                          ),
                          Expanded(
                            flex: wide ? 2 : 4,
                            child: Align(
                              alignment: Alignment.centerRight,
                              child: Text(cp.formatFixed(subtotal, decimals: 2),
                                  style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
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

            // ── Total ────────────────────────────────────────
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
                      Provider.of<CurrencyProvider>(context, listen: true).formatFixed(_total, decimals: 2),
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
      ColorScheme cs, String label, String value, IconData icon, {String? subtitle}) {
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

  // Parsea "Venta|orig:5.0000|disc:10.0000" → (origPrice, discPct) o null
  ({double origPrice, double discPct})? _parseDiscount(StockMovementDetail item) {
    final notes = item.notes ?? '';
    if (!notes.contains('orig:')) return null;
    try {
      final parts = notes.split('|');
      double? orig, disc;
      for (final p in parts) {
        if (p.startsWith('orig:')) orig = double.parse(p.substring(5));
        if (p.startsWith('disc:')) disc = double.parse(p.substring(5));
      }
      if (orig != null && disc != null && disc > 0) {
        return (origPrice: orig, discPct: disc);
      }
    } catch (_) {}
    return null;
  }

  // Extrae de notes ("...|mode:caja|box:12" o "...|mode:unidad") el sufijo
  // a mostrar junto al nombre del producto, ej. " CAJA X12" o " X UNIDAD".
  int _boxOf(StockMovementDetail item) {
    final notes = item.notes ?? '';
    if (!notes.contains('mode:caja')) return 1;
    final n = int.tryParse(RegExp(r'box:(\d+)').firstMatch(notes)?.group(1) ?? '') ?? 1;
    return n > 1 ? n : 1;
  }

  /// Cantidad como se factura: cajas si la linea fue por caja, unidades si no.
  String _dispQty(StockMovementDetail item) {
    final b = _boxOf(item);
    final q = item.quantityChange.abs();
    if (b <= 1) return fmtQty(q);
    return q % b == 0 ? fmtQty(q ~/ b) : (q / b).toStringAsFixed(2);
  }

  String _modeSuffix(StockMovementDetail item) {
    final notes = item.notes ?? '';
    if (notes.contains('mode:caja')) {
      final match = RegExp(r'box:(\d+)').firstMatch(notes);
      final box = match?.group(1) ?? '';
      return box.isNotEmpty ? ' CAJA X$box' : '';
    }
    if (notes.contains('mode:unidad')) return ' X UNIDAD';
    return '';
  }

  static final _trailingPresentation = RegExp(r'\s*\d*[xX]\s*\d+\s*$');

  /// Nombre a mostrar en la factura: si el nombre del producto ya trae su
  /// presentación habitual pegada (ej. "...CAJA 1X12") pero esta línea en
  /// particular se vendió por unidad suelta, se reemplaza esa parte por la
  /// presentación real de la línea (ej. "X1"), en vez de mostrar las dos
  /// cosas a la vez ("...CAJA 1X12 X UNIDAD"), que confundía al cliente.
  String _displayName(StockMovementDetail item) {
    final base = skuName(item.productSku, item.productName);
    final notes = item.notes ?? '';
    if (!notes.contains('mode:caja') && !notes.contains('mode:unidad')) return base;
    if (!_trailingPresentation.hasMatch(item.productName)) return '$base${_modeSuffix(item)}';
    final strippedName = item.productName.replaceFirst(_trailingPresentation, '').trimRight();
    return '${skuName(item.productSku, strippedName)} X${_boxOf(item)}';
  }

  TextStyle _headerStyle(ColorScheme cs) => TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.w800,
        color: cs.tertiary,
        letterSpacing: 0.6,
      );

  // ── PDF compartido ─────────────────────────────────────

  Future<pw.Document> _buildPdfDocument(
      String Function(double) fmt, String companyName, String? logoUrl,
      {String rif = '', String phone = '', String email = '', String address = '',
      required String Function(double) fmt4}) async {
    final first = items.first;
    final saleDate = DateFormat('dd/MM/yyyy').format(first.timestamp);
    final saleTime = DateFormat('hh:mm a', 'es').format(first.timestamp);

    pw.ImageProvider? logoImage;
    if (logoUrl != null) {
      try { logoImage = await networkImage(logoUrl); } catch (_) {}
    }

    final pdf = newPdfDoc();
    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.letter,
        margin: const pw.EdgeInsets.all(36),
        footer: (ctx) => pw.Align(
          alignment: pw.Alignment.centerRight,
          child: pw.Text('Página ${ctx.pageNumber} de ${ctx.pagesCount}',
              style: const pw.TextStyle(fontSize: 8, color: PdfColor.fromInt(0xFF757575))),
        ),
        build: (_) => _buildPdfPage(first, saleDate, saleTime, fmt, companyName, logoImage,
            rif: rif, phone: phone, email: email, address: address, fmt4: fmt4),
      ),
    );
    return pdf;
  }

  // ── Imprimir ───────────────────────────────────────────

  String _fmt2Price(CurrencyProvider cp, double price) =>
      cp.formatFixed(price, decimals: 2);

  Future<void> _printPdf(BuildContext context) async {
    final cp  = Provider.of<CurrencyProvider>(context, listen: false);
    final pdf = await _buildPdfDocument((v) => cp.formatFixed(v, decimals: 2), cp.companyName, cp.companyLogoUrl,
        rif: cp.companyRif,
        phone: cp.showPhone ? cp.companyPhone : '',
        email: cp.showEmail ? cp.companyEmail : '',
        address: cp.showAddress ? cp.companyAddress : '',
        fmt4: (v) => _fmt2Price(cp, v));
    await Printing.layoutPdf(onLayout: (_) => pdf.save());
  }

  // ── Descargar PDF ──────────────────────────────────────

  Future<void> _downloadPdf(BuildContext context) async {
    final cp  = Provider.of<CurrencyProvider>(context, listen: false);
    final pdf = await _buildPdfDocument((v) => cp.formatFixed(v, decimals: 2), cp.companyName, cp.companyLogoUrl,
        rif: cp.companyRif,
        phone: cp.showPhone ? cp.companyPhone : '',
        email: cp.showEmail ? cp.companyEmail : '',
        address: cp.showAddress ? cp.companyAddress : '',
        fmt4: (v) => _fmt2Price(cp, v));
    final bytes = await pdf.save();

    final first = items.first;
    final fileName =
        'venta_${DateFormat('yyyyMMdd_HHmm').format(first.timestamp)}.pdf';

    if (kIsWeb) {
      // En web el navegador abre el diálogo de guardar/descargar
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
      NotificationHelper.showSuccess(context, message: 'PDF guardado en: ${file.path}');
    }
  }

  // ── Enviar por correo ──────────────────────────────────

  /// Abre el cuadro para enviar el comprobante por correo al cliente, al vendedor o a otro correo.
  /// El PDF empieza a armarse en cuanto se abre el cuadro, mientras se elige a quién enviarlo.
  Future<void> _sendEmail(BuildContext context) async {
    final cp = Provider.of<CurrencyProvider>(context, listen: false);
    final first = items.first;
    final ids = [for (final m in items) m.id];
    final pdfBytes = _buildPdfDocument((v) => cp.formatFixed(v, decimals: 2), cp.companyName, cp.companyLogoUrl,
            rif: cp.companyRif,
            phone: cp.showPhone ? cp.companyPhone : '',
            email: cp.showEmail ? cp.companyEmail : '',
            address: cp.showAddress ? cp.companyAddress : '',
            fmt4: (v) => _fmt2Price(cp, v))
        .then((d) => d.save())
      ..ignore();
    final number = first.saleNumber;
    await showSendDocumentEmail(
      context,
      dialogTitle: 'Enviar comprobante de venta',
      clientFallbackName: first.clientName ?? '',
      sellerFallbackName: first.sellerName,
      loadTargets: () => saleEmailTargets(ids),
      pdf: pdfBytes,
      send: (bytes, client, seller, extra) => sendSaleEmail(
        movementIds: ids,
        pdf: bytes,
        filename: 'venta_${DateFormat('yyyyMMdd_HHmm').format(first.timestamp)}.pdf',
        company: cp.companyName,
        docTitle: number == null ? 'Comprobante de venta' : 'Comprobante de venta N° $number',
        summary: [
          if ((first.clientName ?? '').isNotEmpty) ['Cliente', first.clientName!],
          ['Fecha', '${DateFormat('dd/MM/yyyy').format(first.timestamp)} ${DateFormat('hh:mm a', 'es').format(first.timestamp)}'],
          ['Total', cp.formatFixed(_total, decimals: 2)],
        ],
        client: client,
        seller: seller,
        extra: extra,
      ),
    );
  }

  // ── Enviar por WhatsApp ────────────────────────────────

  Future<void> _shareWhatsApp(BuildContext context) async {
    final cp = Provider.of<CurrencyProvider>(context, listen: false);
    final pdf = await _buildPdfDocument((v) => cp.formatFixed(v, decimals: 2), cp.companyName, cp.companyLogoUrl,
        rif: cp.companyRif,
        phone: cp.showPhone ? cp.companyPhone : '',
        email: cp.showEmail ? cp.companyEmail : '',
        address: cp.showAddress ? cp.companyAddress : '',
        fmt4: (v) => _fmt2Price(cp, v));
    final bytes = await pdf.save();
    if (!context.mounted) return;
    final first = items.first;
    await shareWhatsAppPdf(
      context,
      bytes: bytes,
      filename: 'venta_${DateFormat('yyyyMMdd_HHmm').format(first.timestamp)}.pdf',
      message: 'Comprobante de venta${cp.companyName.isNotEmpty ? ' - ${cp.companyName}' : ''}',
    );
  }

  // ── PDF layout ─────────────────────────────────────────

  List<pw.Widget> _buildPdfPage(
      StockMovementDetail first, String saleDate, String saleTime,
      String Function(double) fmt, String companyName, pw.ImageProvider? logoImage,
      {String rif = '', String phone = '', String email = '', String address = '',
      String Function(double)? fmt4}) {
    const tertiary = PdfColor.fromInt(0xFF00796B);
    const tertiaryLight = PdfColor.fromInt(0xFFE0F2F1);
    const textGrey = PdfColor.fromInt(0xFF757575);
    const divider = PdfColor.fromInt(0xFFE0E0E0);

    final headerTitle = companyName.isNotEmpty ? companyName.toUpperCase() : 'SISTEMA DE INVENTARIO';

    final contactParts = [
      if (phone.isNotEmpty) phone,
      if (email.isNotEmpty) email,
      if (address.isNotEmpty) address,
    ];

    return [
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
                          style: const pw.TextStyle(fontSize: 10, color: textGrey)),
                    ],
                    if (contactParts.isNotEmpty) ...[
                      pw.SizedBox(height: 3),
                      pw.Text(contactParts.join('   |   '),
                          style: const pw.TextStyle(fontSize: 9, color: textGrey)),
                    ],
                  ],
                ),
              ],
            ),
            pw.Container(
              padding:
                  const pw.EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              decoration: pw.BoxDecoration(
                border: pw.Border.all(width: 1.2),
                borderRadius: pw.BorderRadius.circular(8),
              ),
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.end,
                children: [
                  pw.Text(
                    first.saleNumber != null
                        ? 'NOTA DE ENTREGA N° ${first.saleNumber!.toString().padLeft(4, '0')}'
                        : 'NOTA DE ENTREGA',
                    style: pw.TextStyle(
                        fontWeight: pw.FontWeight.bold,
                        fontSize: 12),
                  ),
                ],
              ),
            ),
          ],
        ),
        pw.SizedBox(height: 14),
        pw.Divider(color: divider),
        pw.SizedBox(height: 10),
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
                  pw.Text(first.clientName ?? 'Sin cliente',
                      style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 10.5)),
                  if (first.clientRif != null && first.clientRif!.isNotEmpty) ...[
                    pw.SizedBox(height: 2),
                    pw.Text('RIF: ${first.clientRif!}',
                        style: const pw.TextStyle(fontSize: 10, color: textGrey)),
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
                          fontWeight: pw.FontWeight.bold, fontSize: 10.5)),
                ],
              ),
            ),
          ],
        ),
        pw.SizedBox(height: 10),
        pw.Row(
          children: [
            pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Text('TIPO DE PAGO',
                    style: pw.TextStyle(
                        fontSize: 9,
                        fontWeight: pw.FontWeight.bold,
                        color: textGrey)),
                pw.SizedBox(height: 3),
                pw.Text(
                  isCredit
                      ? 'Crédito${creditDays != null ? ' — $creditDays días' : ''}'
                      : 'Contado',
                  style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 10.5),
                ),
              ],
            ),
          ],
        ),
        pw.SizedBox(height: 14),
        pw.Table(
          border: pw.TableBorder.all(color: divider, width: 0.5),
          columnWidths: const {
            0: pw.FixedColumnWidth(55),
            1: pw.FlexColumnWidth(6.0),
            2: pw.FixedColumnWidth(60),
            3: pw.FixedColumnWidth(58),
            4: pw.FixedColumnWidth(62),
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
            ...items.asMap().entries.map((entry) {
              final i = entry.key;
              final item = entry.value;
              final subtotal = (item.unitPrice ?? 0) * item.quantityChange.abs();
              final disc = _parseDiscount(item);
              final bg = i.isOdd ? PdfColors.white : PdfColors.white;
              return pw.TableRow(
                decoration: pw.BoxDecoration(color: bg),
                children: [
                  _pdfCell(item.productSku ?? ''),
                  // Producto + descuento %
                  pw.Padding(
                    padding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                    child: pw.Column(
                      crossAxisAlignment: pw.CrossAxisAlignment.start,
                      children: [
                        pw.Text(_displayName(item),
                            style: pw.TextStyle(fontSize: 8, fontWeight: pw.FontWeight.bold)),
                        if (disc != null)
                          pw.Text('${disc.discPct.toStringAsFixed(0)}% desc.',
                              style: const pw.TextStyle(fontSize: 7, color: PdfColor.fromInt(0xFFD32F2F))),
                      ],
                    ),
                  ),
                  _pdfCell(_dispQty(item), align: pw.TextAlign.center),
                  // Precio: tachado si hay descuento
                  pw.Padding(
                    padding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                    child: pw.Column(
                      crossAxisAlignment: pw.CrossAxisAlignment.end,
                      children: [
                        if (disc != null)
                          pw.Text((fmt4 ?? fmt)(disc.origPrice),
                              textAlign: pw.TextAlign.right,
                              style: pw.TextStyle(
                                fontSize: 7,
                                color: textGrey,
                                decoration: pw.TextDecoration.lineThrough,
                              )),
                        pw.Text(item.unitPrice != null ? (fmt4 ?? fmt)(item.unitPrice! * _boxOf(item)) : '—',
                            textAlign: pw.TextAlign.right,
                            style: const pw.TextStyle(fontSize: 8.5)),
                      ],
                    ),
                  ),
                  _pdfCell(fmt(subtotal), bold: true, align: pw.TextAlign.right),
                ],
              );
            }),
          ],
        ),
        pw.SizedBox(height: 16),
        pw.Align(
          alignment: pw.Alignment.centerRight,
          child: pw.Row(
              mainAxisSize: pw.MainAxisSize.min,
              children: [
                pw.Text('TOTAL',
                    style: pw.TextStyle(
                        fontWeight: pw.FontWeight.bold,
                        fontSize: 13)),
                pw.SizedBox(width: 20),
                pw.Text(fmt(_total),
                    style: pw.TextStyle(
                        fontWeight: pw.FontWeight.bold,
                        fontSize: 18)),
              ],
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
    ];
  }

  pw.Widget _pdfHeader(String text,
      {pw.TextAlign align = pw.TextAlign.left}) {
    return pw.Padding(
      padding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 5),
      child: pw.Text(text,
          textAlign: align,
          style: pw.TextStyle(
              fontSize: 8,
              fontWeight: pw.FontWeight.bold,
              color: const PdfColor.fromInt(0xFF00796B))),
    );
  }

  pw.Widget _pdfCell(String text,
      {pw.TextAlign align = pw.TextAlign.left, bool bold = false}) {
    return pw.Padding(
      padding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      child: pw.Text(text,
          textAlign: align,
          style: pw.TextStyle(
              fontSize: 8.5,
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
