import '../utils/document_email.dart';
import '../widgets/pager_bar.dart';
import 'mostrario_por_vendedor_screen.dart';
import 'dart:io';

import 'package:flutter/material.dart';
import '../services/role_session.dart';
import 'package:intl/intl.dart';
import 'mostrario_transfer.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../widgets/collapsible_header.dart';
import '../widgets/filter_select_box.dart';
import '../models/product.dart';
import '../providers/currency_provider.dart';
import '../providers/inventory_provider.dart';
import '../services/supabase_service.dart';
import '../services/product_export_service.dart';
import 'add_edit_product_screen.dart';
import 'inventario_transito_tab.dart';
import '../utils/format_utils.dart';
import '../utils/notification_helper.dart';
import '../widgets/price_text.dart';
import 'product_order_screen.dart';
import '../widgets/stock_baja_dialog.dart';
import '../widgets/search_field_box.dart';

/// Los 3 depósitos que se pueden elegir en "Imprimir / Exportar" del Inventario.
enum _InvSource { principal, transito, muestras }

extension on _InvSource {
  String get label => switch (this) {
        _InvSource.principal => 'Inventario principal',
        _InvSource.transito => 'En tránsito',
        _InvSource.muestras => 'Muestras por vendedor',
      };

  /// Una sola palabra, para el encabezado de la columna en el reporte comparativo (si no, con el nombre
  /// completo, la columna queda muy ancha o el encabezado se parte en varias líneas).
  String get shortLabel => switch (this) {
        _InvSource.principal => 'Principal',
        _InvSource.transito => 'Tránsito',
        _InvSource.muestras => 'Muestras',
      };
}

class ProductListScreen extends StatefulWidget {
  // Cuando se pasa un token, la pantalla carga los productos por el enlace
  // de demo (sin sesión) y queda en modo de solo lectura: sin botón
  // "Nuevo", sin menú "Gestionar", sin pestaña de Catálogo, y sin las
  // acciones (entrada/salida/activar) de cada fila.
  final String? demoToken;
  final bool viewerMode;
  const ProductListScreen({super.key, this.demoToken, this.viewerMode = false});

  @override
  State<ProductListScreen> createState() => _ProductListScreenState();
}

