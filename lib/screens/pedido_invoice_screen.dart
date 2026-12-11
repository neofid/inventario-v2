import 'package:inventario/utils/pdf_doc.dart';
import '../models/pedido_status_colors.dart';
import '../widgets/client_favor.dart';
import '../utils/document_email.dart';
import 'dart:io' show File;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../models/role_ruta.dart' show fmtKg;
import '../utils/whatsapp_pdf.dart';
import '../services/supabase_service.dart';
import '../services/role_session.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:path_provider/path_provider.dart';
import 'package:printing/printing.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/pedido.dart';
import '../providers/currency_provider.dart';
import '../widgets/price_text.dart';

final _fmt = NumberFormat('#,##0.0000', 'es');

class PedidoInvoiceScreen extends StatelessWidget {
  final Pedido pedido;
  /// true: el documento se llama "Orden de pedido" (lo que recibe el vendedor mientras el pedido no se ha entregado).
  final bool orderLabel;
  const PedidoInvoiceScreen({super.key, required this.pedido, this.orderLabel = false});

  String get _word => orderLabel ? 'ORDEN DE PEDIDO' : 'PEDIDO';
  String get _title => orderLabel ? 'Orden de pedido' : 'Pedido';
  String get _file => orderLabel ? 'Orden_de_pedido' : 'Pedido';

