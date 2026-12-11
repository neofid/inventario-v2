import 'package:inventario/utils/pdf_doc.dart';
import '../utils/document_email.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:provider/provider.dart';
import '../models/stock_movement_detail.dart';
import '../providers/currency_provider.dart';
import '../utils/format_utils.dart';
import '../utils/sku_label.dart';

class PurchaseInvoiceScreen extends StatelessWidget {
  final List<StockMovementDetail> items;

  const PurchaseInvoiceScreen({super.key, required this.items});

  double get _total => items.fold(
      0, (sum, m) => sum + (m.unitPrice ?? 0) * m.quantityChange.abs());

  // Extrae de notes ("...|mode:caja|box:12" o "...|mode:unidad") el sufijo
  // a mostrar junto al nombre del producto, ej. " CAJA X12" o " X UNIDAD".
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

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final first = items.first;
    final invoiceDate = DateFormat('dd/MM/yyyy').format(first.timestamp);
    final invoiceTime = DateFormat('hh:mm a', 'es').format(first.timestamp);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Factura de Compra'),
        actions: [
          Tooltip(
            message: 'Enviar por correo',
            child: IconButton(onPressed: () => _emailPdf(context), icon: const Icon(Icons.mail_outline_rounded)),
          ),
          Tooltip(
            message: 'Imprimir',
            child: IconButton(onPressed: () => _printPdf(context), icon: const Icon(Icons.print_rounded)),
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
            child: _buildInvoiceCard(
              context,
              colorScheme,
              first,
              invoiceDate,
              invoiceTime,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildInvoiceCard(
    BuildContext context,
    ColorScheme colorScheme,
    StockMovementDetail first,
    String invoiceDate,
    String invoiceTime,
  ) {
    final cp = Provider.of<CurrencyProvider>(context, listen: false);
    final headerTitle = cp.companyName.isNotEmpty
        ? cp.companyName.toUpperCase()
        : 'SISTEMA DE INVENTARIO';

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
                if (cp.companyLogoUrl == null)
                Container(
                  width: cp.companyLogoUrl != null ? 170 : 56,
                  height: 56,
                  padding: cp.companyLogoUrl == null
                      ? const EdgeInsets.all(12)
                      : EdgeInsets.zero,
                  decoration: BoxDecoration(
                    color: cp.companyLogoUrl != null ? Colors.transparent : colorScheme.primaryContainer,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: cp.companyLogoUrl != null
                      ? ClipRRect(
                          borderRadius: BorderRadius.circular(14),
                          child: Image.network(
                            cp.companyLogoUrl!,
                            fit: BoxFit.contain,
                            errorBuilder: (_, __, ___) => Icon(
                                Icons.inventory_2_rounded,
                                color: colorScheme.primary, size: 32),
                          ),
                        )
                      : Icon(Icons.inventory_2_rounded,
                          color: colorScheme.primary, size: 32),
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
                          color: colorScheme.primary,
                          letterSpacing: 1.2,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Comprobante de Compra',
                        style: TextStyle(
                          fontSize: 13,
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                // Badge de factura
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  decoration: BoxDecoration(
                    color: colorScheme.primary,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        first.invoiceNumber != null
                            ? 'FACTURA N° ${first.invoiceNumber}'
                            : 'SIN N° FACTURA',
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w800,
                          fontSize: 13,
                          letterSpacing: 0.5,
                        ),
                      ),
                      Text(
                        invoiceDate,
                        style: const TextStyle(
                            color: Colors.white70, fontSize: 11),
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

            // ── Datos de la compra ───────────────────────────
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: _infoBlock(
                    colorScheme,
                    'PROVEEDOR',
                    first.supplierName ?? 'Sin proveedor',
                    Icons.local_shipping_outlined,
                    subtitle: first.supplierRif,
                  ),
                ),
                const SizedBox(width: 24),
                Expanded(
                  child: _infoBlock(
                    colorScheme,
                    'FECHA Y HORA',
                    '$invoiceDate  $invoiceTime',
                    Icons.calendar_today_outlined,
                  ),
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
                  // Cabecera de tabla
                  Container(
                    decoration: BoxDecoration(
                      color: colorScheme.primaryContainer.withAlpha(180),
                      borderRadius: const BorderRadius.vertical(
                          top: Radius.circular(11)),
                    ),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 16, vertical: 12),
                    child: Row(
                      children: [
                        Expanded(
                          flex: 4,
                          child: Text('PRODUCTO',
                              style: _headerStyle(colorScheme)),
                        ),
                        Expanded(
                          flex: 2,
                          child: Text('CANT.',
                              textAlign: TextAlign.center,
                              style: _headerStyle(colorScheme)),
                        ),
                        Expanded(
                          flex: 3,
                          child: Text('P. UNIT.',
                              textAlign: TextAlign.right,
                              style: _headerStyle(colorScheme)),
                        ),
                        Expanded(
                          flex: 4,
                          child: Text('SUBTOTAL',
                              textAlign: TextAlign.right,
                              style: _headerStyle(colorScheme).copyWith(fontSize: 9, letterSpacing: 0)),
                        ),
                      ],
                    ),
                  ),
                  // Filas
                  ...items.asMap().entries.map((entry) {
                    final i = entry.key;
                    final item = entry.value;
                    final subtotal =
                        (item.unitPrice ?? 0) * item.quantityChange.abs();
                    final isLast = i == items.length - 1;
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
                          Expanded(
                            flex: 4,
                            child: Text(
                              '${skuName(item.productSku, item.productName)}${_modeSuffix(item)}',
                              style: const TextStyle(
                                  fontWeight: FontWeight.w600, fontSize: 13),
                            ),
                          ),
                          Expanded(
                            flex: 2,
                            child: Text(
                              fmtQty(item.quantityChange.abs()),
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                  fontSize: 13,
                                  color: colorScheme.onSurfaceVariant),
                            ),
                          ),
                          Expanded(
                            flex: 3,
                            child: Align(
                              alignment: Alignment.centerRight,
                              child: item.unitPrice != null
                                  ? Text(
                                      Provider.of<CurrencyProvider>(context, listen: true).formatFixed(item.unitPrice!, decimals: 2),
                                      style: TextStyle(
                                          fontSize: 13,
                                          color: colorScheme.onSurfaceVariant),
                                    )
                                  : Text('—',
                                      style: TextStyle(
                                          fontSize: 13,
                                          color: colorScheme.onSurfaceVariant)),
                            ),
                          ),
                          Expanded(
                            flex: 4,
                            child: Align(
                              alignment: Alignment.centerRight,
                              child: Text(
                                Provider.of<CurrencyProvider>(context, listen: true).formatFixed(subtotal, decimals: 2),
                                style: const TextStyle(
                                    fontWeight: FontWeight.w700, fontSize: 13),
                              ),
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
                  color: colorScheme.primary,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text(
                      'TOTAL',
                      style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w700,
                        fontSize: 14,
                        letterSpacing: 1,
                      ),
                    ),
                    const SizedBox(width: 20),
                    Text(
                      Provider.of<CurrencyProvider>(context, listen: true).formatFixed(_total, decimals: 2),
                      style: const TextStyle(
                        color: Colors.white,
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

            // ── Pie de página ────────────────────────────────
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
              Icon(Icons.fingerprint, size: 12, color: cs.primary),
              const SizedBox(width: 4),
              Text(subtitle,
                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
            ],
          ),
        ],
      ],
    );
  }

  TextStyle _headerStyle(ColorScheme cs) => TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.w800,
        color: cs.primary,
        letterSpacing: 0.6,
      );

  // ── Generación y envío del PDF ───────────────────────────

  Future<pw.Document> _buildPdfDoc(BuildContext context) async {
    final first = items.first;
    final invoiceDate = DateFormat('dd/MM/yyyy').format(first.timestamp);
    final invoiceTime = DateFormat('hh:mm a', 'es').format(first.timestamp);
    final cp = Provider.of<CurrencyProvider>(context, listen: false);
    String fmt(double v) => cp.formatFixed(v, decimals: 2);
    final companyName = cp.companyName.isNotEmpty ? cp.companyName.toUpperCase() : 'SISTEMA DE INVENTARIO';

    pw.ImageProvider? logoImage;
    if (cp.companyLogoUrl != null) {
      try {
        logoImage = await networkImage(cp.companyLogoUrl!);
      } catch (_) {}
    }

    final pdf = newPdfDoc();
    pdf.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.letter,
        margin: const pw.EdgeInsets.all(40),
        build: (pw.Context ctx) =>
            _buildPdfPage(first, invoiceDate, invoiceTime, fmt, companyName, logoImage,
                phone: cp.showPhone ? cp.companyPhone : '',
                email: cp.showEmail ? cp.companyEmail : '',
                address: cp.showAddress ? cp.companyAddress : ''),
      ),
    );
    return pdf;
  }

  Future<void> _printPdf(BuildContext context) async {
    final doc = await _buildPdfDoc(context);
    await Printing.layoutPdf(onLayout: (_) => doc.save());
  }

  /// Envía el comprobante de compra en PDF por correo (se escribe el correo; también el propio).
  Future<void> _emailPdf(BuildContext context) {
    final bytes = _buildPdfDoc(context).then((d) => d.save())..ignore();
    return showEmailPdf(context, docTitle: 'Comprobante de compra', pdf: bytes, filename: 'compra.pdf');
  }

  pw.Widget _buildPdfPage(
    StockMovementDetail first,
    String invoiceDate,
    String invoiceTime,
    String Function(double) fmt,
    String companyName,
    pw.ImageProvider? logoImage, {
    String phone = '',
    String email = '',
    String address = '',
  }) {
    const primary = PdfColor.fromInt(0xFF1565C0);
    const primaryLight = PdfColor.fromInt(0xFFE3F2FD);
    const textGrey = PdfColor.fromInt(0xFF757575);
    const divider = PdfColor.fromInt(0xFFE0E0E0);

    final contactParts = [
      if (phone.isNotEmpty) phone,
      if (email.isNotEmpty) email,
      if (address.isNotEmpty) address,
    ];

    return pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        // ── Encabezado ──────────────────────────────────────
        pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          children: [
            pw.Row(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    if (logoImage != null) ...[
                      pw.Image(logoImage, width: 190, height: 62, fit: pw.BoxFit.contain, alignment: pw.Alignment.centerLeft),
                      pw.SizedBox(height: 4),
                    ],
                    if (logoImage == null)
                    pw.Text(
                      companyName,
                      style: pw.TextStyle(
                        fontSize: 20,
                        fontWeight: pw.FontWeight.bold,
                        color: primary,
                      ),
                    ),
                    pw.SizedBox(height: 4),
                    pw.Text(
                      'Comprobante de Compra',
                      style: const pw.TextStyle(fontSize: 12, color: textGrey),
                    ),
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
              padding: const pw.EdgeInsets.symmetric(
                  horizontal: 16, vertical: 10),
              decoration: pw.BoxDecoration(
                color: primary,
                borderRadius: pw.BorderRadius.circular(8),
              ),
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.end,
                children: [
                  pw.Text(
                    first.invoiceNumber != null
                        ? 'FACTURA N° ${first.invoiceNumber}'
                        : 'SIN N° FACTURA',
                    style: pw.TextStyle(
                      color: PdfColors.white,
                      fontWeight: pw.FontWeight.bold,
                      fontSize: 12,
                    ),
                  ),
                  pw.SizedBox(height: 2),
                  pw.Text(
                    invoiceDate,
                    style: pw.TextStyle(
                        color: PdfColors.white.shade(0.7), fontSize: 10),
                  ),
                ],
              ),
            ),
          ],
        ),

        pw.SizedBox(height: 20),
        pw.Divider(color: divider),
        pw.SizedBox(height: 14),

        // ── Datos de la compra ───────────────────────────────
        pw.Row(
          children: [
            pw.Expanded(
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Text('PROVEEDOR',
                      style: pw.TextStyle(
                          fontSize: 9,
                          fontWeight: pw.FontWeight.bold,
                          color: textGrey)),
                  pw.SizedBox(height: 3),
                  pw.Text(first.supplierName ?? 'Sin proveedor',
                      style: pw.TextStyle(
                          fontWeight: pw.FontWeight.bold, fontSize: 13)),
                  if (first.supplierRif != null && first.supplierRif!.isNotEmpty) ...[
                    pw.SizedBox(height: 2),
                    pw.Text(first.supplierRif!,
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
                  pw.Text('$invoiceDate  $invoiceTime',
                      style: pw.TextStyle(
                          fontWeight: pw.FontWeight.bold, fontSize: 13)),
                ],
              ),
            ),
          ],
        ),

        pw.SizedBox(height: 24),

        // ── Tabla de productos ────────────────────────────────
        pw.Table(
          border: pw.TableBorder.all(color: divider, width: 0.5),
          columnWidths: const {
            0: pw.FlexColumnWidth(4),
            1: pw.FlexColumnWidth(2),
            2: pw.FlexColumnWidth(3),
            3: pw.FlexColumnWidth(4),
          },
          children: [
            // Cabecera
            pw.TableRow(
              decoration: const pw.BoxDecoration(color: primaryLight),
              children: [
                _pdfTableHeader('PRODUCTO'),
                _pdfTableHeader('CANTIDAD', align: pw.TextAlign.center),
                _pdfTableHeader('P. UNIT.', align: pw.TextAlign.right),
                _pdfTableHeader('SUBTOTAL', align: pw.TextAlign.right),
              ],
            ),
            // Filas de productos
            ...items.asMap().entries.map((entry) {
              final i = entry.key;
              final item = entry.value;
              final subtotal =
                  (item.unitPrice ?? 0) * item.quantityChange.abs();
              final bg = i.isOdd
                  ? const PdfColor.fromInt(0xFFF5F5F5)
                  : PdfColors.white;
              return pw.TableRow(
                decoration: pw.BoxDecoration(color: bg),
                children: [
                  _pdfTableCell('${skuName(item.productSku, item.productName)}${_modeSuffix(item)}'),
                  _pdfTableCell(fmtQty(item.quantityChange.abs()),
                      align: pw.TextAlign.center),
                  _pdfTableCell(
                      item.unitPrice != null
                          ? fmt(item.unitPrice!)
                          : '—',
                      align: pw.TextAlign.right),
                  _pdfTableCell(fmt(subtotal),
                      bold: true, align: pw.TextAlign.right),
                ],
              );
            }),
          ],
        ),

        pw.SizedBox(height: 16),

        // ── Total ─────────────────────────────────────────────
        pw.Align(
          alignment: pw.Alignment.centerRight,
          child: pw.Container(
            padding:
                const pw.EdgeInsets.symmetric(horizontal: 24, vertical: 12),
            decoration: pw.BoxDecoration(
              color: primary,
              borderRadius: pw.BorderRadius.circular(8),
            ),
            child: pw.Row(
              mainAxisSize: pw.MainAxisSize.min,
              children: [
                pw.Text('TOTAL',
                    style: pw.TextStyle(
                        color: PdfColors.white,
                        fontWeight: pw.FontWeight.bold,
                        fontSize: 13)),
                pw.SizedBox(width: 20),
                pw.Text(fmt(_total),
                    style: pw.TextStyle(
                        color: PdfColors.white,
                        fontWeight: pw.FontWeight.bold,
                        fontSize: 18)),
              ],
            ),
          ),
        ),

        pw.SizedBox(height: 30),
        pw.Divider(color: divider),
        pw.SizedBox(height: 8),

        // ── Pie de página ──────────────────────────────────────
        pw.Center(
          child: pw.Text(
            'Documento generado el ${DateFormat('dd/MM/yyyy hh:mm a', 'es').format(DateTime.now())}',
            style: const pw.TextStyle(fontSize: 9, color: textGrey),
          ),
        ),
      ],
    );
  }

  pw.Widget _pdfTableHeader(String text,
      {pw.TextAlign align = pw.TextAlign.left}) {
    return pw.Padding(
      padding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 7),
      child: pw.Text(
        text,
        textAlign: align,
        style: pw.TextStyle(
          fontSize: 9,
          fontWeight: pw.FontWeight.bold,
          color: const PdfColor.fromInt(0xFF1565C0),
        ),
      ),
    );
  }

  pw.Widget _pdfTableCell(String text,
      {pw.TextAlign align = pw.TextAlign.left, bool bold = false}) {
    return pw.Padding(
      padding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      child: pw.Text(
        text,
        textAlign: align,
        style: pw.TextStyle(
          fontSize: 10,
          fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
        ),
      ),
    );
  }
}
