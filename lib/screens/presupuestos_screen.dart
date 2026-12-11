import 'package:flutter/material.dart';
import '../widgets/keyboard_inset.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../models/presupuesto.dart';
import '../models/presupuesto_item.dart';
import '../models/product.dart';
import '../providers/currency_provider.dart';
import '../utils/notification_helper.dart';
import '../providers/inventory_provider.dart';
import '../services/supabase_service.dart';
import 'presupuesto_invoice_screen.dart';
import '../utils/format_utils.dart';
import '../widgets/person_picker_screen.dart';
import '../widgets/price_text.dart';
import '../widgets/search_field_box.dart';
import '../utils/sku_label.dart';

class PresupuestosScreen extends StatefulWidget {
  const PresupuestosScreen({super.key});

  @override
  State<PresupuestosScreen> createState() => _PresupuestosScreenState();
}

class _PresupuestosScreenState extends State<PresupuestosScreen>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      Provider.of<InventoryProvider>(context, listen: false).loadProducts();
    });
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Cotizaciones'),
        bottom: TabBar(
          controller: _tabController,
          tabs: const [
            Tab(icon: Icon(Icons.add_rounded), text: 'Nueva Cotización'),
            Tab(icon: Icon(Icons.history_rounded), text: 'Historial'),
          ],
        ),
      ),
      body: TabBarView(
        controller: _tabController,
        children: [
          _NewPresupuestoTab(onPresupuestoCompleted: () {
            _tabController.animateTo(1);
          }),
          const _PresupuestosHistoryTab(),
        ],
      ),
    );
  }
}

// --- Tab: Nuevo Presupuesto ---

class _NewPresupuestoTab extends StatefulWidget {
  final VoidCallback onPresupuestoCompleted;

  const _NewPresupuestoTab({required this.onPresupuestoCompleted});

  @override
  State<_NewPresupuestoTab> createState() => _NewPresupuestoTabState();
}

class _NewPresupuestoTabState extends State<_NewPresupuestoTab> {
  final List<_CartItem> _cartItems = [];
  int? _selectedClientId;
  double _globalDiscountPct = 0.0;
  final _globalDiscountCtrl = TextEditingController(text: '0');

  @override
  void dispose() {
    _globalDiscountCtrl.dispose();
    super.dispose();
  }

  double _resolvedDiscount(_CartItem item) =>
      item.itemDiscount > 0 ? item.itemDiscount : _globalDiscountPct;

  double _effectivePrice(_CartItem item) =>
      item.unitPrice * (1.0 - _resolvedDiscount(item) / 100.0);

  double get _subtotal => _cartItems.fold(
      0.0, (sum, item) => sum + item.unitPrice * item.quantity);