class _ProductListScreenState extends State<ProductListScreen>
    with SingleTickerProviderStateMixin {
  final _searchController = TextEditingController();
  String? _selectedCategory;
  String? _selectedMarca;
  // null = todos, true = solo activos, false = solo inactivos
  bool? _activeFilter;
  _StockFilter _stockFilter = _StockFilter.todos;
  late TabController _tabController;
  bool _alertsBannerExpanded = false;
  Set<int>? _withMov; // productos con movimientos: no se pueden eliminar
  Map<int, int>? _reserved; // unidades apartadas en pedidos sin facturar (null = sin acceso)
  Map<int, int>? _mos; // unidades del mostrario por producto (solo oficina y administrador; null = sin acceso)
  Map<int, int>? _transitoQty; // unidades en tránsito por producto, para "Imprimir / Exportar" (null = aún no cargado)
  Map<int, int>? _muestrasQty; // unidades en el mostrario de todos los vendedores por producto, para "Imprimir / Exportar" (null = aún no cargado)
  _SortField _sortField = _SortField.orden; // el orden del catálogo (por línea); se puede cambiar
  bool _sortAsc = true;
  int _pageSize = PagerBar.initialSize(20); // en celular abre en 5
  int _page = 0;

  bool get _isDemo => widget.demoToken != null || widget.viewerMode;
  // El enlace de demo anónimo (sin login) usa un layout simplificado;
  // la cuenta viewer (con login real) muestra el panel completo tal
  // cual, para que se vea idéntico al de una cuenta normal.
  bool get _hideChrome => widget.demoToken != null;
  List<Product> _demoProducts = [];
  bool _demoLoading = true;

  // Filtros de Inventario, recordados por dispositivo: la próxima vez que
  // se abra la pantalla, aparece con los mismos filtros que se dejaron la
  // última vez (ej. si se filtró a "Activo", sigue así al volver).
  static const _kPrefCategory = 'inv_filter_category';
  static const _kPrefMarca = 'inv_filter_marca';
  static const _kPrefActive = 'inv_filter_active';
  static const _kPrefStock = 'inv_filter_stock';

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: _hideChrome ? 1 : 3, vsync: this);
    // solo cuando cambia el texto (no al poner el cursor), para no redibujar toda la lista en cada toque
    var lastSearch = _searchController.text;
    _searchController.addListener(() {
      if (_searchController.text == lastSearch) return;
      lastSearch = _searchController.text;
      setState(() { _page = 0; });
    });
    if (_isDemo) _loadDemo();
    _loadFilterPrefs();
    _loadMovIds();
    _loadMostrario();
  }

  Future<void> _loadReserved() async {
    if (_isDemo || widget.viewerMode) return;
    try {
      final m = await SupabaseService.getProductsReserved();
      if (mounted) setState(() => _reserved = {for (final e in m.entries) e.key: e.value.reserved});
    } catch (_) {
      // sin acceso: no ven el apartado
    }
  }

  /// Pedidos que tienen apartado este producto: quién, cuánto y en qué estado.
  Future<void> _showReservations(Product p) async {
    List<Map<String, dynamic>> rows;
    try {
      rows = await SupabaseService.getProductReservations(p.id!);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No se pudo cargar el detalle del apartado.')));
      return;
    }
    if (!mounted) return;
    const labels = {'nuevo': 'Nuevo', 'aprobado': 'Aprobado', 'preparando': 'Preparando', 'preparado': 'Preparado'};
    final box = p.unitsPerBox > 1 ? p.unitsPerBox : 1;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Apartado de ${p.sku}'),
        content: SizedBox(
          width: 420,
          child: rows.isEmpty
              ? const Text('Ningún pedido tiene este producto apartado.')
              : SingleChildScrollView(
                  child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('Existencia: ${fmtQty(p.quantity)} unidades · apartado: ${fmtQty(_reserved?[p.id] ?? 0)} · disponible: ${fmtQty(p.quantity - (_reserved?[p.id] ?? 0))}',
                        style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                    const SizedBox(height: 10),
                    for (final r in rows)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Text(
                          'Pedido #${r['pedido_id']} · ${labels[r['status']] ?? r['status']} · ${r['client_name'] ?? ''}'
                          '${(r['seller_name'] ?? '').toString().isEmpty ? '' : ' · ${r['seller_name']}'} · '
                          '${r['qty']} ${box > 1 ? 'caja${(r['qty'] as num) == 1 ? '' : 's'}' : 'u'}',
                          style: const TextStyle(fontSize: 12.5),
                        ),
                      ),
                  ]),
                ),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cerrar'))],
      ),
    );
  }

  Future<void> _loadMostrario() async {
    if (_isDemo || widget.viewerMode) return;
    _loadReserved();
    try {
      final rows = await SupabaseService.getMostrario();
      if (mounted) setState(() => _mos = {for (final r in rows) (r['product_id'] as num).toInt(): (r['mostrario'] as num?)?.toInt() ?? 0});
    } catch (_) {
      // sin acceso (vendedor, almacén…): no ven el mostrario
    }
  }

  /// Unidades en tránsito (pre-factura + confirmadas) por producto, para el reporte comparativo del "Imprimir / Exportar".
  Future<Map<int, int>> _loadTransitoQty() async {
    final rows = await SupabaseService.getInventarioEnTransito();
    final m = <int, int>{};
    for (final r in rows) {
      final id = (r['product_id'] as num?)?.toInt();
      if (id == null) continue;
      m[id] = (m[id] ?? 0) + ((r['quantity'] as num?) ?? 0).toInt();
    }
    return m;
  }

  /// Unidades en el mostrario de TODOS los vendedores (sumadas), por producto, para el mismo reporte comparativo.
  Future<Map<int, int>> _loadMuestrasQtyTodos() async {
    final rows = await SupabaseService.getMostrarioPorVendedor();
    final m = <int, int>{};
    for (final r in rows) {
      final id = (r['product_id'] as num?)?.toInt();
      if (id == null) continue;
      m[id] = (m[id] ?? 0) + ((r['quantity'] as num?) ?? 0).toInt();
    }
    return m;
  }

  Future<void> _loadMovIds() async {
    if (_isDemo) return;
    try {
      final ids = await SupabaseService.getProductIdsWithMovements();
      if (mounted) setState(() => _withMov = ids);
    } catch (_) {}
  }

  // solo los productos que nunca tuvieron movimientos se pueden eliminar
  bool _canDelete(Product p) => !_isDemo && _withMov != null && p.id != null && !_withMov!.contains(p.id);

  Future<void> _loadFilterPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    final activeStr = prefs.getString(_kPrefActive);
    final stockStr = prefs.getString(_kPrefStock);
    setState(() {
      _selectedCategory = prefs.getString(_kPrefCategory);
      _selectedMarca = prefs.getString(_kPrefMarca);
      _activeFilter = activeStr == null ? null : activeStr == 'true';
      _stockFilter = _StockFilter.values
          .firstWhere((s) => s.name == stockStr, orElse: () => _StockFilter.todos);
    });
  }

  Future<void> _saveFilterPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    if (_selectedCategory == null) {
      await prefs.remove(_kPrefCategory);
    } else {
      await prefs.setString(_kPrefCategory, _selectedCategory!);
    }
    if (_selectedMarca == null) {
      await prefs.remove(_kPrefMarca);
    } else {
      await prefs.setString(_kPrefMarca, _selectedMarca!);
    }
    if (_activeFilter == null) {
      await prefs.remove(_kPrefActive);
    } else {
      await prefs.setString(_kPrefActive, _activeFilter.toString());
    }
    await prefs.setString(_kPrefStock, _stockFilter.name);
  }

  Future<void> _loadDemo() async {
    final data = widget.viewerMode
        ? await SupabaseService.getViewerProducts()
        : await SupabaseService.getDemoProducts(widget.demoToken!);
    if (!mounted) return;
    setState(() {
      _demoProducts = data;
      _demoLoading = false;
    });
  }

  @override
  void dispose() {
    _tabController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  List<Product> _filterProducts(List<Product> source) {
    final searchQuery = _searchController.text.toLowerCase();
    final result = source.where((product) {
      // Filtro de búsqueda
      final matchesSearch = searchQuery.isEmpty ||
          product.name.toLowerCase().contains(searchQuery) ||
          product.sku.toLowerCase().contains(searchQuery);

      // Filtro de categoría
      final matchesCategory = _selectedCategory == null ||
          product.category == _selectedCategory;

      // Filtro de marca
      final matchesMarca = _selectedMarca == null || product.marca == _selectedMarca;

      // Filtro de estado (activo/inactivo)
      final matchesActive = _activeFilter == null || product.active == _activeFilter;

      // Filtro de nivel de stock
      final matchesStock = switch (_stockFilter) {
        _StockFilter.todos => true,
        _StockFilter.conExistencia => product.quantity > 0,
        _StockFilter.agotado => product.quantity <= 0,
        _StockFilter.bajo => product.quantity > 0 && product.quantity <= product.minStock,
      };

      return matchesSearch && matchesCategory && matchesMarca && matchesActive && matchesStock;
    }).toList();

    int cmp;
    switch (_sortField) {
      case _SortField.orden:
        result.sort((a, b) {
          final x = a.sortOrder ?? 1 << 30, y = b.sortOrder ?? 1 << 30;
          cmp = x != y ? x.compareTo(y) : a.name.compareTo(b.name);
          return _sortAsc ? cmp : -cmp;
        });
        break;
      case _SortField.nombre:
        result.sort((a, b) {
          cmp = a.name.compareTo(b.name);
          return _sortAsc ? cmp : -cmp;
        });
        break;
      case _SortField.stock:
        result.sort((a, b) {
          cmp = a.quantity.compareTo(b.quantity);
          return _sortAsc ? cmp : -cmp;
        });
        break;
      case _SortField.precio:
        result.sort((a, b) {
          cmp = a.price.compareTo(b.price);
          return _sortAsc ? cmp : -cmp;
        });
        break;
      case _SortField.sku:
        result.sort((a, b) {
          cmp = a.sku.toLowerCase().compareTo(b.sku.toLowerCase());
          return _sortAsc ? cmp : -cmp;
        });
        break;
      case _SortField.categoria:
        result.sort((a, b) {
          cmp = a.category.toLowerCase().compareTo(b.category.toLowerCase());
          return _sortAsc ? cmp : -cmp;
        });
        break;
      case _SortField.marca:
        result.sort((a, b) {
          cmp = a.marca.toLowerCase().compareTo(b.marca.toLowerCase());
          return _sortAsc ? cmp : -cmp;
        });
        break;
      case _SortField.unidad:
        // Unidades sueltas: lo que sobra después de armar cajas completas.
        int loose(Product x) => x.unitsPerBox > 1 ? x.looseCount : (_soldByUnit(x) ? x.quantity : 0);
        result.sort((a, b) {
          cmp = loose(a).compareTo(loose(b));
          return _sortAsc ? cmp : -cmp;
        });
        break;
    }
    return result;
  }

  List<ProductExportRow> _toExportRows(List<Product> list) => list
      .map((p) => ProductExportRow(
            sku: p.sku,
            name: p.name,
            category: p.category,
            marca: p.marca,
            quantity: p.quantity,
            minStock: p.minStock,
            price: p.price,
            active: p.active,
            unitCost: p.averageCost,
            unitsPerBox: p.unitsPerBox,
            soldByUnit: _soldByUnit(p),
            looseUnits: _mos == null ? null : (_mos![p.id] ?? 0),
            price2: !_seesAllPrices ? 0 : p.priceMayor2, // sin ser administrador solo rige el Mayor 1; todos los productos (también los detallados) muestran todas las listas
            priceGran: !_seesAllPrices ? 0 : p.priceGranMayor,
          ))
      .toList();

  /// Encabezados y filas (ya formateadas) del reporte comparativo de "Imprimir / Exportar" cuando se eligen
  /// 2 o 3 depósitos: una columna de cantidad por cada depósito elegido, más una columna de total cuando son
  /// varios. La última fila es el total general.
  (List<String>, List<List<String>>) _buildInvComparisonTable(List<Product> list, Set<_InvSource> selInv, bool sortBySku) {
    final ordered = [_InvSource.principal, _InvSource.transito, _InvSource.muestras].where(selInv.contains).toList();
    final multi = ordered.length > 1;
    // Junto al Principal también sale "Detallados" (las unidades sueltas del mostrario de oficina), igual
    // que la pareja Existencia/Detallados del reporte normal -- el Principal solo no refleja toda la
    // existencia disponible de ese producto.
    final showDetallados = ordered.contains(_InvSource.principal);
    final headers = [
      'SKU', 'Producto',
      for (final s in ordered) ...[s.shortLabel.toUpperCase(), if (s == _InvSource.principal && showDetallados) 'DETALLADOS'],
      if (multi) 'TOTAL',
    ];
    final sorted = [...list]..sort((a, b) => sortBySku ? a.sku.toLowerCase().compareTo(b.sku.toLowerCase()) : a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    final nf = NumberFormat('#,##0', 'es');
    int qtyFor(_InvSource s, Product p) => switch (s) {
          _InvSource.principal => p.quantity,
          _InvSource.transito => _transitoQty?[p.id] ?? 0,
          _InvSource.muestras => _muestrasQty?[p.id] ?? 0,
        };
    // Los que vienen en caja se muestran en cajas completas (igual que la columna "Existencia" del reporte
    // normal); los que se venden por unidad se quedan en unidades.
    String fmtQty(int units, Product p) => nf.format(p.unitsPerBox > 1 ? units ~/ p.unitsPerBox : units);
    final numCols = ordered.length + (showDetallados ? 1 : 0);
    final totals = List<int>.filled(numCols, 0);
    final rows = <List<String>>[];
    for (final p in sorted) {
      final raw = <int>[]; // unidades crudas de cada columna mostrada, en el mismo orden que headers
      final cells = <String>[];
      for (final s in ordered) {
        final q = qtyFor(s, p);
        raw.add(q);
        cells.add(fmtQty(q, p));
        if (s == _InvSource.principal && showDetallados) {
          final d = _mos?[p.id] ?? 0;
          raw.add(d);
          cells.add(nf.format(d)); // ya son unidades sueltas, sin convertir a cajas
        }
      }
      for (var i = 0; i < raw.length; i++) {
        totals[i] += raw[i];
      }
      rows.add([p.sku, p.active ? p.name : '${p.name} (Inactivo)', ...cells, if (multi) fmtQty(raw.fold<int>(0, (a, b) => a + b), p)]);
    }
    rows.add(['', 'TOTAL (${sorted.length} productos)', for (final t in totals) nf.format(t), if (multi) nf.format(totals.fold<int>(0, (a, b) => a + b))]);
    return (headers, rows);
  }

  void _showPrintSheet(List<Product> screenList, List<Product> list) {
    var groupBy = ProductGroupBy.categoria;
    var sortBySku = false;
    final selCols = {...ProductExportService.selectedCols};
    // al abrir, imprime exactamente lo que se ve en pantalla; al tocar un filtro de aquí se arma la lista desde todos los productos
    var useScreen = true;
    var stockSel = _stockFilter;
    final categorias = list.map((p) => p.category).where((c) => c.isNotEmpty).toSet().toList()..sort();
    final marcas = list.map((p) => p.marca).where((m) => m.isNotEmpty).toSet().toList()..sort();
    // Todo seleccionado por defecto: al abrir, imprime la misma lista que
    // ya se ve en pantalla; desde aquí se puede acotar a una sola
    // categoría/marca/estado, o dejar varias para que salgan agrupadas.
    final selCategorias = categorias.toSet();
    final selMarcas = marcas.toSet();
    final selEstados = <bool>{true, false};
    final isDesktop = MediaQuery.of(context).size.width >= 760;
    var selInv = <_InvSource>{_InvSource.principal};
    var loadingTransito = false;
    var loadingMuestras = false;

    Widget builder(BuildContext ctx, StateSetter setModal) {
      // Comparando 2+ depósitos (o solo uno que no sea el principal): reporte reducido de cantidades por columna, sin agrupar ni elegir columnas de precio.
      final cmp = selInv.length > 1 || !selInv.contains(_InvSource.principal);

      Future<void> toggleInv(_InvSource s) async {
        if (selInv.contains(s)) {
          if (selInv.length == 1) return; // al menos un depósito debe quedar elegido
          setModal(() => selInv.remove(s));
          return;
        }
        if (s == _InvSource.transito && _transitoQty == null) {
          setModal(() => loadingTransito = true);
          final m = await _loadTransitoQty();
          if (!mounted) return;
          setModal(() {
            _transitoQty = m;
            loadingTransito = false;
            selInv.add(s);
          });
          return;
        }
        if (s == _InvSource.muestras && _muestrasQty == null) {
          setModal(() => loadingMuestras = true);
          final m = await _loadMuestrasQtyTodos();
          if (!mounted) return;
          setModal(() {
            _muestrasQty = m;
            loadingMuestras = false;
            selInv.add(s);
          });
          return;
        }
        setModal(() => selInv.add(s));
      }

      bool stockOk(Product p) => switch (stockSel) {
            _StockFilter.todos => true,
            _StockFilter.conExistencia => p.quantity > 0,
            _StockFilter.agotado => p.quantity <= 0,
            _StockFilter.bajo => p.quantity > 0 && p.quantity <= p.minStock,
          };
      List<Product> applyFilters() => useScreen
          ? screenList
          : list
              .where((p) =>
                  (p.category.isEmpty || selCategorias.contains(p.category)) &&
                  (p.marca.isEmpty || selMarcas.contains(p.marca)) &&
                  selEstados.contains(p.active) &&
                  stockOk(p))
              .toList();

      Future<void> runCombined(Future<void> Function(List<String>, List<List<String>>) action) async {
        Navigator.pop(ctx);
        final (headers, rows) = _buildInvComparisonTable(applyFilters(), selInv, sortBySku);
        try {
          await action(headers, rows);
        } catch (_) {
          if (!mounted) return;
          NotificationHelper.showError(context, message: 'No se pudo completar la acción');
        }
      }

      Future<void> run(Future<void> Function(List<ProductExportRow>, ProductGroupBy) action) async {
        Navigator.pop(ctx);
        final rows = _toExportRows(applyFilters());
        ProductExportService.sortBySku = sortBySku;
        ProductExportService.selectedCols = {...selCols};
        try {
          await action(rows, groupBy);
        } catch (_) {
          if (!mounted) return;
          NotificationHelper.showError(context, message: 'No se pudo completar la acción');
        }
      }

      Widget filterChip(String label, bool selected, VoidCallback onTap) {
        final cs = Theme.of(ctx).colorScheme;
        return FilterChip(
          label: Text(label, style: const TextStyle(fontSize: 12)),
          selected: selected,
          onSelected: (_) {
            if (useScreen) setModal(() => useScreen = false);
            onTap();
          },
          visualDensity: VisualDensity.compact,
          selectedColor: cs.primaryContainer.withAlpha(useScreen ? 50 : 120),
          checkmarkColor: cs.primary,
        );
      }

      Widget groupOption(ProductGroupBy g, String label, IconData icon) {
        final selected = groupBy == g;
        final cs = Theme.of(ctx).colorScheme;
        return GestureDetector(
          onTap: () => setModal(() => groupBy = g),
          child: Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: selected ? cs.primaryContainer.withAlpha(90) : cs.surfaceContainerHighest.withAlpha(90),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: selected ? cs.primary : Colors.transparent, width: 1.4),
            ),
            child: Row(
              children: [
                Icon(icon, size: 18, color: selected ? cs.primary : cs.onSurfaceVariant),
                const SizedBox(width: 10),
                Text(label,
                    style: TextStyle(
                        fontWeight: FontWeight.w600, color: selected ? cs.primary : cs.onSurface)),
                const Spacer(),
                if (selected) Icon(Icons.check_circle_rounded, size: 18, color: cs.primary),
              ],
            ),
          ),
        );
      }

      Widget actionButton(IconData icon, String label, VoidCallback onTap) {
        return OutlinedButton.icon(
          onPressed: onTap,
          icon: Icon(icon, size: 18),
          label: Text(label),
          style: OutlinedButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            alignment: Alignment.centerLeft,
          ),
        );
      }

      final count = applyFilters().length;

      final invSourceColumn = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('¿Qué inventario imprimir?', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
          const SizedBox(height: 2),
          Text('Si eliges 2 o 3, cada uno sale en su propia columna, más el total.', style: TextStyle(fontSize: 11.5, color: Theme.of(ctx).colorScheme.onSurfaceVariant)),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final s in _InvSource.values)
                FilterChip(
                  label: Text(s.label, style: const TextStyle(fontSize: 12)),
                  selected: selInv.contains(s),
                  avatar: (s == _InvSource.transito && loadingTransito) || (s == _InvSource.muestras && loadingMuestras)
                      ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                      : null,
                  visualDensity: VisualDensity.compact,
                  onSelected: (_) => toggleInv(s),
                ),
            ],
          ),
          const SizedBox(height: 14),
        ],
      );

      final filtersColumn = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            value: useScreen,
            title: Text('Usar los filtros de la pantalla (${screenList.length})', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
            subtitle: const Text('Imprime lo mismo que estás viendo. Si tocas un filtro de abajo se arma desde todos los productos.', style: TextStyle(fontSize: 11.5)),
            onChanged: (v) => setModal(() {
              useScreen = v;
              if (v) {
                selCategorias..clear()..addAll(categorias);
                selMarcas..clear()..addAll(marcas);
                selEstados..clear()..addAll({true, false});
                stockSel = _stockFilter;
              }
            }),
          ),
          const SizedBox(height: 8),
          if (categorias.isNotEmpty) ...[
            const Text('Categoría', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: categorias
                  .map((c) => filterChip(c, selCategorias.contains(c), () => setModal(() {
                        if (!selCategorias.remove(c)) selCategorias.add(c);
                      })))
                  .toList(),
            ),
            const SizedBox(height: 12),
          ],
          if (marcas.isNotEmpty) ...[
            const Text('Marca', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: marcas
                  .map((m) => filterChip(m, selMarcas.contains(m), () => setModal(() {
                        if (!selMarcas.remove(m)) selMarcas.add(m);
                      })))
                  .toList(),
            ),
            const SizedBox(height: 12),
          ],
          const Text('Existencia', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final e in const [
                (_StockFilter.todos, 'Todos'),
                (_StockFilter.agotado, 'Agotado'),
                (_StockFilter.bajo, 'Existencia baja'),
                (_StockFilter.conExistencia, 'Con existencia'),
              ])
                ChoiceChip(
                  label: Text(e.$2, style: const TextStyle(fontSize: 12)),
                  selected: stockSel == e.$1,
                  visualDensity: VisualDensity.compact,
                  onSelected: (_) => setModal(() {
                    useScreen = false;
                    stockSel = e.$1;
                  }),
                ),
            ],
          ),
          const SizedBox(height: 12),
          const Text('Estado', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              filterChip('Activo', selEstados.contains(true), () => setModal(() {
                    if (!selEstados.remove(true)) selEstados.add(true);
                  })),
              filterChip('Inactivo', selEstados.contains(false), () => setModal(() {
                    if (!selEstados.remove(false)) selEstados.add(false);
                  })),
            ],
          ),
        ],
      );

      final actionsColumn = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (!cmp) ...[
            const Text('Agrupar por', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
            const SizedBox(height: 8),
            groupOption(ProductGroupBy.categoria, 'Categoría', Icons.category_outlined),
            groupOption(ProductGroupBy.marca, 'Marca', Icons.local_offer_outlined),
            groupOption(ProductGroupBy.estado, 'Estado (Activo/Inactivo)', Icons.toggle_on_outlined),
            groupOption(ProductGroupBy.stock, 'Nivel de existencia', Icons.warning_amber_rounded),
            groupOption(ProductGroupBy.ninguno, 'Sin agrupar (todos los productos)', Icons.list_alt_rounded),
            const SizedBox(height: 4),
            const Text('Columnas a mostrar', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
            const SizedBox(height: 2),
            Text('SKU y Producto siempre van. Si no caben en hoja carta vertical, el reporte pasa solo a horizontal.', style: TextStyle(fontSize: 11.5, color: Theme.of(ctx).colorScheme.onSurfaceVariant)),
            const SizedBox(height: 6),
            Wrap(spacing: 6, runSpacing: 2, children: [
              for (final c in ExportCol.values)
                if (_seesAllPrices || !const {ExportCol.mayor2, ExportCol.gran, ExportCol.mayor2U, ExportCol.granU}.contains(c))
                FilterChip(
                  label: Text(c.label, style: const TextStyle(fontSize: 12)),
                  selected: selCols.contains(c),
                  visualDensity: VisualDensity.compact,
                  onSelected: (v) => setModal(() => v ? selCols.add(c) : selCols.remove(c)),
                ),
            ]),
            const SizedBox(height: 10),
          ],
          const Text('Ordenar por', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
          const SizedBox(height: 6),
          Row(children: [
            ChoiceChip(label: const Text('Nombre'), selected: !sortBySku, onSelected: (_) => setModal(() => sortBySku = false)),
            const SizedBox(width: 8),
            ChoiceChip(label: const Text('SKU'), selected: sortBySku, onSelected: (_) => setModal(() => sortBySku = true)),
          ]),
          const SizedBox(height: 12),
          const Text('Acción', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: cmp
                ? [
                    actionButton(Icons.print_outlined, 'Imprimir',
                        () => runCombined((h, r) => ProductExportService.printInventoryComparison(title: 'Inventario (comparación)', headers: h, rows: r))),
                    actionButton(Icons.picture_as_pdf_outlined, 'Exportar PDF', () => runCombined((h, r) =>
                        ProductExportService.shareInventoryComparisonPdf(
                            title: 'Inventario (comparación)', headers: h, rows: r, filename: 'inventario_comparacion.pdf'))),
                    actionButton(Icons.grid_on_outlined, 'Exportar Excel', () => runCombined((h, r) =>
                        ProductExportService.exportInventoryComparisonCsv(headers: h, rows: r, filename: 'inventario_comparacion.xlsx'))),
                    actionButton(Icons.description_outlined, 'Exportar TXT', () => runCombined((h, r) =>
                        ProductExportService.exportInventoryComparisonTxt(
                            title: 'Inventario (comparación)', headers: h, rows: r, filename: 'inventario_comparacion.txt'))),
                    actionButton(Icons.chat_outlined, 'Enviar por WhatsApp', () => runCombined((h, r) =>
                        ProductExportService.shareInventoryComparisonWhatsApp(context: context, title: 'Inventario (comparación)', headers: h, rows: r))),
                    actionButton(Icons.mail_outline_rounded, 'Enviar por correo', () => runCombined((h, r) async {
                          final pdf = ProductExportService.inventoryComparisonPdfBytes(title: 'Inventario (comparación)', headers: h, rows: r)..ignore();
                          if (!mounted) return;
                          await showEmailPdf(context,
                              docTitle: 'Inventario (comparación)', pdf: pdf, filename: 'inventario_comparacion.pdf', summary: [['Productos', '${r.length - 1}']]);
                        })),
                  ]
                : [
                    actionButton(Icons.print_outlined, 'Imprimir',
                        () => run((rows, g) => ProductExportService.printPdf(title: 'Inventario', rows: rows, groupBy: g))),
                    actionButton(Icons.picture_as_pdf_outlined, 'Exportar PDF', () => run((rows, g) =>
                        ProductExportService.sharePdf(
                            title: 'Inventario', rows: rows, groupBy: g, filename: 'inventario.pdf'))),
                    actionButton(Icons.grid_on_outlined, 'Exportar Excel', () => run((rows, g) =>
                        ProductExportService.exportCsv(rows: rows, groupBy: g, filename: 'inventario.xlsx'))),
                    actionButton(Icons.description_outlined, 'Exportar TXT', () => run((rows, g) =>
                        ProductExportService.exportTxt(
                            title: 'Inventario', rows: rows, groupBy: g, filename: 'inventario.txt'))),
                    actionButton(Icons.chat_outlined, 'Enviar por WhatsApp', () => run((rows, g) =>
                        ProductExportService.shareWhatsApp(context: context, title: 'Inventario', rows: rows, groupBy: g))),
                    actionButton(Icons.mail_outline_rounded, 'Enviar por correo', () => run((rows, g) async {
                          final pdf = ProductExportService.pdfBytes(title: 'Inventario', rows: rows, groupBy: g)..ignore();
                          if (!mounted) return;
                          await showEmailPdf(context,
                              docTitle: 'Inventario', pdf: pdf, filename: 'inventario.pdf', summary: [['Productos', '${rows.length}']]);
                        })),
                  ],
          ),
        ],
      );

      final header = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Imprimir / Exportar', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
          const SizedBox(height: 4),
          Text('$count producto${count != 1 ? 's' : ''} según lo elegido abajo',
              style: TextStyle(fontSize: 12, color: Theme.of(ctx).colorScheme.onSurfaceVariant)),
        ],
      );

      return Padding(
        padding: EdgeInsets.fromLTRB(20, 16, 20, 20 + MediaQuery.of(ctx).viewInsets.bottom),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.85),
          child: Scrollbar(
            thumbVisibility: true,
            // visible siempre (no solo al pasar el mouse) -- para que se note que hay más abajo y hay que bajar
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  header,
                  const SizedBox(height: 16),
                  invSourceColumn,
                  filtersColumn,
                  const SizedBox(height: 16),
                  actionsColumn,
                ],
              ),
            ),
          ),
        ),
      );
    }

    if (isDesktop) {
      // En escritorio, un panel deslizante desde el borde derecho (alto
      // completo, con su propio scroll) en vez de una hoja inferior, que
      // en pantallas anchas quedaba cortada fuera del viewport.
      showGeneralDialog(
        context: context,
        barrierDismissible: true,
        barrierLabel: 'Imprimir',
        barrierColor: Colors.black.withAlpha(70),
        transitionDuration: const Duration(milliseconds: 220),
        pageBuilder: (ctx, anim, secAnim) => const SizedBox.shrink(),
        transitionBuilder: (ctx, anim, secAnim, child) {
          return Align(
            alignment: Alignment.centerRight,
            child: SlideTransition(
              position: Tween<Offset>(begin: const Offset(1, 0), end: Offset.zero)
                  .animate(CurvedAnimation(parent: anim, curve: Curves.easeOutCubic)),
              child: Material(
                elevation: 8,
                child: SizedBox(
                  width: 340,
                  height: MediaQuery.of(ctx).size.height,
                  child: StatefulBuilder(
                    builder: (ctx, setModal) => SingleChildScrollView(
                      child: builder(ctx, setModal),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      );
      return;
    }

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => StatefulBuilder(builder: (ctx, setModal) => builder(ctx, setModal)),
    );
  }

  Widget _printButton(List<Product> filtered, List<Product> all) {
    return Row(mainAxisSize: MainAxisSize.min, children: [
      if (_mos != null) ...[
        FilterActionButton(
          icon: Icons.swap_horiz_rounded,
          label: 'Transferir',
          tooltip: 'Transferir al mostrario / vender unidades sueltas',
          onTap: () async {
            await showMostrarioTransfer(context);
            _loadMostrario();
            if (mounted) Provider.of<InventoryProvider>(context, listen: false).loadProducts();
          },
        ),
        const SizedBox(width: 8),
      ],
      Tooltip(
        message: 'Imprimir / Exportar',
        child: IconButton(
          onPressed: all.isEmpty ? null : () => _showPrintSheet(filtered, all),
          icon: const Icon(Icons.print_rounded),
        ),
      ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    if (_hideChrome) {
      return Scaffold(
        appBar: AppBar(title: const Text('Inventario')),
        body: _buildProductsTab(context),
      );
    }
    return Scaffold(
      appBar: AppBar(
        title: const Text('Inventario'),
        bottom: TabBar(
          controller: _tabController,
          tabs: const [
            Tab(icon: Icon(Icons.inventory_2_outlined), text: 'Productos'),
            Tab(icon: Icon(Icons.directions_boat_outlined), text: 'En tránsito'),
            Tab(icon: Icon(Icons.badge_outlined), text: 'Muestras por vendedor'),
          ],
        ),
        actions: [
          AnimatedBuilder(
            animation: _tabController,
            builder: (_, __) => _tabController.index == 0 && !widget.viewerMode
                ? Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: _ManageMenuButton(
                      onCategorias: () => _showManageCategoriesSheet(context),
                      onMarcas: () => _showManageMarcasSheet(context),
                      onPresentaciones: () =>
                          _showManagePresentationsSheet(context),
                      onMargen: () => _showGlobalMarginDialog(context),
                      onOrden: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const ProductOrderScreen())),
                    ),
                  )
                : const SizedBox.shrink(),
          ),
        ],
      ),
      body: TabBarView(
        controller: _tabController,
        children: [
          _buildProductsTab(context),
          const InventarioTransitoTab(),
          const MostrarioPorVendedorScreen(embedded: true),
        ],
      ),
    );
  }

  Widget _buildProductsTab(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Scaffold(
      floatingActionButton: _isDemo
          ? null
          // en pantallas anchas flota encima de la barra de páginas para no salirse por abajo ni taparla
          : Padding(
              padding: EdgeInsets.only(bottom: MediaQuery.of(context).size.width >= 700 ? 56 : 0),
              child: FloatingActionButton.extended(
                onPressed: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const AddEditProductScreen()),
                  );
                },
                icon: const Icon(Icons.add_rounded),
                label: const Text('Nuevo'),
              ),
            ),
      body: _isDemo && _demoLoading
          ? const Center(child: CircularProgressIndicator())
          : Consumer<InventoryProvider>(
        builder: (context, provider, child) {
          final sourceProducts = _isDemo ? _demoProducts : provider.products;
          final filteredProducts = _filterProducts(sourceProducts);
          final isDesktop = MediaQuery.of(context).size.width >= 760;
          final totalPages =
              filteredProducts.isEmpty ? 1 : (filteredProducts.length / _pageSize).ceil();
          if (_page >= totalPages) _page = totalPages - 1;
          if (_page < 0) _page = 0;
          final pageStart = _page * _pageSize;
          final pageEnd = (pageStart + _pageSize).clamp(0, filteredProducts.length);
          final pagedProducts = filteredProducts.sublist(pageStart.clamp(0, filteredProducts.length), pageEnd);

          return Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: isDesktop ? 1500 : 800),
              child: Column(
            children: [
              // Barra de herramientas: buscador + selector de categoría en
              // una fila (como la toolbar de una tabla de escritorio). Las
              // acciones de gestión (categorías/marcas/presentaciones) ya
              // viven en el menú "Gestionar" del AppBar, así que aquí no se
              // repiten.
              // Buscador + filtros: en escritorio, todo en una sola fila
              // (buscador flexible a la izquierda, filtros a la derecha);
              // en celular, el buscador arriba y los filtros debajo en su
              // propia fila con scroll horizontal. Las opciones de
              // categoría/marca se calculan de los productos que ya
              // existen (no de la lista gestionada aparte), para que el
              // filtro no desaparezca si esa lista está vacía.
              Builder(builder: (context) {
                final categoryOptions = sourceProducts
                    .map((p) => p.category)
                    .where((c) => c.isNotEmpty)
                    .toSet()
                    .toList()
                  ..sort();
                final marcaOptions = sourceProducts
                    .map((p) => p.marca)
                    .where((m) => m.isNotEmpty)
                    .toSet()
                    .toList()
                  ..sort();

                final searchField = SearchFieldBox(
                  controller: _searchController,
                  hintText: 'Buscar por nombre o SKU...',
                );

                final filterChips = [
                  if (categoryOptions.isNotEmpty)
                    _CategorySelect(
                      categories: categoryOptions,
                      selected: _selectedCategory,
                      onChanged: (v) {
                        setState(() => _selectedCategory = v);
                        _saveFilterPrefs();
                      },
                    ),
                  if (marcaOptions.isNotEmpty)
                    _SimpleFilterSelect(
                      label: 'Marca',
                      options: marcaOptions,
                      selected: _selectedMarca,
                      onChanged: (v) {
                        setState(() => _selectedMarca = v);
                        _saveFilterPrefs();
                      },
                    ),
                  _SimpleFilterSelect<bool?>(
                    label: 'Estado',
                    options: const [true, false],
                    optionLabel: (v) => v == true ? 'Activo' : 'Inactivo',
                    selected: _activeFilter,
                    onChanged: (v) {
                      setState(() => _activeFilter = v);
                      _saveFilterPrefs();
                    },
                  ),
                  _SimpleFilterSelect<_StockFilter>(
                    label: 'Existencia',
                    allText: 'Todos',
                    options: const [
                      _StockFilter.agotado,
                      _StockFilter.bajo,
                      _StockFilter.conExistencia,
                    ],
                    optionLabel: (v) => switch (v) {
                      _StockFilter.conExistencia => 'Con existencia',
                      _StockFilter.agotado => 'Agotado',
                      _StockFilter.bajo => 'Existencia baja',
                      _StockFilter.todos => 'Todos',
                    },
                    selected: _stockFilter == _StockFilter.todos ? null : _stockFilter,
                    onChanged: (v) {
                      setState(() => _stockFilter = v ?? _StockFilter.todos);
                      _saveFilterPrefs();
                    },
                  ),
                ];

                if (isDesktop) {
                  return Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                      decoration: BoxDecoration(
                        color: colorScheme.surfaceContainerLow,
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            SizedBox(width: 280, child: searchField),
                            for (final chip in filterChips) ...[
                              const SizedBox(width: 8),
                              chip,
                            ],
                            const SizedBox(width: 10),
                            _printButton(filteredProducts, sourceProducts),
                          ],
                        ),
                      ),
                    ),
                  );
                }

                return CollapsibleHeader(
                  summary: '${filteredProducts.length} producto${filteredProducts.length == 1 ? '' : 's'}',
                  child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                      child: searchField,
                    ),
                    if (filterChips.length > 1 || categoryOptions.isNotEmpty || marcaOptions.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            children: [
                              for (var i = 0; i < filterChips.length; i++) ...[
                                if (i > 0) const SizedBox(width: 8),
                                filterChips[i],
                              ],
                            ],
                          ),
                        ),
                      ),
                  ],
                ));
              }),

              // Banner de alertas de stock bajo
              if (_isDemo
                  ? sourceProducts.any((p) => p.quantity <= p.minStock)
                  : provider.lowStockProducts.isNotEmpty)
                _buildLowStockBanner(
                    context,
                    _isDemo
                        ? sourceProducts.where((p) => p.quantity <= p.minStock).toList()
                        : provider.lowStockProducts),

              // Contador de resultados (+ control de orden/imprimir solo en
              // móvil; en escritorio ya viven fusionados en la franja de
              // filtros de arriba, como en Cuentas por Cobrar).
              if (sourceProducts.isNotEmpty)
                Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 20, vertical: 6),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Row(
                        children: [
                          Text(
                            '${filteredProducts.length} producto${filteredProducts.length != 1 ? 's' : ''} · ${NumberFormat.decimalPattern('es').format(filteredProducts.fold<int>(0, (s, p) => s + p.quantity + (_mos?[p.id] ?? 0)))} unidades · valor a costo \$${NumberFormat('#,##0.00', 'es').format(filteredProducts.fold<double>(0, (s, p) => s + (p.quantity + (_mos?[p.id] ?? 0)) * (p.averageCost)))}',
                            style: TextStyle(
                              color: colorScheme.onSurfaceVariant,
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          if (_selectedCategory != null) ...[
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 2),
                              decoration: BoxDecoration(
                                color:
                                    colorScheme.primaryContainer.withAlpha(100),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                _selectedCategory!,
                                style: TextStyle(
                                  fontSize: 11,
                                  color: colorScheme.primary,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                      if (!isDesktop)
                        Row(
                          children: [
                            _printButton(filteredProducts, sourceProducts),
                            const SizedBox(width: 8),
                            _SortSelect(
                              field: _sortField,
                              asc: _sortAsc,
                              onChanged: (f) => setState(() {
                                if (_sortField == f) {
                                  _sortAsc = !_sortAsc;
                                } else {
                                  _sortField = f;
                                  _sortAsc = true;
                                }
                              }),
                            ),
                          ],
                        ),
                    ],
                  ),
                ),

              // Lista o empty state
              if (sourceProducts.isEmpty)
                Expanded(child: RefreshIndicator(
                  onRefresh: () => _isDemo ? _loadDemo() : provider.loadProducts(),
                  child: ListView(
                    children: [const SizedBox(height: 200), _buildEmptyState(context)],
                  ),
                ))
              else if (filteredProducts.isEmpty)
                Expanded(
                  child: RefreshIndicator(
                    onRefresh: () => _isDemo ? _loadDemo() : provider.loadProducts(),
                    child: ListView(
                      children: [
                        const SizedBox(height: 120),
                        Center(
                          child: Column(
                            children: [
                              Icon(Icons.search_off_rounded,
                                  size: 56, color: colorScheme.outlineVariant),
                              const SizedBox(height: 12),
                              Text('No se encontraron productos.',
                                  style: TextStyle(
                                      color: colorScheme.onSurfaceVariant)),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              else ...[
                if (isDesktop)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                    child: _ProductsTableHeader(
                      showAvailable: _reserved != null,
                      sortField: _sortField,
                      sortAsc: _sortAsc,
                      onSort: (f) => setState(() {
                        if (_sortField == f) {
                          _sortAsc = !_sortAsc;
                        } else {
                          _sortField = f;
                          _sortAsc = true;
                        }
                      }),
                    ),
                  ),
                Expanded(
                  child: RefreshIndicator(
                    onRefresh: () => _isDemo ? _loadDemo() : provider.loadProducts(),
                    child: ListView.builder(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 16, vertical: 8),
                      itemCount: pagedProducts.length,
                      itemBuilder: (context, index) {
                        final product = pagedProducts[index];
                        // cada fila es seleccionable por su cuenta (SKU, nombre…): así se puede copiar aunque la fila sea tocable
                        return SelectionArea(
                          child: isDesktop
                            ? _ProductRow(
                                product: product,
                                onEdit: _isDemo
                                    ? null
                                    : () => Navigator.push(
                                        context,
                                        MaterialPageRoute(
                                            builder: (_) => AddEditProductScreen(product: product))),
                                onToggleActive: _isDemo ? null : () => _toggleActive(context, product),
                                onExit: _isDemo ? null : () => showStockBajaDialog(context, product),
                                onDelete: _canDelete(product) ? () => _confirmDelete(context, product) : null,
                                mostrarioUnits: _mos == null ? null : (_mos![product.id] ?? 0),
                                reservedUnits: _reserved == null ? null : (_reserved![product.id] ?? 0),
                                onShowReserved: _reserved == null ? null : () => _showReservations(product),
                              )
                            : _buildProductCard(context, product),
                        );
                      },
                    ),
                  ),
                ),
                _ProductsPagerBar(
                    endInset: isDesktop ? 0 : 150, // en celular el botón flotante no tapa la flecha
                    start: filteredProducts.isEmpty ? 0 : pageStart + 1,
                    end: pageEnd,
                    total: filteredProducts.length,
                    pageSize: _pageSize,
                    page: _page,
                    totalPages: totalPages,
                    onPageSizeChanged: (v) => setState(() { _pageSize = v; _page = 0; }),
                    onPageChanged: (p) => setState(() => _page = p),
                  ),
              ],
            ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildLowStockBanner(BuildContext context, List<Product> lowStock) {
    final cs = Theme.of(context).colorScheme;
    const amber = Color(0xFFF59E0B);
    const amberBg = Color(0xFFFFFBEB);
    const amberBorder = Color(0xFFF5C04A);
    const amberText = Color(0xFF78350F);
    const amberChipBg = Color(0xFFFDE68A);

    return AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      decoration: BoxDecoration(
        color: amberBg,
        border: Border.all(color: amberBorder),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => setState(() => _alertsBannerExpanded = !_alertsBannerExpanded),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Row(
                children: [
                  Icon(Icons.warning_amber_rounded, color: amber, size: 20),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      '${lowStock.length} producto${lowStock.length != 1 ? 's' : ''} con existencia baja',
                      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: amberText),
                    ),
                  ),
                  Icon(
                    _alertsBannerExpanded ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                    color: amberText,
                    size: 20,
                  ),
                ],
              ),
            ),
          ),
          if (_alertsBannerExpanded)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: lowStock.map((p) => Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: amberChipBg,
                    border: Border.all(color: amberBorder),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.inventory_2_outlined, size: 12, color: amberText),
                      const SizedBox(width: 5),
                      Text(
                        '${p.name} · ${p.quantity.toStringAsFixed(p.quantity.truncateToDouble() == p.quantity ? 0 : 2)} unid',
                        style: const TextStyle(fontSize: 12, color: amberText),
                      ),
                    ],
                  ),
                )).toList(),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildEmptyState(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.primaryContainer,
                shape: BoxShape.circle,
              ),
              child: Icon(
                Icons.inventory_2_outlined,
                size: 48,
                color: Theme.of(context).colorScheme.primary,
              ),
            ),
            const SizedBox(height: 20),
            Text(
              'Sin productos aún',
              style: Theme.of(context)
                  .textTheme
                  .titleLarge
                  ?.copyWith(fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            Text(
              'Agrega tu primer producto para comenzar a gestionar tu inventario.',
              textAlign: TextAlign.center,
              style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildProductCard(BuildContext context, Product product) {
    final colorScheme = Theme.of(context).colorScheme;
    final isLowStock = product.quantity <= product.minStock;

    if (_isDemo) {
      // Sin swipe-to-eliminar ni acciones: los productos de un enlace de
      // demo no tienen id real con el que operar.
      return Opacity(
        opacity: product.active ? 1.0 : 0.55,
        child: Card(
          margin: const EdgeInsets.symmetric(vertical: 5),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              children: [
                _buildProductAvatar(product, colorScheme),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(product.name,
                          style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
                          maxLines: 1, overflow: TextOverflow.ellipsis),
                      const SizedBox(height: 6),
                      Wrap(
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 8,
                        runSpacing: 6,
                        children: [
                          Text('SKU: ${product.sku}',
                              style: TextStyle(color: colorScheme.onSurfaceVariant, fontSize: 12)),
                          _buildStockBadge(product, isLowStock, colorScheme),
                          PriceText(
                            formatted: Provider.of<CurrencyProvider>(context, listen: true).format(product.price),
                            style: TextStyle(color: colorScheme.primary, fontWeight: FontWeight.w700, fontSize: 14),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Dismissible(
      key: Key(product.id.toString()),
      direction: _canDelete(product) ? DismissDirection.endToStart : DismissDirection.none,
      confirmDismiss: (direction) async {
        // Confirmación antes de eliminar
        return await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: colorScheme.errorContainer,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(Icons.delete_outline_rounded,
                      color: colorScheme.error, size: 20),
                ),
                const SizedBox(width: 12),
                const Text('Eliminar Producto'),
              ],
            ),
            content: Text(
                '¿Eliminar "${product.name}"? Se borrarán también sus movimientos de existencia.'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancelar'),
              ),
              ElevatedButton(
                onPressed: () => Navigator.pop(ctx, true),
                style: ElevatedButton.styleFrom(
                  backgroundColor: colorScheme.error,
                  foregroundColor: colorScheme.onError,
                ),
                child: const Text('Eliminar'),
              ),
            ],
          ),
        );
      },
      onDismissed: (direction) {
        final deletedProduct = product;
        Provider.of<InventoryProvider>(context, listen: false)
            .deleteProduct(deletedProduct.id!);
        ScaffoldMessenger.of(context).hideCurrentSnackBar();
        final sw = MediaQuery.of(context).size.width;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('${deletedProduct.name} eliminado'),
            behavior: SnackBarBehavior.floating,
            width: sw > 650 ? 600.0 : null,
            action: SnackBarAction(
              label: 'DESHACER',
              onPressed: () {
                Provider.of<InventoryProvider>(context, listen: false)
                    .undoDelete(deletedProduct);
              },
            ),
          ),
        );
      },
      background: Container(
        margin: const EdgeInsets.symmetric(vertical: 5),
        decoration: BoxDecoration(
          color: colorScheme.error,
          borderRadius: BorderRadius.circular(18),
        ),
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: const Icon(Icons.delete_outline_rounded,
            color: Colors.white, size: 28),
      ),
      child: Opacity(
        opacity: product.active ? 1.0 : 0.55,
        child: Card(
        margin: const EdgeInsets.symmetric(vertical: 5),
        shape: isLowStock
            ? RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(18),
                side: const BorderSide(color: Color(0xFFF5C04A), width: 1.2),
              )
            : null,
        color: isLowStock ? const Color(0xFFFFFDF5) : null,
        child: InkWell(
          onTap: () {
            Navigator.push(
              context,
              MaterialPageRoute(
                builder: (context) =>
                    AddEditProductScreen(product: product),
              ),
            );
          },
          borderRadius: BorderRadius.circular(18),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              children: [
                _buildProductAvatar(product, colorScheme),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              product.name,
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 15,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if (product.averageCost > 0) ...[
                            const SizedBox(width: 6),
                            _buildGainBadge(product),
                          ],
                          if (!product.active) ...[
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: colorScheme.surfaceContainerHighest,
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text('INACTIVO',
                                  style: TextStyle(
                                      fontSize: 9.5,
                                      fontWeight: FontWeight.w700,
                                      color: colorScheme.outline)),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 8,
                        runSpacing: 6,
                        children: [
                          Text(
                            'SKU: ${product.sku}',
                            style: TextStyle(
                              color: colorScheme.onSurfaceVariant,
                              fontSize: 12,
                            ),
                          ),
                          _buildStockBadge(
                              product, isLowStock, colorScheme),
                          PriceText(
                            formatted: Provider.of<CurrencyProvider>(context, listen: true).format(product.price),
                            style: TextStyle(
                              color: colorScheme.primary,
                              fontWeight: FontWeight.w700,
                              fontSize: 14,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                Column(
                  children: [
                    _buildMiniActionButton(
                      icon: Icons.remove_rounded,
                      color: colorScheme.tertiary,
                      onTap: () => showStockBajaDialog(context, product),
                      tooltip: 'Dar de baja',
                    ),
                    const SizedBox(height: 6),
                    _buildMiniActionButton(
                      icon: product.active
                          ? Icons.visibility_off_outlined
                          : Icons.visibility_outlined,
                      color: product.active ? colorScheme.outline : colorScheme.primary,
                      onTap: () => _toggleActive(context, product),
                      tooltip: product.active ? 'Desactivar producto' : 'Activar producto',
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        ),
      ),
    );
  }

  // Eliminar desde la lista de escritorio (en celular se desliza la tarjeta).
  Future<void> _confirmDelete(BuildContext context, Product product) async {
    final cs = Theme.of(context).colorScheme;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Eliminar producto'),
        content: Text('¿Eliminar "${product.name}"? Se borrarán también sus movimientos de existencia.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(backgroundColor: cs.error, foregroundColor: cs.onError),
            child: const Text('Eliminar'),
          ),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    final provider = Provider.of<InventoryProvider>(context, listen: false);
    final messenger = ScaffoldMessenger.of(context);
    final done = await provider.deleteProduct(product.id!);
    _loadMovIds();
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(SnackBar(
      content: Text(done ? '${product.name} eliminado' : (provider.errorMessage ?? 'No se pudo eliminar el producto')),
      action: done ? SnackBarAction(label: 'DESHACER', onPressed: () => provider.undoDelete(product)) : null,
    ));
  }

  Future<void> _toggleActive(BuildContext context, Product product) async {
    final provider = Provider.of<InventoryProvider>(context, listen: false);
    final newActive = !product.active;
    if (!newActive) {
      final confirm = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Desactivar producto'),
          content: Text(
              '"${product.name}" ya no aparecerá para vender ni comprar. Se conserva su historial y reportes, y puedes reactivarlo cuando quieras.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
            ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Desactivar')),
          ],
        ),
      );
      if (confirm != true) return;
    }
    await provider.updateProduct(product.copyWith(active: newActive));
    if (!context.mounted) return;
    NotificationHelper.showSuccess(context,
        message: newActive ? 'Producto activado' : 'Producto desactivado');
  }

  Widget _buildProductAvatar(Product product, ColorScheme colorScheme) {
    if (product.imagePath == null || product.imagePath!.isEmpty) {
      return Container(
        width: 52,
        height: 52,
        decoration: BoxDecoration(
          color: colorScheme.primaryContainer.withAlpha(120),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Icon(Icons.inventory_2_outlined,
            color: colorScheme.primary, size: 26),
      );
    }

    // Si es una URL (de Supabase Storage)
    if (product.imagePath!.startsWith('http')) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(14),
        child: Image.network(
          product.imagePath!,
          width: 52,
          height: 52,
          fit: BoxFit.contain,
          // fondo blanco detrás: las fotos con transparencia o sobrantes se ven parejas
          frameBuilder: (_, child, __, ___) => Container(width: 52, height: 52, color: Colors.white, padding: const EdgeInsets.all(2), child: child),
          errorBuilder: (_, __, ___) => Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(
              color: colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(14),
            ),
            child: Icon(Icons.broken_image_outlined,
                color: colorScheme.onSurfaceVariant, size: 24),
          ),
        ),
      );
    }

    // Si es ruta local
    if (kIsWeb) {
      return Container(
        width: 52,
        height: 52,
        decoration: BoxDecoration(
          color: colorScheme.primaryContainer.withAlpha(120),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Icon(Icons.inventory_2_outlined,
            color: colorScheme.primary, size: 26),
      );
    }

    final imageFile = File(product.imagePath!);
    return FutureBuilder<bool>(
      future: imageFile.exists(),
      builder: (context, snapshot) {
        if (snapshot.data == true) {
          return ClipRRect(
            borderRadius: BorderRadius.circular(14),
            child: Image.file(
              imageFile,
              width: 52,
              height: 52,
              fit: BoxFit.cover,
            ),
          );
        }
        return Container(
          width: 52,
          height: 52,
          decoration: BoxDecoration(
            color: colorScheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Icon(Icons.broken_image_outlined,
              color: colorScheme.onSurfaceVariant, size: 24),
        );
      },
    );
  }

  Widget _buildStockBadge(
      Product product, bool isLowStock, ColorScheme colorScheme) {
    // Mismo criterio que la tabla de escritorio (_ProductRow): si el producto
    // viene en cajas (unitsPerBox > 1) se muestra en cajas (+ sueltas si sobran),
    // no en unidades.
    final box = product.unitsPerBox;
    final String cantidadText;
    if (box > 1) {
      final loose = product.looseCount;
      cantidadText = '${fmtQty(product.boxCount)} caj.' +
          (loose > 0 ? ' + ${fmtQty(loose)} u.' : '');
    } else {
      cantidadText = fmtQty(product.quantity);
    }
    final reserved = _reserved?[product.id] ?? 0;
    final reservedText = box > 1 ? fmtQty((reserved / box).ceil()) : fmtQty(reserved);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: isLowStock
            ? colorScheme.errorContainer
            : colorScheme.secondaryContainer.withAlpha(120),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (isLowStock)
            Padding(
              padding: const EdgeInsets.only(right: 4),
              child: Icon(Icons.warning_amber_rounded,
                  size: 12, color: colorScheme.error),
            ),
          Text(
            cantidadText + (reserved > 0 ? ' · $reservedText apart.' : ''),
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color:
                  isLowStock ? colorScheme.error : colorScheme.secondary,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildGainBadge(Product product) {
    final gainPct = ((product.price - product.averageCost) / product.averageCost) * 100;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: const Color(0xFFEAF3DE),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        '${gainPct >= 0 ? '+' : ''}${gainPct.toStringAsFixed(0)}% ganancia',
        style: const TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          color: Color(0xFF27500A),
        ),
      ),
    );
  }

  Widget _buildMiniActionButton({
    required IconData icon,
    required Color color,
    required VoidCallback onTap,
    required String tooltip,
  }) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: color.withAlpha(20),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: color.withAlpha(50)),
          ),
          child: Icon(icon, color: color, size: 18),
        ),
      ),
    );
  }

  /// % de ganancia global: se guarda como ganancia por defecto de los productos nuevos y, si se quiere, se aplica de una vez a los
  /// productos existentes (precio = costo de la caja x (1 + %)), eligiendo categorías y/o marcas (sin elegir = todos). Se puede deshacer.
  void _showGlobalMarginDialog(BuildContext context) {
    final cp = Provider.of<CurrencyProvider>(context, listen: false);
    final inv = Provider.of<InventoryProvider>(context, listen: false);
    final ctrl = TextEditingController(text: cp.globalMarginPct > 0 ? cp.globalMarginPct.toStringAsFixed(2) : '');
    String key(String? s) => (s ?? '').trim().toUpperCase();
    final products = inv.products.where((p) => p.active).toList();
    final cats = <String, String>{}; // clave en mayúsculas -> nombre a mostrar
    final brands = <String, String>{};
    for (final p in products) {
      if (key(p.category).isNotEmpty) cats.putIfAbsent(key(p.category), () => p.category.trim());
      if (key(p.marca).isNotEmpty) brands.putIfAbsent(key(p.marca), () => p.marca.trim());
    }
    final selCats = <String>{};
    final selBrands = <String>{};
    bool apply = false;
    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setD) {
        final matching = products.where((p) => (selCats.isEmpty || selCats.contains(key(p.category))) && (selBrands.isEmpty || selBrands.contains(key(p.marca)))).toList();
        final withCost = matching.where((p) => p.averageCost > 0).length;
        final pct = double.tryParse(ctrl.text.trim().replaceAll(',', '.')) ?? 0.0;
        Widget chips(String title, Map<String, String> items, Set<String> sel) => Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 10, bottom: 4),
                  child: Text('$title${sel.isEmpty ? ' (todas)' : ' (${sel.length})'}', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                ),
                Wrap(spacing: 6, runSpacing: 4, children: [
                  for (final e in (items.entries.toList()..sort((a, b) => a.value.compareTo(b.value))))
                    FilterChip(
                      label: Text(e.value, style: const TextStyle(fontSize: 12)),
                      selected: sel.contains(e.key),
                      visualDensity: VisualDensity.compact,
                      onSelected: (v) => setD(() => v ? sel.add(e.key) : sel.remove(e.key)),
                    ),
                ]),
              ],
            );
        return AlertDialog(
          title: const Text('% Ganancia global'),
          content: SizedBox(
            width: 460,
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                TextField(
                  controller: ctrl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  onChanged: (_) => setD(() {}),
                  decoration: const InputDecoration(labelText: 'Porcentaje de ganancia', suffixText: '%', helperText: 'Sobre el costo. Se pre-llena al crear productos nuevos.'),
                  autofocus: true,
                ),
                const SizedBox(height: 6),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: const Text('Aplicar también a los productos existentes', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                  subtitle: const Text('Cambia su precio: costo de la caja + este porcentaje.', style: TextStyle(fontSize: 12)),
                  value: apply,
                  onChanged: (v) => setD(() => apply = v),
                ),
                if (apply) ...[
                  if (cats.isNotEmpty) chips('Categorías', cats, selCats),
                  if (brands.isNotEmpty) chips('Marcas', brands, selBrands),
                  const SizedBox(height: 10),
                  Text(
                    'Se cambiará el precio de $withCost producto${withCost == 1 ? '' : 's'}'
                    '${matching.length - withCost > 0 ? ' (${matching.length - withCost} sin costo se omiten)' : ''}. Se puede deshacer.',
                    style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: Theme.of(ctx).colorScheme.primary),
                  ),
                ],
              ]),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
            FilledButton(
              onPressed: () async {
                if (pct <= 0 || pct > 1000) {
                  NotificationHelper.showError(ctx, message: 'Escribe un porcentaje válido');
                  return;
                }
                if (apply && withCost == 0) {
                  NotificationHelper.showError(ctx, message: 'No hay productos con costo para esa selección');
                  return;
                }
                await cp.setGlobalMarginPct(pct);
                if (!apply) {
                  if (ctx.mounted) Navigator.pop(ctx);
                  if (context.mounted) NotificationHelper.showSuccess(context, message: '% ganancia global actualizado a ${pct.toStringAsFixed(2)}%');
                  return;
                }
                final ok = await showDialog<bool>(
                  context: ctx,
                  builder: (c2) => AlertDialog(
                    title: const Text('Cambiar precios'),
                    content: Text('Se cambiará el precio de $withCost producto${withCost == 1 ? '' : 's'} a costo de la caja + ${pct.toStringAsFixed(2)}%. Podrás deshacerlo justo después.'),
                    actions: [
                      TextButton(onPressed: () => Navigator.pop(c2, false), child: const Text('Cancelar')),
                      FilledButton(onPressed: () => Navigator.pop(c2, true), child: const Text('Cambiar precios')),
                    ],
                  ),
                );
                if (ok != true) return;
                try {
                  final r = await SupabaseService.applyGlobalMargin(margin: pct, categories: [for (final k in selCats) cats[k]!], brands: [for (final k in selBrands) brands[k]!]);
                  await inv.loadProducts();
                  if (ctx.mounted) Navigator.pop(ctx);
                  if (!context.mounted) return;
                  ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                    duration: const Duration(seconds: 12),
                    content: Text('Precios actualizados: ${r.affected} producto${r.affected == 1 ? '' : 's'} a ${pct.toStringAsFixed(2)}% de ganancia.'),
                    action: SnackBarAction(
                      label: 'Deshacer',
                      onPressed: () async {
                        try {
                          final n = await SupabaseService.undoGlobalMargin(r.batch);
                          await inv.loadProducts();
                          if (context.mounted) NotificationHelper.showSuccess(context, message: 'Se devolvieron los precios anteriores de $n producto${n == 1 ? '' : 's'}');
                        } catch (e) {
                          if (context.mounted) NotificationHelper.showError(context, message: 'No se pudo deshacer: $e');
                        }
                      },
                    ),
                  ));
                } catch (e) {
                  if (ctx.mounted) NotificationHelper.showError(ctx, message: 'No se pudo cambiar los precios: $e');
                }
              },
              child: Text(apply ? 'Guardar y aplicar' : 'Guardar'),
            ),
          ],
        );
      }),
    );
  }

  void _showManageCategoriesSheet(BuildContext context) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) {
        return DraggableScrollableSheet(
          initialChildSize: 0.85,
          maxChildSize: 0.95,
          minChildSize: 0.4,
          expand: false,
          builder: (context, scrollController) {
            return Consumer<InventoryProvider>(
              builder: (context, provider, _) {
                return Padding(
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Center(
                        child: Container(
                          width: 40,
                          height: 4,
                          decoration: BoxDecoration(
                            color: Theme.of(context).colorScheme.outlineVariant,
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                      Row(
                        children: [
                          Icon(Icons.category_outlined,
                              color: Theme.of(context).colorScheme.primary),
                          const SizedBox(width: 10),
                          Text(
                            'Categorías',
                            style: Theme.of(context)
                                .textTheme
                                .titleMedium
                                ?.copyWith(fontWeight: FontWeight.w700),
                          ),
                          const Spacer(),
                          Text(
                            '${provider.categories.length} categoría${provider.categories.length != 1 ? 's' : ''}',
                            style: TextStyle(
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurfaceVariant,
                                fontSize: 13),
                          ),
                          const SizedBox(width: 8),
                          FilledButton.icon(
                            onPressed: () => _showAddItemDialog(
                              context,
                              title: 'Nueva Categoría',
                              hint: 'Nombre de la categoría',
                              icon: Icons.category_outlined,
                              color: Theme.of(context).colorScheme.primary,
                              onAdd: (name) => provider.addCategory(name),
                              successMessage: 'Categoría creada correctamente',
                            ),
                            icon: const Icon(Icons.add_rounded, size: 18),
                            label: const Text('Nueva'),
                            style: FilledButton.styleFrom(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 12, vertical: 8),
                              visualDensity: VisualDensity.compact,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      const Divider(),
                      if (provider.categories.isEmpty)
                        Expanded(
                          child: Center(
                            child: Text(
                              'No hay categorías creadas',
                              style: TextStyle(
                                  color: Theme.of(context)
                                      .colorScheme
                                      .onSurfaceVariant),
                            ),
                          ),
                        )
                      else
                        Expanded(
                          child: ListView.builder(
                            controller: scrollController,
                            itemCount: provider.categories.length,
                            itemBuilder: (context, index) {
                              final category = provider.categories[index];
                              final productCount = provider.products
                                  .where((p) => p.category == category)
                                  .length;
                              return ListTile(
                                contentPadding:
                                    const EdgeInsets.symmetric(horizontal: 4),
                                leading: Container(
                                  width: 38,
                                  height: 38,
                                  decoration: BoxDecoration(
                                    color: Theme.of(context)
                                        .colorScheme
                                        .primaryContainer
                                        .withAlpha(120),
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: Icon(Icons.label_outline_rounded,
                                      size: 18,
                                      color: Theme.of(context)
                                          .colorScheme
                                          .primary),
                                ),
                                title: Text(category,
                                    style: const TextStyle(
                                        fontWeight: FontWeight.w600)),
                                subtitle: Text(
                                  '$productCount producto${productCount != 1 ? 's' : ''}',
                                  style: TextStyle(
                                      fontSize: 12,
                                      color: Theme.of(context)
                                          .colorScheme
                                          .onSurfaceVariant),
                                ),
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    IconButton(
                                      icon: Icon(Icons.edit_outlined,
                                          color: Theme.of(context)
                                              .colorScheme
                                              .primary,
                                          size: 20),
                                      tooltip: 'Renombrar',
                                      onPressed: () => _showEditCategoryDialog(
                                          context, category, provider),
                                    ),
                                  ],
                                ),
                              );
                            },
                          ),
                        ),
                    ],
                  ),
                );
              },
            );
          },
        );
      },
    );
  }

  void _showEditCategoryDialog(
      BuildContext context, String current, InventoryProvider provider) {
    final controller = TextEditingController(text: current);
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Renombrar categoría'),
        content: TextField(
          controller: controller,
          decoration: const InputDecoration(
            labelText: 'Nombre',
            prefixIcon: Icon(Icons.label_outline_rounded),
          ),
          textCapitalization: TextCapitalization.characters,
          inputFormatters: [
            TextInputFormatter.withFunction(
              (oldValue, newValue) =>
                  newValue.copyWith(text: newValue.text.toUpperCase()),
            ),
          ],
          autofocus: true,
          onSubmitted: (_) async {
            final newName = controller.text.trim();
            if (newName.isNotEmpty && newName != current) {
              await provider.updateCategory(current, newName);
              if (ctx.mounted) Navigator.pop(ctx);
              if (context.mounted) NotificationHelper.showSuccess(context, message: 'Categoría renombrada a $newName');
            } else {
              if (ctx.mounted) Navigator.pop(ctx);
            }
          },
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancelar'),
          ),
          ElevatedButton(
            onPressed: () async {
              final newName = controller.text.trim();
              if (newName.isNotEmpty && newName != current) {
                await provider.updateCategory(current, newName);
                if (ctx.mounted) Navigator.pop(ctx);
                if (context.mounted) NotificationHelper.showSuccess(context, message: 'Categoría renombrada a $newName');
              } else {
                if (ctx.mounted) Navigator.pop(ctx);
              }
            },
            child: const Text('Guardar'),
          ),
        ],
      ),
    );
  }

  void _showManageMarcasSheet(BuildContext context) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => DraggableScrollableSheet(
        initialChildSize: 0.75,
        maxChildSize: 0.92,
        minChildSize: 0.4,
        expand: false,
        builder: (context, scrollController) => Consumer<InventoryProvider>(
          builder: (context, provider, _) => Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 40, height: 4,
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.outlineVariant,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Icon(Icons.branding_watermark_outlined,
                        color: Theme.of(context).colorScheme.tertiary),
                    const SizedBox(width: 10),
                    Text('Marcas',
                        style: Theme.of(context)
                            .textTheme
                            .titleMedium
                            ?.copyWith(fontWeight: FontWeight.w700)),
                    const Spacer(),
                    Text(
                      '${provider.marcas.length} marca${provider.marcas.length != 1 ? 's' : ''}',
                      style: TextStyle(
                          color: Theme.of(context)
                              .colorScheme
                              .onSurfaceVariant,
                          fontSize: 13),
                    ),
                    const SizedBox(width: 8),
                    FilledButton.icon(
                      onPressed: () => _showAddItemDialog(
                        context,
                        title: 'Nueva Marca',
                        hint: 'Ej: SAMSUNG, NIKE...',
                        icon: Icons.branding_watermark_outlined,
                        color: Theme.of(context).colorScheme.tertiary,
                        onAdd: (name) => provider.addMarca(name),
                        successMessage: 'Marca creada correctamente',
                      ),
                      icon: const Icon(Icons.add_rounded, size: 18),
                      label: const Text('Nueva'),
                      style: FilledButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 8),
                        visualDensity: VisualDensity.compact,
                        backgroundColor: Theme.of(context).brightness == Brightness.dark
                            ? Theme.of(context).colorScheme.surfaceVariant
                            : Theme.of(context).colorScheme.tertiaryContainer,
                        foregroundColor: Theme.of(context).colorScheme.tertiary,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                const Divider(),
                if (provider.marcas.isEmpty)
                  Expanded(
                    child: Center(
                      child: Text('No hay marcas creadas',
                          style: TextStyle(
                              color: Theme.of(context)
                                  .colorScheme
                                  .onSurfaceVariant)),
                    ),
                  )
                else
                  Expanded(
                    child: ListView.builder(
                      controller: scrollController,
                      itemCount: provider.marcas.length,
                      itemBuilder: (context, index) {
                        final marca = provider.marcas[index];
                        final productCount = provider.products
                            .where((p) => p.marca == marca)
                            .length;
                        return ListTile(
                          contentPadding:
                              const EdgeInsets.symmetric(horizontal: 4),
                          leading: Container(
                            width: 38, height: 38,
                            decoration: BoxDecoration(
                              color: Theme.of(context)
                                  .colorScheme
                                  .tertiaryContainer
                                  .withAlpha(120),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Icon(Icons.branding_watermark_outlined,
                                size: 18,
                                color: Theme.of(context)
                                    .colorScheme
                                    .tertiary),
                          ),
                          title: Text(marca,
                              style: const TextStyle(
                                  fontWeight: FontWeight.w600)),
                          subtitle: Text(
                            '$productCount producto${productCount != 1 ? 's' : ''}',
                            style: TextStyle(
                                fontSize: 12,
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurfaceVariant),
                          ),
                          trailing: IconButton(
                            icon: Icon(Icons.edit_outlined,
                                color: Theme.of(context)
                                    .colorScheme
                                    .tertiary,
                                size: 20),
                            tooltip: 'Renombrar',
                            onPressed: () => _showEditMarcaDialog(
                                context, marca, provider),
                          ),
                        );
                      },
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _showEditMarcaDialog(
      BuildContext context, String current, InventoryProvider provider) {
    final controller = TextEditingController(text: current);
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Renombrar marca'),
        content: TextField(
          controller: controller,
          decoration: const InputDecoration(
            labelText: 'Nombre',
            prefixIcon: Icon(Icons.branding_watermark_outlined),
          ),
          textCapitalization: TextCapitalization.characters,
          inputFormatters: [
            TextInputFormatter.withFunction(
              (oldValue, newValue) =>
                  newValue.copyWith(text: newValue.text.toUpperCase()),
            ),
          ],
          autofocus: true,
          onSubmitted: (_) async {
            final newName = controller.text.trim();
            if (newName.isNotEmpty && newName != current) {
              await provider.updateMarca(current, newName);
              if (ctx.mounted) Navigator.pop(ctx);
              if (context.mounted) NotificationHelper.showSuccess(context, message: 'Marca renombrada a $newName');
            } else {
              if (ctx.mounted) Navigator.pop(ctx);
            }
          },
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancelar'),
          ),
          ElevatedButton(
            onPressed: () async {
              final newName = controller.text.trim();
              if (newName.isNotEmpty && newName != current) {
                await provider.updateMarca(current, newName);
                if (ctx.mounted) Navigator.pop(ctx);
                if (context.mounted) NotificationHelper.showSuccess(context, message: 'Marca renombrada a $newName');
              } else {
                if (ctx.mounted) Navigator.pop(ctx);
              }
            },
            child: const Text('Guardar'),
          ),
        ],
      ),
    );
  }

  void _showManagePresentationsSheet(BuildContext context) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => DraggableScrollableSheet(
        initialChildSize: 0.75,
        maxChildSize: 0.92,
        minChildSize: 0.4,
        expand: false,
        builder: (context, scrollController) => Consumer<InventoryProvider>(
          builder: (context, provider, _) => Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 40, height: 4,
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.outlineVariant,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Icon(Icons.inventory_2_outlined,
                        color: Theme.of(context).colorScheme.secondary),
                    const SizedBox(width: 10),
                    Text('Presentaciones',
                        style: Theme.of(context)
                            .textTheme
                            .titleMedium
                            ?.copyWith(fontWeight: FontWeight.w700)),
                    const Spacer(),
                    Text(
                      '${provider.presentations.length} presentación${provider.presentations.length != 1 ? 'es' : ''}',
                      style: TextStyle(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                          fontSize: 13),
                    ),
                    const SizedBox(width: 8),
                    FilledButton.icon(
                      onPressed: () => _showAddItemDialog(
                        context,
                        title: 'Nueva Presentación',
                        hint: 'Ej: CAJA 12 UNIDADES, BOLSA 500GR...',
                        icon: Icons.inventory_2_outlined,
                        color: Theme.of(context).colorScheme.secondary,
                        onAdd: (name) => provider.addPresentation(name),
                        successMessage: 'Presentación creada correctamente',
                      ),
                      icon: const Icon(Icons.add_rounded, size: 18),
                      label: const Text('Nueva'),
                      style: FilledButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 8),
                        visualDensity: VisualDensity.compact,
                        backgroundColor: Theme.of(context)
                            .colorScheme
                            .secondaryContainer,
                        foregroundColor:
                            Theme.of(context).colorScheme.secondary,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                const Divider(),
                if (provider.presentations.isEmpty)
                  Expanded(
                    child: Center(
                      child: Text('No hay presentaciones creadas',
                          style: TextStyle(
                              color: Theme.of(context)
                                  .colorScheme
                                  .onSurfaceVariant)),
                    ),
                  )
                else
                  Expanded(
                    child: ListView.builder(
                      controller: scrollController,
                      itemCount: provider.presentations.length,
                      itemBuilder: (context, index) {
                        final pres = provider.presentations[index];
                        final productCount = provider.products
                            .where((p) => p.presentation == pres)
                            .length;
                        return ListTile(
                          contentPadding:
                              const EdgeInsets.symmetric(horizontal: 4),
                          leading: Container(
                            width: 38, height: 38,
                            decoration: BoxDecoration(
                              color: Theme.of(context)
                                  .colorScheme
                                  .secondaryContainer
                                  .withAlpha(120),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Icon(Icons.inventory_2_outlined,
                                size: 18,
                                color: Theme.of(context)
                                    .colorScheme
                                    .secondary),
                          ),
                          title: Text(pres,
                              style: const TextStyle(
                                  fontWeight: FontWeight.w600)),
                          subtitle: Text(
                            '$productCount producto${productCount != 1 ? 's' : ''}',
                            style: TextStyle(
                                fontSize: 12,
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurfaceVariant),
                          ),
                          trailing: IconButton(
                            icon: Icon(Icons.edit_outlined,
                                color: Theme.of(context)
                                    .colorScheme
                                    .secondary,
                                size: 20),
                            tooltip: 'Renombrar',
                            onPressed: () => _showEditPresentationDialog(
                                context, pres, provider),
                          ),
                        );
                      },
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _showEditPresentationDialog(
      BuildContext context, String current, InventoryProvider provider) {
    final controller = TextEditingController(text: current);
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Renombrar presentación'),
        content: TextField(
          controller: controller,
          decoration: const InputDecoration(
            labelText: 'Nombre',
            prefixIcon: Icon(Icons.inventory_2_outlined),
          ),
          textCapitalization: TextCapitalization.characters,
          inputFormatters: [
            TextInputFormatter.withFunction(
              (oldValue, newValue) =>
                  newValue.copyWith(text: newValue.text.toUpperCase()),
            ),
          ],
          autofocus: true,
          onSubmitted: (_) async {
            final newName = controller.text.trim();
            if (newName.isNotEmpty && newName != current) {
              await provider.updatePresentation(current, newName);
              if (ctx.mounted) Navigator.pop(ctx);
              if (context.mounted) NotificationHelper.showSuccess(context, message: 'Presentación renombrada a $newName');
            } else {
              if (ctx.mounted) Navigator.pop(ctx);
            }
          },
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancelar'),
          ),
          ElevatedButton(
            onPressed: () async {
              final newName = controller.text.trim();
              if (newName.isNotEmpty && newName != current) {
                await provider.updatePresentation(current, newName);
                if (ctx.mounted) Navigator.pop(ctx);
                if (context.mounted) NotificationHelper.showSuccess(context, message: 'Presentación renombrada a $newName');
              } else {
                if (ctx.mounted) Navigator.pop(ctx);
              }
            },
            child: const Text('Guardar'),
          ),
        ],
      ),
    );
  }

  void _showAddItemDialog(
    BuildContext context, {
    required String title,
    required String hint,
    required IconData icon,
    required Color color,
    required Future<void> Function(String) onAdd,
    String? successMessage,
  }) {
    final controller = TextEditingController();
    bool isSubmitting = false;
    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) {
          Future<void> submit() async {
            if (isSubmitting) return;
            final name = controller.text.trim();
            if (name.isEmpty) return;
            setD(() => isSubmitting = true);
            try {
              await onAdd(name);
            } catch (e) {
              setD(() => isSubmitting = false);
              return;
            }
            if (ctx.mounted) Navigator.pop(ctx);
            if (context.mounted && successMessage != null) {
              NotificationHelper.showSuccess(context, message: successMessage);
            }
          }

          return AlertDialog(
            title: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: color.withAlpha(30),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(icon, color: color, size: 20),
                ),
                const SizedBox(width: 12),
                Text(title),
              ],
            ),
            content: TextField(
              controller: controller,
              decoration: InputDecoration(hintText: hint),
              autofocus: true,
              textCapitalization: TextCapitalization.characters,
              inputFormatters: [
                TextInputFormatter.withFunction(
                  (oldValue, newValue) =>
                      newValue.copyWith(text: newValue.text.toUpperCase()),
                ),
              ],
              onSubmitted: (_) => submit(),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Cancelar'),
              ),
              ElevatedButton(
                onPressed: isSubmitting ? null : submit,
                child: isSubmitting
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Text('Guardar'),
              ),
            ],
          );
        },
      ),
    );
  }
}

