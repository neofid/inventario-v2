import 'package:flutter/material.dart';
import '../widgets/app_bar_action.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import '../models/role_product.dart';
import '../services/role_session.dart';
import '../services/supabase_service.dart';
import '../utils/image_compress.dart';
import '../utils/pdf_doc.dart';
import '../widgets/product_gallery.dart';
import '../widgets/cached_photo.dart';
import '../widgets/size_badge.dart';

/// Catálogo dentro de la app para el vendedor: los productos con foto y precio, con búsqueda,
/// y arriba las opciones para mostrarlo al cliente (abrir, enviar por WhatsApp o copiar el enlace).
class VendorCatalogScreen extends StatefulWidget {
  const VendorCatalogScreen({super.key});

  @override
  State<VendorCatalogScreen> createState() => _VendorCatalogScreenState();
}

class _VendorCatalogScreenState extends State<VendorCatalogScreen> {
  static final _fmt = NumberFormat('#,##0.00', 'es');
  List<RoleProduct> _all = [];
  bool _loading = true;
  String? _error;
  final _search = TextEditingController();
  Set<String> _cat = {};
  Set<String> _marca = {};
  bool _prefsLoaded = false;
  String _sortBy = 'catalog'; // catalog = el orden del catálogo impreso (como llega del servidor)

  String get _url => 'https://app.diservenca.com/c/${SupabaseService.currentUserId ?? ''}';