  @override
  Widget build(BuildContext context) {
    final cs  = Theme.of(context).colorScheme;
    final cp  = context.watch<CurrencyProvider>();
    final num = pedido.id.toString().padLeft(4, '0');

    return Scaffold(
      appBar: AppBar(
        title: Text('$_title #$num'),
        actions: [
          Tooltip(
            message: 'Enviar por WhatsApp',
            child: IconButton(
              onPressed: () => _shareWhatsApp(context, cp),
              icon: SvgPicture.string(_kWhatsAppSvg, width: 22, height: 22),
              style: IconButton.styleFrom(foregroundColor: const Color(0xFF25D366)),
            ),
          ),
          Tooltip(
            message: 'Descargar PDF',
            child: IconButton(
              onPressed: () => _downloadPdf(context, cp),
              icon: const Icon(Icons.download_rounded),
              style: IconButton.styleFrom(foregroundColor: cs.tertiary),
            ),
          ),
          Tooltip(
            message: 'Enviar por correo',
            child: IconButton(
              onPressed: () => _emailPdf(context, cp),
              icon: const Icon(Icons.mail_outline_rounded),
              style: IconButton.styleFrom(foregroundColor: cs.tertiary),
            ),
          ),
          Tooltip(
            message: 'Imprimir',
            child: IconButton(
              onPressed: () => _printPdf(context, cp),
              icon: const Icon(Icons.print_rounded),
              style: IconButton.styleFrom(foregroundColor: cs.tertiary),
            ),
          ),
          const SizedBox(width: 8),
        ],
      ),
      backgroundColor: cs.surfaceContainerLow,
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 900), // ancho de una hoja carta (8,5 in) y con aire para las columnas
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: _buildCard(context, cs, cp),
          ),
        ),
      ),
    );
  }

  Widget _buildCard(BuildContext context, ColorScheme cs, CurrencyProvider cp) {
    // en pantalla ancha el precio va en columnas; en el teléfono, en una línea bajo el producto
    final priceCols = _showPrices && MediaQuery.of(context).size.width >= 520;
    final num      = pedido.id.toString().padLeft(4, '0');
    final dateStr  = DateFormat('dd/MM/yyyy').format(pedido.createdAt);
    final timeStr  = DateFormat('hh:mm a', 'es').format(pedido.createdAt);
    final statusLabels = {
      'nuevo':          'Nuevo',
      'aprobado':       'Aprobado',
      'preparando':     'Preparando',
      'preparado':      'Preparado',
      'listo_despacho': 'Facturado',
      'en_ruta':        'En ruta',
      'entregado':      'Entregado',
      'cancelado':      'Cancelado',
    };
    final statusColors = kPedidoStatusColors;
    final statusColor = statusColors[pedido.status] ?? cs.primary;

    return Card(
      elevation: 4,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Encabezado empresa
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        cp.companyName.isNotEmpty ? cp.companyName : 'Diservenca',
                        style: TextStyle(fontSize: 22, fontWeight: FontWeight.w900, color: cs.primary, letterSpacing: 0.5),
                      ),
                      if (cp.companyRif.isNotEmpty)
                        Text('RIF: ${cp.companyRif}', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                    ],
                  ),
                ),
                // Badge número de pedido
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  decoration: BoxDecoration(color: cs.primary, borderRadius: BorderRadius.circular(10)),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(_word, style: const TextStyle(color: Colors.white70,
                          fontWeight: FontWeight.w600, fontSize: 10, letterSpacing: 0.5)),
                      Text('N° $num', style: const TextStyle(color: Colors.white,
                          fontWeight: FontWeight.w900, fontSize: 15)),
                    ],
                  ),
                ),
              ],
            ),

            // Contacto empresa
            if (cp.showPhone && cp.companyPhone.isNotEmpty ||
                cp.showEmail && cp.companyEmail.isNotEmpty ||
                cp.showAddress && cp.companyAddress.isNotEmpty) ...[
              const SizedBox(height: 8),
              Wrap(spacing: 16, runSpacing: 2, children: [
                if (cp.showPhone && cp.companyPhone.isNotEmpty)
                  _chip(cs, Icons.phone_outlined, cp.companyPhone),
                if (cp.showEmail && cp.companyEmail.isNotEmpty)
                  _chip(cs, Icons.email_outlined, cp.companyEmail),
                if (cp.showAddress && cp.companyAddress.isNotEmpty)
                  _chip(cs, Icons.location_on_outlined, cp.companyAddress),
              ]),
            ],

            const SizedBox(height: 20),
            Divider(color: cs.outlineVariant),
            const SizedBox(height: 16),

            // Status + fecha
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: BoxDecoration(
                    color: statusColor.withOpacity(0.12),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: statusColor.withOpacity(0.4)),
                  ),
                  child: Text(statusLabels[pedido.status] ?? pedido.status,
                      style: TextStyle(color: statusColor, fontWeight: FontWeight.bold, fontSize: 12)),
                ),
                const Spacer(),
                Text('$dateStr  $timeStr',
                    style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
              ],
            ),
            if (pedido.preparedText != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Row(children: [
                  Icon(Icons.inventory_2_outlined, size: 15, color: cs.onSurfaceVariant),
                  const SizedBox(width: 6),
                  Expanded(child: Text(pedido.preparedText!, style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant, fontWeight: FontWeight.w600))),
                ]),
              ),

            const SizedBox(height: 16),

            // Datos del cliente
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (pedido.clientName != null)
                  Expanded(child: _infoBlock(cs, 'CLIENTE', pedido.clientName!,
                      Icons.person_outline_rounded, subtitle: pedido.clientRif)),
                if (pedido.clientPhone != null || pedido.clientEmail != null || (pedido.sellerName ?? '').isNotEmpty)
                  Expanded(child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (pedido.clientPhone != null)
                        _infoBlock(cs, 'TELÉFONO', pedido.clientPhone!, Icons.phone_outlined),
                      if ((pedido.sellerName ?? '').isNotEmpty) ...[
                        if (pedido.clientPhone != null) const SizedBox(height: 8),
                        _infoBlock(cs, 'VENDEDOR', pedido.sellerName!, Icons.badge_outlined),
                      ],
                      if (pedido.clientEmail != null) ...[
                        const SizedBox(height: 8),
                        _infoBlock(cs, 'CORREO', pedido.clientEmail!, Icons.email_outlined),
                      ],
                    ],
                  )),
              ],
            ),

            if ((pedido.clientDeliveryAddress ?? '').trim().isNotEmpty) ...[
              const SizedBox(height: 10),
              _infoBlock(cs, 'DIRECCIÓN DE DESPACHO', pedido.clientDeliveryAddress!.trim(), Icons.local_shipping_outlined),
            ] else if ((pedido.clientAddress ?? '').trim().isNotEmpty) ...[
              const SizedBox(height: 10),
              _infoBlock(cs, 'DIRECCIÓN', pedido.clientAddress!.trim(), Icons.location_on_outlined),
            ],


            const SizedBox(height: 20),

            // Tabla de productos
            Container(
              decoration: BoxDecoration(
                border: Border.all(color: cs.outlineVariant),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Column(
                children: [
                  // Header
                  Container(
                    decoration: BoxDecoration(
                      color: cs.primaryContainer.withAlpha(180),
                      borderRadius: const BorderRadius.vertical(top: Radius.circular(11)),
                    ),
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                    child: Row(
                      children: [
                        SizedBox(width: 84, child: Text('CÓDIGO', style: _headerStyle(cs))),
                        Expanded(child: Text('PRODUCTO', style: _headerStyle(cs))),
                        SizedBox(width: 82, child: Text('CANT. PED.', textAlign: TextAlign.center, style: _headerStyle(cs))),
                        if (pedido.showDispatched)
                          SizedBox(width: 96, child: Text('DESPACH.', textAlign: TextAlign.center, style: _headerStyle(cs))),
                        if (pedido.hideAmounts)
                          SizedBox(width: 100, child: Text('CANT. DESP.', textAlign: TextAlign.center, style: _headerStyle(cs))),
                        if (priceCols) SizedBox(width: 100, child: Text('PRECIO', textAlign: TextAlign.right, style: _headerStyle(cs))),
                        if (priceCols) SizedBox(width: 112, child: Text('SUBTOTAL', textAlign: TextAlign.right, style: _headerStyle(cs))),
                      ],
                    ),
                  ),
                  ...pedido.items.asMap().entries.map((e) {
                    final i = e.key;
                    final item = e.value;
                    final isLast = i == pedido.items.length - 1;
                    return Container(
                      decoration: BoxDecoration(
                        color: i.isOdd ? cs.surfaceContainerHighest.withAlpha(60) : null,
                        borderRadius: isLast
                            ? const BorderRadius.vertical(bottom: Radius.circular(11))
                            : null,
                        border: !isLast
                            ? Border(bottom: BorderSide(color: cs.outlineVariant.withAlpha(80)))
                            : null,
                      ),
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
                      child: Row(
                        children: [
                          SizedBox(width: 84, child: Text(item.productSku, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12))),
                          Expanded(
                            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Text(item.productName, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12.5)),
                              if (_showPrices && !priceCols)
                                Padding(
                                  padding: const EdgeInsets.only(top: 3),
                                  child: Text(
                                    '${item.quantity} × ${cp.format(item.unitPrice)} = ${cp.format(item.subtotal)}',
                                    style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: cs.primary),
                                  ),
                                ),
                            ]),
                          ),
                          SizedBox(width: 82, child: Text('${item.quantity}',
                              textAlign: TextAlign.center,
                              style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant))),
                          if (pedido.showDispatched)
                            SizedBox(width: 96, child: Text('${pedido.dispatched(item)}',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w800,
                                    color: pedido.dispatched(item) < item.quantity ? const Color(0xFFB45309) : const Color(0xFF047857)))),
                          if (pedido.hideAmounts)
                            Container(width: 70, height: 24, margin: const EdgeInsets.symmetric(horizontal: 15), decoration: BoxDecoration(border: Border(bottom: BorderSide(color: cs.outlineVariant)))),
                          if (priceCols) SizedBox(width: 100, child: Text(cp.format(item.unitPrice), textAlign: TextAlign.right, style: const TextStyle(fontSize: 13))),
                          if (priceCols) SizedBox(width: 112, child: Text(cp.format(item.subtotal), textAlign: TextAlign.right, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800))),
                        ],
                      ),
                    );
                  }),
                ],
              ),
            ),

            const SizedBox(height: 14),

            // Cantidad de productos, unidades y peso del pedido
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(color: cs.surfaceContainerHighest.withAlpha(90), borderRadius: BorderRadius.circular(10)),
              child: Wrap(spacing: 36, runSpacing: 8, children: [
                _stat(cs, 'CANTIDAD DE PRODUCTOS', '${pedido.productCount}'),
                _stat(cs, 'CANTIDAD DE UNIDADES', '${pedido.unitCount}'),
                _stat(cs, 'PESO', pedido.totalWeightKg > 0 ? '${fmtKg(pedido.totalWeightKg)}${pedido.itemsWithoutWeight > 0 ? ' *' : ''}' : '—'),
              ]),
            ),
            if (pedido.itemsWithoutWeight > 0)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text('* Peso parcial: ${pedido.itemsWithoutWeight} producto${pedido.itemsWithoutWeight == 1 ? '' : 's'} sin peso registrado.', style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
              ),

            const SizedBox(height: 16),

            if (_showPrices && pedido.discountAmount > 0)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Align(
                  alignment: Alignment.centerRight,
                  child: Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                    Text('Subtotal: ${cp.format(pedido.itemsSubtotal)}', style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant)),
                    Text('Descuento: -${cp.format(pedido.discountAmount)}',
                        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: Color(0xFFB45309))),
                  ]),
                ),
              ),

            // Total (en todos los estatus se muestra solo el monto total)
            Align(
              alignment: Alignment.centerRight,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
                decoration: BoxDecoration(color: cs.primary, borderRadius: BorderRadius.circular(12)),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text('TOTAL', style: TextStyle(color: Colors.white,
                        fontWeight: FontWeight.w700, fontSize: 14, letterSpacing: 1)),
                    const SizedBox(width: 20),
                    PriceText(formatted: cp.format(pedido.total),
                        style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 22)),
                  ],
                ),
              ),
            ),

            PedidoFavorBanner(pedidoId: pedido.id, margin: const EdgeInsets.only(top: 12)),

            // Bultos armados en Almacén (si ya los tiene)
            FutureBuilder<int>(
              future: _bultosCount(),
              builder: (_, snap) => (snap.data ?? 0) > 0
                  ? Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: Text('BULTOS: ${snap.data}',
                            style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15, color: cs.onSurface)),
                      ),
                    )
                  : const SizedBox.shrink(),
            ),


          ],
        ),
      ),
    );
  }

  // ── Helpers ──

  Widget _chip(ColorScheme cs, IconData icon, String text) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(icon, size: 12, color: cs.onSurfaceVariant),
      const SizedBox(width: 4),
      Text(text, style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
    ],
  );

  Widget _infoBlock(ColorScheme cs, String label, String value, IconData icon, {String? subtitle}) =>
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Icon(icon, size: 13, color: cs.onSurfaceVariant),
            const SizedBox(width: 5),
            Text(label, style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700,
                color: cs.onSurfaceVariant, letterSpacing: 0.8)),
          ]),
          const SizedBox(height: 4),
          Text(value, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
          if (subtitle != null && subtitle.isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(subtitle, style: TextStyle(fontSize: 11, color: cs.primary, fontWeight: FontWeight.w500)),
          ],
        ],
      );

  /// Dato del resumen del pedido: título pequeño arriba y valor debajo.
  Widget _stat(ColorScheme cs, String title, String value) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title, style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, letterSpacing: 0.5, color: cs.onSurfaceVariant)),
        const SizedBox(height: 2),
        Text(value, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
      ]);

  TextStyle _headerStyle(ColorScheme cs) => TextStyle(
    fontSize: 11, fontWeight: FontWeight.w800, color: cs.primary, letterSpacing: 0.6);

  // ── PDF ──

  Future<int> _bultosCount() async {
    if (pedido.id == null) return 0;
    try {
      return (await SupabaseService.getRolePedidoBultos(pedido.id!)).length;
    } catch (_) {
      return 0;
    }
  }

  /// El detalle de precios (unitario y subtotal) lo ven vendedor, oficina y administrador; no Almacén ni Despacho,
  /// y tampoco la hoja de preparación de Almacén (estatus aprobado/preparando/preparado) salvo que sea la orden del vendedor.
  bool get _showPrices => !const {'almacen', 'despachador'}.contains(RoleSession.role) && (!pedido.hideAmounts || orderLabel);

  Future<pw.Document> _buildPdf(CurrencyProvider cp) async {
    final nBultos = await _bultosCount();
    final doc = newPdfDoc();
    // MultiPage: con muchos artículos la tabla no cabe en una hoja y, con una sola página, el generador la descartaba entera (sin tabla, total ni pie)
    doc.addPage(pw.MultiPage(
      pageFormat: PdfPageFormat.letter,
      margin: const pw.EdgeInsets.symmetric(horizontal: 24, vertical: 36),
      build: (_) => _pdfContent(cp, nBultos),
    ));
    return doc;
  }

  /// Arma un solo PDF con el comprobante de cada pedido, uno por página (lo que ve Almacén al imprimir por lotes).
  static Future<pw.Document> buildBatchPdf(List<Pedido> pedidos, CurrencyProvider cp, {bool orderLabel = false}) async {
    final doc = newPdfDoc();
    for (final p in pedidos) {
      final screen = PedidoInvoiceScreen(pedido: p, orderLabel: orderLabel);
      final nBultos = await screen._bultosCount();
      doc.addPage(pw.MultiPage(
        pageFormat: PdfPageFormat.letter,
        margin: const pw.EdgeInsets.symmetric(horizontal: 24, vertical: 36),
        build: (_) => screen._pdfContent(cp, nBultos),
      ));
    }
    return doc;
  }

  List<pw.Widget> _pdfContent(CurrencyProvider cp, int nBultos) {
    final num     = pedido.id.toString().padLeft(4, '0');
    final dateStr = DateFormat('dd/MM/yyyy').format(pedido.createdAt);
    final timeStr = DateFormat('hh:mm a', 'es').format(pedido.createdAt);

    return [
          // Header
          pw.Row(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Expanded(child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Text(cp.companyName.isNotEmpty ? cp.companyName : 'Diservenca',
                      style: pw.TextStyle(fontSize: 20, fontWeight: pw.FontWeight.bold)),
                  if (cp.companyRif.isNotEmpty)
                    pw.Text('RIF: ${cp.companyRif}', style: const pw.TextStyle(fontSize: 10)),
                ],
              )),
              pw.Container(
                padding: const pw.EdgeInsets.all(4),
                // sin fondos de color ni bordes: se imprime y así no se gasta tinta
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.end,
                  children: [
                    pw.Text('$_word N° $num',
                        style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 15)),
                  ],
                ),
              ),
            ],
          ),

          pw.SizedBox(height: 20),
          pw.Divider(),
          pw.SizedBox(height: 12),

          // Cliente
          if (pedido.clientName != null) ...[
            pw.Row(children: [
              pw.Expanded(child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Text('CLIENTE', style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold, color: PdfColors.grey600)),
                  pw.Text(pedido.clientName!, style: pw.TextStyle(fontSize: 13, fontWeight: pw.FontWeight.bold)),
                  if (pedido.clientRif != null) pw.Text('RIF: ${pedido.clientRif}', style: const pw.TextStyle(fontSize: 10)),
                ],
              )),
              pw.Expanded(child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Text('FECHA', style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold, color: PdfColors.grey600)),
                  pw.Text('$dateStr  $timeStr', style: const pw.TextStyle(fontSize: 11)),
                  if ((pedido.sellerName ?? '').isNotEmpty) ...[
                    pw.SizedBox(height: 4),
                    pw.Text('VENDEDOR', style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold, color: PdfColors.grey600)),
                    pw.Text(pedido.sellerName!, style: const pw.TextStyle(fontSize: 11)),
                  ],
                  if (pedido.clientEmail != null)
                    pw.Text(pedido.clientEmail!, style: const pw.TextStyle(fontSize: 10)),
                ],
              )),
            ]),
            if ((pedido.clientDeliveryAddress ?? '').trim().isNotEmpty) ...[
              pw.SizedBox(height: 8),
              pw.Text('DIRECCIÓN DE DESPACHO', style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold, color: PdfColors.grey600)),
              pw.Text(pedido.clientDeliveryAddress!.trim(), style: const pw.TextStyle(fontSize: 10.5)),
            ] else if ((pedido.clientAddress ?? '').trim().isNotEmpty) ...[
              pw.SizedBox(height: 8),
              pw.Text('DIRECCIÓN', style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold, color: PdfColors.grey600)),
              pw.Text(pedido.clientAddress!.trim(), style: const pw.TextStyle(fontSize: 10.5)),
            ],
            if ((pedido.clientPhone ?? '').trim().isNotEmpty) ...[
              pw.SizedBox(height: 8),
              pw.Text('TELÉFONO', style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold, color: PdfColors.grey600)),
              pw.Text(pedido.clientPhone!.trim(), style: const pw.TextStyle(fontSize: 10.5)),
            ],
            pw.SizedBox(height: 16),
          ],

          if (pedido.preparedText != null) ...[
            pw.Text(pedido.preparedText!, style: const pw.TextStyle(fontSize: 10, color: PdfColors.grey800)),
            pw.SizedBox(height: 8),
          ],

          // Tabla
          pw.TableHelper.fromTextArray(
            headers: ['CÓDIGO', 'PRODUCTO', 'CANT. PED.', if (pedido.showDispatched) 'DESPACH.', if (pedido.hideAmounts) 'CANT. DESP.', if (_showPrices) 'PRECIO', if (_showPrices) 'SUBTOTAL'],
            data: pedido.items.map((item) => [
              item.productSku,
              item.productName,
              '${item.quantity}',
              if (pedido.showDispatched) '${pedido.dispatched(item)}',
              if (pedido.hideAmounts) pw.Container(height: 22, margin: const pw.EdgeInsets.symmetric(horizontal: 14), decoration: const pw.BoxDecoration(border: pw.Border(bottom: pw.BorderSide(width: 0.8)))),
              if (_showPrices) cp.format(item.unitPrice),
              if (_showPrices) cp.format(item.subtotal),
            ]).toList(),
            headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 10),
            headerDecoration: const pw.BoxDecoration(),
            cellStyle: const pw.TextStyle(fontSize: 10),
            columnWidths: () {
              var i = 0;
              return <int, pw.TableColumnWidth>{
                i++: const pw.FixedColumnWidth(64), // código
                i++: const pw.FlexColumnWidth(3), // producto
                i++: const pw.FixedColumnWidth(62), // cant. pedida
                if (pedido.showDispatched) i++: const pw.FixedColumnWidth(60), // despachada
                if (pedido.hideAmounts) i++: const pw.FixedColumnWidth(82), // cantidad despachada (línea para escribir)
                if (_showPrices) i++: const pw.FixedColumnWidth(60), // precio unitario
                if (_showPrices) i++: const pw.FixedColumnWidth(64), // subtotal
              };
            }(),
            cellAlignments: () {
              var i = 3;
              final a = <int, pw.Alignment>{0: pw.Alignment.centerLeft, 1: pw.Alignment.centerLeft, 2: pw.Alignment.center};
              if (pedido.showDispatched) a[i++] = pw.Alignment.center;
              if (pedido.hideAmounts) a[i++] = pw.Alignment.center;
              if (_showPrices) {
                a[i++] = pw.Alignment.centerRight;
                a[i++] = pw.Alignment.centerRight;
              }
              return a;
            }(),
          ),

          pw.SizedBox(height: 12),

          // Cantidad de productos, unidades y peso del pedido
          pw.Container(
            padding: const pw.EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Text('CANTIDAD DE PRODUCTOS: ${pedido.productCount}', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 10)),
                pw.Text('CANTIDAD DE UNIDADES: ${pedido.unitCount}', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 10)),
                pw.Text('PESO: ${pedido.totalWeightKg > 0 ? '${fmtKg(pedido.totalWeightKg)}${pedido.itemsWithoutWeight > 0 ? ' *' : ''}' : '—'}', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 10)),
              ],
            ),
          ),
          if (pedido.itemsWithoutWeight > 0)
            pw.Padding(
              padding: const pw.EdgeInsets.only(top: 3),
              child: pw.Text('* Peso parcial: ${pedido.itemsWithoutWeight} producto${pedido.itemsWithoutWeight == 1 ? '' : 's'} sin peso registrado.', style: const pw.TextStyle(fontSize: 8)),
            ),

          pw.SizedBox(height: 14),

          if (_showPrices && pedido.discountAmount > 0)
            pw.Align(
              alignment: pw.Alignment.centerRight,
              child: pw.Padding(
                padding: const pw.EdgeInsets.only(bottom: 4),
                child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.end, children: [
                  pw.Text('Subtotal: ${cp.format(pedido.itemsSubtotal)}', style: const pw.TextStyle(fontSize: 9)),
                  pw.Text('Descuento: -${cp.format(pedido.discountAmount)}', style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold)),
                ]),
              ),
            ),

          // Total (en todos los estatus solo se muestra el monto total)
          pw.Align(
            alignment: pw.Alignment.centerRight,
            child: pw.Container(
              padding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 6),
              child: pw.Row(
                mainAxisSize: pw.MainAxisSize.min,
                children: [
                  pw.Text('TOTAL  ', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 12)),
                  pw.Text(cp.format(pedido.total),
                      style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 18)),
                ],
              ),
            ),
          ),

          if (nBultos > 0)
            pw.Padding(
              padding: const pw.EdgeInsets.only(top: 8),
              child: pw.Align(
                alignment: pw.Alignment.centerRight,
                child: pw.Text('BULTOS: $nBultos', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 13)),
              ),
            ),

          pw.SizedBox(height: 26),
          pw.Text('OBSERVACIONES', style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold, color: PdfColors.grey700)),
          pw.SizedBox(height: 26),
          pw.Divider(thickness: 0.6),
    ];
  }

  Future<void> _printPdf(BuildContext context, CurrencyProvider cp) async {
    final doc = await _buildPdf(cp);
    await Printing.layoutPdf(onLayout: (_) => doc.save());
  }

  /// Envía el pedido en PDF por correo (se escribe el correo; también el propio).
  Future<void> _emailPdf(BuildContext context, CurrencyProvider cp) {
    final num = pedido.id.toString().padLeft(4, '0');
    final bytes = _buildPdf(cp).then((d) => d.save())..ignore();
    return showEmailPdf(context,
        docTitle: '$_title N° $num',
        pdf: bytes,
        filename: '${_file}_$num.pdf',
        summary: [
          if ((pedido.clientName ?? '').isNotEmpty) ['Cliente', pedido.clientName!],
        ]);
  }

  Future<void> _downloadPdf(BuildContext context, CurrencyProvider cp) async {
    final doc  = await _buildPdf(cp);
    final bytes = await doc.save();
    final num  = pedido.id.toString().padLeft(4, '0');
    await Printing.layoutPdf(
      onLayout: (_) => bytes,
      name: '${_file}_$num.pdf',
    );
    if (kIsWeb) return;
    final dir  = await getTemporaryDirectory();
    final file = File('${dir.path}/${_file}_$num.pdf');
    await file.writeAsBytes(bytes);
  }

  Future<void> _shareWhatsApp(BuildContext context, CurrencyProvider cp) async {
    final num = pedido.id.toString().padLeft(4, '0');
    final doc = await _buildPdf(cp);
    final bytes = await doc.save();
    if (!context.mounted) return;
    await shareWhatsAppPdf(
      context,
      bytes: bytes,
      filename: '${_file}_$num.pdf',
      message: '$_title N° $num${cp.companyName.isNotEmpty ? ' - ${cp.companyName}' : ''}',
      phone: pedido.clientPhone,
    );
  }
}