// Anchos de columna compartidos entre encabezado y filas de la tabla de
// productos (vista de escritorio). SKU · Producto · Categoría · Stock ·
// Precio · Acciones.
const int _kDispFlex = 5; // columna Disponible (solo Oficina y administradores)
const List<int> _kProductColFlex = [4, 11, 5, 4, 5, 5, 4, 4, 4, 4, 5]; // más ancho en Existencia y Detallados para que se lean completos

/// Mayor 2 y Gran mayor solo los ve el administrador (dueño de la cuenta); el vendedor y la oficina ven el Mayor 1.
bool get _seesAllPrices => !RoleSession.active || RoleSession.role == 'admin';

class _ProductsTableHeader extends StatelessWidget {
  const _ProductsTableHeader({required this.sortField, required this.sortAsc, required this.onSort, this.showAvailable = false});
  final bool showAvailable; // Oficina y administradores ven también la columna Disponible (existencia - apartado)
  final _SortField sortField;
  final bool sortAsc;
  final void Function(_SortField) onSort;

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(
      fontSize: 13.5,
      fontWeight: FontWeight.w800,
      color: Theme.of(context).colorScheme.onSurface,
    );
    final cs = Theme.of(context).colorScheme;
    Widget cell(int flex, String text, {TextAlign align = TextAlign.left, _SortField? field}) {
      if (field == null) {
        return Expanded(
          flex: flex,
          child: Padding(
            padding: const EdgeInsets.only(right: 10),
            child: Text(text, style: style, textAlign: align),
          ),
        );
      }
      final active = sortField == field;
      return Expanded(
        flex: flex,
        child: Padding(
          padding: const EdgeInsets.only(right: 6),
          child: InkWell(
            borderRadius: BorderRadius.circular(6),
            onTap: () => onSort(field),
            child: Row(
              mainAxisAlignment: align == TextAlign.right ? MainAxisAlignment.end : MainAxisAlignment.start,
              children: [
                Flexible(child: Text(text, style: style, maxLines: 1, overflow: TextOverflow.ellipsis)),
                const SizedBox(width: 3),
                Icon(
                  active ? (sortAsc ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded) : Icons.unfold_more_rounded,
                  size: 16,
                  color: active ? cs.primary : cs.onSurfaceVariant.withAlpha(110),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest.withAlpha(120),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          cell(_kProductColFlex[0], 'SKU', field: _SortField.sku),
          cell(_kProductColFlex[1], 'Producto', field: _SortField.nombre),
          cell(_kProductColFlex[2], 'Categoría', field: _SortField.categoria),
          cell(_kProductColFlex[3], 'Marca', field: _SortField.marca),
          cell(_kProductColFlex[4], 'Existencia', align: TextAlign.right, field: _SortField.stock),
          if (showAvailable) cell(_kDispFlex, 'Disponible', align: TextAlign.right),
          cell(_kProductColFlex[5], 'Detallados', align: TextAlign.right, field: _SortField.unidad),
          cell(_kProductColFlex[6], 'Costo', align: TextAlign.right),
          cell(_kProductColFlex[7], 'Mayor 1', align: TextAlign.right, field: _SortField.precio),
          if (_seesAllPrices) cell(_kProductColFlex[8], 'Mayor 2', align: TextAlign.right),
          if (_seesAllPrices) cell(_kProductColFlex[9], 'Gran mayor', align: TextAlign.right),
          cell(_kProductColFlex[10], 'Acciones', align: TextAlign.right),
        ],
      ),
    );
  }
}

/// Producto de 1 unidad por caja cuya presentación dice UNIDAD (p. ej. "UNIDAD X1"): su existencia se ve como unidades sueltas.
/// Los demás (cajas enteras, pimpinas, canecas, filtros…) muestran su existencia completa en Cajas.
bool _soldByUnit(Product p) => p.unitsPerBox <= 1 && p.presentation.trim().toUpperCase().startsWith('UNIDAD');

class _ProductRow extends StatelessWidget {
  const _ProductRow({
    required this.product,
    this.onEdit,
    this.onToggleActive,
    this.onExit,
    this.onDelete,
    this.mostrarioUnits,
    this.reservedUnits,
    this.onShowReserved,
  });
  final int? reservedUnits; // unidades apartadas en pedidos sin facturar (null = el usuario no lo ve)
  final VoidCallback? onShowReserved;
  final Product product;
  final VoidCallback? onDelete;
  final int? mostrarioUnits; // unidades sueltas del mostrario (null = el usuario no lo ve)
  // Null en modo de solo lectura (demo): esconde/deshabilita cada acción.
  final VoidCallback? onEdit;
  final VoidCallback? onToggleActive;
  final VoidCallback? onExit;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isLowStock = product.quantity <= product.minStock;
    final valueStyle = TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: cs.onSurface);
    final stockColor = product.quantity == 0
        ? cs.error
        : isLowStock
            ? const Color(0xFFC4560A)
            : const Color(0xFF388E3C);

    Widget cell(int flex, Widget child) =>
        Expanded(flex: flex, child: Padding(padding: const EdgeInsets.only(right: 10), child: child));

    // Cajas completas y unidades sueltas. Si el producto no tiene factor de caja, su unidad ya es la caja,
    // pimpina o caneca ("existencia" completa): se muestra en Cajas. Solo si su presentación dice UNIDAD
    // se muestra como unidades sueltas.
    final box = product.unitsPerBox;
    final String cajasText;
    final String sueltasText;
    if (box > 1) {
      cajasText = fmtQty(product.boxCount);
      final r = mostrarioUnits ?? product.looseCount;
      sueltasText = r == 0 ? '—' : fmtQty(r);
    } else if (_soldByUnit(product)) {
      cajasText = '—';
      sueltasText = fmtQty(product.quantity);
    } else {
      cajasText = fmtQty(product.quantity);
      sueltasText = '—';
    }
    // un precio de la lista (Mayor 1, Mayor 2 o Gran mayor) y, debajo, el de cada unidad suelta (detallado)
    Widget tierCell(double v, {bool main = false}) {
      final cp = Provider.of<CurrencyProvider>(context, listen: false);
      if (v <= 0) return Align(alignment: Alignment.centerRight, child: Text('—', style: valueStyle.copyWith(color: cs.outline)));
      return Align(
        alignment: Alignment.centerRight,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.end, children: [
          PriceText(
            formatted: cp.format(v),
            style: valueStyle.copyWith(color: main ? cs.primary : cs.onSurface, fontWeight: main ? FontWeight.w800 : FontWeight.w600),
          ),
          if (product.unitsPerBox > 1) Text('${cp.format(v / product.unitsPerBox)} c/u', style: TextStyle(fontSize: 10, color: cs.onSurfaceVariant)),
        ]),
      );
    }

    return Opacity(
      opacity: product.active ? 1.0 : 0.55,
      child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        decoration: BoxDecoration(
          color: Theme.of(context).cardColor,
          borderRadius: BorderRadius.circular(10),
          border: Border(left: BorderSide(color: stockColor, width: 4)),
          boxShadow: [BoxShadow(color: Colors.black.withAlpha(10), blurRadius: 2, offset: const Offset(0, 1))],
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onEdit,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                cell(_kProductColFlex[0], Text(product.sku, style: valueStyle, overflow: TextOverflow.ellipsis)),
                cell(
                    _kProductColFlex[1],
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: Text(product.name,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13, height: 1.25)),
                        ),
                        if (!product.active) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: cs.surfaceContainerHighest,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text('INACTIVO',
                                style: TextStyle(fontSize: 9, fontWeight: FontWeight.w700, color: cs.outline)),
                          ),
                        ],
                      ],
                    )),
                cell(_kProductColFlex[2], Text(product.category, style: valueStyle, overflow: TextOverflow.ellipsis)),
                cell(_kProductColFlex[3], Text(product.marca, style: valueStyle, overflow: TextOverflow.ellipsis)),
                cell(
                    _kProductColFlex[4],
                    Align(
                      alignment: Alignment.centerRight,
                      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.end, children: [
                        Tooltip(
                          message: '${fmtQty(product.quantity)} unidades en total',
                          child: Text(cajasText,
                              style: valueStyle.copyWith(color: stockColor, fontWeight: FontWeight.w700),
                              overflow: TextOverflow.ellipsis),
                        ),
                        // solo si hay algo apartado: una línea pequeña naranja; al tocarla se ve qué pedidos lo tienen
                        if ((reservedUnits ?? 0) > 0)
                          InkWell(
                            onTap: onShowReserved,
                            child: Text(
                              '${box > 1 ? fmtQty((reservedUnits! / box).ceil()) : fmtQty(reservedUnits!)} apartada${(box > 1 ? (reservedUnits! / box).ceil() : reservedUnits!) == 1 ? '' : 's'}',
                              style: const TextStyle(fontSize: 10.5, color: Color(0xFFC4560A), fontWeight: FontWeight.w700),
                            ),
                          ),
                      ]),
                    )),
                if (reservedUnits != null)
                  cell(
                      _kDispFlex,
                      Align(
                        alignment: Alignment.centerRight,
                        child: Builder(builder: (_) {
                          final disp = (product.quantity - reservedUnits!).clamp(0, product.quantity);
                          final txt = box > 1 ? fmtQty(disp ~/ box) : (_soldByUnit(product) || box <= 1 ? fmtQty(disp) : fmtQty(disp));
                          return Tooltip(
                            message: '${fmtQty(disp)} unidades disponibles (existencia menos lo apartado)',
                            child: Text(txt, style: valueStyle.copyWith(fontWeight: FontWeight.w800, color: disp == 0 ? cs.error : cs.onSurface)),
                          );
                        }),
                      )),
                cell(
                    _kProductColFlex[5],
                    Align(
                      alignment: Alignment.centerRight,
                      child: Text(sueltasText,
                          style: valueStyle.copyWith(
                              color: sueltasText == '—' ? cs.outline : stockColor, fontWeight: FontWeight.w700),
                          overflow: TextOverflow.ellipsis),
                    )),
                cell(
                    _kProductColFlex[6],
                    Align(
                      alignment: Alignment.centerRight,
                      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.end, children: [
                        Text(
                          product.averageCost > 0 ? Provider.of<CurrencyProvider>(context, listen: false).format(product.averageCost * (product.unitsPerBox > 1 ? product.unitsPerBox : 1)) : '—',
                          style: valueStyle.copyWith(fontWeight: FontWeight.w600),
                        ),
                        // costo de cada unidad suelta (detallado): el de la caja entre las unidades por caja
                        if (product.unitsPerBox > 1 && product.averageCost > 0)
                          Text('${Provider.of<CurrencyProvider>(context, listen: false).format(product.averageCost)} c/u', style: TextStyle(fontSize: 10, color: cs.onSurfaceVariant)),
                      ]),
                    )),
                cell(_kProductColFlex[7], tierCell(product.price, main: true)),
                if (_seesAllPrices) cell(_kProductColFlex[8], tierCell(product.priceMayor2)),
                if (_seesAllPrices) cell(_kProductColFlex[9], tierCell(product.priceGranMayor)),
                Expanded(
                  flex: _kProductColFlex[10],
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      IconButton(
                        icon: const Icon(Icons.remove_rounded, size: 18),
                        tooltip: 'Dar de baja',
                        onPressed: onExit,
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.all(6),
                        constraints: const BoxConstraints(),
                        color: cs.tertiary,
                      ),
                      IconButton(
                        icon: Icon(product.active ? Icons.visibility_off_outlined : Icons.visibility_outlined,
                            size: 18),
                        tooltip: product.active ? 'Desactivar' : 'Activar',
                        onPressed: onToggleActive,
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.all(6),
                        constraints: const BoxConstraints(),
                        color: product.active ? cs.outline : cs.primary,
                      ),
                      if (onDelete != null)
                      IconButton(
                        icon: const Icon(Icons.delete_outline_rounded, size: 18),
                        tooltip: 'Eliminar (nunca tuvo movimientos)',
                        onPressed: onDelete,
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.all(6),
                        constraints: const BoxConstraints(),
                        color: cs.error,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ProductsPagerBar extends StatelessWidget {
  const _ProductsPagerBar({
    this.endInset = 0,
    required this.start,
    required this.end,
    required this.total,
    required this.pageSize,
    required this.page,
    required this.totalPages,
    required this.onPageSizeChanged,
    required this.onPageChanged,
  });
  final double endInset;
  final int start;
  final int end;
  final int total;
  final int pageSize;
  final int page;
  final int totalPages;
  final ValueChanged<int> onPageSizeChanged;
  final ValueChanged<int> onPageChanged;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final textStyle = TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant);

    Widget roundArrow(IconData icon, VoidCallback? onTap) => InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(20),
          child: Container(
            width: 38,
            height: 38,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: cs.surface,
              border: Border.all(color: cs.outlineVariant),
            ),
            child: Icon(icon, size: 20, color: onTap == null ? cs.onSurfaceVariant.withAlpha(90) : cs.primary),
          ),
        );

    return Container(
      width: double.infinity,
      padding: EdgeInsets.fromLTRB(16, 10, 16 + endInset, 10),
      decoration: BoxDecoration(
        color: cs.surface,
        border: Border(top: BorderSide(color: cs.outlineVariant.withAlpha(120))),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          roundArrow(Icons.chevron_left_rounded, page > 0 ? () => onPageChanged(page - 1) : null),
          const SizedBox(width: 16),
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Página ${page + 1} de $totalPages',
                  style: textStyle.copyWith(fontWeight: FontWeight.w700, color: cs.onSurface)),
              const SizedBox(height: 2),
              _PageSizeTrigger(
                label: '$start–$end de $total · Ver $pageSize',
                onTap: () => _showProductPageSizeSheet(context, pageSize, onPageSizeChanged),
              ),
            ],
          ),
          const SizedBox(width: 16),
          roundArrow(Icons.chevron_right_rounded, page < totalPages - 1 ? () => onPageChanged(page + 1) : null),
        ],
      ),
    );
  }
}

