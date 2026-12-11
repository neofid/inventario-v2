import 'package:inventario/utils/pdf_doc.dart';
import '../utils/open_maps.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../utils/notification_helper.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:provider/provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/product.dart';
import '../providers/currency_provider.dart';
import '../providers/inventory_provider.dart';
import '../services/supabase_service.dart';
import '../widgets/price_text.dart';
import '../utils/sku_label.dart';

const _kBaseUrl = 'https://app.diservenca.com';

class CatalogTab extends StatelessWidget {
  const CatalogTab({super.key});

  // Ojo: NO auth.currentUser?.id directo. Para una cuenta de rol (vendedor, admin-staff…) eso da el id de
  // ESA cuenta, no el del dueño de los productos, y el catálogo salía vacío (0 productos) para cualquiera
  // que generara el enlace estando logueado como un rol en vez de como el dueño.
  String get _userId => SupabaseService.currentUserId ?? Supabase.instance.client.auth.currentUser?.id ?? '';
  // Enlace "bonito" que pasa primero por una función servidor (api/c/[userId])
  // para mostrar el nombre y logo de la empresa en la vista previa de
  // WhatsApp/Facebook, y luego redirige al catálogo real de la app.
  String get _catalogUrl => '$_kBaseUrl/c/$_userId';

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final cp = context.watch<CurrencyProvider>();
    final ip = context.watch<InventoryProvider>();
    // El catálogo público (y su PDF) solo muestra productos activos, igual
    // que la vista web (ver SupabaseService.getPublicProducts).
    final products = ip.products.where((p) => p.active).toList();
    final url = _catalogUrl;

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        // ── URL Card ──
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.link_rounded, color: cs.primary),
                    const SizedBox(width: 8),
                    Text('Tu catálogo público',
                        style: TextStyle(fontWeight: FontWeight.bold, color: cs.primary, fontSize: 15)),
                  ],
                ),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    color: cs.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(url,
                            style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                            overflow: TextOverflow.ellipsis),
                      ),
                      IconButton(
                        icon: const Icon(Icons.copy_rounded, size: 20),
                        tooltip: 'Copiar enlace',
                        onPressed: () {
                          Clipboard.setData(ClipboardData(text: url));
                          NotificationHelper.showSuccess(context, message: 'Enlace copiado al portapapeles');
                        },
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      icon: const Icon(Icons.copy_all_rounded, size: 18),
                      label: const Text('Copiar enlace'),
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: url));
                        NotificationHelper.showSuccess(context, message: 'Enlace copiado');
                      },
                    ),
                    OutlinedButton.icon(
                      icon: const Icon(Icons.picture_as_pdf_rounded, size: 18),
                      label: const Text('Descargar PDF'),
                      onPressed: products.isEmpty
                          ? null
                          : () => _downloadPdf(context, cp, products),
                    ),
                    OutlinedButton.icon(
                      icon: const Icon(Icons.send_rounded, size: 18),
                      label: const Text('Enviar por WhatsApp'),
                      style: OutlinedButton.styleFrom(foregroundColor: const Color(0xFF25D366)),
                      onPressed: () => _shareWhatsApp(url, cp.companyName),
                    ),
                    OutlinedButton.icon(
                      icon: const Icon(Icons.open_in_new_rounded, size: 18),
                      label: const Text('Ver catálogo'),
                      onPressed: () async {
                        final uri = Uri.parse(url);
                        await openLinkSameTab(uri);
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  'Cualquier persona con este enlace puede ver tu catálogo sin iniciar sesión.',
                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),

        // ── Configuración: productos sin stock ──
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  Icon(Icons.inventory_outlined, color: cs.primary),
                  const SizedBox(width: 8),
                  Text('¿Cómo se muestran los productos sin existencia?',
                      style: TextStyle(fontWeight: FontWeight.bold, color: cs.onSurface, fontSize: 15)),
                ]),
                const SizedBox(height: 4),
                Text('Establece cómo se listan los productos cuando están sin existencia.',
                    style: TextStyle(fontSize: 12, color: cs.error)),
                const SizedBox(height: 12),
                _OosModeOption(
                  value: CatalogOosMode.show,
                  current: cp.catalogOosMode,
                  title: 'Mostrarlos como están en el inventario',
                  subtitle: 'El producto aparece igual que uno con existencia, sin ningún aviso. El cliente puede añadirlo al carrito y pedirlo aunque no haya unidades disponibles.',
                  subtitleColor: cs.primary,
                  onChanged: (v) => cp.setCatalogOosMode(v),
                ),
                const Divider(height: 16),
                _OosModeOption(
                  value: CatalogOosMode.hide,
                  current: cp.catalogOosMode,
                  title: 'Ocultar los artículos sin existencia',
                  subtitle: 'El producto desaparece por completo del catálogo público. Vuelve a mostrarse automáticamente en cuanto registres unidades disponibles.',
                  subtitleColor: cs.primary,
                  recommended: true,
                  onChanged: (v) => cp.setCatalogOosMode(v),
                ),
                const Divider(height: 16),
                _OosModeOption(
                  value: CatalogOosMode.badge,
                  current: cp.catalogOosMode,
                  title: 'Mostrarlos como agotados',
                  subtitle: 'Sigue visible en el catálogo con la etiqueta "Agotado", pero se bloquea el botón de añadir al carrito: el cliente lo ve como referencia sin poder pedirlo.',
                  subtitleColor: cs.primary,
                  onChanged: (v) => cp.setCatalogOosMode(v),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),

        // ── Vista previa ──
        Text('Vista previa del catálogo',
            style: TextStyle(fontWeight: FontWeight.bold, color: cs.onSurface, fontSize: 15)),
        const SizedBox(height: 12),

        Builder(builder: (ctx) {
          final oosMode = cp.catalogOosMode;
          final visibleProducts = oosMode == CatalogOosMode.hide
              ? products.where((p) => p.quantity > 0).toList()
              : products;

          if (visibleProducts.isEmpty)
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Column(
                  children: [
                    Icon(Icons.inventory_2_outlined, size: 56, color: cs.onSurfaceVariant.withOpacity(0.4)),
                    const SizedBox(height: 12),
                    Text('No hay productos para mostrar',
                        style: TextStyle(color: cs.onSurfaceVariant)),
                  ],
                ),
              ),
            );
          return Column(children: [
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: visibleProducts.length > 12 ? 12 : visibleProducts.length,
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 180,
              mainAxisExtent: 220,
              crossAxisSpacing: 10,
              mainAxisSpacing: 10,
            ),
            itemBuilder: (ctx, i) {
              final p = visibleProducts[i];
              final isOos = p.quantity <= 0;
              return _PreviewCard(
                product: p,
                price: cp.format(p.price),
                showOosBadge: isOos && oosMode == CatalogOosMode.badge,
              );
            },
          ),
          if (visibleProducts.length > 12)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(
                '... y ${visibleProducts.length - 12} productos más',
                style: TextStyle(color: cs.onSurfaceVariant, fontSize: 13),
                textAlign: TextAlign.center,
              ),
            ),
          ]);
        }),

        const SizedBox(height: 32),
      ],
        ),
      ),
    );
  }

  Future<void> _downloadPdf(
      BuildContext context, CurrencyProvider cp, List<Product> products) async {
    final pdf = await _buildCatalogPdf(cp, products);
    await Printing.layoutPdf(onLayout: (_) async => pdf.save());
  }

  Future<pw.Document> _buildCatalogPdf(
      CurrencyProvider cp, List<Product> products) async {
    final pdf = newPdfDoc();
    const red = PdfColor.fromInt(0xFFD32F2F);

    pdf.addPage(pw.MultiPage(
      pageFormat: PdfPageFormat.letter,
      margin: const pw.EdgeInsets.all(40),
      header: (_) => pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
                pw.Text(
                  cp.companyName.isNotEmpty ? cp.companyName.toUpperCase() : 'CATÁLOGO',
                  style: pw.TextStyle(fontSize: 18, fontWeight: pw.FontWeight.bold, color: red),
                ),
                if (cp.companyRif.isNotEmpty)
                  pw.Text('RIF: ${cp.companyRif}', style: const pw.TextStyle(fontSize: 10, color: PdfColors.grey600)),
              ]),
              pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.end, children: [
                pw.Text('CATÁLOGO DE PRODUCTOS',
                    style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold)),
                pw.Text(DateFormat('dd/MM/yyyy').format(DateTime.now()),
                    style: const pw.TextStyle(fontSize: 10, color: PdfColors.grey600)),
              ]),
            ],
          ),
          pw.Divider(color: red, thickness: 1.5),
          pw.SizedBox(height: 8),
        ],
      ),
      build: (_) => [
        pw.TableHelper.fromTextArray(
          headers: ['SKU', 'Producto', 'Categoría', 'Precio'],
          headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 10, color: PdfColors.white),
          headerDecoration: const pw.BoxDecoration(color: PdfColor.fromInt(0xFFD32F2F)),
          cellStyle: const pw.TextStyle(fontSize: 10),
          rowDecoration: const pw.BoxDecoration(color: PdfColors.white),
          oddRowDecoration: const pw.BoxDecoration(color: PdfColor.fromInt(0xFFFFF8F8)),
          cellAlignment: pw.Alignment.centerLeft,
          columnWidths: {
            0: const pw.FlexColumnWidth(2),
            1: const pw.FlexColumnWidth(3),
            2: const pw.FlexColumnWidth(2),
            3: const pw.FlexColumnWidth(1.5),
          },
          data: products.map((p) => [
            p.sku,
            p.name,
            p.category.isNotEmpty ? p.category : '-',
            cp.format(p.price),
          ]).toList(),
        ),
      ],
    ));
    return pdf;
  }

  Future<void> _shareWhatsApp(String url, String companyName) async {
    final text = Uri.encodeComponent(
        '¡Visita el catálogo de productos de ${companyName.isNotEmpty ? companyName : "nuestra tienda"}!\n\n$url');
    final waUrl = Uri.parse('https://wa.me/?text=$text');
    await openLinkSameTab(waUrl);
  }
}

