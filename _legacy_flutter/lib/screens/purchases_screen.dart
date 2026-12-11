import 'dart:async';

import 'package:flutter/material.dart';
import '../widgets/keyboard_inset.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../models/product.dart';
import '../models/stock_movement_detail.dart';
import '../utils/notification_helper.dart';
import '../providers/currency_provider.dart';
import '../providers/inventory_provider.dart';
import '../providers/purchase_draft_provider.dart';
import '../models/cuenta_por_pagar.dart';
import '../services/supabase_service.dart';
import 'imports_tab.dart';
import 'import_doc_screen.dart';
import '../services/import_export_service.dart';
import '../widgets/pager_bar.dart';
import 'purchase_invoice_screen.dart';
import '../utils/format_utils.dart';
import '../widgets/person_picker_screen.dart';
import '../widgets/price_text.dart';
import '../widgets/search_field_box.dart';
import '../utils/sku_label.dart';

class PurchasesScreen extends StatefulWidget {
  /// 0 Nacionales, 1 Importaciones, 2 Historial.
  final int initialTab;
  const PurchasesScreen({super.key, this.initialTab = 0});

  @override
  State<PurchasesScreen> createState() => _PurchasesScreenState();
}

class _PurchasesScreenState extends State<PurchasesScreen>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;
  // la pestaña Historial trae su propia lista acotada por fecha (ver _PurchasesHistoryTabState);
  // esta key es para pedirle que se refresque después de registrar una compra.
  final _historyKey = GlobalKey<_PurchasesHistoryTabState>();

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this, initialIndex: widget.initialTab.clamp(0, 2));
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  void _onTabTap(int index) {
    _tabController.animateTo(index);
  }

  @override
  Widget build(BuildContext context) {
    // con la barra lateral (pantalla ancha) el submenú Nacionales / Importaciones / Historial ya está a la izquierda
    final hasSidebar = MediaQuery.of(context).size.width >= 1000;
    const titles = ['Compras nacionales', 'Importaciones', 'Historial de compras'];
    return Scaffold(
      appBar: AppBar(
        title: AnimatedBuilder(animation: _tabController, builder: (_, __) => Text(hasSidebar ? titles[_tabController.index] : 'Compras')),
        bottom: hasSidebar
            ? null
            : TabBar(
                controller: _tabController,
                onTap: _onTabTap,
                tabs: const [
                  Tab(icon: Icon(Icons.add_shopping_cart_rounded), text: 'Nacionales'),
                  Tab(icon: Icon(Icons.directions_boat_rounded), text: 'Importaciones'),
                  Tab(icon: Icon(Icons.history_rounded), text: 'Historial'),
                ],
              ),
      ),
      body: TabBarView(
        controller: _tabController,
        physics: const NeverScrollableScrollPhysics(),
        children: [
          _NewPurchaseTab(
            onPurchaseCompleted: () {
              _historyKey.currentState?.reload();
              _tabController.animateTo(2);
            },
          ),
          const ImportsTab(),
          _PurchasesHistoryTab(key: _historyKey),
        ],
      ),
    );
  }
}

// --- Tab: Nueva Compra ---

class _NewPurchaseTab extends StatefulWidget {
  final VoidCallback onPurchaseCompleted;

  const _NewPurchaseTab({required this.onPurchaseCompleted});

  @override
  State<_NewPurchaseTab> createState() => _NewPurchaseTabState();
}

class _NewPurchaseTabState extends State<_NewPurchaseTab> {
  // Solo estado UI local — los datos reales viven en PurchaseDraftProvider
  late TextEditingController _invoiceController;
  bool _submitted = false;
  bool _isDuplicateInvoice = false;
  Timer? _debounceTimer;
  bool _initialized = false;