/// Texto "1–20 de 32 · Ver 20" que abre la hoja para cambiar cuántos
/// productos ver por página. Lleva una flechita para que se note que es
/// tocable (antes era texto plano, sin ninguna pista de que hacía algo).
class _PageSizeTrigger extends StatelessWidget {
  const _PageSizeTrigger({required this.label, required this.onTap});
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(20),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(label, style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
            const SizedBox(width: 2),
            Icon(Icons.keyboard_arrow_down_rounded, size: 14, color: cs.onSurfaceVariant),
          ],
        ),
      ),
    );
  }
}

void _showProductPageSizeSheet(BuildContext context, int current, ValueChanged<int> onChanged) {
  showModalBottomSheet(
    context: context,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
    builder: (ctx) => Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 28),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Productos por página', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
          const SizedBox(height: 12),
          for (final n in const [5, 10, 20, 50, 100])
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text('$n'),
              trailing: current == n
                  ? Icon(Icons.check_circle_rounded, color: Theme.of(ctx).colorScheme.primary)
                  : null,
              onTap: () {
                onChanged(n);
                Navigator.pop(ctx);
              },
            ),
        ],
      ),
    ),
  );
}

/// Botón "Gestionar" del AppBar de Inventario: agrupa las 4 acciones de
/// configuración (categorías, marcas, presentaciones, % ganancia global) en
/// un único menú desplegable en vez de 4 iconos sueltos, para un look más
/// de barra de herramientas de escritorio.
class _ManageMenuButton extends StatelessWidget {
  final VoidCallback onCategorias;
  final VoidCallback onMarcas;
  final VoidCallback onPresentaciones;
  final VoidCallback onMargen;
  final VoidCallback onOrden;

