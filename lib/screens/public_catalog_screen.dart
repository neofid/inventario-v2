import '../widgets/size_badge.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../widgets/pager_bar.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import '../models/product.dart';
import '../models/pedido_item.dart';
import '../models/client.dart';
import '../services/supabase_service.dart';
import '../services/otp_service.dart';
import '../models/seller.dart';
import '../utils/notification_helper.dart';
import '../utils/pdf_doc.dart';
import '../services/catalog_url_web.dart' if (dart.library.io) '../services/catalog_url_stub.dart' as catalog_url;
import '../utils/brand.dart';

// Formatea RIF según estándar SENIAT: J-12.345.678-9
class _RifFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(TextEditingValue old, TextEditingValue next) {
    final raw = next.text.toUpperCase();

    // Separar letra y dígitos
    String letter = '';
    String digits = '';

    for (final ch in raw.characters) {
      if (letter.isEmpty && RegExp(r'[JVEGP]').hasMatch(ch)) {
        letter = ch;
      } else if (RegExp(r'[0-9]').hasMatch(ch)) {
        digits += ch;
        if (digits.length == 9) break; // máximo 9 dígitos
      }
    }

    // Construir string formateado
    final buf = StringBuffer();
    if (letter.isNotEmpty) {
      buf.write('$letter-');
      // XX.XXX.XXX-X
      for (int i = 0; i < digits.length && i < 9; i++) {
        if (i == 2 || i == 5) buf.write('.');
        if (i == 8) buf.write('-');
        buf.write(digits[i]);
      }
    } else {
      // Solo dígitos hasta que se escriba la letra
      buf.write(digits.length > 9 ? digits.substring(0, 9) : digits);
    }

    final result = buf.toString();
    return TextEditingValue(
      text: result,
      selection: TextSelection.collapsed(offset: result.length),
    );
  }
}

class _CartEntry {
  final Product product;
  int quantity;
  _CartEntry({required this.product, this.quantity = 1});
}

class PublicCatalogScreen extends StatefulWidget {
  final String userId;
  const PublicCatalogScreen({super.key, required this.userId});

  @override
  State<PublicCatalogScreen> createState() => _PublicCatalogScreenState();
}

class _PublicCatalogScreenState extends State<PublicCatalogScreen> {
  List<Product> _products = [];
  Map<String, dynamic>? _company;
  bool _loading = true;
  String? _error;

  final _searchCtrl = TextEditingController();
  Set<String> _selectedCategory = {};
  Set<String> _selectedMarca = {};
  String _sortBy = 'catalog'; // orden del catálogo impreso; se puede cambiar
  bool _isGrid = true;
  // Paginación: se pintan pocos productos a la vez para que el catálogo cargue rápido.
  int _pageSize = PagerBar.isNarrow ? 12 : 24; // configurable con "Ver N"
  int _page = 0;
  String _filterSig = '';
  final ScrollController _scroll = ScrollController();

  // Carrito
  final List<_CartEntry> _cart = [];
  int get _cartCount => _cart.fold(0, (s, e) => s + e.quantity);

  static final _fmt = NumberFormat('#,##0.00', 'es');