const _kWhatsAppSvg = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">
  <path fill="#25D366" d="M17.472 14.382c-.297-.149-1.758-.867-2.03-.967-.273-.099-.471-.148-.67.15-.197.297-.767.966-.94 1.164-.173.199-.347.223-.644.075-.297-.15-1.255-.463-2.39-1.475-.883-.788-1.48-1.761-1.653-2.059-.173-.297-.018-.458.13-.606.134-.133.298-.347.446-.52.149-.174.198-.298.298-.497.099-.198.05-.371-.025-.52-.075-.149-.669-1.612-.916-2.207-.242-.579-.487-.5-.669-.51-.173-.008-.371-.01-.57-.01-.198 0-.52.074-.792.372-.272.297-1.04 1.016-1.04 2.479 0 1.462 1.065 2.875 1.213 3.074.149.198 2.096 3.2 5.077 4.487.709.306 1.262.489 1.694.625.712.227 1.36.195 1.871.118.571-.085 1.758-.719 2.006-1.413.248-.694.248-1.289.173-1.413-.074-.124-.272-.198-.57-.347m-5.421 7.403h-.004a9.87 9.87 0 01-5.031-1.378l-.361-.214-3.741.982.998-3.648-.235-.374a9.86 9.86 0 01-1.51-5.26c.001-5.45 4.436-9.884 9.888-9.884 2.64 0 5.122 1.03 6.988 2.898a9.825 9.825 0 012.893 6.994c-.003 5.45-4.437 9.884-9.885 9.884m8.413-18.297A11.815 11.815 0 0012.05 0C5.495 0 .16 5.335.157 11.892c0 2.096.547 4.142 1.588 5.945L.057 24l6.305-1.654a11.882 11.882 0 005.683 1.448h.005c6.554 0 11.89-5.335 11.893-11.893a11.821 11.821 0 00-3.48-8.413z"/>
</svg>
''';