  const _ManageMenuButton({
    required this.onCategorias,
    required this.onMarcas,
    required this.onPresentaciones,
    required this.onMargen,
    required this.onOrden,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return PopupMenuButton<VoidCallback>(
      tooltip: 'Gestionar',
      offset: const Offset(0, 44),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      onSelected: (action) => action(),
      itemBuilder: (context) => [
        PopupMenuItem(
          value: onCategorias,
          child: const _ManageMenuItem(
            icon: Icons.category_outlined,
            label: 'Categorías',
          ),
        ),
        PopupMenuItem(
          value: onMarcas,
          child: const _ManageMenuItem(
            icon: Icons.branding_watermark_outlined,
            label: 'Marcas',
          ),
        ),
        PopupMenuItem(
          value: onPresentaciones,
          child: const _ManageMenuItem(
            icon: Icons.inventory_2_outlined,
            label: 'Presentaciones',
          ),
        ),
        PopupMenuItem(
          value: onMargen,
          child: const _ManageMenuItem(
            icon: Icons.percent_rounded,
            label: '% Ganancia global',
          ),
        ),
        PopupMenuItem(
          value: onOrden,
          child: const _ManageMenuItem(
            icon: Icons.format_list_numbered_rounded,
            label: 'Orden del catálogo',
          ),
        ),
      ],
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: colorScheme.surfaceContainerHighest.withAlpha(120),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: colorScheme.outline.withAlpha(40)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.tune_rounded, size: 18, color: colorScheme.onSurface),
            const SizedBox(width: 6),
            Text('Gestionar',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: colorScheme.onSurface,
                )),
            const SizedBox(width: 4),
            Icon(Icons.keyboard_arrow_down_rounded,
                size: 18, color: colorScheme.onSurfaceVariant),
          ],
        ),
      ),
    );
  }
}