  @override
  void initState() {
    super.initState();
    _loadData();
    _searchCtrl.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _loadData() async {
    try {
      final results = await Future.wait([
        SupabaseService.getPublicProducts(widget.userId),
        SupabaseService.getPublicCompanyInfo(widget.userId),
      ]).timeout(const Duration(seconds: 20));
      if (mounted) {
        setState(() {
          _products = results[0] as List<Product>;
          _company = results[1] as Map<String, dynamic>?;
          _loading = false;
        });
        final companyName = _company?['company_name'] as String? ?? '';
        catalog_url.setFavicon(isDiservenca(companyName)
            ? diservencaFaviconDataUri
            : _company?['company_logo_url'] as String? ?? '');
        catalog_url.setPageTitle(
            companyName.isNotEmpty ? companyName : 'Catálogo');
      }
    } on TimeoutException {
      if (mounted) {
        setState(() {
          _error = 'La conexión está tardando demasiado. Verifica tu internet e intenta de nuevo.';
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) setState(() { _error = e.toString(); _loading = false; });
    }
  }

  String get _oosMode => _company?['catalog_oos_mode'] as String? ?? 'badge';

  void _addToCart(Product p) {
    setState(() {
      final existing = _cart.where((e) => e.product.id == p.id).firstOrNull;
      if (existing != null) {
        existing.quantity++;
      } else {
        _cart.add(_CartEntry(product: p));
      }
    });
    NotificationHelper.showSuccess(context, message: '${p.name} añadido al carrito');
  }

  void _openCart(BuildContext context) {
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => _CartSheet(
        cart: _cart,
        company: _company,
        userId: widget.userId,
        priceFormatter: _price,
        products: _products,
        oosMode: _oosMode,
        onCartChanged: () => setState(() {}),
        onOrderPlaced: () {
          ScaffoldMessenger.of(context).clearSnackBars();
          setState(() => _cart.clear());
          Navigator.pop(context);
          NotificationHelper.showSuccess(context, message: '¡Pedido enviado con éxito! El vendedor se pondrá en contacto contigo.');
        },
      ),
    ));
  }

  void _goToPage(int page) {
    setState(() => _page = page);
    if (_scroll.hasClients) _scroll.animateTo(0, duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
  }

  List<Product> get _filtered {
    final q = _searchCtrl.text.toLowerCase();
    var list = _products.where((p) {
      if (_oosMode == 'hide' && p.quantity <= 0) return false;
      final matchQ = q.isEmpty || p.name.toLowerCase().contains(q) || p.sku.toLowerCase().contains(q);
      final matchCat = _selectedCategory.isEmpty || _selectedCategory.contains(p.category);
      final matchMarca = _selectedMarca.isEmpty || _selectedMarca.contains(p.marca);
      return matchQ && matchCat && matchMarca;
    }).toList();

    switch (_sortBy) {
      case 'catalog':
        list.sort((a, b) {
          final x = a.sortOrder ?? 1 << 30, y = b.sortOrder ?? 1 << 30;
          return x != y ? x.compareTo(y) : a.name.compareTo(b.name);
        });
        break;
      case 'name':  list.sort((a, b) => a.name.compareTo(b.name)); break;
      case 'asc':   list.sort((a, b) => a.price.compareTo(b.price)); break;
      case 'desc':  list.sort((a, b) => b.price.compareTo(a.price)); break;
      case 'new':   list.sort((a, b) => (b.id ?? 0).compareTo(a.id ?? 0)); break;
    }
    return list;
  }

  /// Categorías que tienen productos de la marca elegida (y al revés), para no ofrecer combinaciones vacías.
  Set<String> get _categoriesAvailable =>
      _products.where((p) => _selectedMarca.isEmpty || _selectedMarca.contains(p.marca)).map((p) => p.category).where((c) => c.isNotEmpty).toSet();

  Set<String> get _marcasAvailable =>
      _products.where((p) => _selectedCategory.isEmpty || _selectedCategory.contains(p.category)).map((p) => p.marca.trim()).where((m) => m.isNotEmpty).toSet();

  int get _activeFilters => (_selectedCategory.isNotEmpty ? 1 : 0) + (_selectedMarca.isNotEmpty ? 1 : 0);

  /// PDF del catálogo: de lo que está filtrado en pantalla, o de todo (según se elija en el menú).
  Future<pw.Document> _buildPdf(List<Product> products) async {
    final pdf = newPdfDoc(title: '$_companyName · Catálogo');
    const accent = PdfColor.fromInt(0xFFE96B10);
    pw.MemoryImage? logo;
    final logoUrl = _company?['company_logo_url'] as String?;
    if (logoUrl != null && logoUrl.isNotEmpty) {
      try {
        final bytes = await NetworkAssetBundle(Uri.parse(logoUrl)).load(logoUrl);
        logo = pw.MemoryImage(bytes.buffer.asUint8List());
      } catch (_) {}
    }
    final filtroTxt = [if (_selectedCategory.isNotEmpty) 'Categoría: ${_selectedCategory.join(', ')}', if (_selectedMarca.isNotEmpty) 'Marca: ${_selectedMarca.join(', ')}'].join('  ·  ');
    pdf.addPage(pw.MultiPage(
      pageFormat: PdfPageFormat.letter,
      margin: const pw.EdgeInsets.all(32),
      header: (_) => pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
        pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
          pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
            if (logo != null) pw.Image(logo, width: 110, height: 34, fit: pw.BoxFit.contain, alignment: pw.Alignment.centerLeft) else pw.Text(_companyName.toUpperCase(), style: pw.TextStyle(color: accent, fontWeight: pw.FontWeight.bold, fontSize: 14)),
            if ((_company?['company_rif'] as String?)?.isNotEmpty == true) pw.Text('RIF: ${_company!['company_rif']}', style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey700)),
          ]),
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
          data: products.map((p) => [p.sku, p.name, p.category.isNotEmpty ? p.category : '-', _price(p)]).toList(),
        ),
      ],
    ));
    return pdf;
  }

  Future<void> _downloadPdf(List<Product> products) async {
    final pdf = await _buildPdf(products);
    final bytes = await pdf.save();
    await Printing.sharePdf(bytes: bytes, filename: 'catalogo-${_companyName.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '-')}.pdf');
  }

  Future<void> _printPdf(List<Product> products) async {
    final bytes = await (await _buildPdf(products)).save();
    await Printing.layoutPdf(onLayout: (_) async => bytes);
  }

  void _pdfMenu(BuildContext context, List<Product> filtered) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            leading: const Icon(Icons.filter_alt_rounded),
            title: Text('Descargar/compartir PDF · lo filtrado (${filtered.length})'),
            enabled: _activeFilters > 0 || _searchCtrl.text.isNotEmpty,
            subtitle: _activeFilters == 0 && _searchCtrl.text.isEmpty ? const Text('No hay filtros aplicados: es igual al catálogo completo') : null,
            onTap: () {
              Navigator.pop(ctx);
              _downloadPdf(filtered);
            },
          ),
          ListTile(
            leading: const Icon(Icons.inventory_2_outlined),
            title: Text('Descargar/compartir PDF · catálogo completo (${_products.length})'),
            onTap: () {
              Navigator.pop(ctx);
              _downloadPdf(_products);
            },
          ),
          ListTile(
            leading: const Icon(Icons.print_outlined),
            title: const Text('Imprimir lo filtrado'),
            onTap: () {
              Navigator.pop(ctx);
              _printPdf(filtered);
            },
          ),
        ]),
      ),
    );
  }

  /// Hoja de filtros: categoría y marca. Se aplican al tocar; el botón de abajo dice cuántos productos hay.
  Future<void> _openFilters() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.85, maxWidth: 640),
      builder: (ctx) => StatefulBuilder(builder: (ctx, setSheet) {
        final cs = Theme.of(ctx).colorScheme;
        void pick(VoidCallback f) {
          setState(f);
          setSheet(() {});
        }

        // selección múltiple: cada chip se prende/apaga por su cuenta, no como un radio de una sola opción
        Widget chips(String title, List<String> all, Set<String> sel) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Padding(padding: const EdgeInsets.only(top: 6, bottom: 8), child: Text(title, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700))),
              Wrap(spacing: 8, runSpacing: 4, children: [
                ChoiceChip(label: const Text('Todas'), selected: sel.isEmpty, onSelected: (_) => pick(() => sel.clear())),
                for (final c in all) FilterChip(label: Text(c), selected: sel.contains(c), onSelected: (v) => pick(() => v ? sel.add(c) : sel.remove(c))),
              ]),
            ]);
        final cats = _categoriesAvailable.toList()..sort();
        final marcas = _marcasAvailable.toList()..sort();
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                const Expanded(child: Text('Filtros', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800))),
                if (_activeFilters > 0)
                  TextButton(
                    onPressed: () => pick(() {
                      _selectedCategory = {};
                      _selectedMarca = {};
                    }),
                    child: const Text('Limpiar'),
                  ),
              ]),
              Flexible(
                child: SingleChildScrollView(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    chips('Categoría', cats, _selectedCategory),
                    const SizedBox(height: 10),
                    if (marcas.isNotEmpty) chips('Marca', marcas, _selectedMarca),
                  ]),
                ),
              ),
              const SizedBox(height: 14),
              SizedBox(
                width: double.infinity,
                child: FilledButton(onPressed: () => Navigator.pop(ctx), child: Text('Ver ${_filtered.length} producto${_filtered.length == 1 ? '' : 's'}')),
              ),
              if (cs.brightness == Brightness.dark) const SizedBox(height: 0),
            ]),
          ),
        );
      }),
    );
  }

  String get _companyName =>
      (_company?['company_name'] as String? ?? '').isNotEmpty
          ? _company!['company_name'] as String
          : 'Catálogo';

  String _price(Product p) {
    final sym = _company?['currency_code'] == 'ves'
        ? 'Bs.'
        : _company?['currency_code'] == 'cop'
            ? 'COP \$'
            : '\$';
    double rate = 1.0;
    if (_company?['currency_code'] == 'cop') rate = (_company?['cop_rate'] as num?)?.toDouble() ?? 1.0;
    if (_company?['currency_code'] == 'ves') rate = (_company?['ves_rate'] as num?)?.toDouble() ?? 1.0;
    return '$sym${_fmt.format(p.price * rate)}';
  }

  // Identidad de marca por cuenta (opt-in). Por defecto el catálogo usa el
  // azul de la app; el catálogo de Diservenca usa su naranja de marca.
  bool get _isDiservenca =>
      (_company?['company_name'] as String? ?? '').trim().toLowerCase() ==
      'diservenca';

  ColorScheme _brandColorScheme(ColorScheme base) {
    if (!_isDiservenca) return base;
    return base.copyWith(
      primary: const Color(0xFFE96B10),
      onPrimary: Colors.white,
      primaryContainer: const Color(0xFFFCEBDD),
      onPrimaryContainer: const Color(0xFF7A4A20),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = _brandColorScheme(Theme.of(context).colorScheme);

    if (_loading) {
      return Scaffold(
        body: Center(child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(),
            const SizedBox(height: 16),
            Text('Cargando catálogo...', style: TextStyle(color: cs.onSurfaceVariant)),
          ],
        )),
      );
    }

    if (_error != null) {
      return Scaffold(
        body: Center(child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.error_outline_rounded, size: 64, color: cs.error),
              const SizedBox(height: 16),
              const Text('No se pudo cargar el catálogo', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
              const SizedBox(height: 8),
              Text('El catálogo puede no estar disponible públicamente.\nContacta al propietario.', textAlign: TextAlign.center),
            ],
          ),
        )),
      );
    }

    final filtered = _filtered;
    final sig = '${_searchCtrl.text}|$_selectedCategory|$_selectedMarca|$_sortBy|$_oosMode';
    if (sig != _filterSig) {
      _filterSig = sig;
      _page = 0;
    }
    final totalPages = filtered.isEmpty ? 1 : (filtered.length + _pageSize - 1) ~/ _pageSize;
    if (_page >= totalPages) _page = totalPages - 1;
    final pageItems = filtered.skip(_page * _pageSize).take(_pageSize).toList();
    // Centra la cuadrícula/lista de productos en pantallas anchas, sin
    // limitar el ancho del encabezado (logo/nombre de empresa).
    final screenWidth = MediaQuery.of(context).size.width;
    const maxContentWidth = 1200.0;
    final gridSideInset = screenWidth > maxContentWidth + 24
        ? (screenWidth - maxContentWidth) / 2
        : 12.0;

    return Theme(
      data: Theme.of(context).copyWith(
        colorScheme: cs,
        // El tema base ya trae botón/FAB con un color "horneado" al color
        // de acento del usuario (o el azul por defecto) — hay que pisarlo
        // explícitamente aquí para que coincidan con `cs` (el color de
        // marca de Diservenca, cuando aplica).
        floatingActionButtonTheme: Theme.of(context)
            .floatingActionButtonTheme
            .copyWith(backgroundColor: cs.primary, foregroundColor: cs.onPrimary),
        elevatedButtonTheme: ElevatedButtonThemeData(
          style: ElevatedButton.styleFrom(
              backgroundColor: cs.primary, foregroundColor: cs.onPrimary),
        ),
      ),
      child: Scaffold(
      backgroundColor: cs.surfaceContainerLowest,
      floatingActionButton: _cartCount > 0
          ? Builder(
              builder: (btnContext) => FloatingActionButton.extended(
                onPressed: () => _openCart(btnContext),
                icon: const Icon(Icons.shopping_cart_rounded),
                label: Text('Ver carrito ($_cartCount)'),
              ),
            )
          : null,
      body: RefreshIndicator(
        onRefresh: _loadData,
        child: CustomScrollView(
        controller: _scroll,
        slivers: [
          // Header empresa
          SliverToBoxAdapter(
            child: Container(
              color: _isDiservenca ? const Color(0xFF191510) : cs.primary, // mismo color de la barra lateral
              padding: const EdgeInsets.fromLTRB(24, 48, 24, 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Diservenca: solo el logo completo (D naranja + letras negras) sobre fondo claro, sin repetir el nombre
                  if (_isDiservenca)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Image.asset('assets/diservenca_logo_dark.png', height: 52, fit: BoxFit.contain, alignment: Alignment.centerLeft),
                    )
                  else if ((_company?['company_logo_url'] as String?)?.isNotEmpty == true)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: Image.network(
                          _company!['company_logo_url'] as String,
                          height: 56,
                          fit: BoxFit.contain,
                          errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                        ),
                      ),
                    ),
                  if (!_isDiservenca)
                    Text(
                      _companyName.toUpperCase(),
                      style: TextStyle(color: cs.onPrimary, fontSize: 22, fontWeight: FontWeight.bold, letterSpacing: 1),
                    ),
                  if ((_company?['company_rif'] as String?)?.isNotEmpty == true)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text('RIF: ${_company!['company_rif']}',
                          style: TextStyle(color: _isDiservenca ? const Color(0xFFB8B2A7) : cs.onPrimary.withOpacity(0.8), fontSize: 13, fontWeight: _isDiservenca ? FontWeight.w600 : null)),
                    ),
                ],
              ),
            ),
          ),

          // Barra fija: buscador, orden y vista; debajo, filtros y categorías con scroll horizontal
          SliverPersistentHeader(
            pinned: true,
            delegate: _ToolbarDelegate(
              extent: 116,
              color: cs.surface,
              border: cs.outlineVariant,
              child: Builder(builder: (bctx) {
                final wide = MediaQuery.of(bctx).size.width >= 800;
                final searchField = SizedBox(
                  height: 46,
                  child: TextField(
                    controller: _searchCtrl,
                    textInputAction: TextInputAction.search,
                    decoration: InputDecoration(
                      hintText: 'Buscar por nombre o código',
                      prefixIcon: const Icon(Icons.search_rounded, size: 22),
                      filled: true,
                      fillColor: cs.surfaceContainerLowest,
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(28), borderSide: BorderSide(color: cs.outlineVariant)),
                      enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(28), borderSide: BorderSide(color: cs.outlineVariant)),
                      focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(28), borderSide: BorderSide(color: cs.primary, width: 1.6)),
                      suffixIcon: _searchCtrl.text.isNotEmpty
                          ? IconButton(icon: const Icon(Icons.close_rounded, size: 20), tooltip: 'Borrar búsqueda', onPressed: _searchCtrl.clear)
                          : null,
                    ),
                  ),
                );
                final sortBtn = PopupMenuButton<String>(
                  tooltip: 'Ordenar',
                  onSelected: (v) => setState(() => _sortBy = v),
                  itemBuilder: (_) => [
                    for (final o in const [
                      ('catalog', 'Orden del catálogo'),
                      ('name', 'Alfabéticamente'),
                      ('asc', 'Precio de menor a mayor'),
                      ('desc', 'Precio de mayor a menor'),
                      ('new', 'Más nuevos'),
                    ])
                      CheckedPopupMenuItem(value: o.$1, checked: _sortBy == o.$1, child: Text(o.$2)),
                  ],
                  child: Container(
                    height: wide ? 46 : 38,
                    padding: EdgeInsets.symmetric(horizontal: wide ? 14 : 9),
                    decoration: BoxDecoration(border: Border.all(color: _sortBy == 'catalog' ? cs.outlineVariant : cs.primary), borderRadius: BorderRadius.circular(wide ? 28 : 10)),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Icon(Icons.swap_vert_rounded, size: 20, color: _sortBy == 'catalog' ? cs.onSurface : cs.primary),
                      if (wide) ...[
                        const SizedBox(width: 6),
                        Text('Ordenar', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: _sortBy == 'catalog' ? cs.onSurface : cs.primary)),
                      ],
                    ]),
                  ),
                );
                final viewToggle = Container(
                  decoration: BoxDecoration(border: Border.all(color: cs.outlineVariant), borderRadius: BorderRadius.circular(wide ? 28 : 10)),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _ToggleBtn(icon: Icons.grid_view_rounded, active: _isGrid, onTap: () => setState(() => _isGrid = true)),
                      Container(width: 1, height: 26, color: cs.outlineVariant),
                      _ToggleBtn(icon: Icons.view_list_rounded, active: !_isGrid, onTap: () => setState(() => _isGrid = false)),
                    ],
                  ),
                );
                final pdfBtn = Builder(builder: (btnContext) => Container(
                  height: wide ? 46 : 38,
                  padding: EdgeInsets.symmetric(horizontal: wide ? 14 : 9),
                  decoration: BoxDecoration(border: Border.all(color: cs.outlineVariant), borderRadius: BorderRadius.circular(wide ? 28 : 10)),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(wide ? 28 : 10),
                    onTap: () => _pdfMenu(btnContext, filtered),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Icon(Icons.picture_as_pdf_outlined, size: 20, color: cs.onSurface),
                      if (wide) ...[const SizedBox(width: 6), Text('PDF', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: cs.onSurface))],
                    ]),
                  ),
                ));
                // solo el botón de Filtros: la categoría/marca rápida de chips se quitó porque ya se elige
                // (y ahora con selección múltiple) dentro del panel de Filtros, sin duplicar los mismos botones.
                final chips = Align(
                  alignment: Alignment.centerLeft,
                  child: ActionChip(
                    avatar: Icon(Icons.tune_rounded, size: 17, color: _activeFilters > 0 ? cs.onPrimary : cs.onSurface),
                    label: Text(_activeFilters > 0 ? 'Filtros ($_activeFilters)' : 'Filtros', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: _activeFilters > 0 ? cs.onPrimary : cs.onSurface)),
                    backgroundColor: _activeFilters > 0 ? cs.primary : null,
                    side: BorderSide(color: _activeFilters > 0 ? cs.primary : cs.outlineVariant),
                    visualDensity: VisualDensity.compact,
                    onPressed: _openFilters,
                  ),
                );
                return Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 1200),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
                      child: wide
                          ? Column(children: [
                              Row(children: [
                                Expanded(child: searchField),
                                const SizedBox(width: 10),
                                sortBtn,
                                const SizedBox(width: 10),
                                viewToggle,
                                const SizedBox(width: 10),
                                pdfBtn,
                              ]),
                              const SizedBox(height: 8),
                              SizedBox(height: 38, child: chips),
                            ])
                          : Column(children: [
                              searchField,
                              const SizedBox(height: 8),
                              SizedBox(
                                height: 38,
                                child: Row(children: [
                                  Expanded(child: chips),
                                  const SizedBox(width: 6),
                                  sortBtn,
                                  const SizedBox(width: 6),
                                  viewToggle,
                                  const SizedBox(width: 6),
                                  pdfBtn,
                                ]),
                              ),
                            ]),
                    ),
                  ),
                );
              }),
            ),
          ),

          // cuántos productos hay con lo elegido, y filtros activos que se quitan con un toque
          SliverToBoxAdapter(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1200),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                  child: Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                    Text('${filtered.length} producto${filtered.length == 1 ? '' : 's'}', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: cs.onSurfaceVariant)),
                    if (_selectedMarca.isNotEmpty)
                      InputChip(
                        label: Text('Marca: ${_selectedMarca.join(', ')}', style: const TextStyle(fontSize: 12)),
                        visualDensity: VisualDensity.compact,
                        onDeleted: () => setState(() => _selectedMarca = {}),
                      ),
                    if (_activeFilters > 0 || _searchCtrl.text.isNotEmpty)
                      TextButton(
                        style: TextButton.styleFrom(visualDensity: VisualDensity.compact, padding: const EdgeInsets.symmetric(horizontal: 8)),
                        onPressed: () => setState(() {
                          _selectedCategory = {};
                          _selectedMarca = {};
                          _searchCtrl.clear();
                        }),
                        child: const Text('Quitar todo', style: TextStyle(fontSize: 12.5)),
                      ),
                  ]),
                ),
              ),
            ),
          ),

          // Productos
          if (filtered.isEmpty)
            SliverFillRemaining(
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.inventory_2_outlined, size: 64, color: cs.onSurfaceVariant.withOpacity(0.4)),
                    const SizedBox(height: 12),
                    Text('No se encontraron productos', style: TextStyle(color: cs.onSurfaceVariant)),
                  ],
                ),
              ),
            )
          else if (_isGrid)
            SliverPadding(
              padding: EdgeInsets.symmetric(horizontal: gridSideInset, vertical: 12),
              sliver: SliverGrid(
                delegate: SliverChildBuilderDelegate(
                  (ctx, i) => _ProductGridCard(
                    product: pageItems[i],
                    price: _price(pageItems[i]),
                    showOosBadge: _oosMode == 'badge' && pageItems[i].quantity <= 0,
                    onAdd: pageItems[i].quantity > 0 ? () => _addToCart(pageItems[i]) : null,
                  ),
                  childCount: pageItems.length,
                ),
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 220,
                  mainAxisExtent: 240,
                  crossAxisSpacing: 12,
                  mainAxisSpacing: 12,
                ),
              ),
            )
          else
            SliverPadding(
              padding: EdgeInsets.symmetric(horizontal: gridSideInset, vertical: 12),
              sliver: SliverList(
                delegate: SliverChildBuilderDelegate(
                  (ctx, i) => _ProductListTile(
                    product: pageItems[i],
                    price: _price(pageItems[i]),
                    showOosBadge: _oosMode == 'badge' && pageItems[i].quantity <= 0,
                    onAdd: pageItems[i].quantity > 0 ? () => _addToCart(pageItems[i]) : null,
                  ),
                  childCount: pageItems.length,
                ),
              ),
            ),

          if (filtered.length > 12)
            SliverToBoxAdapter(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 1200),
                  child: PagerBar(
                    total: filtered.length,
                    pageSize: _pageSize,
                    page: _page,
                    itemsLabel: 'Productos',
                    sizes: const [12, 24, 48, 96],
                    onPageSizeChanged: (v) => setState(() {
                      _pageSize = v;
                      _page = 0;
                    }),
                    onPageChanged: _goToPage,
                  ),
                ),
              ),
            ),

          // Footer
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text(
                'Catálogo generado con Diservenca App',
                textAlign: TextAlign.center,
                style: TextStyle(color: cs.onSurfaceVariant.withOpacity(0.5), fontSize: 12),
              ),
            ),
          ),
        ],
        ),
      ),
      ),
    );
  }

}