  double get _total => _cartItems.fold(
      0.0, (sum, item) => sum + _effectivePrice(item) * item.quantity);

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final provider = Provider.of<InventoryProvider>(context);
    final cp = Provider.of<CurrencyProvider>(context);

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 800),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
              child: _buildClientField(context, provider),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
              child: Card(
                margin: EdgeInsets.zero,
                child: InkWell(
                  onTap: () => _showAddProductDialog(provider),
                  borderRadius: BorderRadius.circular(16),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 16, vertical: 12),
                    child: Row(
                      children: [
                        Builder(builder: (context) {
                          final isDark = Theme.of(context).brightness == Brightness.dark;
                          return Container(
                            width: 46,
                            height: 46,
                            decoration: BoxDecoration(
                              color: isDark
                                  ? colorScheme.tertiary.withAlpha(80)
                                  : colorScheme.tertiaryContainer,
                              borderRadius: BorderRadius.circular(13),
                            ),
                            child: Icon(Icons.add_shopping_cart_rounded,
                                color: isDark ? Colors.white : colorScheme.tertiary,
                                size: 22),
                          );
                        }),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('Agregar Producto',
                                  style: TextStyle(
                                      fontWeight: FontWeight.w700,
                                      fontSize: 15,
                                      color: colorScheme.onSurface)),
                              const SizedBox(height: 2),
                              Text('Seleccionar producto y cantidad',
                                  style: TextStyle(
                                      fontSize: 12,
                                      color:
                                          colorScheme.onSurfaceVariant)),
                            ],
                          ),
                        ),
                        Icon(Icons.chevron_right_rounded,
                            color: colorScheme.onSurfaceVariant),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            Expanded(
              child: _cartItems.isEmpty
                  ? Center(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(Icons.description_outlined,
                              size: 56,
                              color: colorScheme.outlineVariant),
                          const SizedBox(height: 12),
                          Text('Agrega productos a la cotización',
                              style: TextStyle(
                                  color: colorScheme.onSurfaceVariant)),
                        ],
                      ),
                    )
                  : ListView.builder(
                      padding:
                          const EdgeInsets.symmetric(horizontal: 16),
                      itemCount: _cartItems.length,
                      itemBuilder: (context, index) {
                        final item = _cartItems[index];
                        final disc = _resolvedDiscount(item);
                        final effPrice = _effectivePrice(item);
                        final hasDiscount = disc > 0;
                        final isGlobal =
                            item.itemDiscount == 0 && _globalDiscountPct > 0;
                        return Card(
                          margin:
                              const EdgeInsets.symmetric(vertical: 4),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(12),
                            onTap: () => _showEditItemDialog(index),
                            child: Padding(
                              padding:
                                  const EdgeInsets.fromLTRB(12, 10, 4, 10),
                              child: Row(
                                children: [
                                  Builder(builder: (context) {
                                    final isDark = Theme.of(context).brightness == Brightness.dark;
                                    return Container(
                                      width: 40,
                                      height: 40,
                                      decoration: BoxDecoration(
                                        color: isDark
                                            ? colorScheme.surfaceVariant
                                            : colorScheme.tertiaryContainer.withAlpha(100),
                                        borderRadius: BorderRadius.circular(10),
                                      ),
                                      child: Center(
                                        child: Text('${item.quantity}',
                                            style: TextStyle(
                                                fontWeight: FontWeight.w800,
                                                color: colorScheme.tertiary)),
                                      ),
                                    );
                                  }),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(skuName(item.product?.sku, item.productName),
                                            style: const TextStyle(
                                                fontWeight:
                                                    FontWeight.w600)),
                                        if (hasDiscount)
                                          Row(
                                            children: [
                                              PriceText(formatted: cp.format(item.unitPrice),
                                                  style: TextStyle(fontSize: 12, color: colorScheme.onSurfaceVariant)),
                                              Text(' − ${disc.toStringAsFixed(0)}%${isGlobal ? ' (global)' : ''} = ',
                                                  style: TextStyle(fontSize: 12, color: colorScheme.onSurfaceVariant)),
                                              PriceText(formatted: cp.format(effPrice),
                                                  style: TextStyle(fontSize: 12, color: colorScheme.onSurfaceVariant)),
                                              Text('/u',
                                                  style: TextStyle(fontSize: 12, color: colorScheme.onSurfaceVariant)),
                                            ],
                                          ),
                                        Row(
                                          children: [
                                            if (!hasDiscount) ...[
                                              PriceText(formatted: cp.format(effPrice),
                                                  style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                                              const Text('/u × ', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                                            ] else
                                              Text('× ', style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                                            Text('${item.quantity} = ', style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                                            PriceText(formatted: cp.format(effPrice * item.quantity),
                                                style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                                          ],
                                        ),
                                      ],
                                    ),
                                  ),
                                  IconButton(
                                    icon: Icon(Icons.edit_outlined,
                                        size: 20,
                                        color: colorScheme.primary),
                                    tooltip: 'Editar',
                                    onPressed: () =>
                                        _showEditItemDialog(index),
                                  ),
                                  IconButton(
                                    icon: Icon(
                                        Icons.remove_circle_outline,
                                        size: 20,
                                        color: colorScheme.error),
                                    tooltip: 'Eliminar',
                                    onPressed: () => setState(
                                        () => _cartItems.removeAt(index)),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    ),
            ),
            if (_cartItems.isNotEmpty)
              Container(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
                decoration: BoxDecoration(
                  color:
                      Theme.of(context).cardTheme.color ?? Colors.white,
                  borderRadius: const BorderRadius.only(
                    topLeft: Radius.circular(24),
                    topRight: Radius.circular(24),
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withAlpha(10),
                      blurRadius: 10,
                      offset: const Offset(0, -4),
                    ),
                  ],
                ),
                child: Column(
                  children: [
                    Row(
                      children: [
                        Icon(Icons.local_offer_outlined,
                            size: 18, color: colorScheme.primary),
                        const SizedBox(width: 8),
                        Text('Descuento global:',
                            style: TextStyle(
                                color: colorScheme.onSurfaceVariant,
                                fontSize: 13)),
                        const SizedBox(width: 8),
                        SizedBox(
                          width: 72,
                          child: TextField(
                            controller: _globalDiscountCtrl,
                            keyboardType:
                                const TextInputType.numberWithOptions(
                                    decimal: true),
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 14),
                            decoration: InputDecoration(
                              isDense: true,
                              contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 8),
                              suffixText: '%',
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(8),
                              ),
                            ),
                            onChanged: (v) {
                              final pct = double.tryParse(v) ?? 0.0;
                              setState(() => _globalDiscountPct =
                                  pct.clamp(0.0, 100.0));
                            },
                          ),
                        ),
                        const Spacer(),
                        if (_subtotal > _total)
                          Text(
                            '− ${cp.format(_subtotal - _total)}',
                            style: TextStyle(
                                color: colorScheme.error,
                                fontWeight: FontWeight.w600,
                                fontSize: 13),
                          ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    if (_subtotal > _total) ...[
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text('Subtotal:',
                              style: TextStyle(
                                  color: colorScheme.onSurfaceVariant,
                                  fontSize: 13)),
                          PriceText(formatted: cp.format(_subtotal),
                              style: TextStyle(
                                  color: colorScheme.onSurfaceVariant,
                                  fontSize: 13)),
                        ],
                      ),
                      const SizedBox(height: 4),
                    ],
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                            '${_cartItems.length} producto${_cartItems.length != 1 ? 's' : ''}',
                            style: TextStyle(
                                color: colorScheme.onSurfaceVariant)),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text('Total: ',
                                style: TextStyle(
                                    fontSize: 20,
                                    fontWeight: FontWeight.w800,
                                    color: colorScheme.primary)),
                            PriceText(
                              formatted: cp.format(_total),
                              style: TextStyle(
                                  fontSize: 20,
                                  fontWeight: FontWeight.w800,
                                  color: colorScheme.primary),
                            ),
                          ],
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    SizedBox(
                      width: double.infinity,
                      height: 52,
                      child: ElevatedButton.icon(
                        onPressed: () => _confirmPresupuesto(provider),
                        icon: const Icon(Icons.check_rounded),
                        label: const Text('Confirmar Cotización'),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildClientField(BuildContext context, InventoryProvider provider) {
    final colorScheme = Theme.of(context).colorScheme;
    final hasClient = provider.clients.any((c) => c.id == _selectedClientId);
    final selectedClient = hasClient
        ? provider.clients.firstWhere((c) => c.id == _selectedClientId)
        : null;
    final initials = selectedClient == null
        ? ''
        : selectedClient.name.trim().split(' ').take(2).map((w) => w.isNotEmpty ? w[0] : '').join().toUpperCase();

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colorScheme.outline.withAlpha(60)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Row(
        children: [
          if (selectedClient != null)
            Container(width: 4, color: colorScheme.primary),
          Expanded(
            child: InkWell(
              onTap: () => _showClientPickerSheet(context, provider),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                child: selectedClient == null
                    ? Row(
                        children: [
                          Icon(Icons.person_outline_rounded, color: colorScheme.onSurfaceVariant),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text('Seleccionar cliente',
                                style: TextStyle(color: colorScheme.onSurfaceVariant, fontSize: 14)),
                          ),
                          Icon(Icons.arrow_drop_down_rounded, color: colorScheme.onSurfaceVariant),
                        ],
                      )
                    : Row(
                        children: [
                          Container(
                            width: 34,
                            height: 34,
                            decoration: BoxDecoration(color: colorScheme.primaryContainer, shape: BoxShape.circle),
                            alignment: Alignment.center,
                            child: Text(initials, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: colorScheme.primary)),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(selectedClient.name,
                                style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
                                overflow: TextOverflow.ellipsis),
                          ),
                          if (selectedClient.rif != null && selectedClient.rif!.isNotEmpty) ...[
                            const SizedBox(width: 8),
                            Container(width: 1, height: 16, color: colorScheme.primary.withOpacity(0.4)),
                            const SizedBox(width: 8),
                            Text(selectedClient.rif!, style: TextStyle(fontSize: 12, color: colorScheme.onSurfaceVariant)),
                          ],
                          const SizedBox(width: 4),
                          Icon(Icons.arrow_drop_down_rounded, color: colorScheme.onSurfaceVariant),
                        ],
                      ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _showClientPickerSheet(BuildContext context, InventoryProvider provider) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PersonPickerScreen(
          title: 'Seleccionar cliente',
          people: provider.clients
              .where((c) => !c.isPending && c.active)
              .map((c) => PickablePerson(id: c.id!, name: c.name, rif: c.rif))
              .toList(),
          selectedId: _selectedClientId,
          onSelected: (person) {
            setState(() => _selectedClientId = person.id);
          },
        ),
      ),
    );
  }

  void _showAddProductDialog(InventoryProvider provider) {
    final searchController = TextEditingController();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => KeyboardInset(child: Builder(builder: (ctx) {
        return StatefulBuilder(
          builder: (context, setModalState) {
            final query = searchController.text.toLowerCase();
            // All products (no stock restriction for presupuestos)
            final available = provider.products.where((p) {
              return query.isEmpty ||
                  p.name.toLowerCase().contains(query) ||
                  p.sku.toLowerCase().contains(query);
            }).toList();

            return DraggableScrollableSheet(
              initialChildSize: 0.7,
              maxChildSize: 0.9,
              minChildSize: 0.4,
              expand: false,
              builder: (context, scrollController) {
                return Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    children: [
                      Container(
                          width: 40,
                          height: 4,
                          decoration: BoxDecoration(
                              color: Theme.of(context)
                                  .colorScheme
                                  .outlineVariant,
                              borderRadius: BorderRadius.circular(2))),
                      const SizedBox(height: 16),
                      TextField(
                        controller: searchController,
                        decoration: const InputDecoration(
                            hintText: 'Buscar producto...',
                            prefixIcon: Icon(Icons.search_rounded)),
                        onChanged: (_) => setModalState(() {}),
                      ),
                      const SizedBox(height: 12),
                      Expanded(
                        child: ListView.builder(
                          controller: scrollController,
                          itemCount: available.length,
                          itemBuilder: (context, index) {
                            final product = available[index];
                            final cp = Provider.of<CurrencyProvider>(
                                context,
                                listen: false);
                            final colorScheme = Theme.of(context).colorScheme;
                            final isLowStock = product.quantity <= product.minStock;
                            final stockColor = isLowStock ? const Color(0xFFEF9F27) : const Color(0xFF639922);
                            final badgeBg = isLowStock ? const Color(0xFFFAEEDA) : const Color(0xFFEAF3DE);
                            final badgeFg = isLowStock ? const Color(0xFF854F0B) : const Color(0xFF27500A);
                            return Container(
                              margin: const EdgeInsets.only(bottom: 8),
                              decoration: BoxDecoration(
                                color: Colors.white,
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(color: colorScheme.outlineVariant.withAlpha(100)),
                              ),
                              child: InkWell(
                                borderRadius: BorderRadius.circular(14),
                                onTap: () {
                                  Navigator.pop(ctx);
                                  _showQuantityDialog(product);
                                },
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                                  child: Row(
                                    children: [
                                      Container(
                                        width: 8, height: 8,
                                        margin: const EdgeInsets.only(right: 10),
                                        decoration: BoxDecoration(color: stockColor, shape: BoxShape.circle),
                                      ),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Text(skuName(product.sku, product.name),
                                                style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
                                                maxLines: 1, overflow: TextOverflow.ellipsis),
                                            const SizedBox(height: 4),
                                            Row(
                                              children: [
                                                Text(fmtStockBoxes(product.quantity, product.unitsPerBox),
                                                    style: TextStyle(fontSize: 12, color: colorScheme.onSurfaceVariant)),
                                                const SizedBox(width: 6),
                                                Container(
                                                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                                  decoration: BoxDecoration(
                                                    color: badgeBg,
                                                    borderRadius: BorderRadius.circular(8),
                                                  ),
                                                  child: Text(isLowStock ? 'existencia baja' : 'en existencia',
                                                      style: TextStyle(fontSize: 10, color: badgeFg, fontWeight: FontWeight.w600)),
                                                ),
                                              ],
                                            ),
                                          ],
                                        ),
                                      ),
                                      const SizedBox(width: 10),
                                      PriceText(
                                        formatted: cp.format(product.price),
                                        style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: colorScheme.primary),
                                      ),
                                      const SizedBox(width: 10),
                                      Container(
                                        width: 30, height: 30,
                                        decoration: BoxDecoration(color: colorScheme.primary.withOpacity(0.1), shape: BoxShape.circle),
                                        child: Icon(Icons.add_rounded, size: 18, color: colorScheme.primary),
                                      ),
                                    ],
                                  ),
                                ),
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
      })),
    );
  }

  void _showQuantityDialog(Product product) {
    final qtyController = TextEditingController(text: '1');
    final priceController =
        TextEditingController(text: product.price.priceField);
    final discountController = TextEditingController(text: '0');
    // Producto con caja: se cotiza por CAJA por defecto (el precio de la
    // ficha es el de la caja); si se cambia a unidad, el precio pasa a ser
    // el de la unidad suelta.
    final hasBox = product.unitsPerBox > 1;
    String quoteMode = hasBox ? 'caja' : 'unidad';

    final qtyFocus = FocusNode();
    final priceFocus = FocusNode();
    final discountFocus = FocusNode();

    qtyFocus.addListener(() {
      if (qtyFocus.hasFocus) {
        qtyController.selection = TextSelection(
          baseOffset: 0,
          extentOffset: qtyController.text.length,
        );
      }
    });

    qtyFocus.onKeyEvent = (_, event) {
      if (event is KeyDownEvent &&
          event.logicalKey == LogicalKeyboardKey.arrowDown) {
        priceFocus.requestFocus();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    };

    priceFocus.onKeyEvent = (_, event) {
      if (event is KeyDownEvent) {
        if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
          qtyFocus.requestFocus();
          return KeyEventResult.handled;
        }
        if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
          discountFocus.requestFocus();
          return KeyEventResult.handled;
        }
      }
      return KeyEventResult.ignored;
    };

    discountFocus.onKeyEvent = (_, event) {
      if (event is KeyDownEvent &&
          event.logicalKey == LogicalKeyboardKey.arrowUp) {
        priceFocus.requestFocus();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    };

    showDialog(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            final cp =
                Provider.of<CurrencyProvider>(context, listen: false);

            double effectivePrice() {
              final price = double.tryParse(priceController.text) ?? 0;
              final pct = (double.tryParse(discountController.text) ?? 0)
                  .clamp(0.0, 100.0);
              return price * (1.0 - pct / 100.0);
            }

            void tryAdd() {
              final qty = int.tryParse(qtyController.text);
              final price = double.tryParse(priceController.text);
              final disc =
                  (double.tryParse(discountController.text) ?? 0.0)
                      .clamp(0.0, 100.0);
              if (hasBox && quoteMode.isEmpty) return;
              if (qty == null || qty <= 0 || price == null || price < 0)
                return;
              setState(() {
                _cartItems.add(_CartItem(
                  product: product,
                  productName: hasBox
                      ? '${product.name} · ${quoteMode == 'caja' ? 'CAJA x${product.unitsPerBox}' : 'UNIDAD'}'
                      : product.name,
                  quantity: qty,
                  unitPrice: price,
                  itemDiscount: disc,
                ));
              });
              Navigator.pop(ctx);
            }

            return AlertDialog(
              title: Text(product.name),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (hasBox) ...[
                      SegmentedButton<String>(
                        segments: [
                          ButtonSegment(value: 'caja', label: Text('Caja x${product.unitsPerBox}')),
                          const ButtonSegment(value: 'unidad', label: Text('Unidad x1')),
                        ],
                        selected: quoteMode.isEmpty ? <String>{} : {quoteMode},
                        emptySelectionAllowed: true,
                        onSelectionChanged: (sel) => setDialogState(() {
                          if (sel.isEmpty) return;
                          quoteMode = sel.first;
                          priceController.text = (quoteMode == 'caja'
                                  ? product.price
                                  : product.price / product.unitsPerBox)
                              .priceField;
                        }),
                      ),
                      const SizedBox(height: 12),
                    ],
                    if (hasBox && quoteMode.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 10),
                        child: Text('Elige primero cómo se cotiza este producto: por caja o por unidad.',
                            textAlign: TextAlign.center,
                            style: TextStyle(fontSize: 13, color: Theme.of(context).colorScheme.error)),
                      )
                    else ...[
                    TextField(
                      controller: qtyController,
                      focusNode: qtyFocus,
                      decoration: InputDecoration(
                          labelText: hasBox && quoteMode == 'caja' ? 'Cantidad de cajas' : 'Cantidad'),
                      keyboardType: TextInputType.number,
                      textInputAction: TextInputAction.next,
                      autofocus: true,
                      onSubmitted: (_) => priceFocus.requestFocus(),
                      onChanged: (_) => setDialogState(() {}),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: priceController,
                      focusNode: priceFocus,
                      decoration: const InputDecoration(
                          labelText: 'Precio de venta',
                          prefixText: '\$ '),
                      keyboardType:
                          const TextInputType.numberWithOptions(
                              decimal: true),
                      textInputAction: TextInputAction.next,
                      onSubmitted: (_) => discountFocus.requestFocus(),
                      onChanged: (_) => setDialogState(() {}),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: discountController,
                      focusNode: discountFocus,
                      decoration: const InputDecoration(
                        labelText: 'Descuento por unidad',
                        suffixText: '%',
                        hintText: '0',
                      ),
                      keyboardType:
                          const TextInputType.numberWithOptions(
                              decimal: true),
                      textInputAction: TextInputAction.done,
                      onSubmitted: (_) => tryAdd(),
                      onChanged: (_) => setDialogState(() {}),
                    ),
                    const SizedBox(height: 16),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 10),
                      decoration: BoxDecoration(
                        color: Theme.of(context)
                            .colorScheme
                            .primaryContainer
                            .withAlpha(100),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Row(
                        mainAxisAlignment:
                            MainAxisAlignment.spaceBetween,
                        children: [
                          Text(hasBox && quoteMode == 'caja' ? 'Precio final/caja:' : 'Precio final/u:',
                              style: TextStyle(
                                  fontSize: 13,
                                  color: Theme.of(context)
                                      .colorScheme
                                      .onSurfaceVariant)),
                          PriceText(
                            formatted: cp.format(effectivePrice()),
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w800,
                              color:
                                  Theme.of(context).colorScheme.primary,
                            ),
                          ),
                        ],
                      ),
                    ),
                    ],
                  ],
                ),
              ),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text('Cancelar')),
                ElevatedButton(
                  onPressed: hasBox && quoteMode.isEmpty ? null : tryAdd,
                  child: const Text('Agregar'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  void _showEditItemDialog(int index) {
    final item = _cartItems[index];
    final qtyController =
        TextEditingController(text: '${item.quantity}');
    final priceController =
        TextEditingController(text: item.unitPrice.priceField);
    final discountController = TextEditingController(
        text: item.itemDiscount.toStringAsFixed(0));

    showDialog(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            final cp =
                Provider.of<CurrencyProvider>(context, listen: false);

            double previewPrice() {
              final price = double.tryParse(priceController.text) ?? 0;
              final pct =
                  (double.tryParse(discountController.text) ?? 0)
                      .clamp(0.0, 100.0);
              return price * (1.0 - pct / 100.0);
            }

            void trySave() {
              final qty = int.tryParse(qtyController.text);
              final price = double.tryParse(priceController.text);
              final disc =
                  (double.tryParse(discountController.text) ?? 0.0)
                      .clamp(0.0, 100.0);
              if (qty == null || qty <= 0 || price == null || price < 0)
                return;
              setState(() {
                _cartItems[index] = _CartItem(
                  product: item.product,
                  productName: item.productName,
                  quantity: qty,
                  unitPrice: price,
                  itemDiscount: disc,
                );
              });
              Navigator.pop(ctx);
            }

            return AlertDialog(
              title: Text(item.productName),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextField(
                      controller: qtyController,
                      decoration:
                          const InputDecoration(labelText: 'Cantidad'),
                      keyboardType: TextInputType.number,
                      autofocus: true,
                      onChanged: (_) => setDialogState(() {}),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: priceController,
                      decoration: const InputDecoration(
                          labelText: 'Precio de venta',
                          prefixText: '\$ '),
                      keyboardType:
                          const TextInputType.numberWithOptions(
                              decimal: true),
                      onChanged: (_) => setDialogState(() {}),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: discountController,
                      decoration: const InputDecoration(
                        labelText: 'Descuento por unidad',
                        suffixText: '%',
                        hintText: '0',
                      ),
                      keyboardType:
                          const TextInputType.numberWithOptions(
                              decimal: true),
                      onChanged: (_) => setDialogState(() {}),
                    ),
                    const SizedBox(height: 16),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 10),
                      decoration: BoxDecoration(
                        color: Theme.of(context)
                            .colorScheme
                            .primaryContainer
                            .withAlpha(100),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Row(
                        mainAxisAlignment:
                            MainAxisAlignment.spaceBetween,
                        children: [
                          Text('Precio final/u:',
                              style: TextStyle(
                                  fontSize: 13,
                                  color: Theme.of(context)
                                      .colorScheme
                                      .onSurfaceVariant)),
                          PriceText(
                            formatted: cp.format(previewPrice()),
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w800,
                              color:
                                  Theme.of(context).colorScheme.primary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text('Cancelar')),
                ElevatedButton(
                  onPressed: trySave,
                  child: const Text('Guardar'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Future<void> _confirmPresupuesto(InventoryProvider provider) async {
    final cp = Provider.of<CurrencyProvider>(context, listen: false);
    if (_selectedClientId == null) {
      final screenWidth = MediaQuery.of(context).size.width;
      NotificationHelper.showError(context, message: 'Debes seleccionar un cliente para continuar');
      return;
    }

    try {
      final presupuestoNumber =
          await SupabaseService.getNextPresupuestoNumber();

      final client = provider.clients
          .firstWhere((c) => c.id == _selectedClientId);

      final items = _cartItems.map((ci) {
        final disc = _resolvedDiscount(ci);
        return PresupuestoItem(
          productId: ci.product?.id,
          productName: ci.productName,
          quantity: ci.quantity,
          unitPrice: ci.unitPrice,
          itemDiscount: disc,
        );
      }).toList();

      final presupuesto = await SupabaseService.insertPresupuesto(
        clientId: _selectedClientId,
        clientName: client.name,
        clientRif: client.rif,
        items: items,
        presupuestoNumber: presupuestoNumber,
      );

      if (!mounted) return;

      final screenWidth = MediaQuery.of(context).size.width;
      NotificationHelper.showSuccess(context, message: 'Cotización N° ${presupuestoNumber.toString().padLeft(4, '0')} registrada: ${cp.format(presupuesto.total)}');

      setState(() {
        _cartItems.clear();
        _selectedClientId = null;
        _globalDiscountPct = 0.0;
        _globalDiscountCtrl.text = '0';
      });

      widget.onPresupuestoCompleted();
    } catch (e) {
      if (!mounted) return;
      NotificationHelper.showError(context, message: 'Error al registrar cotización: $e');
    }
  }
}

// --- Tab: Historial de Presupuestos ---

class _PresupuestosHistoryTab extends StatefulWidget {
  const _PresupuestosHistoryTab();

  @override
  State<_PresupuestosHistoryTab> createState() =>
      _PresupuestosHistoryTabState();
}

class _PresupuestosHistoryTabState
    extends State<_PresupuestosHistoryTab> {
  final TextEditingController _searchCtrl = TextEditingController();
  List<Presupuesto> _presupuestos = [];
  bool _loading = true;
  DateTime? _fromDate;
  DateTime? _toDate;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final list = await SupabaseService.getPresupuestos();
      if (mounted) setState(() => _presupuestos = list);
    } catch (e) {
      if (mounted) setState(() => _presupuestos = []);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }

    final query = _searchCtrl.text.toLowerCase().trim();
    final filtered = _presupuestos.where((p) {
      if (query.isNotEmpty) {
        final client = (p.clientName ?? '').toLowerCase();
        if (!client.contains(query)) return false;
      }
      if (_fromDate != null) {
        final from =
            DateTime(_fromDate!.year, _fromDate!.month, _fromDate!.day);
        if (p.timestamp.isBefore(from)) return false;
      }
      if (_toDate != null) {
        final to = DateTime(
            _toDate!.year, _toDate!.month, _toDate!.day, 23, 59, 59);
        if (p.timestamp.isAfter(to)) return false;
      }
      return true;
    }).toList();

    return Column(
      children: [
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 800),
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                  child: SearchFieldBox(
                    controller: _searchCtrl,
                    hintText: 'Buscar por cliente...',
                    onChanged: (_) => setState(() {}),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 16, vertical: 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: _DateChip(
                          label: _fromDate == null
                              ? 'Desde'
                              : DateFormat('dd/MM/yy')
                                  .format(_fromDate!),
                          active: _fromDate != null,
                          onTap: () async {
                            final p = await showDatePicker(
                              context: context,
                              initialDate: _fromDate ?? DateTime.now(),
                              firstDate: DateTime(2020),
                              lastDate: DateTime.now(),
                            );
                            if (p != null) setState(() => _fromDate = p);
                          },
                          onClear: _fromDate != null
                              ? () => setState(() => _fromDate = null)
                              : null,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _DateChip(
                          label: _toDate == null
                              ? 'Hasta'
                              : DateFormat('dd/MM/yy').format(_toDate!),
                          active: _toDate != null,
                          onTap: () async {
                            final p = await showDatePicker(
                              context: context,
                              initialDate: _toDate ?? DateTime.now(),
                              firstDate: DateTime(2020),
                              lastDate: DateTime.now(),
                            );
                            if (p != null) setState(() => _toDate = p);
                          },
                          onClear: _toDate != null
                              ? () => setState(() => _toDate = null)
                              : null,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        Expanded(
          child: filtered.isEmpty
              ? Center(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(Icons.description_outlined,
                          size: 56, color: colorScheme.outlineVariant),
                      const SizedBox(height: 12),
                      Text(
                        _presupuestos.isEmpty
                            ? 'No hay cotizaciones registradas'
                            : 'Sin resultados para los filtros aplicados',
                        textAlign: TextAlign.center,
                        style:
                            TextStyle(color: colorScheme.onSurfaceVariant),
                      ),
                    ],
                  ),
                )
              : Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 800),
                    child: RefreshIndicator(
                      onRefresh: _load,
                      child: ListView.builder(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 16, vertical: 8),
                        itemCount: filtered.length,
                        itemBuilder: (context, index) =>
                            _buildPresupuestoCard(
                                context, filtered[index], colorScheme),
                      ),
                    ),
                  ),
                ),
        ),
      ],
    );
  }

  Widget _buildPresupuestoCard(
      BuildContext context, Presupuesto p, ColorScheme colorScheme) {
    final formattedDate =
        DateFormat('dd MMM yyyy, hh:mm a', 'es').format(p.timestamp);
    final cp = Provider.of<CurrencyProvider>(context, listen: false);
    final numStr = p.presupuestoNumber.toString().padLeft(4, '0');

    return Card(
      margin: const EdgeInsets.symmetric(vertical: 5),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 8, 14),
        child: Row(
          children: [
            Builder(builder: (context) {
              final isDark = Theme.of(context).brightness == Brightness.dark;
              return Container(
                width: 46,
                height: 46,
                decoration: BoxDecoration(
                  color: isDark
                      ? colorScheme.surfaceVariant
                      : colorScheme.tertiaryContainer.withAlpha(120),
                  borderRadius: BorderRadius.circular(13),
                ),
                child: Icon(Icons.description_rounded,
                    color: colorScheme.tertiary, size: 22),
              );
            }),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    p.clientName ?? 'Sin cliente',
                    style: const TextStyle(
                        fontWeight: FontWeight.w700, fontSize: 14),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'COTIZACIÓN N° $numStr',
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: colorScheme.tertiary),
                  ),
                  Text(
                    formattedDate,
                    style: TextStyle(
                        fontSize: 12,
                        color: colorScheme.onSurfaceVariant),
                  ),
                  Text(
                    '${p.items.length} producto${p.items.length != 1 ? 's' : ''}',
                    style: TextStyle(
                        fontSize: 12,
                        color: colorScheme.onSurfaceVariant),
                  ),
                ],
              ),
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                PriceText(
                  formatted: cp.format(p.total),
                  style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                      color: colorScheme.tertiary),
                ),
                const SizedBox(height: 4),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      icon: Icon(Icons.article_outlined,
                          color: colorScheme.tertiary),
                      tooltip: 'Ver cotización',
                      onPressed: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) =>
                              PresupuestoInvoiceScreen(presupuesto: p),
                        ),
                      ),
                    ),
                    IconButton(
                      icon: Icon(Icons.delete_outline_rounded,
                          color: colorScheme.error),
                      tooltip: 'Eliminar',
                      onPressed: () => _confirmDelete(p),
                    ),
                  ],
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _confirmDelete(Presupuesto p) async {
    final numStr = p.presupuestoNumber.toString().padLeft(4, '0');
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Eliminar cotización'),
        content:
            Text('¿Eliminar la Cotización N° $numStr de ${p.clientName ?? 'Sin cliente'}?'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancelar')),
          FilledButton(
            style: FilledButton.styleFrom(
                backgroundColor: Theme.of(context).colorScheme.error),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Eliminar'),
          ),
        ],
      ),
    );
    if (confirmed != true || p.id == null) return;
    await SupabaseService.deletePresupuesto(p.id!);
    _load();
  }
}

// ── Widget reutilizable: chip de fecha ──
class _DateChip extends StatelessWidget {
  final String label;
  final bool active;
  final VoidCallback onTap;
  final VoidCallback? onClear;

  const _DateChip({
    required this.label,
    required this.active,
    required this.onTap,
    this.onClear,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return OutlinedButton.icon(
      onPressed: onTap,
      icon: Icon(
        Icons.calendar_today_rounded,
        size: 14,
        color: active ? colorScheme.tertiary : colorScheme.onSurfaceVariant,
      ),
      label: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              label,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                color: active
                    ? colorScheme.tertiary
                    : colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          if (onClear != null) ...[
            const SizedBox(width: 4),
            GestureDetector(
              onTap: onClear,
              child: Icon(Icons.close_rounded,
                  size: 14, color: colorScheme.onSurfaceVariant),
            ),
          ],
        ],
      ),
      style: OutlinedButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        side: BorderSide(
          color:
              active ? colorScheme.tertiary : colorScheme.outlineVariant,
        ),
        shape:
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    );
  }
}

// --- Modelo auxiliar del carrito ---

class _CartItem {
  final Product? product;
  final String productName;
  final int quantity;
  final double unitPrice;
  final double itemDiscount;

  _CartItem({
    this.product,
    required this.productName,
    required this.quantity,
    required this.unitPrice,
    this.itemDiscount = 0.0,
  });
}