enum _SortField { orden, sku, nombre, categoria, marca, stock, unidad, precio }
enum _StockFilter { todos, agotado, bajo, conExistencia }

extension on _SortField {
  String get label => switch (this) {
        _SortField.orden => 'Orden del catálogo',
        _SortField.sku => 'Código (SKU)',
        _SortField.nombre => 'Nombre',
        _SortField.categoria => 'Categoría',
        _SortField.marca => 'Marca',
        _SortField.stock => 'Existencia',
        _SortField.unidad => 'Detallados',
        _SortField.precio => 'Precio',
      };
}

/// Selector de categoría tipo "select" de escritorio (reemplaza los chips
/// horizontales con scroll, que se sentían más de app móvil).
class _CategorySelect extends StatelessWidget {
  final List<String> categories;
  final String? selected;
  final ValueChanged<String?> onChanged;

  const _CategorySelect({
    required this.categories,
    required this.selected,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      height: 48,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: isDark ? colorScheme.surfaceContainerHighest : Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colorScheme.outlineVariant.withValues(alpha: .6)),
        boxShadow: const [
          BoxShadow(color: Color(0x0F000000), blurRadius: 3, offset: Offset(0, 1)),
        ],
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String?>(
          value: selected,
          hint: const Text('Categoría: Todas',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
          icon: Icon(Icons.keyboard_arrow_down_rounded,
              color: colorScheme.onSurfaceVariant),
          borderRadius: BorderRadius.circular(12),
          items: [
            const DropdownMenuItem<String?>(
              value: null,
              child: Text('Categoría: Todas',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
            ),
            ...categories.map((c) => DropdownMenuItem<String?>(
                  value: c,
                  child: Text(c,
                      style: const TextStyle(
                          fontSize: 13, fontWeight: FontWeight.w600)),
                )),
          ],
          onChanged: onChanged,
        ),
      ),
    );
  }
}