/// Hoja con las hasta 3 fotos del producto (carrusel), nombre, precio y
/// botón de agregar. Se abre al tocar la tarjeta/fila del catálogo.
void _showProductDetailSheet(
    BuildContext context, Product product, String price, VoidCallback? onAdd) {
  final images = product.images;
  showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
    builder: (ctx) {
      final cs = Theme.of(ctx).colorScheme;
      final pageCtrl = PageController();
      var page = 0;
      return StatefulBuilder(
        builder: (ctx, setModal) => SafeArea(
          child: Padding(
            padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(height: 10),
                Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                      color: cs.outlineVariant, borderRadius: BorderRadius.circular(2)),
                ),
                const SizedBox(height: 14),
                AspectRatio(
                  aspectRatio: 1,
                  child: images.isEmpty
                      ? Container(
                          color: cs.surfaceContainerHighest,
                          child: Center(
                              child: Icon(Icons.image_outlined,
                                  size: 56, color: cs.onSurfaceVariant.withOpacity(0.4))),
                        )
                      : Stack(
                          children: [
                            PageView.builder(
                              controller: pageCtrl,
                              itemCount: images.length,
                              onPageChanged: (i) => setModal(() => page = i),
                              itemBuilder: (_, i) => Image.network(
                                images[i],
                                fit: BoxFit.contain,
                                errorBuilder: (_, __, ___) => Center(
                                    child: Icon(Icons.broken_image_outlined,
                                        size: 48, color: cs.onSurfaceVariant)),
                              ),
                            ),
                            if (images.length > 1)
                              Positioned(
                                bottom: 10,
                                left: 0,
                                right: 0,
                                child: Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    for (var i = 0; i < images.length; i++)
                                      Container(
                                        margin: const EdgeInsets.symmetric(horizontal: 3),
                                        width: 7,
                                        height: 7,
                                        decoration: BoxDecoration(
                                          shape: BoxShape.circle,
                                          color: i == page ? cs.primary : cs.outlineVariant,
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                          ],
                        ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(product.name, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
                      const SizedBox(height: 6),
                      Text(price,
                          style: TextStyle(color: cs.primary, fontWeight: FontWeight.bold, fontSize: 18)),
                      if (onAdd != null) ...[
                        const SizedBox(height: 16),
                        SizedBox(
                          width: double.infinity,
                          child: FilledButton.icon(
                            onPressed: () {
                              Navigator.pop(ctx);
                              onAdd();
                            },
                            icon: const Icon(Icons.add_shopping_cart_rounded, size: 18),
                            label: const Text('Agregar al pedido'),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}

class _ProductGridCard extends StatelessWidget {
  final Product product;
  final String price;
  final bool showOosBadge;
  final VoidCallback? onAdd;
  const _ProductGridCard({required this.product, required this.price, this.showOosBadge = false, this.onAdd});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
      onTap: () => _showProductDetailSheet(context, product, price, onAdd),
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
                        // el producto se ve completo (sin recortes), centrado sobre fondo blanco
                        child: SizedProductImage(
                          name: product.name,
                          sku: product.sku,
                          child: Image.network(product.imagePath!, fit: BoxFit.contain, cacheWidth: 440, errorBuilder: (_, __, ___) => _placeholder(cs)),
                        ),
                      )
                    : _placeholder(cs),
                if (product.images.length > 1)
                  Positioned(
                    bottom: 6, left: 6,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(10)),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        const Icon(Icons.photo_library_outlined, size: 10, color: Colors.white),
                        const SizedBox(width: 3),
                        Text('${product.images.length}', style: const TextStyle(color: Colors.white, fontSize: 9.5)),
                      ]),
                    ),
                  ),
                if (showOosBadge)
                  Positioned(
                    top: 6, right: 6,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(color: cs.error, borderRadius: BorderRadius.circular(12)),
                      child: Text('Agotado',
                          style: TextStyle(color: cs.onError, fontSize: 10, fontWeight: FontWeight.bold)),
                    ),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (product.sku.trim().isNotEmpty)
                  Text(product.sku, maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5, color: showOosBadge ? cs.onSurfaceVariant : cs.primary)),
                Text(product.name, maxLines: 2, overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontWeight: FontWeight.normal,
                      fontSize: 11.5,
                      color: showOosBadge ? cs.onSurfaceVariant : null,
                    )),
                const SizedBox(height: 4),
                Row(
                  children: [
                    Expanded(
                      child: Text(price, style: TextStyle(
                        color: showOosBadge ? cs.onSurfaceVariant : cs.primary,
                        fontWeight: FontWeight.bold,
                        fontSize: 14,
                        decoration: showOosBadge ? TextDecoration.lineThrough : null,
                      )),
                    ),
                    if (onAdd != null)
                      InkWell(
                        onTap: onAdd,
                        borderRadius: BorderRadius.circular(20),
                        child: Container(
                          padding: const EdgeInsets.all(6),
                          decoration: BoxDecoration(
                            color: cs.primary,
                            shape: BoxShape.circle,
                          ),
                          child: Icon(Icons.add_rounded, color: cs.onPrimary, size: 16),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
      ),
    );
  }

  Widget _placeholder(ColorScheme cs) => Container(
    color: cs.surfaceContainerHighest,
    child: Center(child: Icon(Icons.image_outlined, size: 40, color: cs.onSurfaceVariant.withOpacity(0.4))),
  );
}

class _ProductListTile extends StatelessWidget {
  final Product product;
  final String price;
  final bool showOosBadge;
  final VoidCallback? onAdd;
  const _ProductListTile({required this.product, required this.price, this.showOosBadge = false, this.onAdd});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        onTap: () => _showProductDetailSheet(context, product, price, onAdd),
        leading: ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: product.imagePath != null
              ? Container(
                  width: 56,
                  height: 56,
                  color: Colors.white,
                  padding: const EdgeInsets.all(2),
                  child: Image.network(product.imagePath!, fit: BoxFit.contain, cacheWidth: 112,
                      errorBuilder: (_, __, ___) => _placeholder(cs)),
                )
              : _placeholder(cs),
        ),
        title: product.sku.trim().isEmpty
            ? Text(product.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.normal, color: showOosBadge ? cs.onSurfaceVariant : null))
            : Text(product.sku, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15.5, color: showOosBadge ? cs.onSurfaceVariant : cs.primary)),
        subtitle: Text(
          [if (product.sku.trim().isNotEmpty) product.name, if (product.category.isNotEmpty) product.category].join('  ·  '),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 12.5, color: showOosBadge ? cs.onSurfaceVariant : null),
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(price, style: TextStyle(
                  color: showOosBadge ? cs.onSurfaceVariant : cs.primary,
                  fontWeight: FontWeight.bold,
                  fontSize: 15,
                  decoration: showOosBadge ? TextDecoration.lineThrough : null,
                )),
                if (showOosBadge)
                  Container(
                    margin: const EdgeInsets.only(top: 2),
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(color: cs.error, borderRadius: BorderRadius.circular(8)),
                    child: Text('Agotado',
                        style: TextStyle(color: cs.onError, fontSize: 10, fontWeight: FontWeight.bold)),
                  ),
              ],
            ),
            if (onAdd != null) ...[
              const SizedBox(width: 10),
              InkWell(
                onTap: onAdd,
                borderRadius: BorderRadius.circular(20),
                child: Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(color: cs.primary, shape: BoxShape.circle),
                  child: Icon(Icons.add_rounded, color: cs.onPrimary, size: 18),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _placeholder(ColorScheme cs) => Container(
    width: 56, height: 56,
    color: cs.surfaceContainerHighest,
    child: Icon(Icons.image_outlined, color: cs.onSurfaceVariant.withOpacity(0.4)),
  );
}

// ─── Cart Sheet ────────────────────────────────────────────────────────────────

class _CartSheet extends StatefulWidget {
  final List<_CartEntry> cart;
  final Map<String, dynamic>? company;
  final String userId;
  final String Function(Product) priceFormatter;
  final VoidCallback onCartChanged;
  final VoidCallback onOrderPlaced;
  /// Catálogo completo, para poder buscar y añadir más productos sin salir
  /// del carrito (solo se usa en la columna de productos en escritorio).
  final List<Product> products;
  final String oosMode;

  const _CartSheet({
    required this.cart,
    required this.company,
    required this.userId,
    required this.priceFormatter,
    required this.onCartChanged,
    required this.onOrderPlaced,
    required this.products,
    required this.oosMode,
  });

  @override
  State<_CartSheet> createState() => _CartSheetState();
}

class _CartSheetState extends State<_CartSheet> {
  final _rifCtrl   = TextEditingController();
  final _otpCtrl   = TextEditingController();
  final _notesCtrl = TextEditingController();
  final _productSearchCtrl = TextEditingController();

  List<Product> get _productSearchResults {
    final q = _productSearchCtrl.text.trim().toLowerCase();
    if (q.isEmpty) return const [];
    return widget.products.where((p) {
      if (widget.oosMode == 'hide' && p.quantity <= 0) return false;
      return p.name.toLowerCase().contains(q) || p.sku.toLowerCase().contains(q);
    }).take(6).toList();
  }

  void _addProductToCart(Product p) {
    setState(() {
      final existing = widget.cart.where((e) => e.product.id == p.id).firstOrNull;
      if (existing != null) {
        existing.quantity++;
      } else {
        widget.cart.add(_CartEntry(product: p));
      }
      _productSearchCtrl.clear();
    });
    widget.onCartChanged();
    NotificationHelper.showSuccess(context, message: '${p.name} añadido al carrito');
  }

  String? _clientName;
  String? _clientPhone;
  String? _clientEmail;
  int?    _clientId;
  bool _lookingUp   = false;
  bool _sendingOtp  = false;
  bool _otpSent     = false;
  bool _placing     = false;
  String? _lookupError;
  String? _otpError;
  bool _rifTouched  = false;
  List<Seller> _sellers = [];
  int? _sellerId;

  static const _rifCompleteLen = 14;

  @override
  void initState() {
    super.initState();
    SupabaseService.getPublicSellers(widget.userId).then((list) {
      if (mounted) setState(() => _sellers = list);
    }).catchError((_) {});
    _rifCtrl.addListener(_onRifChanged);
  }

  void _onRifChanged() {
    setState(() {});
    if (_rifCtrl.text.length == _rifCompleteLen && !_lookingUp) {
      _lookupRif();
    }
  }

  @override
  void dispose() {
    _rifCtrl.dispose();
    _otpCtrl.dispose();
    _notesCtrl.dispose();
    _productSearchCtrl.dispose();
    super.dispose();
  }

  String get _normalizedRif =>
      _rifCtrl.text.replaceAll(RegExp(r'[.\-]'), '').trim();

  // Enmascara el email: edwinayuver@gmail.com → ed***@g***.com
  String _maskEmail(String email) {
    final parts = email.split('@');
    if (parts.length != 2) return email;
    final local  = parts[0];
    final domain = parts[1].split('.');
    final domainName = domain.first;
    final ext = domain.length > 1 ? '.${domain.last}' : '';
    final localMask  = local.length  > 2 ? '${local.substring(0, 2)}***'      : '${local[0]}***';
    final domainMask = domainName.length > 1 ? '${domainName[0]}***' : '***';
    return '$localMask@$domainMask$ext';
  }

  Future<void> _sendOtp() async {
    final email = _clientEmail;
    if (email == null || email.isEmpty) return;
    setState(() { _sendingOtp = true; _otpError = null; });
    try {
      await OtpService.sendOtp(
        email,
        companyName: widget.company?['company_name'] as String?,
        companyLogoUrl: widget.company?['company_logo_url'] as String?,
      );
      setState(() { _sendingOtp = false; _otpSent = true; });
    } catch (e) {
      setState(() { _sendingOtp = false; _otpError = e.toString(); });
    }
  }

  Future<void> _verifyAndPlace() async {
    final email = _clientEmail;
    if (email == null) return;
    setState(() => _placing = true);
    final valid = await OtpService.verify(email, _otpCtrl.text.trim());
    if (!valid) {
      setState(() { _placing = false; _otpError = 'Código incorrecto o expirado. Solicita uno nuevo.'; });
      return;
    }
    await _placeOrder();
  }

  Future<void> _lookupRif() async {
    final rif = _rifCtrl.text.trim();
    if (rif.isEmpty) return;
    setState(() { _rifTouched = true; });
    if (_normalizedRif.length < 9) {
      setState(() => _lookupError = 'RIF incompleto');
      return;
    }
    setState(() { _lookingUp = true; _lookupError = null; });
    try {
      final client = await SupabaseService.getPublicClientByRif(widget.userId, rif);
      setState(() {
        _lookingUp = false;
        if (client != null) {
          _clientName  = client.name;
          _clientPhone = client.phone;
          _clientEmail = client.email;
          _clientId    = client.id;
          _lookupError = null;
        } else {
          _clientName  = null;
          _clientPhone = null;
          _clientEmail = null;
          _clientId    = null;
          _lookupError = 'No se encontró ningún cliente con ese RIF.';
        }
      });
    } catch (e) {
      setState(() { _lookingUp = false; _lookupError = e.toString(); });
    }
  }

  Future<void> _placeOrder() async {
    if (widget.cart.isEmpty) return;
    setState(() => _placing = true);
    try {
      final items = widget.cart.map((e) => PedidoItem(
        productId:   e.product.id,
        productName: e.product.name,
        productSku:  e.product.sku,
        quantity:    e.quantity,
        unitPrice:   e.product.price,
      )).toList();

      final total = widget.cart.fold<double>(0, (s, e) => s + e.product.price * e.quantity);

      final pedido = await SupabaseService.insertPublicPedido(
        userId:      widget.userId,
        clientName:  _clientName,
        clientRif:   _rifCtrl.text.trim().isEmpty ? null : _rifCtrl.text.trim().toUpperCase(),
        clientPhone: _clientPhone,
        clientEmail: _clientEmail,
        clientId:    _clientId,
        total:       total,
        notes:       _notesCtrl.text.trim().isEmpty ? null : _notesCtrl.text.trim(),
        items:       items,
      );

      if (_sellerId != null && pedido.id != null) {
        try {
          await SupabaseService.setPublicPedidoSeller(pedido.id!, _sellerId!);
        } catch (_) {}
      }

      // Enviar email de confirmación al cliente
      if (_clientEmail != null) {
        final sym = widget.company?['currency_code'] == 'ves' ? 'Bs.'
            : widget.company?['currency_code'] == 'cop' ? 'COP \$' : '\$';
        double rate = 1.0;
        if (widget.company?['currency_code'] == 'cop') rate = (widget.company?['cop_rate'] as num?)?.toDouble() ?? 1.0;
        if (widget.company?['currency_code'] == 'ves') rate = (widget.company?['ves_rate'] as num?)?.toDouble() ?? 1.0;
        final fmtNum = NumberFormat('#,##0.00', 'es');
        OtpService.sendOrderConfirmation(
          email: _clientEmail!,
          companyName: widget.company?['company_name'] as String?,
          companyLogoUrl: widget.company?['company_logo_url'] as String?,
          orderNum: pedido.id as int?,
          clientName: _clientName,
          items: widget.cart.map((e) => {
            'name': e.product.name,
            'qty': e.quantity,
            'price': '$sym${fmtNum.format(e.product.price * e.quantity * rate)}',
          }).toList(),
          total: '$sym${fmtNum.format(total * rate)}',
          notes: _notesCtrl.text.trim().isEmpty ? null : _notesCtrl.text.trim(),
        );
      }

      widget.onOrderPlaced();
    } catch (e) {
      if (mounted) {
        setState(() => _placing = false);
        NotificationHelper.showError(context, message: 'Error al enviar pedido: $e');
      }
    }
  }

  /// Buscador para añadir más productos sin salir del carrito. Solo se usa
  /// en la columna de productos en escritorio.
  Widget _buildProductSearch(ColorScheme cs) {
    final results = _productSearchResults;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          controller: _productSearchCtrl,
          decoration: InputDecoration(
            labelText: 'Añadir otro producto',
            hintText: 'Buscar por nombre o código',
            prefixIcon: const Icon(Icons.search_rounded, size: 20),
            isDense: true,
            border: const OutlineInputBorder(),
            suffixIcon: _productSearchCtrl.text.isEmpty
                ? null
                : IconButton(
                    icon: const Icon(Icons.close_rounded, size: 18),
                    onPressed: () => setState(_productSearchCtrl.clear),
                  ),
          ),
          onChanged: (_) => setState(() {}),
        ),
        if (results.isNotEmpty)
          Container(
            margin: const EdgeInsets.only(top: 6),
            decoration: BoxDecoration(
              border: Border.all(color: cs.outlineVariant),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: results.map((p) {
                return ListTile(
                  dense: true,
                  title: Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: Text(widget.priceFormatter(p), style: TextStyle(color: cs.primary)),
                  trailing: Icon(Icons.add_circle_outline_rounded, color: cs.primary),
                  onTap: () => _addProductToCart(p),
                );
              }).toList(),
            ),
          )
        else if (_productSearchCtrl.text.trim().isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text('Sin resultados', style: TextStyle(color: cs.onSurfaceVariant, fontSize: 12)),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final total = widget.cart.fold<double>(0, (s, e) => s + e.product.price * e.quantity);

    final sym = widget.company?['currency_code'] == 'ves' ? 'Bs.'
        : widget.company?['currency_code'] == 'cop' ? 'COP \$' : '\$';
    double rate = 1.0;
    if (widget.company?['currency_code'] == 'cop') rate = (widget.company?['cop_rate'] as num?)?.toDouble() ?? 1.0;
    if (widget.company?['currency_code'] == 'ves') rate = (widget.company?['ves_rate'] as num?)?.toDouble() ?? 1.0;
    final fmt = NumberFormat('#,##0.00', 'es');
    String fmtTotal(double v) => '$sym${fmt.format(v * rate)}';

    final productChildren = <Widget>[

                // Artículos del carrito
                ...widget.cart.map((e) => Card(
                  margin: const EdgeInsets.only(bottom: 8),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(e.product.name,
                                  style: const TextStyle(fontWeight: FontWeight.w600)),
                              Text(widget.priceFormatter(e.product),
                                  style: TextStyle(color: cs.primary, fontSize: 13)),
                            ],
                          ),
                        ),
                        // Controles de cantidad
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _QtyBtn(
                              icon: Icons.remove_rounded,
                              onTap: () {
                                setState(() {
                                  if (e.quantity > 1) {
                                    e.quantity--;
                                  } else {
                                    widget.cart.remove(e);
                                  }
                                });
                                widget.onCartChanged();
                              },
                            ),
                            SizedBox(
                              width: 32,
                              child: Text('${e.quantity}',
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(fontWeight: FontWeight.bold)),
                            ),
                            _QtyBtn(
                              icon: Icons.add_rounded,
                              onTap: () {
                                setState(() => e.quantity++);
                                widget.onCartChanged();
                              },
                            ),
                          ],
                        ),
                        const SizedBox(width: 12),
                        Text(fmtTotal(e.product.price * e.quantity),
                            style: TextStyle(fontWeight: FontWeight.bold, color: cs.primary)),
                      ],
                    ),
                  ),
                )),

                const SizedBox(height: 8),
                // Total
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                  decoration: BoxDecoration(
                    color: cs.primaryContainer,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text('Total del pedido', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                      Text(fmtTotal(total),
                          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18, color: cs.primary)),
                    ],
                  ),
                ),
    ];

    final formFields = <Widget>[
                Text('Tus datos', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15, color: cs.onSurface)),
                const SizedBox(height: 12),

                // RIF lookup
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _rifCtrl,
                        inputFormatters: [_RifFormatter()],
                        keyboardType: TextInputType.text,
                        textCapitalization: TextCapitalization.characters,
                        enabled: !_otpSent,
                        decoration: InputDecoration(
                          labelText: 'RIF *',
                          hintText: 'Ej: V-12.345.678-9',
                          border: const OutlineInputBorder(),
                          isDense: true,
                          errorText: _rifTouched && _rifCtrl.text.isEmpty
                              ? 'El RIF es obligatorio'
                              : _lookupError,
                          suffixIcon: _lookingUp
                              ? const Padding(
                                  padding: EdgeInsets.all(12),
                                  child: SizedBox(width: 16, height: 16,
                                      child: CircularProgressIndicator(strokeWidth: 2)),
                                )
                              : _clientName != null
                                  ? Icon(Icons.check_circle_rounded, color: Theme.of(context).brightness == Brightness.dark ? Colors.green.shade300 : Colors.green)
                                  : null,
                        ),
                        onSubmitted: (_) => _lookupRif(),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      onPressed: (_lookingUp || _otpSent) ? null : _lookupRif,
                      style: FilledButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: const Text('Buscar'),
                    ),
                  ],
                ),

                if (_clientName != null) ...[
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: cs.secondaryContainer,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(children: [
                          Icon(Icons.check_circle_rounded, size: 16, color: cs.secondary),
                          const SizedBox(width: 6),
                          Text('Cliente encontrado',
                              style: TextStyle(color: cs.secondary, fontWeight: FontWeight.bold, fontSize: 12)),
                        ]),
                        const SizedBox(height: 6),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.baseline,
                          textBaseline: TextBaseline.alphabetic,
                          children: [
                            Flexible(
                              child: Text(_clientName!,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
                            ),
                            if (_clientPhone != null) ...[
                              const SizedBox(width: 8),
                              Text(_clientPhone!,
                                  style: TextStyle(fontSize: 13, color: cs.onSecondaryContainer)),
                            ],
                          ],
                        ),
                        if (_clientEmail != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Text(_clientEmail!, style: TextStyle(fontSize: 13, color: cs.onSecondaryContainer)),
                          ),
                      ],
                    ),
                  ),
                ],

                const SizedBox(height: 16),
                TextField(
                  controller: _notesCtrl,
                  minLines: 1,
                  maxLines: 2,
                  enabled: !_otpSent,
                  decoration: const InputDecoration(
                    labelText: 'Notas del pedido (opcional)',
                    hintText: 'Ej: Entregar en la tarde, embalaje especial...',
                    border: OutlineInputBorder(),
                    isDense: true,
                    alignLabelWithHint: true,
                  ),
                ),

                // ── Sección verificación email ──
                const SizedBox(height: 24),
                const Divider(),
                const SizedBox(height: 12),
                Row(children: [
                  Icon(Icons.verified_user_outlined, size: 18, color: cs.primary),
                  const SizedBox(width: 8),
                  Text('Verificación de identidad',
                      style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15, color: cs.onSurface)),
                ]),
                const SizedBox(height: 8),

                if (_clientEmail == null) ...[
                  // Sin email registrado — no puede continuar
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: cs.errorContainer,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Row(children: [
                      Icon(Icons.warning_amber_rounded, color: cs.error, size: 20),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          _clientName != null
                              ? 'Tu cuenta no tiene correo electrónico registrado. Contacta al vendedor para registrarlo.'
                              : 'Ingresa tu RIF para verificar tu identidad.',
                          style: TextStyle(fontSize: 13, color: cs.onErrorContainer),
                        ),
                      ),
                    ]),
                  ),
                ] else if (!_otpSent) ...[
                  // Email encontrado — mostrar enmascarado + botón enviar
                  Text('Enviaremos un código de verificación al correo registrado en tu cuenta.',
                      style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Icon(Icons.email_outlined, size: 18, color: cs.onSurfaceVariant),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                          decoration: BoxDecoration(
                            color: cs.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: cs.outlineVariant),
                          ),
                          child: Text(
                            _maskEmail(_clientEmail!),
                            style: TextStyle(fontWeight: FontWeight.w600, color: cs.onSurface, letterSpacing: 0.5),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(
                        onPressed: _sendingOtp ? null : _sendOtp,
                        style: FilledButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        child: _sendingOtp
                            ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                            : const Text('Enviar código'),
                      ),
                    ],
                  ),
                  if (_otpError != null) ...[
                    const SizedBox(height: 6),
                    Text(_otpError!, style: TextStyle(color: cs.error, fontSize: 12)),
                  ],
                ] else ...[
                  // Código enviado — ingresar OTP
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: cs.primaryContainer.withOpacity(0.4),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: cs.primary.withOpacity(0.3)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(children: [
                          Icon(Icons.mark_email_read_outlined, size: 16, color: cs.primary),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              'Código enviado a ${_maskEmail(_clientEmail!)}',
                              style: TextStyle(fontSize: 12, color: cs.primary, fontWeight: FontWeight.w600),
                            ),
                          ),
                          TextButton(
                            onPressed: () => setState(() { _otpSent = false; _otpError = null; _otpCtrl.clear(); }),
                            style: TextButton.styleFrom(
                              padding: EdgeInsets.zero,
                              minimumSize: Size.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            child: const Text('Reenviar', style: TextStyle(fontSize: 12)),
                          ),
                        ]),
                        const SizedBox(height: 12),
                        TextField(
                          controller: _otpCtrl,
                          keyboardType: TextInputType.number,
                          maxLength: 6,
                          textAlign: TextAlign.center,
                          style: const TextStyle(fontSize: 28, fontWeight: FontWeight.bold, letterSpacing: 10),
                          decoration: InputDecoration(
                            hintText: '------',
                            counterText: '',
                            border: const OutlineInputBorder(),
                            isDense: true,
                            errorText: _otpError,
                            filled: true,
                            fillColor: cs.surface,
                          ),
                          onChanged: (_) => setState(() => _otpError = null),
                        ),
                        if (_sellers.isNotEmpty) ...[
                          const SizedBox(height: 14),
                          DropdownButtonFormField<int>(
                            value: _sellerId,
                            isExpanded: true,
                            decoration: const InputDecoration(
                              labelText: 'Vendedor que te atiende *',
                              isDense: true,
                              prefixIcon: Icon(Icons.badge_outlined, size: 18),
                            ),
                            items: _sellers
                                .map((s) => DropdownMenuItem(value: s.id, child: Text(s.name)))
                                .toList(),
                            onChanged: (v) => setState(() => _sellerId = v),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],

                const SizedBox(height: 24),
    ];

    final submitButton = FilledButton.icon(
      onPressed: (widget.cart.isEmpty || _placing || _normalizedRif.length < 9 || _clientEmail == null || !_otpSent || _otpCtrl.text.length < 6 || (_sellers.isNotEmpty && _sellerId == null))
          ? null
          : _verifyAndPlace,
      icon: _placing
          ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
          : const Icon(Icons.send_rounded),
      label: Text(_placing ? 'Enviando...' : 'Confirmar y enviar pedido'),
      style: FilledButton.styleFrom(
        minimumSize: const Size(double.infinity, 50),
        textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
      ),
    );

    // Siempre a pantalla completa (no modal): la lista scrollea de forma
    // independiente del formulario/botón, así que abrir el teclado (RIF,
    // notas, OTP) o tener 30-50 productos en el carrito nunca "encoge" ni
    // esconde nada.
    final isWide = MediaQuery.of(context).size.width >= 900;

    Widget body;
    if (isWide) {
      // Escritorio: dos columnas — productos (con su propio scroll) a la
      // izquierda, datos/verificación a la derecha. Centradas con un ancho
      // máximo para que no queden estiradas de punta a punta en monitores
      // grandes.
      body = Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1100),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
                      child: _buildProductSearch(cs),
                    ),
                    Expanded(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.all(20),
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: productChildren),
                      ),
                    ),
                  ],
                ),
              ),
              VerticalDivider(width: 1, color: cs.outlineVariant),
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start, children: formFields),
                ),
              ),
            ],
          ),
        ),
      );
    } else {
      body = SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [...productChildren, const SizedBox(height: 24), ...formFields],
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(title: const Text('Tu pedido')),
      body: SafeArea(bottom: false, child: body),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: EdgeInsets.fromLTRB(16, 8, 16, isWide ? 16 : 12),
          child: isWide
              // Ni Center ni Align sirven aquí: bottomNavigationBar da alto
              // "loose" (no acotado) a su hijo, y ambos intentan expandirse
              // al máximo en el eje sin límite, lo que revienta el layout
              // de todo el frame (pantalla en blanco, sin error visible).
              // Row sí funciona: su alto siempre es el intrínseco del hijo.
              ? Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [SizedBox(width: 320, child: submitButton)],
                )
              : submitButton,
        ),
      ),
    );
  }
}

