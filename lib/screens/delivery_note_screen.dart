import 'package:inventario/utils/pdf_doc.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:provider/provider.dart';
import '../models/stock_movement_detail.dart';
import '../providers/currency_provider.dart';
import '../widgets/price_text.dart';
import '../utils/sku_label.dart';


class DeliveryNoteScreen extends StatelessWidget {
  final StockMovementDetail movement;

  const DeliveryNoteScreen({super.key, required this.movement});

  Future<void> _generateAndSharePdf(BuildContext context, String formattedDate, int quantity, double total, String Function(double) fmt, {String? companyName, String? logoUrl}) async {
    // Cargar logo si existe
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
        build: (ctx) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            // Header
            pw.Center(
              child: pw.Column(
                children: [
                  if (logoImage != null) ...[
                    pw.Image(logoImage, width: 200, height: 72, fit: pw.BoxFit.contain),
                    pw.SizedBox(height: 8),
                  ],
                  if (logoImage == null && companyName != null && companyName.isNotEmpty) ...[
                    pw.Text(companyName,
                        style: pw.TextStyle(
                            fontSize: 16, fontWeight: pw.FontWeight.bold)),
                    pw.SizedBox(height: 6),
                  ],
                  pw.Text('NOTA DE ENTREGA',
                      style: pw.TextStyle(
                          fontSize: 22, fontWeight: pw.FontWeight.bold)),
                  pw.SizedBox(height: 6),
                  pw.Text(formattedDate,
                      style: const pw.TextStyle(
                          fontSize: 12, color: PdfColors.grey700)),
                ],
              ),
            ),
            pw.SizedBox(height: 24),
            pw.Divider(thickness: 1.5),
            pw.SizedBox(height: 20),

            // Cliente
            if (movement.clientName != null) ...[
              _buildPdfRow('Cliente:', movement.clientName!),
              pw.SizedBox(height: 12),
              pw.Divider(color: PdfColors.grey300),
              pw.SizedBox(height: 12),
            ],

            // Producto
            _buildPdfRow('Producto:', skuName(movement.productSku, movement.productName)),
            pw.SizedBox(height: 10),
            _buildPdfRow('Cantidad:', '$quantity unidades'),
            pw.SizedBox(height: 10),
            if (movement.unitPrice != null) ...[
              _buildPdfRow('Precio Unitario:',
                  fmt(movement.unitPrice!)),
              pw.SizedBox(height: 10),
            ],

            pw.SizedBox(height: 12),
            pw.Divider(thickness: 1.5),
            pw.SizedBox(height: 12),

            // Total
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Text('TOTAL',
                    style: pw.TextStyle(
                        fontSize: 16, fontWeight: pw.FontWeight.bold)),
                pw.Text(fmt(total),
                    style: pw.TextStyle(
                        fontSize: 20, fontWeight: pw.FontWeight.bold)),
              ],
            ),

            // Notas
            if (movement.notes != null && movement.notes!.isNotEmpty) ...[
              pw.SizedBox(height: 20),
              pw.Divider(color: PdfColors.grey300),
              pw.SizedBox(height: 10),
              pw.Text('Notas:',
                  style: pw.TextStyle(
                      fontSize: 11,
                      fontWeight: pw.FontWeight.bold,
                      color: PdfColors.grey700)),
              pw.SizedBox(height: 4),
              pw.Text(movement.notes!,
                  style: const pw.TextStyle(fontSize: 12)),
            ],

            pw.Spacer(),
          ],
        ),
      ),
    );

    final pdfBytes = await pdf.save();

    if (!context.mounted) return;

    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => Scaffold(
          appBar: AppBar(
            title: const Text('Vista Previa PDF'),
            actions: [
              IconButton(
                icon: const Icon(Icons.share_rounded),
                tooltip: 'Compartir',
                onPressed: () => Printing.sharePdf(
                  bytes: pdfBytes,
                  filename: 'nota_entrega_${movement.productName.replaceAll(' ', '_')}.pdf',
                ),
              ),
            ],
          ),
          body: PdfPreview(
            build: (_) => pdfBytes,
            canChangeOrientation: false,
            canChangePageFormat: false,
            allowPrinting: true,
            allowSharing: true,
            pdfFileName: 'nota_entrega_${movement.productName.replaceAll(' ', '_')}.pdf',
          ),
        ),
      ),
    );
  }

  pw.Widget _buildPdfRow(String label, String value) {
    return pw.Row(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.SizedBox(
          width: 120,
          child: pw.Text(label,
              style: pw.TextStyle(
                  fontSize: 12,
                  fontWeight: pw.FontWeight.bold,
                  color: PdfColors.grey700)),
        ),
        pw.Expanded(
          child: pw.Text(value, style: const pw.TextStyle(fontSize: 13)),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final cp = Provider.of<CurrencyProvider>(context, listen: true);
    final formattedDate =
        DateFormat('dd/MM/yyyy hh:mm a', 'es').format(movement.timestamp);
    final quantity = movement.quantityChange.abs();
    final total = (movement.unitPrice ?? 0) * quantity;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Nota de Entrega'),
        actions: [
          IconButton(
            icon: const Icon(Icons.picture_as_pdf_rounded),
            onPressed: () => _generateAndSharePdf(
              context, formattedDate, quantity, total, cp.format,
              companyName: cp.companyName.isNotEmpty ? cp.companyName : null,
              logoUrl: cp.companyLogoUrl,
            ),
            tooltip: 'Generar PDF',
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 800),
            child: Column(
          children: [
            // Nota principal
            Container(
              width: double.infinity,
              decoration: BoxDecoration(
                color: Theme.of(context).cardTheme.color ?? Colors.white,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                    color: colorScheme.outlineVariant.withAlpha(80)),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withAlpha(8),
                    blurRadius: 12,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: Column(
                children: [
                  // Header de la nota
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(20),
                    decoration: BoxDecoration(
                      color: colorScheme.primary.withAlpha(10),
                      borderRadius: const BorderRadius.only(
                        topLeft: Radius.circular(20),
                        topRight: Radius.circular(20),
                      ),
                    ),
                    child: Column(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: colorScheme.primaryContainer,
                            shape: BoxShape.circle,
                          ),
                          child: Icon(Icons.receipt_long_rounded,
                              color: colorScheme.primary, size: 28),
                        ),
                        const SizedBox(height: 12),
                        Text(
                          'NOTA DE ENTREGA',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 1.5,
                            color: colorScheme.primary,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          formattedDate,
                          style: TextStyle(
                            color: colorScheme.onSurfaceVariant,
                            fontSize: 13,
                          ),
                        ),
                      ],
                    ),
                  ),

                  // Cuerpo de la nota
                  Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (movement.clientName != null) ...[
                          _buildInfoRow(
                            context,
                            icon: Icons.person_outline_rounded,
                            label: 'Cliente',
                            value: movement.clientName!,
                          ),
                          const SizedBox(height: 16),
                          Divider(color: colorScheme.outlineVariant.withAlpha(60)),
                          const SizedBox(height: 16),
                        ],

                        // Producto
                        _buildInfoRow(
                          context,
                          icon: Icons.inventory_2_outlined,
                          label: 'Producto',
                          value: skuName(movement.productSku, movement.productName),
                        ),
                        const SizedBox(height: 12),
                        _buildInfoRow(
                          context,
                          icon: Icons.numbers_rounded,
                          label: 'Cantidad',
                          value: '$quantity unidades',
                        ),
                        if (movement.unitPrice != null) ...[
                          const SizedBox(height: 12),
                          _buildInfoRow(
                            context,
                            icon: Icons.payments_outlined,
                            label: 'Precio Unitario',
                            value: cp.format(movement.unitPrice!),
                            isPrice: true,
                          ),
                        ],

                        const SizedBox(height: 16),
                        Divider(color: colorScheme.outlineVariant.withAlpha(60)),
                        const SizedBox(height: 16),

                        // Total
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              'TOTAL',
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ),
                            PriceText(
                              formatted: cp.format(total),
                              style: TextStyle(
                                fontSize: 24,
                                fontWeight: FontWeight.w800,
                                color: colorScheme.primary,
                              ),
                            ),
                          ],
                        ),

                        if (movement.notes != null &&
                            movement.notes!.isNotEmpty) ...[
                          const SizedBox(height: 16),
                          Divider(
                              color: colorScheme.outlineVariant.withAlpha(60)),
                          const SizedBox(height: 12),
                          Text(
                            'Notas',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            movement.notes!,
                            style: TextStyle(
                              color: colorScheme.onSurface,
                              fontStyle: FontStyle.italic,
                            ),
                          ),
                        ],

                        const SizedBox(height: 32),
                      ],
                    ),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 20),

            // Botón generar PDF
            SizedBox(
              width: double.infinity,
              height: 52,
              child: ElevatedButton.icon(
                onPressed: () => _generateAndSharePdf(
                  context, formattedDate, quantity, total, cp.format,
                  companyName: cp.companyName.isNotEmpty ? cp.companyName : null,
                  logoUrl: cp.companyLogoUrl,
                ),
                icon: const Icon(Icons.picture_as_pdf_rounded),
                label: const Text('Generar PDF'),
              ),
            ),
          ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildInfoRow(
    BuildContext context, {
    required IconData icon,
    required String label,
    required String value,
    bool isPrice = false,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: colorScheme.primaryContainer.withAlpha(80),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Icon(icon, size: 18, color: colorScheme.primary),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 2),
              isPrice
                  ? PriceText(
                      formatted: value,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    )
                  : Text(
                      value,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
            ],
          ),
        ),
      ],
    );
  }
}