/// Selector genérico de filtro tipo "Etiqueta: Todos" (usado para Marca,
/// Estado y Stock), con el mismo estilo visual que _CategorySelect.
class _SimpleFilterSelect<T> extends StatelessWidget {
  final String label;
  final List<T> options;
  final T? selected;
  final ValueChanged<T?> onChanged;
  final String Function(T)? optionLabel;
  final String? allText; // texto de la opción "todos" (por defecto "Etiqueta: Todos")

  const _SimpleFilterSelect({
    this.allText,
    required this.label,
    required this.options,
    required this.selected,
    required this.onChanged,
    this.optionLabel,
  });

  String _labelFor(T v) => optionLabel != null ? optionLabel!(v) : v.toString();

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final hintText = allText ?? '$label: Todos';
    return Container(
      height: 48,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: isDark ? colorScheme.surfaceContainerHighest : Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colorScheme.outlineVariant.withValues(alpha: .6)),
        boxShadow: const [
          BoxShadow(color: Color(0x0F000000), blurRadius: 3, offset: Offset(0, 1)),
        ],
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<T?>(
          value: selected,
          hint: Text(hintText, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
          icon: Icon(Icons.keyboard_arrow_down_rounded, color: colorScheme.onSurfaceVariant),
          borderRadius: BorderRadius.circular(12),
          items: [
            DropdownMenuItem<T?>(
              value: null,
              child: Text(hintText, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
            ),
            ...options.map((o) => DropdownMenuItem<T?>(
                  value: o,
                  child: Text(_labelFor(o), style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                )),
          ],
          onChanged: onChanged,
        ),
      ),
    );
  }
}