class _QtyBtn extends StatelessWidget {
  final IconData icon;
  final VoidCallback onTap;
  const _QtyBtn({required this.icon, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(6),
      child: Container(
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(
          border: Border.all(color: cs.outlineVariant),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Icon(icon, size: 16),
      ),
    );
  }
}

// ─── Toggle Button ──────────────────────────────────────────────────────────────

class _ToggleBtn extends StatelessWidget {
  final IconData icon;
  final bool active;
  final VoidCallback onTap;
  const _ToggleBtn({required this.icon, required this.active, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(6),
      child: Container(
        padding: const EdgeInsets.all(7),
        color: active ? cs.onSurface : Colors.transparent,
        child: Icon(icon, size: 18, color: active ? cs.surface : cs.onSurfaceVariant),
      ),
    );
  }
}


/// Barra de búsqueda y filtros que se queda fija arriba al desplazar el catálogo.
class _ToolbarDelegate extends SliverPersistentHeaderDelegate {
  final double extent;
  final Color color;
  final Color border;
  final Widget child;
  _ToolbarDelegate({required this.extent, required this.color, required this.border, required this.child});

  @override
  double get minExtent => extent;
  @override
  double get maxExtent => extent;

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) => Container(
        decoration: BoxDecoration(
          color: color,
          border: Border(bottom: BorderSide(color: border.withAlpha(overlapsContent ? 255 : 90))),
          boxShadow: overlapsContent ? const [BoxShadow(color: Color(0x14000000), blurRadius: 8, offset: Offset(0, 2))] : null,
        ),
        child: child,
      );

  @override
  bool shouldRebuild(covariant _ToolbarDelegate old) => true;
}