  @override
  void initState() {
    super.initState();
    _invoiceController = TextEditingController();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_initialized) {
      _initialized = true;
      final draft =
          Provider.of<PurchaseDraftProvider>(context, listen: false);
      // Sincronizar el controller con el valor guardado en el provider
      _invoiceController.text = draft.invoiceNumber;
      _invoiceController.addListener(() {
        draft.setInvoice(_invoiceController.text);
      });
    }
  }

  @override
  void dispose() {
    _invoiceController.dispose();
    _debounceTimer?.cancel();
    super.dispose();
  }

  void _scheduleInvoiceCheck() {
    _debounceTimer?.cancel();
    _debounceTimer = Timer(
      const Duration(milliseconds: 600),
      _checkDuplicateInvoice,
    );
  }

  Future<void> _checkDuplicateInvoice() async {
    final draft =
        Provider.of<PurchaseDraftProvider>(context, listen: false);
    final invoice = draft.invoiceNumber.trim();
    if (invoice.isEmpty || draft.selectedSupplierId == null) {
      if (_isDuplicateInvoice) setState(() => _isDuplicateInvoice = false);
      return;
    }
    final invProvider =
        Provider.of<InventoryProvider>(context, listen: false);
    final isDup = await invProvider.isDuplicateInvoice(
        invoice, draft.selectedSupplierId!);
    if (mounted) setState(() => _isDuplicateInvoice = isDup);
  }

  Future<void> _pickDate() async {
    final draft =
        Provider.of<PurchaseDraftProvider>(context, listen: false);
    final picked = await showDatePicker(
      context: context,
      initialDate: draft.purchaseDate,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (picked != null) {
      draft.setDate(DateTime(
        picked.year,
        picked.month,
        picked.day,
        draft.purchaseDate.hour,
        draft.purchaseDate.minute,
      ));
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final invProvider = Provider.of<InventoryProvider>(context);
    final draft = Provider.of<PurchaseDraftProvider>(context);
    final cp = Provider.of<CurrencyProvider>(context);

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 800),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
              child: _buildSupplierField(context, invProvider, draft),
            ),
            // Fecha y número de factura
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Row(
                children: [
                  Expanded(
                    child: InkWell(
                      onTap: _pickDate,
                      borderRadius: BorderRadius.circular(12),
                      child: InputDecorator(
                        decoration: InputDecoration(
                          labelText: 'Fecha *',
                          prefixIcon:
                              const Icon(Icons.calendar_today_outlined),
                          suffixIcon:
                              const Icon(Icons.arrow_drop_down_rounded),
                          border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12)),
                        ),
                        child: Text(
                          DateFormat('dd/MM/yyyy')
                              .format(draft.purchaseDate),
                          style: const TextStyle(fontSize: 14),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextField(
                      controller: _invoiceController,
                      decoration: InputDecoration(
                        labelText: 'N° Factura *',
                        prefixIcon: const Icon(Icons.receipt_outlined),
                        border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12)),
                        errorText: _isDuplicateInvoice
                            ? 'Esta factura ya existe para este proveedor'
                            : (_submitted &&
                                    draft.invoiceNumber.trim().isEmpty
                                ? 'Ingresa el número de factura'
                                : null),
                      ),
                      textCapitalization: TextCapitalization.characters,
                      inputFormatters: [
                        TextInputFormatter.withFunction(
                          (oldValue, newValue) => newValue.copyWith(
                              text: newValue.text.toUpperCase()),
                        ),
                      ],
                      onChanged: (_) {
                        setState(() {});
                        _scheduleInvoiceCheck();
                      },
                    ),
                  ),
                ],
              ),
            ),
            // Total corriente
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 6),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    '${draft.items.length} producto${draft.items.length != 1 ? 's' : ''}',
                    style: TextStyle(
                        fontSize: 13,
                        color: colorScheme.onSurfaceVariant),
                  ),
                  Row(
                    children: [
                      Text('Total: ',
                          style: TextStyle(
                              fontSize: 13,
                              color: colorScheme.onSurfaceVariant)),
                      PriceText(
                        formatted: cp.format(draft.total),
                        style: TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w800,
                          color: colorScheme.primary,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            // Contado / Crédito
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.payment_outlined, size: 18, color: colorScheme.primary),
                      const SizedBox(width: 8),
                      Text('Tipo de pago:', style: TextStyle(fontSize: 13, color: colorScheme.onSurfaceVariant)),
                      const SizedBox(width: 10),
                      ChoiceChip(
                        label: const Text('Contado'),
                        selected: !draft.isCredit,
                        onSelected: (_) => draft.setCredit(isCredit: false, days: draft.creditDays),
                        visualDensity: VisualDensity.compact,
                      ),
                      const SizedBox(width: 6),
                      ChoiceChip(
                        label: const Text('Crédito'),
                        selected: draft.isCredit,
                        onSelected: (_) => draft.setCredit(isCredit: true, days: draft.creditDays),
                        visualDensity: VisualDensity.compact,
                      ),
                      if (draft.isCredit) ...[
                        const SizedBox(width: 12),
                        Icon(Icons.calendar_today_outlined, size: 14, color: colorScheme.onSurfaceVariant),
                        const SizedBox(width: 6),
                        Text('Días:', style: TextStyle(fontSize: 13, color: colorScheme.onSurfaceVariant)),
                        const SizedBox(width: 6),
                        SizedBox(
                          width: 60,
                          child: TextFormField(
                            initialValue: '${draft.creditDays}',
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(
                              isDense: true,
                              contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                              border: OutlineInputBorder(),
                              suffixText: 'd',
                            ),
                            onChanged: (v) {
                              final d = int.tryParse(v);
                              if (d != null && d > 0) draft.setCredit(isCredit: true, days: d);
                            },
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
              child: Card(
                margin: EdgeInsets.zero,
                child: InkWell(
                  onTap: () => _showAddProductDialog(invProvider),
                  borderRadius: BorderRadius.circular(16),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 16, vertical: 12),
                    child: Row(
                      children: [
                        Container(
                          width: 46,
                          height: 46,
                          decoration: BoxDecoration(
                            color: colorScheme.primaryContainer,
                            borderRadius: BorderRadius.circular(13),
                          ),
                          child: Icon(Icons.add_shopping_cart_rounded,
                              color: colorScheme.primary, size: 22),
                        ),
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
                                      color: colorScheme.onSurfaceVariant)),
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
              child: draft.items.isEmpty
                  ? Center(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(Icons.local_shipping_outlined,
                              size: 56,
                              color: colorScheme.outlineVariant),
                          const SizedBox(height: 12),
                          Text('Agrega productos a la compra',
                              style: TextStyle(
                                  color: colorScheme.onSurfaceVariant)),
                        ],
                      ),
                    )
                  : ListView.builder(
                      padding:
                          const EdgeInsets.symmetric(horizontal: 16),
                      itemCount: draft.items.length,
                      itemBuilder: (context, index) {
                        final item = draft.items[index];
                        return Card(
                          margin: const EdgeInsets.symmetric(vertical: 4),
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
                            child: Row(
                              children: [
                                // Nombre + precio
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(skuName(item.product.sku, item.product.name),
                                          style: const TextStyle(fontWeight: FontWeight.w600)),
                                      Row(
                                        children: [
                                          PriceText(formatted: cp.format(item.unitCost),
                                              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                                          Text('/u × ${item.quantity} = ',
                                              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                                          PriceText(formatted: cp.format(item.unitCost * item.quantity),
                                              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                                // Controles − cantidad +
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    InkWell(
                                      borderRadius: BorderRadius.circular(20),
                                      onTap: () {
                                        if (item.quantity <= 1) {
                                          draft.removeItem(index);
                                        } else {
                                          draft.updateItem(index, item.copyWith(quantity: item.quantity - 1));
                                        }
                                      },
                                      child: Padding(
                                        padding: const EdgeInsets.all(6),
                                        child: Icon(
                                          item.quantity <= 1 ? Icons.delete_outline : Icons.remove,
                                          size: 18,
                                          color: item.quantity <= 1 ? colorScheme.error : colorScheme.primary,
                                        ),
                                      ),
                                    ),
                                    GestureDetector(
                                      onTap: () => _showQtyDialog(context, index, item, draft),
                                      child: Container(
                                        width: 36,
                                        height: 32,
                                        alignment: Alignment.center,
                                        decoration: BoxDecoration(
                                          color: colorScheme.primaryContainer.withOpacity(0.4),
                                          borderRadius: BorderRadius.circular(8),
                                          border: Border.all(color: colorScheme.primary.withOpacity(0.3)),
                                        ),
                                        child: Text(
                                          '${item.quantity}',
                                          style: TextStyle(fontWeight: FontWeight.w800, color: colorScheme.primary),
                                        ),
                                      ),
                                    ),
                                    InkWell(
                                      borderRadius: BorderRadius.circular(20),
                                      onTap: () {
                                        draft.updateItem(index, item.copyWith(quantity: item.quantity + 1));
                                      },
                                      child: Padding(
                                        padding: const EdgeInsets.all(6),
                                        child: Icon(Icons.add, size: 18, color: colorScheme.primary),
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
            ),
            if (draft.items.isNotEmpty)
              Container(
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: Theme.of(context).cardTheme.color ??
                      colorScheme.surface,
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
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                            '${draft.items.length} producto${draft.items.length != 1 ? 's' : ''}',
                            style: TextStyle(
                                color: colorScheme.onSurfaceVariant)),
                        Text(
                            'Total: ${cp.format(draft.total)}',
                            style: TextStyle(
                                fontSize: 20,
                                fontWeight: FontWeight.w800,
                                color: colorScheme.primary)),
                      ],
                    ),
                    const SizedBox(height: 14),
                    SizedBox(
                      width: double.infinity,
                      height: 52,
                      child: ElevatedButton.icon(
                        onPressed: () =>
                            _showConfirmDialog(invProvider, draft),
                        icon: const Icon(Icons.check_rounded),
                        label: const Text('Registrar Compra'),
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

  void _showAddProductDialog(InventoryProvider invProvider) {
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
            final filtered = invProvider.activeProducts.where((p) {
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
                          itemCount: filtered.length,
                          itemBuilder: (context, index) {
                            final product = filtered[index];
                            final cp = Provider.of<CurrencyProvider>(
                                context,
                                listen: true);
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
                                        formatted: cp.format(product.averageCost),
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

  Widget _buildSupplierField(BuildContext context, InventoryProvider invProvider, PurchaseDraftProvider draft) {
    final colorScheme = Theme.of(context).colorScheme;
    final hasSupplier = invProvider.suppliers.any((s) => s.id == draft.selectedSupplierId);
    final selectedSupplier = hasSupplier
        ? invProvider.suppliers.firstWhere((s) => s.id == draft.selectedSupplierId)
        : null;
    final initials = selectedSupplier == null
        ? ''
        : selectedSupplier.name.trim().split(' ').take(2).map((w) => w.isNotEmpty ? w[0] : '').join().toUpperCase();
    final showError = _submitted && draft.selectedSupplierId == null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: showError ? colorScheme.error : colorScheme.outline.withAlpha(60)),
          ),
          clipBehavior: Clip.antiAlias,
          child: Row(
            children: [
              if (selectedSupplier != null)
                Container(width: 4, color: colorScheme.primary),
              Expanded(
                child: InkWell(
                  onTap: () => _showSupplierPickerSheet(context, invProvider, draft),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                    child: selectedSupplier == null
                        ? Row(
                            children: [
                              Icon(Icons.local_shipping_outlined, color: colorScheme.onSurfaceVariant),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text('Seleccionar proveedor',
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
                                child: Text(selectedSupplier.name,
                                    style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
                                    overflow: TextOverflow.ellipsis),
                              ),
                              if (selectedSupplier.rif != null && selectedSupplier.rif!.isNotEmpty) ...[
                                const SizedBox(width: 8),
                                Container(width: 1, height: 16, color: colorScheme.primary.withOpacity(0.4)),
                                const SizedBox(width: 8),
                                Text(selectedSupplier.rif!, style: TextStyle(fontSize: 12, color: colorScheme.onSurfaceVariant)),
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
        ),
        if (showError)
          Padding(
            padding: const EdgeInsets.only(left: 14, top: 6),
            child: Text('Selecciona un proveedor', style: TextStyle(color: colorScheme.error, fontSize: 12)),
          ),
      ],
    );
  }

  void _showSupplierPickerSheet(BuildContext context, InventoryProvider invProvider, PurchaseDraftProvider draft) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PersonPickerScreen(
          title: 'Seleccionar proveedor',
          people: invProvider.suppliers
              .map((s) => PickablePerson(id: s.id!, name: s.name, rif: s.rif))
              .toList(),
          selectedId: draft.selectedSupplierId,
          onSelected: (person) {
            draft.setSupplier(person.id);
            _scheduleInvoiceCheck();
          },
        ),
      ),
    );
  }

  void _showQuantityDialog(Product product) {
    final draft =
        Provider.of<PurchaseDraftProvider>(context, listen: false);
    final qtyController = TextEditingController(text: '1');
    final costController = TextEditingController(
        text: product.averageCost > 0
            ? product.averageCost.toStringAsFixed(2)
            : '');

    final qtyFocus = FocusNode();
    final costFocus = FocusNode();
    // Las facturas de proveedor siempre traen el costo por caja completa,
    // así que arranca en 'caja' cuando el producto maneja cajas.
    String purchaseMode = product.unitsPerBox > 1 ? 'caja' : 'unidad';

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
        costFocus.requestFocus();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    };

    costFocus.onKeyEvent = (_, event) {
      if (event is KeyDownEvent &&
          event.logicalKey == LogicalKeyboardKey.arrowUp) {
        qtyFocus.requestFocus();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    };

    WidgetsBinding.instance.addPostFrameCallback((_) {
      Future.delayed(const Duration(milliseconds: 100), () {
        qtyFocus.requestFocus();
        qtyController.selection = TextSelection(baseOffset: 0, extentOffset: qtyController.text.length);
        SystemChannels.textInput.invokeMethod('TextInput.show');
      });
    });

    showDialog(
      context: context,
      builder: (ctx) {
        String? qtyError;
        String? costError;

        return StatefulBuilder(
          builder: (context, setDialogState) {
            final sellsByBox = product.unitsPerBox > 1;

            void tryAdd() {
              final qtyText = qtyController.text.trim();
              final costText = costController.text.trim();
              final qty = int.tryParse(qtyText);
              final cost = double.tryParse(costText);

              String? qErr;
              String? cErr;

              if (qtyText.isEmpty) {
                qErr = 'Ingresa una cantidad';
              } else if (qty == null || qty <= 0) {
                qErr = 'La cantidad debe ser mayor a 0';
              }

              if (costText.isEmpty) {
                cErr = 'Ingresa el costo';
              } else if (cost == null || cost <= 0) {
                cErr = 'El costo debe ser mayor a 0';
              }

              setDialogState(() {
                qtyError = qErr;
                costError = cErr;
              });

              if (qErr != null || cErr != null) return;
              if (sellsByBox && purchaseMode.isEmpty) return;

              // El proveedor factura por caja o por unidad según el modo
              // elegido; el borrador de compra siempre trabaja en unidades
              // reales.
              final realQty = sellsByBox && purchaseMode == 'caja' ? qty! * product.unitsPerBox : qty!;
              final unitCost = sellsByBox && purchaseMode == 'caja' ? cost! / product.unitsPerBox : cost!;

              draft.addItem(PurchaseDraftItem(
                  product: product,
                  quantity: realQty,
                  unitCost: unitCost,
                  purchaseMode: sellsByBox ? purchaseMode : null));
              Navigator.pop(ctx);
            }

            return AlertDialog(
              title: Text(skuName(product.sku, product.name)),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (sellsByBox) ...[
                      SegmentedButton<String>(
                        segments: [
                          ButtonSegment(value: 'caja', label: Text('Caja x${product.unitsPerBox}')),
                          const ButtonSegment(value: 'unidad', label: Text('Unidad x1')),
                        ],
                        selected: purchaseMode.isEmpty ? <String>{} : {purchaseMode},
                        emptySelectionAllowed: true,
                        onSelectionChanged: (s) => setDialogState(() {
                          if (s.isNotEmpty) purchaseMode = s.first;
                        }),
                      ),
                      const SizedBox(height: 12),
                    ],
                    if (sellsByBox && purchaseMode.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 10),
                        child: Text('Elige primero cómo se compra este producto: por caja o por unidad.',
                            textAlign: TextAlign.center,
                            style: TextStyle(fontSize: 13, color: Theme.of(context).colorScheme.error)),
                      )
                    else ...[
                    TextField(
                      controller: qtyController,
                      focusNode: qtyFocus,
                      decoration: InputDecoration(
                        labelText: sellsByBox && purchaseMode == 'caja' ? 'Cantidad de cajas' : 'Cantidad',
                        errorText: qtyError,
                      ),
                      keyboardType: TextInputType.number,
                      textInputAction: TextInputAction.next,
                      autofocus: true,
                      onChanged: (_) =>
                          setDialogState(() => qtyError = null),
                      onSubmitted: (_) => costFocus.requestFocus(),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: costController,
                      focusNode: costFocus,
                      decoration: InputDecoration(
                        labelText: sellsByBox
                            ? (purchaseMode == 'caja' ? 'Costo por caja' : 'Costo por unidad')
                            : 'Costo por unidad',
                        prefixText: '\$ ',
                        errorText: costError,
                      ),
                      keyboardType: const TextInputType.numberWithOptions(
                          decimal: true),
                      textInputAction: TextInputAction.done,
                      onChanged: (_) =>
                          setDialogState(() => costError = null),
                      onSubmitted: (_) => tryAdd(),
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
                  onPressed: sellsByBox && purchaseMode.isEmpty ? null : tryAdd,
                  child: const Text('Agregar'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Future<void> _showConfirmDialog(
      InventoryProvider invProvider, PurchaseDraftProvider draft) async {
    final cp = Provider.of<CurrencyProvider>(context, listen: false);
    final colorScheme = Theme.of(context).colorScheme;

    setState(() => _submitted = true);
    if (draft.selectedSupplierId == null ||
        draft.invoiceNumber.trim().isEmpty ||
        _isDuplicateInvoice) {
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.check_circle_outline_rounded),
            SizedBox(width: 10),
            Text('Registrar Compra'),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('¿Confirmas el registro de esta compra?'),
            const SizedBox(height: 12),
            Text(
              '${draft.items.length} producto${draft.items.length != 1 ? 's' : ''} · Total: ${cp.format(draft.total)}',
              style: TextStyle(fontWeight: FontWeight.w700, color: colorScheme.primary, fontSize: 15),
            ),
            if (draft.isCredit) ...[
              const SizedBox(height: 6),
              Row(children: [
                Icon(Icons.schedule_outlined, size: 14, color: colorScheme.secondary),
                const SizedBox(width: 4),
                Text('Crédito ${draft.creditDays} días', style: TextStyle(color: colorScheme.secondary, fontSize: 13)),
              ]),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.pop(ctx, true),
            icon: const Icon(Icons.check_rounded),
            label: const Text('Registrar'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      await _registerPurchase(invProvider, draft);
    }
  }

  Future<void> _registerPurchase(
      InventoryProvider invProvider, PurchaseDraftProvider draft) async {
    final cp = Provider.of<CurrencyProvider>(context, listen: false);
    final purchaseId = DateTime.now().millisecondsSinceEpoch.toString();

    bool allSuccess = true;
    for (final item in draft.items) {
      final modeTag = item.purchaseMode == 'caja'
          ? '|mode:caja|box:${item.product.unitsPerBox}'
          : item.purchaseMode == 'unidad'
              ? '|mode:unidad'
              : '';
      final success = await invProvider.adjustStock(
        productId: item.product.id!,
        quantityChange: item.quantity,
        type: 'Entrada',
        notes: 'Compra$modeTag',
        unitPrice: item.unitCost,
        supplierId: draft.selectedSupplierId,
        purchaseId: purchaseId,
        invoiceNumber: draft.invoiceNumber.trim(),
        timestamp: draft.purchaseDate,
      );
      if (!success) allSuccess = false;
    }
    if (!mounted) return;

    final screenWidth = MediaQuery.of(context).size.width;
    final snackWidth = screenWidth > 650 ? 600.0 : null;

    if (allSuccess) {
      final total = draft.total;
      final count = draft.items.length;
      final isCredit = draft.isCredit;
      final creditDays = draft.creditDays;
      final supplierName = invProvider.suppliers
          .firstWhere((s) => s.id == draft.selectedSupplierId,
              orElse: () => invProvider.suppliers.first)
          .name;
      if (isCredit) {
        final days = creditDays > 0 ? creditDays : 30;
        await SupabaseService.insertCuentaPorPagar(CuentaPorPagar(
          purchaseId: purchaseId,
          invoiceNumber: draft.invoiceNumber.trim(),
          supplierId: draft.selectedSupplierId,
          supplierName: supplierName,
          totalAmount: total,
          creditDays: days,
          issueDate: draft.purchaseDate,
          dueDate: draft.purchaseDate.add(Duration(days: days)),
        ));
      }
      draft.clear();
      _invoiceController.clear();
      setState(() {
        _submitted = false;
        _isDuplicateInvoice = false;
      });
      NotificationHelper.showSuccess(context, message: 'Compra registrada: $count producto${count != 1 ? 's' : ''} por ${cp.format(total)}${isCredit ? ' (Crédito ${creditDays}d)' : ''}');
      widget.onPurchaseCompleted();
    } else {
      NotificationHelper.showError(context, message: invProvider.errorMessage ?? 'Error al procesar la compra');
    }
  }

  void _showQtyDialog(BuildContext context, int index, PurchaseDraftItem item, PurchaseDraftProvider draft) {
    final ctrl = TextEditingController(text: '${item.quantity}');
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ctrl.selection = TextSelection(baseOffset: 0, extentOffset: ctrl.text.length);
    });
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(skuName(item.product.sku, item.product.name), style: const TextStyle(fontSize: 15)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(labelText: 'Cantidad', border: OutlineInputBorder()),
          onSubmitted: (_) {
            final qty = int.tryParse(ctrl.text.trim());
            if (qty != null && qty > 0) draft.updateItem(index, item.copyWith(quantity: qty));
            Navigator.pop(ctx);
          },
        ),
        actions: [
          TextButton.icon(
            onPressed: () { draft.removeItem(index); Navigator.pop(ctx); },
            icon: const Icon(Icons.delete_outline, color: Colors.red, size: 16),
            label: const Text('Eliminar', style: TextStyle(color: Colors.red)),
          ),
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
          ElevatedButton(
            onPressed: () {
              final qty = int.tryParse(ctrl.text.trim());
              if (qty != null && qty > 0) draft.updateItem(index, item.copyWith(quantity: qty));
              Navigator.pop(ctx);
            },
            child: const Text('Listo'),
          ),
        ],
      ),
    );
  }
}

// --- Tab: Historial de Compras ---

class _PurchasesHistoryTab extends StatefulWidget {
  const _PurchasesHistoryTab({super.key});

  @override
  State<_PurchasesHistoryTab> createState() => _PurchasesHistoryTabState();
}

class _PurchasesHistoryTabState extends State<_PurchasesHistoryTab> {
  final TextEditingController _searchCtrl = TextEditingController();
  DateTime? _fromDate;
  DateTime? _toDate;
  String? _supplier; // filtro por proveedor
  String _kind = 'local'; // local | import: el historial va separado
  int _page = 0;
  int _pageSize = 10;

  // Lista propia de esta pestaña (no el InventoryProvider compartido, que otras pantallas usan con el
  // historial completo): se trae acotada por fecha para no esperar por años de movimientos cada vez que
  // se entra a Compras. _movFrom es el límite ya cargado; si el usuario elige un "Desde" anterior, se
  // vuelve a pedir con esa fecha (ver _load).
  List<StockMovementDetail> _movements = [];
  DateTime? _movFrom;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({DateTime? desdeOverride}) async {
    setState(() => _loading = true);
    try {
      final desde = desdeOverride ?? DateTime(DateTime.now().year - 1, 1, 1);
      final list = await SupabaseService.getStockMovements(fromDate: desde);
      if (!mounted) return;
      setState(() {
        _movements = list;
        _movFrom = desde;
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// Para refrescar después de registrar una compra, sin perder el rango ya elegido.
  void reload() => _load(desdeOverride: _movFrom);

  static bool _isImport(List<StockMovementDetail> items) => (items.first.purchaseId ?? '').startsWith('imp-');

  Widget _filterChip(String text, bool active, IconData icon, List<PopupMenuEntry<String>> items, void Function(String) onSelected) {
    final cs = Theme.of(context).colorScheme;
    return PopupMenuButton<String>(
      onSelected: onSelected,
      itemBuilder: (_) => items,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: active ? cs.primaryContainer.withAlpha(120) : null,
          border: Border.all(color: active ? cs.primary : cs.outlineVariant),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 16, color: active ? cs.primary : cs.onSurfaceVariant),
          const SizedBox(width: 6),
          Flexible(child: Text(text, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, fontWeight: active ? FontWeight.w700 : FontWeight.w500, color: active ? cs.primary : null))),
          Icon(Icons.arrow_drop_down_rounded, size: 18, color: active ? cs.primary : cs.onSurfaceVariant),
        ]),
      ),
    );
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Map<String, List<StockMovementDetail>> _groupEntries(
      List<StockMovementDetail> entries) {
    final Map<String, List<StockMovementDetail>> grouped = {};
    for (final m in entries) {
      String key;
      if (m.invoiceNumber != null && m.invoiceNumber!.isNotEmpty) {
        key = 'inv_${m.invoiceNumber}_${m.supplierName ?? ''}';
      } else if (m.purchaseId != null && m.purchaseId!.isNotEmpty) {
        key = 'pid_${m.purchaseId}';
      } else {
        final ts = DateFormat('yyyyMMddHHmm').format(m.timestamp);
        key = 'ts_${ts}_${m.supplierName ?? ''}';
      }
      grouped.putIfAbsent(key, () => []).add(m);
    }
    return grouped;
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    if (_loading && _movements.isEmpty) return const Center(child: CircularProgressIndicator());
    final entries = _movements.where((m) => m.type == 'Entrada').toList();

    final batches = _groupEntries(entries).values.toList()
          ..sort((a, b) =>
              b.first.timestamp.compareTo(a.first.timestamp));

        final query = _searchCtrl.text.toLowerCase().trim();
        final filtered = batches.where((items) {
          final first = items.first;
          if (_supplier != null && first.supplierName != _supplier) return false;
          if (_isImport(items) != (_kind == 'import')) return false;
          if (query.isNotEmpty) {
            final inv = (first.invoiceNumber ?? '').toLowerCase();
            final sup = (first.supplierName ?? '').toLowerCase();
            if (!inv.contains(query) && !sup.contains(query)) return false;
          }
          if (_fromDate != null) {
            final from = DateTime(
                _fromDate!.year, _fromDate!.month, _fromDate!.day);
            if (first.timestamp.isBefore(from)) return false;
          }
          if (_toDate != null) {
            final to = DateTime(
                _toDate!.year, _toDate!.month, _toDate!.day, 23, 59, 59);
            if (first.timestamp.isAfter(to)) return false;
          }
          return true;
        }).toList();

        final suppliers = ({for (final b in batches) if ((b.first.supplierName ?? '').isNotEmpty) b.first.supplierName!}.toList()..sort());
        final page = PagerBar.clampPage(_page, filtered.length, _pageSize);
        final pageItems = filtered.skip(page * _pageSize).take(_pageSize).toList();

        return Column(
          children: [
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1100),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
                  // todos los controles en una sola línea (en celular se acomodan en varias)
                  child: Wrap(
                    alignment: WrapAlignment.center,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      SegmentedButton<String>(
                        showSelectedIcon: false,
                        style: SegmentedButton.styleFrom(visualDensity: VisualDensity.compact),
                        segments: [
                          ButtonSegment(value: 'local', icon: const Icon(Icons.add_shopping_cart_rounded, size: 18), label: Text('Nacionales (${batches.where((b) => !_isImport(b)).length})')),
                          ButtonSegment(value: 'import', icon: const Icon(Icons.directions_boat_rounded, size: 18), label: Text('Importaciones (${batches.where(_isImport).length})')),
                        ],
                        selected: {_kind},
                        onSelectionChanged: (v) => setState(() {
                          _page = 0;
                          _kind = v.first;
                        }),
                      ),
                      SizedBox(
                        width: 250,
                        child: SearchFieldBox(
                          controller: _searchCtrl,
                          hintText: 'Factura o proveedor...',
                          onChanged: (_) => setState(() => _page = 0),
                        ),
                      ),
                      _filterChip(_supplier ?? 'Proveedor', _supplier != null, Icons.local_shipping_outlined, [
                        const PopupMenuItem(value: '__todos__', child: Text('Todos los proveedores')),
                        for (final sname in suppliers) PopupMenuItem(value: sname, child: Text(sname)),
                      ], (v) => setState(() {
                        _page = 0;
                        _supplier = v == '__todos__' ? null : v;
                      })),
                      SizedBox(
                        width: 130,
                        child: _HistoryDateChip(
                          label: _fromDate == null ? 'Desde' : DateFormat('dd/MM/yy').format(_fromDate!),
                          active: _fromDate != null,
                          onTap: () async {
                            final p = await showDatePicker(context: context, initialDate: _fromDate ?? DateTime.now(), firstDate: DateTime(2020), lastDate: DateTime.now());
                            if (p != null) {
                              setState(() {
                                _page = 0;
                                _fromDate = p;
                              });
                              // si pidió una fecha más vieja que lo ya traído, hace falta volver a pedir
                              if (_movFrom != null && p.isBefore(_movFrom!)) await _load(desdeOverride: p);
                            }
                          },
                          onClear: _fromDate != null ? () => setState(() => _fromDate = null) : null,
                        ),
                      ),
                      SizedBox(
                        width: 130,
                        child: _HistoryDateChip(
                          label: _toDate == null ? 'Hasta' : DateFormat('dd/MM/yy').format(_toDate!),
                          active: _toDate != null,
                          onTap: () async {
                            final p = await showDatePicker(context: context, initialDate: _toDate ?? DateTime.now(), firstDate: DateTime(2020), lastDate: DateTime.now());
                            if (p != null) setState(() {
                              _page = 0;
                              _toDate = p;
                            });
                          },
                          onClear: _toDate != null ? () => setState(() => _toDate = null) : null,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            Expanded(
              child: RefreshIndicator(
                onRefresh: () =>
                    Provider.of<InventoryProvider>(context, listen: false)
                        .loadStockMovements(),
                child: filtered.isEmpty
                    ? ListView(
                        children: [
                          const SizedBox(height: 120),
                          Center(
                            child: Column(
                              children: [
                                Icon(Icons.local_shipping_outlined,
                                    size: 56,
                                    color: colorScheme.outlineVariant),
                                const SizedBox(height: 12),
                                Text(
                                  entries.isEmpty
                                      ? 'No hay compras registradas'
                                      : 'Sin resultados para los filtros aplicados',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                      color:
                                          colorScheme.onSurfaceVariant),
                                ),
                              ],
                            ),
                          ),
                        ],
                      )
                    : Center(
                        child: ConstrainedBox(
                          constraints:
                              const BoxConstraints(maxWidth: 1400),
                          child: ListView.builder(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 16, vertical: 8),
                            itemCount: pageItems.length,
                            itemBuilder: (context, index) =>
                                _buildPurchaseBatchCard(
                                    context,
                                    pageItems[index],
                                    colorScheme),
                          ),
                        ),
                      ),
              ),
            ),
            if (filtered.isNotEmpty)
              Container(
                width: double.infinity,
                decoration: BoxDecoration(color: colorScheme.surface, border: Border(top: BorderSide(color: colorScheme.outlineVariant))),
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 1400),
                    child: PagerBar(
                      total: filtered.length,
                      pageSize: _pageSize,
                      page: page,
                      itemsLabel: 'Compras',
                      sizes: const [5, 10, 20, 50],
                      onPageSizeChanged: (v) => setState(() {
                        _pageSize = v;
                        _page = 0;
                      }),
                      onPageChanged: (pg) => setState(() => _page = pg),
                    ),
                  ),
                ),
              ),
          ],
        );
  }

  /// Una compra nacional abre su factura; una importación abre el comprobante de carga
  /// (código, producto, cantidad, costo, costo + gastos y totales) para verlo, imprimirlo o exportarlo.
  Future<void> _openInvoice(BuildContext context, List<StockMovementDetail> items) async {
    final pid = items.first.purchaseId ?? '';
    final id = pid.startsWith('imp-') ? int.tryParse(pid.substring(4)) : null;
    if (id == null) {
      Navigator.push(context, MaterialPageRoute(builder: (_) => PurchaseInvoiceScreen(items: items)));
      return;
    }
    final d = await SupabaseService.getImport(id);
    if (!context.mounted) return;
    if (d == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No se pudo abrir el comprobante de la importación')));
      return;
    }
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ImportDocScreen(
          title: 'Comprobante de carga · Importación N°$id',
          filename: 'comprobante-carga-importacion-$id',
          pdf: () => ImportExportService.loadReceiptPdf(d),
          csv: () => ImportExportService.loadReceiptCsv(d),
        ),
      ),
    );
  }

  Widget _buildPurchaseBatchCard(
    BuildContext context,
    List<StockMovementDetail> items,
    ColorScheme colorScheme,
  ) {
    final first = items.first;
    final total = items.fold<double>(
        0, (sum, m) => sum + (m.unitPrice ?? 0) * m.quantityChange.abs());
    final formattedDate =
        DateFormat('dd MMM yyyy, hh:mm a', 'es').format(first.timestamp);

    // pantalla angosta (celular): los datos van uno debajo de otro
    final narrow = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(children: [
          Flexible(child: Text(first.supplierName ?? 'Sin proveedor', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14))),
          if (_isImport(items))
            Container(
              margin: const EdgeInsets.only(left: 8),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(color: colorScheme.primaryContainer.withAlpha(150), borderRadius: BorderRadius.circular(10)),
              child: Text('Importación', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: colorScheme.primary)),
            ),
        ]),
        if (first.invoiceNumber != null && first.invoiceNumber!.isNotEmpty)
          Text('FACTURA N°: ${first.invoiceNumber}', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: colorScheme.primary)),
        Text(formattedDate, style: TextStyle(fontSize: 12, color: colorScheme.onSurfaceVariant)),
        Text('${items.length} producto${items.length != 1 ? 's' : ''}', style: TextStyle(fontSize: 12, color: colorScheme.onSurfaceVariant)),
      ],
    );

    return Card(
      margin: const EdgeInsets.symmetric(vertical: 5),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 8, 14),
        child: Row(
          children: [
            Container(
              width: 46,
              height: 46,
              decoration: BoxDecoration(
                color: colorScheme.primaryContainer.withAlpha(120),
                borderRadius: BorderRadius.circular(13),
              ),
              child: Icon(Icons.receipt_long_rounded,
                  color: colorScheme.primary, size: 22),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: LayoutBuilder(builder: (context, box) => box.maxWidth < 640 ? narrow : Row(
                children: [
                  Flexible(flex: 3, child: Text(first.supplierName ?? 'Sin proveedor', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14))),
                  if (_isImport(items))
                    Container(
                      margin: const EdgeInsets.only(left: 8),
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(color: colorScheme.primaryContainer.withAlpha(150), borderRadius: BorderRadius.circular(10)),
                      child: Text('Importación', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: colorScheme.primary)),
                    ),
                  const SizedBox(width: 18),
                  if (first.invoiceNumber != null && first.invoiceNumber!.isNotEmpty)
                    Flexible(
                      flex: 2,
                      child: Text('FACTURA N°: ${first.invoiceNumber}', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: colorScheme.primary)),
                    ),
                  const Spacer(),
                  Text(formattedDate, maxLines: 1, style: TextStyle(fontSize: 12.5, color: colorScheme.onSurfaceVariant)),
                  const SizedBox(width: 18),
                  Text('${items.length} producto${items.length != 1 ? 's' : ''}', maxLines: 1, style: TextStyle(fontSize: 12.5, color: colorScheme.onSurfaceVariant)),
                  const SizedBox(width: 22),
                ],
              )),
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  Provider.of<CurrencyProvider>(context, listen: true)
                      .formatFixed(total, decimals: 2),
                  style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                      color: colorScheme.primary),
                ),
                const SizedBox(width: 6),
                IconButton(
                  icon: Icon(Icons.article_outlined,
                      color: colorScheme.primary),
                  tooltip: 'Ver factura',
                  onPressed: () => _openInvoice(context, items),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

// ── Widget reutilizable: chip de fecha ──
class _HistoryDateChip extends StatelessWidget {
  final String label;
  final bool active;
  final VoidCallback onTap;
  final VoidCallback? onClear;

  const _HistoryDateChip({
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
        color: active ? colorScheme.primary : colorScheme.onSurfaceVariant,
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
                    ? colorScheme.primary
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
        padding:
            const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        side: BorderSide(
          color: active
              ? colorScheme.primary
              : colorScheme.outlineVariant,
        ),
        shape:
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    );
  }
}