class _PreviewCard extends StatelessWidget {
  final Product product;
  final String price;
  final bool showOosBadge;
  const _PreviewCard({required this.product, required this.price, this.showOosBadge = false});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Card(
      clipBehavior: Clip.antiAlias,
      elevation: 1,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Stack(
              fit: StackFit.expand,
              children: [
                product.imagePath != null
                    ? Container(
                        color: Colors.white,
                        padding: const EdgeInsets.all(6),
                        child: Image.network(product.imagePath!, fit: BoxFit.contain,
                            errorBuilder: (_, __, ___) => _placeholder(cs)),
                      )
                    : _placeholder(cs),
                if (showOosBadge)
                  Positioned(
                    top: 6, right: 6,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: cs.error,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text('Agotado',
                          style: TextStyle(color: cs.onError, fontSize: 10, fontWeight: FontWeight.bold)),
                    ),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(skuName(product.sku, product.name),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 12,
                      color: showOosBadge ? cs.onSurfaceVariant : null,
                    )),
                const SizedBox(height: 4),
                showOosBadge
                    ? Text(price,
                        style: TextStyle(
                          color: cs.onSurfaceVariant,
                          fontWeight: FontWeight.bold,
                          fontSize: 14,
                          decoration: TextDecoration.lineThrough,
                        ))
                    : PriceText(
                        formatted: price,
                        style: TextStyle(
                          color: cs.primary,
                          fontWeight: FontWeight.bold,
                          fontSize: 14,
                        ),
                      ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _placeholder(ColorScheme cs) => Container(
        color: cs.surfaceContainerHighest,
        child: Center(
          child: Icon(Icons.image_outlined, size: 36, color: cs.onSurfaceVariant.withOpacity(0.4)),
        ),
      );
}

class _OosModeOption extends StatelessWidget {
  final CatalogOosMode value;
  final CatalogOosMode current;
  final String title;
  final String subtitle;
  final Color subtitleColor;
  final bool recommended;
  final ValueChanged<CatalogOosMode> onChanged;

  const _OosModeOption({
    required this.value,
    required this.current,
    required this.title,
    required this.subtitle,
    required this.subtitleColor,
    required this.onChanged,
    this.recommended = false,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final selected = value == current;
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: () => onChanged(value),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Radio<CatalogOosMode>(
              value: value,
              groupValue: current,
              onChanged: (v) => onChanged(v!),
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            const SizedBox(width: 4),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SizedBox(height: 12),
                  Row(children: [
                    Text(title,
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          color: selected ? cs.onSurface : cs.onSurfaceVariant,
                        )),
                    if (recommended) ...[
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                        decoration: BoxDecoration(
                          color: cs.secondaryContainer,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text('Recomendado',
                            style: TextStyle(fontSize: 11, color: cs.onSecondaryContainer)),
                      ),
                    ],
                  ]),
                  const SizedBox(height: 2),
                  Text(subtitle, style: TextStyle(fontSize: 12, color: subtitleColor)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