/// Control de orden ("↕ Ordenar") junto al contador de resultados. Una fila
/// por campo; el campo activo muestra la flecha y "Asc"/"Desc" actuales, y
/// tocarlo de nuevo invierte la dirección (mismo patrón que Cuentas x
/// Cobrar/Pagar).
class _SortSelect extends StatelessWidget {
  final _SortField field;
  final bool asc;
  final ValueChanged<_SortField> onChanged;

  const _SortSelect({required this.field, required this.asc, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return PopupMenuButton<_SortField>(
      tooltip: 'Ordenar',
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      onSelected: onChanged,
      itemBuilder: (context) => _SortField.values
          .map((f) => PopupMenuItem(
                value: f,
                child: Row(
                  children: [
                    Icon(
                      field == f
                          ? (asc ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded)
                          : Icons.sort_rounded,
                      size: 16,
                      color: field == f ? colorScheme.primary : colorScheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 8),
                    Text(f.label,
                        style: TextStyle(
                            fontSize: 13,
                            fontWeight: field == f ? FontWeight.w700 : FontWeight.normal,
                            color: field == f ? colorScheme.primary : null)),
                    if (field == f) ...[
                      const Spacer(),
                      Text(asc ? 'Asc' : 'Desc',
                          style: TextStyle(fontSize: 12, color: colorScheme.primary)),
                    ],
                  ],
                ),
              ))
          .toList(),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
        decoration: BoxDecoration(
          border: Border.all(color: colorScheme.outline.withAlpha(40)),
          borderRadius: BorderRadius.circular(9),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.swap_vert_rounded, size: 16, color: colorScheme.onSurfaceVariant),
            const SizedBox(width: 5),
            Text('Ordenar',
                style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: colorScheme.onSurfaceVariant)),
          ],
        ),
      ),
    );
  }
}

class _ManageMenuItem extends StatelessWidget {
  final IconData icon;
  final String label;
  const _ManageMenuItem({required this.icon, required this.label});

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        Icon(icon, size: 19, color: colorScheme.onSurfaceVariant),
        const SizedBox(width: 12),
        Text(label,
            style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500)),
      ],
    );
  }
}