  @override
  void initState() {
    super.initState();
    // los filtros y el orden se recuerdan hasta que el vendedor los limpie o cambie
    SharedPreferences.getInstance().then((p) {
      if (!mounted) return;
      setState(() {
        _cat = (p.getString('vendor_cat_cat') ?? '').split(',').where((s) => s.isNotEmpty).toSet();
        _marca = (p.getString('vendor_cat_marca') ?? '').split(',').where((s) => s.isNotEmpty).toSet();
        _sortBy = p.getString('vendor_cat_sort') ?? 'catalog';
        _prefsLoaded = true;
      });
    }).catchError((_) {});
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final l = await SupabaseService.getRoleProducts();
      if (mounted) setState(() {
        _all = l;
        _loading = false;
        _error = null;
      });
    } catch (e) {
      if (mounted) setState(() {
        _loading = false;
        _error = 'No se pudo cargar el catálogo.';
      });
    }
  }

  void _snack(String t) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t)));

  /// PDF del catálogo con los filtros de pantalla (categoría/marca/búsqueda) ya aplicados, o de todo si no hay ninguno.
  Future<pw.Document> _buildPdf(List<RoleProduct> products) async {
    final company = RoleSession.companyName;
    final pdf = newPdfDoc(title: '$company · Catálogo');
    const accent = PdfColor.fromInt(0xFFE96B10);
    final filtroTxt = [if (_cat.isNotEmpty) 'Categoría: ${_cat.join(', ')}', if (_marca.isNotEmpty) 'Marca: ${_marca.join(', ')}', if (_search.text.trim().isNotEmpty) 'Búsqueda: "${_search.text.trim()}"'].join('  ·  ');
    pdf.addPage(pw.MultiPage(
      pageFormat: PdfPageFormat.letter,
      margin: const pw.EdgeInsets.all(32),
      header: (_) => pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
        pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, children: [
          pw.Text(company.isNotEmpty ? company.toUpperCase() : 'CATÁLOGO', style: pw.TextStyle(color: accent, fontWeight: pw.FontWeight.bold, fontSize: 14)),
          pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.end, children: [
            pw.Text('CATÁLOGO', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 12, color: accent)),
            pw.Text(DateFormat('dd/MM/yyyy').format(DateTime.now()), style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey700)),
          ]),
        ]),
        if (filtroTxt.isNotEmpty) pw.Padding(padding: const pw.EdgeInsets.only(top: 4), child: pw.Text(filtroTxt, style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey700))),
        pw.Divider(color: accent, thickness: 1.2),
        pw.SizedBox(height: 4),
      ]),
      build: (_) => [
        pw.TableHelper.fromTextArray(
          headers: ['SKU', 'Producto', 'Categoría', 'Precio'],
          headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9.5, color: PdfColors.white),
          headerDecoration: pw.BoxDecoration(color: accent),
          cellStyle: const pw.TextStyle(fontSize: 9.5),
          rowDecoration: const pw.BoxDecoration(color: PdfColors.white),
          oddRowDecoration: pw.BoxDecoration(color: PdfColor.fromInt(0xFFFCEBDD)),
          cellAlignment: pw.Alignment.centerLeft,
          columnWidths: {0: const pw.FlexColumnWidth(1.6), 1: const pw.FlexColumnWidth(3), 2: const pw.FlexColumnWidth(1.8), 3: const pw.FlexColumnWidth(1.3)},
          data: products.map((p) => [p.sku, p.name, p.category.isNotEmpty ? p.category : '-', '\$${_fmt.format(p.price)}']).toList(),
        ),
      ],
    ));
    return pdf;
  }

  Future<void> _downloadPdf() async {
    final products = _shown;
    final bytes = await (await _buildPdf(products)).save();
    await Printing.sharePdf(bytes: bytes, filename: 'catalogo.pdf');
  }

  /// PDF del catálogo en tarjetas con foto: 4 por fila, con código, nombre y precio. Las fotos se reducen
  /// antes de incrustarlas (son miniaturas) para que el PDF no pese demasiado. Varios productos pueden
  /// compartir la misma foto (p. ej. un logo genérico de la marca cuando no hay foto propia): se descarga y
  /// se reduce una sola vez por URL, no una vez por producto.
  Future<pw.Document> _buildPdfWithImages(List<RoleProduct> products, {void Function(int done, int total)? onProgress}) async {
    final company = RoleSession.companyName;
    final pdf = newPdfDoc(title: '$company · Catálogo');
    const accent = PdfColor.fromInt(0xFFE96B10);
    final filtroTxt = [if (_cat.isNotEmpty) 'Categoría: ${_cat.join(', ')}', if (_marca.isNotEmpty) 'Marca: ${_marca.join(', ')}', if (_search.text.trim().isNotEmpty) 'Búsqueda: "${_search.text.trim()}"'].join('  ·  ');

    var done = 0;
    final cache = <String, Future<pw.MemoryImage?>>{};
    Future<pw.MemoryImage?> fetchThumb(String url) => cache.putIfAbsent(url, () async {
          try {
            final r = await http.get(Uri.parse(url)).timeout(const Duration(seconds: 8));
            if (r.statusCode == 200 && r.bodyBytes.isNotEmpty) {
              final ext = url.split('?').first.split('.').last.toLowerCase();
              final small = compressForUpload(r.bodyBytes, ext.length <= 4 ? ext : 'jpg', maxSide: 300, quality: 62, minBytes: 20 * 1024);
              return pw.MemoryImage(small.bytes);
            }
          } catch (_) {}
          return null;
        }).whenComplete(() => onProgress?.call(++done, products.length));

    Future<pw.MemoryImage?> thumbFor(RoleProduct p) async {
      if (p.imageUrls.isEmpty) {
        onProgress?.call(++done, products.length);
        return null;
      }
      return fetchThumb(p.imageUrls.first);
    }

    final thumbs = await Future.wait([for (final p in products) thumbFor(p)]);

    pw.Widget card(RoleProduct p, pw.MemoryImage? img) => pw.Container(
          width: 128,
          padding: const pw.EdgeInsets.all(6),
          decoration: pw.BoxDecoration(border: pw.Border.all(color: PdfColors.grey300, width: 0.6), borderRadius: pw.BorderRadius.circular(6)),
          child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
            pw.Container(
              width: 116,
              height: 116,
              decoration: pw.BoxDecoration(color: PdfColors.grey100, borderRadius: pw.BorderRadius.circular(4)),
              alignment: pw.Alignment.center,
              child: img != null ? pw.ClipRRect(horizontalRadius: 4, verticalRadius: 4, child: pw.Image(img, fit: pw.BoxFit.cover, width: 116, height: 116)) : pw.Text('Sin foto', style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey500)),
            ),
            pw.SizedBox(height: 4),
            pw.Text(p.sku, style: pw.TextStyle(fontSize: 8.5, fontWeight: pw.FontWeight.bold, color: accent)),
            pw.SizedBox(height: 1),
            pw.Text(p.name, style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold), maxLines: 2, overflow: pw.TextOverflow.clip),
            pw.SizedBox(height: 2),
            pw.Text('\$${_fmt.format(p.price)}', style: pw.TextStyle(fontSize: 11.5, fontWeight: pw.FontWeight.bold)),
          ]),
        );

    pdf.addPage(pw.MultiPage(
      pageFormat: PdfPageFormat.letter,
      margin: const pw.EdgeInsets.all(32),
      header: (_) => pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
        pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, children: [
          pw.Text(company.isNotEmpty ? company.toUpperCase() : 'CATÁLOGO', style: pw.TextStyle(color: accent, fontWeight: pw.FontWeight.bold, fontSize: 14)),
          pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.end, children: [
            pw.Text('CATÁLOGO', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 12, color: accent)),
            pw.Text(DateFormat('dd/MM/yyyy').format(DateTime.now()), style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey700)),
          ]),
        ]),
        if (filtroTxt.isNotEmpty) pw.Padding(padding: const pw.EdgeInsets.only(top: 4), child: pw.Text(filtroTxt, style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey700))),
        pw.Divider(color: accent, thickness: 1.2),
        pw.SizedBox(height: 4),
      ]),
      build: (_) => [
        pw.Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [for (var i = 0; i < products.length; i++) card(products[i], thumbs[i])],
        ),
      ],
    ));
    return pdf;
  }

  Future<void> _downloadPdfWithImages() async {
    final products = _shown;
    final progress = ValueNotifier<String>('Descargando fotos… 0 de ${products.length}');
    if (!mounted) return;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => AlertDialog(
        content: Row(children: [
          const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.4)),
          const SizedBox(width: 16),
          Expanded(child: ValueListenableBuilder<String>(valueListenable: progress, builder: (_, v, __) => Text(v))),
        ]),
      ),
    );
    try {
      final bytes = await (await _buildPdfWithImages(products, onProgress: (done, total) => progress.value = 'Descargando fotos… $done de $total')).save();
      if (mounted) Navigator.of(context, rootNavigator: true).pop();
      await Printing.sharePdf(bytes: bytes, filename: 'catalogo-con-fotos.pdf');
    } catch (e) {
      if (mounted) Navigator.of(context, rootNavigator: true).pop();
      _snack('No se pudo generar el PDF: $e');
    }
  }

  List<RoleProduct> get _shown {
    final q = _search.text.trim().toLowerCase();
    final l = _all.where((p) {
      if (_cat.isNotEmpty && !_cat.contains(p.category)) return false;
      if (_marca.isNotEmpty && !_marca.contains(p.marca)) return false;
      if (q.isEmpty) return true;
      return p.name.toLowerCase().contains(q) || p.sku.toLowerCase().contains(q) || p.marca.toLowerCase().contains(q);
    }).toList();
    switch (_sortBy) {
      case 'name':
        l.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      case 'asc':
        l.sort((a, b) => a.price.compareTo(b.price));
      case 'desc':
        l.sort((a, b) => b.price.compareTo(a.price));
    }
    return l;
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final cats = ({for (final p in _all) if (p.category.isNotEmpty) p.category}.toList()..sort());
    // marcas de la categoría elegida (para no ofrecer combinaciones vacías)
    final marcas = ({for (final p in _all) if (p.marca.trim().isNotEmpty && (_cat.isEmpty || _cat.contains(p.category))) p.marca}.toList()..sort());
    _marca.removeWhere((m) => !marcas.contains(m));
    if (_prefsLoaded) {
      SharedPreferences.getInstance().then((p) {
        p.setString('vendor_cat_cat', _cat.join(','));
        p.setString('vendor_cat_marca', _marca.join(','));
        p.setString('vendor_cat_sort', _sortBy);
      }).catchError((_) {});
    }
    final shown = _shown;
    final company = RoleSession.companyName;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Catálogo'),
        actions: [
          appBarMenu<String>(
            context,
            icon: Icons.share_outlined,
            label: 'Compartir',
            tooltip: 'Compartir el catálogo',
            onSelected: (v) {
              switch (v) {
                case 'wa':
                  final text = Uri.encodeComponent('¡Mira el catálogo de productos de ${company.isNotEmpty ? company : 'nuestra tienda'}!\n\n$_url');
                  launchUrl(Uri.parse('https://wa.me/?text=$text'), mode: LaunchMode.externalApplication);
                case 'copy':
                  Clipboard.setData(ClipboardData(text: _url));
                  _snack('Enlace copiado');
                case 'pdf':
                  _downloadPdf();
                case 'pdf_img':
                  _downloadPdfWithImages();
                default:
                  launchUrl(Uri.parse(_url), mode: LaunchMode.externalApplication);
              }
            },
            itemBuilder: (_) {
              final sufijo = _cat.isEmpty && _marca.isEmpty && _search.text.trim().isEmpty ? '' : ' (con filtros)';
              return [
                const PopupMenuItem(value: 'wa', child: ListTile(leading: Icon(Icons.send_rounded, color: Color(0xFF25D366)), title: Text('Enviar el enlace por WhatsApp'), dense: true, contentPadding: EdgeInsets.zero)),
                const PopupMenuItem(value: 'copy', child: ListTile(leading: Icon(Icons.copy_rounded), title: Text('Copiar enlace'), dense: true, contentPadding: EdgeInsets.zero)),
                const PopupMenuItem(value: 'open', child: ListTile(leading: Icon(Icons.open_in_new_rounded), title: Text('Ver como lo ve el cliente'), dense: true, contentPadding: EdgeInsets.zero)),
                PopupMenuItem(value: 'pdf', child: ListTile(leading: const Icon(Icons.picture_as_pdf_outlined), title: Text('PDF sin imágenes$sufijo'), dense: true, contentPadding: EdgeInsets.zero)),
                PopupMenuItem(value: 'pdf_img', child: ListTile(leading: const Icon(Icons.image_outlined), title: Text('PDF con imágenes$sufijo'), dense: true, contentPadding: EdgeInsets.zero)),
              ];
            },
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(child: Column(mainAxisSize: MainAxisSize.min, children: [Text(_error!), const SizedBox(height: 8), OutlinedButton(onPressed: _load, child: const Text('Reintentar'))]))
              : Theme(
                  // paleta Diservenca: fondos blancos, bordes durazno y naranja del logo
                  data: Theme.of(context).copyWith(
                    chipTheme: Theme.of(context).chipTheme.copyWith(
                          backgroundColor: Colors.white,
                          selectedColor: const Color(0xFFFFE9DA),
                          checkmarkColor: const Color(0xFFF2600C),
                          side: const BorderSide(color: Color(0xFFFFD2A8)),
                          labelStyle: const TextStyle(color: Color(0xFF3A3A38), fontWeight: FontWeight.w600),
                          secondaryLabelStyle: const TextStyle(color: Color(0xFFB34A00), fontWeight: FontWeight.w700),
                        ),
                    inputDecorationTheme: InputDecorationTheme(
                      filled: true,
                      fillColor: Colors.white,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: Color(0xFFFFD2A8))),
                      enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: Color(0xFFFFD2A8))),
                      focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: Color(0xFFF2600C), width: 1.5)),
                    ),
                  ),
                  child: Column(children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
                    child: TextField(
                      controller: _search,
                      onChanged: (_) => setState(() {}),
                      decoration: InputDecoration(
                        hintText: 'Buscar por nombre, código o marca',
                        prefixIcon: const Icon(Icons.search_rounded),
                        isDense: true,
                        suffixIcon: PopupMenuButton<String>(
                          tooltip: 'Ordenar',
                          icon: const Icon(Icons.swap_vert_rounded),
                          onSelected: (v) => setState(() => _sortBy = v),
                          itemBuilder: (_) => [
                            for (final o in const {'catalog': 'Orden del catálogo', 'name': 'Alfabéticamente', 'asc': 'Precio de menor a mayor', 'desc': 'Precio de mayor a menor'}.entries)
                              CheckedPopupMenuItem(value: o.key, checked: _sortBy == o.key, child: Text(o.value)),
                          ],
                        ),
                      ),
                    ),
                  ),
                  if (cats.isNotEmpty)
                    SizedBox(
                      height: 42,
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        children: [
                          Padding(padding: const EdgeInsets.only(right: 8), child: ChoiceChip(label: const Text('Todas'), selected: _cat.isEmpty, onSelected: (_) => setState(() { _cat = {}; _marca = {}; }))),
                          for (final c in cats) Padding(padding: const EdgeInsets.only(right: 8), child: FilterChip(label: Text(c), selected: _cat.contains(c), onSelected: (v) => setState(() => v ? _cat.add(c) : _cat.remove(c)))),
                        ],
                      ),
                    ),
                  if (marcas.length > 1)
                    SizedBox(
                      height: 40,
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        children: [
                          Padding(padding: const EdgeInsets.only(right: 8), child: ChoiceChip(visualDensity: VisualDensity.compact, label: const Text('Todas las marcas'), selected: _marca.isEmpty, onSelected: (_) => setState(() => _marca = {}))),
                          for (final m in marcas) Padding(padding: const EdgeInsets.only(right: 8), child: FilterChip(visualDensity: VisualDensity.compact, label: Text(m), selected: _marca.contains(m), onSelected: (v) => setState(() => v ? _marca.add(m) : _marca.remove(m)))),
                        ],
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 2, 16, 2),
                    child: Align(alignment: Alignment.centerLeft, child: Text('${shown.length} producto${shown.length == 1 ? '' : 's'}', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant))),
                  ),
                  Expanded(
                    child: RefreshIndicator(
                      onRefresh: _load,
                      child: shown.isEmpty
                          ? ListView(children: const [SizedBox(height: 80), Center(child: Text('No hay productos con ese filtro.'))])
                          : LayoutBuilder(builder: (context, c) {
                              return GridView.builder(
                                physics: const AlwaysScrollableScrollPhysics(),
                                padding: const EdgeInsets.fromLTRB(12, 4, 12, 20),
                                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(maxCrossAxisExtent: 190, mainAxisExtent: 230, mainAxisSpacing: 10, crossAxisSpacing: 10),
                                itemCount: shown.length,
                                itemBuilder: (_, i) => _card(shown[i], cs),
                              );
                            }),
                    ),
                  ),
                ])),
    );
  }

  Widget _card(RoleProduct p, ColorScheme cs) {
    final hasPhotos = p.imageUrls.isNotEmpty;
    return Material(
      color: Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14), side: const BorderSide(color: Color(0xFFFFD2A8))),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: hasPhotos ? () => showProductGallery(context, name: p.name, urls: p.imageUrls, subtitle: '\$${_fmt.format(p.price)}') : null,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          // la foto completa, sin recortar y de tamaño fijo
          ClipRRect(
            borderRadius: const BorderRadius.vertical(top: Radius.circular(14)),
            child: Container(
              width: double.infinity,
              height: 118,
              color: Colors.white,
              padding: const EdgeInsets.all(6),
              child: hasPhotos
                  ? SizedProductImage(name: p.name, sku: p.sku, child: CachedPhoto(p.imageUrls.first, cacheWidth: 400, error: (_) => Icon(Icons.image_not_supported_outlined, color: cs.onSurfaceVariant)))
                  : Icon(Icons.inventory_2_outlined, size: 36, color: cs.onSurfaceVariant.withAlpha(140)),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (p.sku.trim().isNotEmpty) Text(p.sku, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5, color: cs.primary)),
              Text(p.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.normal, fontSize: 11.5)),
              const SizedBox(height: 2),
              Text('\$${_fmt.format(p.price)}', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 14, color: cs.primary)),
              Text(p.quantity > 0 ? '${p.quantity} disponibles' : 'Agotado', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: p.quantity > 0 ? cs.onSurfaceVariant : cs.error)),
            ]),
          ),
        ]),
      ),
    );
  }
}
