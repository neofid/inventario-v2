import '../utils/rif_search.dart';
import '../utils/sku_label.dart';
import '../widgets/approve_code_dialog.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../models/devolucion.dart';
import '../models/devolucion_item.dart';
import '../models/stock_movement_detail.dart';
import '../providers/currency_provider.dart';
import '../utils/notification_helper.dart';
import '../providers/inventory_provider.dart';
import '../services/supabase_service.dart';
import 'devolucion_invoice_screen.dart';
import 'notas_credito_tab.dart';
import 'sale_detail_screen.dart';
import '../widgets/collapsible_header.dart';
import '../widgets/pager_bar.dart';
import '../widgets/search_field_box.dart';

final _dateFmtDev = DateFormat('dd/MM/yyyy');

String _fmt4(CurrencyProvider cp, double price) =>
    cp.formatFixed(price, decimals: 2);

enum _DevSortField { cliente, fecha, total, numeroVenta }

class DevolucionesScreen extends StatefulWidget {
  const DevolucionesScreen({super.key});

  @override
  State<DevolucionesScreen> createState() => _DevolucionesScreenState();
}

class _DevolucionesScreenState extends State<DevolucionesScreen>
    with SingleTickerProviderStateMixin {
  late TabController _tabCtrl;

  @override
  void initState() {
    super.initState();
    _tabCtrl = TabController(length: 3, vsync: this);
  }

  @override
  void dispose() {
    _tabCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Devoluciones'),
        bottom: TabBar(
          controller: _tabCtrl,
          tabs: const [
            Tab(text: 'Nueva Devolución'),
            Tab(text: 'Historial'),
            Tab(text: 'Notas de crédito'),
          ],
        ),
      ),
      body: TabBarView(
        controller: _tabCtrl,
        children: [
          _NuevaDevolucionTab(onCompleted: () => _tabCtrl.animateTo(1)),
          const _HistorialDevolucionesTab(),
          const NotasCreditoTab(),
        ],
      ),
    );
  }
}

// ─── Tab: Nueva Devolución ─────────────────────────────────────────────────

class _NuevaDevolucionTab extends StatefulWidget {
  final VoidCallback onCompleted;
  const _NuevaDevolucionTab({required this.onCompleted});

  @override
  State<_NuevaDevolucionTab> createState() => _NuevaDevolucionTabState();
}

/// Buscador y filtros (fechas, vendedor). En pantalla ancha van todos en UNA sola línea; en celular, uno debajo de otro.
class _DevFilterBar extends StatelessWidget {
  final TextEditingController search;
  final String hint;
  final ValueChanged<String>? onSearch;
  final DateTime? from;
  final DateTime? to;
  final ValueChanged<DateTime> onFrom;
  final ValueChanged<DateTime> onTo;
  final VoidCallback onClearDates;
  final List<String> sellers;
  final String? seller;
  final ValueChanged<String?> onSeller;
  final Widget? trailing;
  const _DevFilterBar({
    required this.search,
    required this.hint,
    this.onSearch,
    required this.from,
    required this.to,
    required this.onFrom,
    required this.onTo,
    required this.onClearDates,
    required this.sellers,
    required this.seller,
    required this.onSeller,
    this.trailing,
  });

  Widget _dateBtn(BuildContext context, String label, DateTime? value, ValueChanged<DateTime> onPick) => OutlinedButton.icon(
        icon: const Icon(Icons.calendar_today_outlined, size: 15),
        label: Text(value == null ? label : _dateFmtDev.format(value), style: const TextStyle(fontSize: 12)),
        style: OutlinedButton.styleFrom(minimumSize: const Size(0, 48)),
        onPressed: () async {
          final d = await showDatePicker(context: context, initialDate: value ?? DateTime.now(), firstDate: DateTime(2020), lastDate: DateTime.now());
          if (d != null) onPick(d);
        },
      );

  Widget _sellerDrop() => DropdownButtonFormField<String?>(
        value: sellers.contains(seller) ? seller : null,
        isExpanded: true,
        isDense: true,
        decoration: const InputDecoration(labelText: 'Vendedor', isDense: true, prefixIcon: Icon(Icons.badge_outlined, size: 18)),
        items: [
          const DropdownMenuItem<String?>(value: null, child: Text('Todos los vendedores')),
          for (final v in sellers) DropdownMenuItem<String?>(value: v, child: Text(v, overflow: TextOverflow.ellipsis)),
        ],
        onChanged: onSeller,
      );

  @override
  Widget build(BuildContext context) {
    final hasDates = from != null || to != null;
    final clear = IconButton(tooltip: 'Quitar fechas', icon: const Icon(Icons.clear_rounded), onPressed: onClearDates);
    return LayoutBuilder(builder: (context, c) {
      if (c.maxWidth >= 760) {
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
          child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
            Expanded(flex: 5, child: SearchFieldBox(controller: search, hintText: hint, onChanged: onSearch)),
            const SizedBox(width: 8),
            SizedBox(width: 132, child: _dateBtn(context, 'Desde', from, onFrom)),
            const SizedBox(width: 8),
            SizedBox(width: 132, child: _dateBtn(context, 'Hasta', to, onTo)),
            if (hasDates) clear,
            if (sellers.isNotEmpty) ...[const SizedBox(width: 8), Expanded(flex: 3, child: _sellerDrop())],
            if (trailing != null) ...[const SizedBox(width: 8), trailing!],
          ]),
        );
      }
      return Column(mainAxisSize: MainAxisSize.min, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
          child: Row(children: [
            Expanded(child: SearchFieldBox(controller: search, hintText: hint, onChanged: onSearch)),
            if (trailing != null) ...[const SizedBox(width: 8), trailing!],
          ]),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: Row(children: [
            Expanded(child: _dateBtn(context, 'Desde', from, onFrom)),
            const SizedBox(width: 8),
            Expanded(child: _dateBtn(context, 'Hasta', to, onTo)),
            if (hasDates) clear,
          ]),
        ),
        if (sellers.isNotEmpty) Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 6), child: _sellerDrop()),
      ]);
    });
  }
}

class _NuevaDevolucionTabState extends State<_NuevaDevolucionTab> {
  String? _seller;
  final _searchCtrl = TextEditingController();
  DateTime? _fromDate;
  DateTime? _toDate;
  // Cantidad ya devuelta por producto de cada venta (para saber si queda algo pendiente
  // de devolver): saleNumber/purchaseId -> productId -> cantidad ya devuelta en total.
  Map<int, Map<int, int>> _returnedQtyBySale = {};
  Map<String, Map<int, int>> _returnedQtyByPurchase = {};
  int _pageSize = 5; // siempre abre en 5
  int _page = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // Limitado a los últimos 6 meses por defecto: traer todo el historial sin límite de fecha
      // es, de lejos, la consulta más pesada de la app (recorre todos los movimientos de inventario
      // con sus datos de producto, cliente, proveedor y vendedor). Para buscar una venta más vieja,
      // usa el filtro "Desde" de arriba.
      Provider.of<InventoryProvider>(context, listen: false)
          .loadStockMovements(fromDate: DateTime.now().subtract(const Duration(days: 180)));
      _loadReturnedIds();
    });
  }

  Future<void> _loadReturnedIds() async {
    final devoluciones = await SupabaseService.getDevoluciones();
    if (!mounted) return;
    final bySale = <int, Map<int, int>>{};
    final byPurchase = <String, Map<int, int>>{};
    for (final d in devoluciones) {
      for (final it in d.items) {
        if (it.productId == null) continue;
        if (d.saleNumber != null) {
          final m = bySale.putIfAbsent(d.saleNumber!, () => {});
          m[it.productId!] = (m[it.productId!] ?? 0) + it.quantity;
        }
        if (d.salePurchaseId != null && d.salePurchaseId!.isNotEmpty) {
          final m = byPurchase.putIfAbsent(d.salePurchaseId!, () => {});
          m[it.productId!] = (m[it.productId!] ?? 0) + it.quantity;
        }
      }
    }
    setState(() {
      _returnedQtyBySale = bySale;
      _returnedQtyByPurchase = byPurchase;
    });
  }

  /// Cuánto ya se devolvió de cada producto de esta venta (sumando todas sus devoluciones previas).
  Map<int, int> _alreadyReturnedFor(List<StockMovementDetail> items) {
    final first = items.first;
    if (first.purchaseId != null && first.purchaseId!.isNotEmpty) {
      return _returnedQtyByPurchase[first.purchaseId] ?? const {};
    }
    if (first.saleNumber != null) {
      return _returnedQtyBySale[first.saleNumber] ?? const {};
    }
    return const {};
  }

  /// true solo si YA se devolvió, para cada producto de la venta, toda la cantidad que se vendió
  /// (una devolución parcial deja la venta visible, para poder devolver lo que falta).
  bool _isReturned(List<StockMovementDetail> items) {
    final returned = _alreadyReturnedFor(items);
    if (returned.isEmpty) return false;
    final sold = <int, int>{};
    for (final m in items) {
      sold[m.productId] = (sold[m.productId] ?? 0) + (-m.quantityChange);
    }
    for (final entry in sold.entries) {
      if ((returned[entry.key] ?? 0) < entry.value) return false;
    }
    return true;
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Map<String, List<StockMovementDetail>> _groupSales(
      List<StockMovementDetail> movements) {
    final Map<String, List<StockMovementDetail>> grouped = {};
    for (final m in movements.where((m) => m.type == 'Salida')) {
      final key = m.purchaseId != null && m.purchaseId!.isNotEmpty
          ? 'sid_${m.purchaseId}'
          : 'ts_${DateFormat('yyyyMMddHHmm').format(m.timestamp)}_${m.clientName ?? ''}';
      grouped.putIfAbsent(key, () => []).add(m);
    }
    return grouped;
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Consumer<InventoryProvider>(builder: (ctx, provider, _) {
      final batches = _groupSales(provider.movements).values.toList()
        ..sort((a, b) => b.first.timestamp.compareTo(a.first.timestamp));

      final q = _searchCtrl.text.toLowerCase().trim();
      final filtered = batches.where((items) {
        // Excluir completamente las ventas ya devueltas
        if (_isReturned(items)) return false;
        final first = items.first;
        if (q.isNotEmpty) {
          final client = (first.clientName ?? '').toLowerCase();
          final num = (first.saleNumber?.toString() ?? '');
          final inv = (first.invoiceNumber ?? '').toLowerCase();
          final seller = (first.sellerName ?? '').toLowerCase();
          final inItems = items.any((m) => m.productName.toLowerCase().contains(q) || (m.productSku ?? '').toLowerCase().contains(q));
          if (!client.contains(q) && !num.contains(q) && !inv.contains(q) && !seller.contains(q) && !inItems) return false;
        }
        if (_seller != null && (first.sellerName ?? '') != _seller) return false;
        if (_fromDate != null &&
            first.timestamp
                .isBefore(DateTime(_fromDate!.year, _fromDate!.month, _fromDate!.day)))
          return false;
        if (_toDate != null &&
            first.timestamp.isAfter(DateTime(
                _toDate!.year, _toDate!.month, _toDate!.day, 23, 59, 59)))
          return false;
        return true;
      }).toList();
      final page = PagerBar.clampPage(_page, filtered.length, _pageSize);
      final paged = filtered.skip(page * _pageSize).take(_pageSize).toList();
      final sellers = <String>{for (final b in batches) if ((b.first.sellerName ?? '').trim().isNotEmpty) b.first.sellerName!.trim()}.toList()..sort();

      return Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1240),
          child: Column(
        children: [
          CollapsibleHeader(
            summary: '${filtered.length} venta${filtered.length == 1 ? '' : 's'}${_searchCtrl.text.trim().isEmpty ? '' : ' · "${_searchCtrl.text.trim()}"'}',
            child: _DevFilterBar(
              search: _searchCtrl,
              hint: 'Buscar por código, producto, cliente, N° factura…',
              onSearch: (_) => setState(() => _page = 0),
              from: _fromDate,
              to: _toDate,
              onFrom: (d) {
                setState(() { _fromDate = d; _page = 0; });
                // Si busca más atrás de lo que ya se trajo (últimos 6 meses), hay que recargar con ese rango.
                if (d != null && d.isBefore(DateTime.now().subtract(const Duration(days: 180)))) {
                  Provider.of<InventoryProvider>(context, listen: false).loadStockMovements(fromDate: d);
                }
              },
              onTo: (d) => setState(() { _toDate = d; _page = 0; }),
              onClearDates: () => setState(() { _fromDate = null; _toDate = null; _page = 0; }),
              sellers: sellers,
              seller: _seller,
              onSeller: (v) => setState(() { _seller = v; _page = 0; }),
            )),
          Expanded(
            child: filtered.isEmpty
                ? Center(
                    child: Text('No hay ventas',
                        style:
                            TextStyle(color: colorScheme.onSurfaceVariant)))
                : Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 1240),
                      child: ListView.builder(
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 80),
                        itemCount: paged.length,
                        itemBuilder: (ctx, i) => _SaleBatchCard(
                          items: paged[i],
                          provider: provider,
                          alreadyReturned: _alreadyReturnedFor(paged[i]),
                          onDevolucionCreated: () {
                            _loadReturnedIds();
                            widget.onCompleted();
                          },
                        ),
                      ),
                    ),
                  ),
          ),
          PagerBar(
            total: filtered.length,
            pageSize: _pageSize,
            page: page,
            itemsLabel: 'Ventas',
            sizes: const [5, 10, 20, 50],
            onPageSizeChanged: (v) => setState(() {
              _pageSize = v;
              _page = 0;
            }),
            onPageChanged: (pg) => setState(() => _page = pg),
          ),
        ],
          ),
        ),
      );
    });
  }
}

class _SaleBatchCard extends StatelessWidget {
  final List<StockMovementDetail> items;
  final InventoryProvider provider;
  final VoidCallback onDevolucionCreated;
  final Map<int, int> alreadyReturned;

  const _SaleBatchCard({
    required this.items,
    required this.provider,
    required this.onDevolucionCreated,
    this.alreadyReturned = const {},
  });

  double get _total =>
      items.fold(0.0, (s, m) => s + (m.unitPrice ?? 0) * m.quantityChange.abs());

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final cp = Provider.of<CurrencyProvider>(context, listen: false);
    final first = items.first;
    final dateStr = _dateFmtDev.format(first.timestamp);

    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => Navigator.of(context).push(MaterialPageRoute(
          builder: (_) => SaleDetailScreen(items: items, onReturn: () => showReturnDialog(context, items: items, provider: provider, onDevolucionCreated: onDevolucionCreated, alreadyReturned: alreadyReturned)),
        )),
        child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    if (first.saleNumber != null)
                      Builder(builder: (context) {
                        final isDark = Theme.of(context).brightness == Brightness.dark;
                        return Container(
                          margin: const EdgeInsets.only(right: 8),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 2),
                          decoration: BoxDecoration(
                            color: isDark
                                ? colorScheme.surfaceVariant
                                : colorScheme.tertiaryContainer,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            'N° ${first.saleNumber!.toString().padLeft(4, '0')}',
                            style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: isDark ? colorScheme.tertiary : colorScheme.onTertiaryContainer),
                          ),
                        );
                      }),
                    Text(dateStr,
                        style: TextStyle(
                            fontSize: 12,
                            color: colorScheme.onSurfaceVariant)),
                  ]),
                  const SizedBox(height: 4),
                  Text(
                    first.clientName ?? 'Sin cliente',
                    style: const TextStyle(
                        fontWeight: FontWeight.w700, fontSize: 14),
                  ),
                  if (first.clientRif != null && first.clientRif!.isNotEmpty)
                    Text(first.clientRif!,
                        style: TextStyle(
                            fontSize: 11,
                            color: colorScheme.onSurfaceVariant)),
                  const SizedBox(height: 4),
                  Text(
                    '${items.length} producto${items.length != 1 ? 's' : ''}  •  ${_fmt4(cp, _total)}',
                    style: TextStyle(
                        fontSize: 12, color: colorScheme.onSurfaceVariant),
                  ),
                ],
              ),
            ),
            ElevatedButton.icon(
              onPressed: () => _openDevolucionDialog(context),
              icon: const Icon(Icons.undo_rounded, size: 16),
              label: const Text('Devolver'),
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFFD32F2F),
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                textStyle: const TextStyle(fontSize: 13),
              ),
            ),
          ],
        ),
      ),
      ),
    );
  }

  Future<void> _openDevolucionDialog(BuildContext context) =>
      showReturnDialog(context, items: items, provider: provider, onDevolucionCreated: onDevolucionCreated, alreadyReturned: alreadyReturned);
}

const _hdrStyle = TextStyle(fontSize: 11, fontWeight: FontWeight.w800, letterSpacing: .3);

/// Diálogo de devolución de una venta: se elige cuántas unidades devolver de cada artículo (todos o solo algunos);
/// registra la devolución y regresa lo devuelto al inventario. Devuelve la devolución creada (null si se cancela).
/// Unidades por caja de una línea vendida: la venta guarda en sus notas «mode:caja|box:24» o «mode:unidad».
/// Solo se devuelve por cajas cuando la propia venta lo dice explícitamente (box:N) y la cantidad vendida
/// cuadra exacto con esas cajas. Una venta vieja sin esa etiqueta (de antes del 2026-09-29, cuando no existía
/// la venta por unidad/caja) NUNCA debe adivinarse como caja usando el tamaño de caja actual del catálogo --
/// eso hacía que, al devolver, el botón +/- sumara de a una caja completa (p. ej. 12 o 24 unidades) aunque en
/// realidad se hubiera vendido en unidades detalladas, solo porque la cantidad vendida coincidía por casualidad
/// con un múltiplo de caja. Sin la etiqueta, siempre se devuelve de a 1 unidad (el botón "Devolver todo" sigue
/// devolviendo la cantidad exacta vendida, sea como sea).
int _cajaDe(StockMovementDetail m) {
  final n = m.notes ?? '';
  if (n.contains('mode:unidad')) return 1;
  final box = int.tryParse(RegExp(r'box:(\d+)').firstMatch(n)?.group(1) ?? '') ?? 0;
  return (box > 1 && m.quantityChange.abs() % box == 0) ? box : 1;
}

final _trailingPresentationDev = RegExp(r'\s*\d*[xX]\s*\d+\s*$');

/// Nombre a guardar en la devolución: si el producto se vendió por unidad suelta (mode:unidad) y su
/// nombre trae pegada la presentación de caja (ej. "...CAJA 1X12"), se reemplaza por "X1" -- igual que ya
/// se hace en la factura de venta (sale_invoice_screen._displayName) -- para que no diga "X12" cuando en
/// realidad se devolvió/vendió 1 sola unidad suelta.
String _nombreDevolucion(StockMovementDetail m) {
  final name = m.productName ?? '';
  final notes = m.notes ?? '';
  if (!notes.contains('mode:unidad')) return name;
  if (!_trailingPresentationDev.hasMatch(name)) return name;
  return '${name.replaceFirst(_trailingPresentationDev, '').trimRight()} X1';
}

Future<({Devolucion devolucion, List<DevolucionItem> items})?> showReturnDialog(
  BuildContext context, {
  required List<StockMovementDetail> items,
  required InventoryProvider provider,
  VoidCallback? onDevolucionCreated,
  bool openInvoice = true,
  Map<int, int> alreadyReturned = const {},
}) async {
  final notesCtrl = TextEditingController();
  final cajas = [for (final m in items) _cajaDe(m)]; // unidades por caja de cada línea (1 = se despachó en unidades)
  // Lo que todavía se puede devolver de cada línea: lo vendido menos lo ya devuelto antes de ese
  // producto (si el mismo producto viene en varias líneas, lo ya devuelto se reparte entre ellas en orden).
  final pendingByProduct = Map<int, int>.from(alreadyReturned);
  final Map<int, int> maxReturnable = {};
  for (int i = 0; i < items.length; i++) {
    final pid = items[i].productId;
    final sold = items[i].quantityChange.abs();
    final already = (pendingByProduct[pid] ?? 0).clamp(0, sold);
    maxReturnable[i] = sold - already;
    pendingByProduct[pid] = (pendingByProduct[pid] ?? 0) - already;
  }
  // Estado de cantidades a devolver por ítem (siempre en unidades; en pantalla se manejan por cajas)
  final Map<int, int> returnQty = {
    for (int i = 0; i < items.length; i++) i: maxReturnable[i]!
  };
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setModal) {
        final cp = Provider.of<CurrencyProvider>(ctx, listen: false);
        final errorColor = Theme.of(ctx).colorScheme.error;
        double total = 0;
        for (int i = 0; i < items.length; i++) {
          total += (items[i].unitPrice ?? 0) * returnQty[i]!;
        }

        return AlertDialog(
          constraints: const BoxConstraints(minWidth: 280, maxWidth: 900),
          title: Row(children: [
            Icon(Icons.undo_rounded, color: errorColor),
            const SizedBox(width: 8),
            const Text('Nueva Devolución'),
          ]),
          content: SizedBox(
            width: (MediaQuery.of(ctx).size.width - 100).clamp(300.0, 820.0).toDouble(),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Info venta
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: Theme.of(ctx).colorScheme.errorContainer,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Row(children: [
                      Icon(Icons.receipt_outlined,
                          size: 16,
                          color: Theme.of(ctx).colorScheme.onErrorContainer),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          items.first.saleNumber != null
                              ? 'Venta N° ${items.first.saleNumber!.toString().padLeft(4, '0')}  •  ${items.first.clientName ?? ''}'
                              : items.first.clientName ?? 'Sin cliente',
                          style: TextStyle(
                              fontWeight: FontWeight.w600,
                              fontSize: 13,
                              color: Theme.of(ctx).colorScheme.onErrorContainer),
                        ),
                      ),
                    ]),
                  ),
                  const SizedBox(height: 14),
                  const Text('Selecciona cantidades a devolver:',
                      style: TextStyle(
                          fontWeight: FontWeight.w600, fontSize: 13)),
                  const SizedBox(height: 8),

                  // Ítems: código, producto, lo vendido, cuánto se devuelve y el subtotal
                  Builder(builder: (_) {
                    final cs = Theme.of(ctx).colorScheme;
                    final big = MediaQuery.of(ctx).size.width >= 760;
                    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      Row(children: [
                        TextButton.icon(
                          onPressed: () => setModal(() {
                            for (var i = 0; i < items.length; i++) {
                              returnQty[i] = maxReturnable[i]!;
                            }
                          }),
                          icon: const Icon(Icons.done_all_rounded, size: 16),
                          label: const Text('Devolver todo'),
                        ),
                        TextButton.icon(
                          onPressed: () => setModal(() {
                            for (var i = 0; i < items.length; i++) {
                              returnQty[i] = 0;
                            }
                          }),
                          icon: const Icon(Icons.remove_done_rounded, size: 16),
                          label: const Text('Ninguno'),
                        ),
                      ]),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
                        color: cs.surfaceContainerHighest.withValues(alpha: .5),
                        child: Row(children: [
                          if (big) const SizedBox(width: 110, child: Text('CÓDIGO', style: _hdrStyle)),
                          const Expanded(child: Text('PRODUCTO', style: _hdrStyle)),
                          if (big) const SizedBox(width: 130, child: Text('VENDIDO', textAlign: TextAlign.right, style: _hdrStyle)),
                          const SizedBox(width: 124, child: Text('A DEVOLVER', textAlign: TextAlign.center, style: _hdrStyle)),
                          if (big) const SizedBox(width: 100, child: Text('SUBTOTAL', textAlign: TextAlign.right, style: _hdrStyle)),
                        ]),
                      ),
                      ...List.generate(items.length, (i) {
                        final m = items[i];
                        final sold = m.quantityChange.abs();
                        final maxQty = maxReturnable[i]!;
                        final yaDevuelto = sold - maxQty;
                        final price = m.unitPrice ?? 0;
                        final q = returnQty[i]!;
                        final box = cajas[i];
                        final porCaja = box > 1;
                        final vendido = porCaja ? '${sold ~/ box} ${sold ~/ box == 1 ? 'caja' : 'cajas'} × ${_fmt4(cp, price * box)}' : '$sold × ${_fmt4(cp, price)}';
                        return Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                          decoration: BoxDecoration(
                            color: q > 0 ? errorColor.withValues(alpha: .05) : null,
                            border: Border(bottom: BorderSide(color: cs.outlineVariant.withValues(alpha: .5))),
                          ),
                          child: Row(children: [
                            if (big) SizedBox(width: 110, child: Text(m.productSku ?? '—', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5))),
                            Expanded(
                              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                Text(m.productName ?? '', style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                                if (yaDevuelto > 0)
                                  Text(maxQty > 0 ? 'Ya se devolvieron $yaDevuelto · quedan $maxQty por devolver' : 'Ya se devolvió todo este producto',
                                      style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: cs.tertiary)),
                                if (porCaja) Text('Caja de $box unidades · se devuelve por cajas', style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
                                if (!big)
                                  Text('${m.productSku ?? '—'} · $vendido', style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
                              ]),
                            ),
                            if (big) SizedBox(width: 130, child: Text(vendido, textAlign: TextAlign.right, style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant))),
                            SizedBox(
                              width: 124,
                              child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                                IconButton(
                                  icon: const Icon(Icons.remove_rounded, size: 18),
                                  onPressed: q > 0 ? () => setModal(() => returnQty[i] = (q - box).clamp(0, maxQty)) : null,
                                  padding: EdgeInsets.zero,
                                  constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
                                ),
                                SizedBox(width: 32, child: Text('${q ~/ box}', textAlign: TextAlign.center, style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15, color: q > 0 ? errorColor : null))),
                                IconButton(
                                  icon: const Icon(Icons.add_rounded, size: 18),
                                  onPressed: q < maxQty ? () => setModal(() => returnQty[i] = (q + box).clamp(0, maxQty)) : null,
                                  padding: EdgeInsets.zero,
                                  constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
                                ),
                              ]),
                            ),
                            if (big) SizedBox(width: 100, child: Text(q > 0 ? _fmt4(cp, price * q) : '—', textAlign: TextAlign.right, style: TextStyle(fontWeight: FontWeight.w800, color: q > 0 ? errorColor : cs.onSurfaceVariant))),
                          ]),
                        );
                      }),
                    ]);
                  }),

                  const Divider(),

                  // Total
                  Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text('Total a devolver:',
                            style: TextStyle(fontWeight: FontWeight.w600)),
                        Text(_fmt4(cp, total),
                            style: TextStyle(
                                fontWeight: FontWeight.w800,
                                fontSize: 16,
                                color: errorColor)),
                      ]),

                  const SizedBox(height: 10),

                  // Notas
                  TextField(
                    controller: notesCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Motivo / Notas (opcional)',
                      isDense: true,
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancelar')),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                  backgroundColor: errorColor,
                  foregroundColor: Colors.white),
              onPressed: () async {
                final hasItems = returnQty.values.any((q) => q > 0);
                if (!hasItems) {
                  NotificationHelper.showWarning(ctx, message: 'Selecciona al menos un producto a devolver');
                  return;
                }
                final confirm = await showDialog<bool>(
                  context: ctx,
                  builder: (c) => AlertDialog(
                    title: Row(children: [
                      Icon(Icons.warning_amber_rounded,
                          color: errorColor),
                      SizedBox(width: 8),
                      Text('Confirmar devolución'),
                    ]),
                    content: const Text(
                        '¿Estás seguro de que deseas realizar esta devolución? '
                        'Los productos serán regresados al inventario y esta acción no se puede deshacer.'),
                    actions: [
                      TextButton(
                          onPressed: () => Navigator.pop(c, false),
                          child: const Text('Cancelar')),
                      ElevatedButton(
                        style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFFD32F2F),
                            foregroundColor: Colors.white),
                        onPressed: () => Navigator.pop(c, true),
                        child: const Text('Sí, realizar devolución'),
                      ),
                    ],
                  ),
                );
                if (confirm == true) Navigator.pop(ctx, true);
              },
              child: const Text('Realizar Devolución'),
            ),
          ],
        );
      },
    ),
  );

  if (confirmed != true) return null;
  if (!context.mounted) return null;

  // Construir ítems de devolución. Se guarda aparte, por posición, de qué almacén salió cada línea (notes
  // del movimiento original) para saber adónde reingresarla más abajo: el mostrario detallados es una
  // existencia aparte del almacén principal (mostrario_stock, no products.quantity).
  final devItems = <DevolucionItem>[];
  final devItemsWarehouse = <String?>[];
  for (int i = 0; i < items.length; i++) {
    final qty = returnQty[i]!;
    if (qty == 0) continue;
    final m = items[i];
    devItems.add(DevolucionItem(
      productId: m.productId,
      productName: _nombreDevolucion(m),
      quantity: qty,
      unitPrice: m.unitPrice ?? 0,
    ));
    devItemsWarehouse.add(m.warehouse);
  }

  final total =
      devItems.fold<double>(0, (s, i) => s + i.subtotal);
  final first = items.first;

  // Autorización con código OTP: si está activa y hay quién autorice, quien pide la devolución elige a esa persona, le llega el código por correo
  // (y, si el administrador lo activó, un aviso push) y se escribe aquí. Sin autorizadores configurados no se pide nada.
  final ref = (first.purchaseId != null && first.purchaseId!.isNotEmpty) ? first.purchaseId! : 'venta_${first.saleNumber ?? 0}';
  String? approverId;
  String? approverName;
  try {
    final approvers = await SupabaseService.getDevolucionApprovers();
    if (approvers.isNotEmpty) {
      if (!context.mounted) return null;
      final what = first.saleNumber != null ? 'Venta N° ${first.saleNumber!.toString().padLeft(4, '0')}' : 'Venta sin número';
      final amount = '\$${total.toStringAsFixed(2)}';
      final codeId = await showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (_) => ApproveCodeDialog(
          isDevolucion: true,
          approvers: approvers,
          payload: {'kind': 'devolucion', 'ref': ref},
          summary: {
            'what': what,
            'client': first.clientName ?? 'Sin cliente',
            'items': devItems.map((i) => '${i.quantity} × ${i.productName}').join(', '),
            'amount': amount,
            'reason': notesCtrl.text.trim().isEmpty ? 'Sin motivo escrito' : notesCtrl.text.trim(),
          },
          headline: 'Devolución de $what\n$amount · ${first.clientName ?? 'Sin cliente'}',
        ),
      );
      if (codeId == null) return null; // canceló
      final used = await SupabaseService.devolucionUseCode(codeId, ref);
      approverId = used.approverId;
      approverName = used.approverName;
    }
  } catch (e) {
    if (context.mounted) {
      final m = '$e'.contains('message: ') ? '$e'.split('message: ').last.split(', code').first : 'No se pudo validar la autorización. Intenta de nuevo.';
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
    }
    return null;
  }
  if (!context.mounted) return null;

  final devNum = await SupabaseService.getNextDevolucionNumber();

  final devolucion = Devolucion(
    devolucionNumber: devNum,
    salePurchaseId: first.purchaseId,
    saleNumber: first.saleNumber,
    clientName: first.clientName,
    clientRif: first.clientRif,
    totalAmount: total,
    notes: notesCtrl.text.isNotEmpty ? notesCtrl.text : null,
    createdAt: DateTime.now(),
  );

  final saved = await SupabaseService.insertDevolucion(devolucion, devItems,
      sellerName: first.sellerName, requestedByName: await SupabaseService.currentUserLabel(), approvedBy: approverId, approvedByName: approverName);

  // Devolver al inventario (siempre). El costo promedio del producto NUNCA debe tocarse por una
  // devolución -- se le pasa el propio costo promedio actual como "unitPrice" (en vez del precio de
  // venta) para que la fórmula de promedio ponderado de 'Entrada' quede matemáticamente sin cambio;
  // antes se pasaba el precio de venta y eso lo contaminaba (igual que pasó con la factura 11030).
  // Si la línea se había facturado desde el Mostrario detallados (mostrario_sale, warehouse='mostrario'),
  // reingresa ahí mismo -- es una existencia aparte del Almacén Principal -- en vez de a products.quantity.
  if (context.mounted) {
    for (int i = 0; i < devItems.length; i++) {
      final item = devItems[i];
      if (item.productId == null) continue;
      if (devItemsWarehouse[i] == 'mostrario') {
        await SupabaseService.mostrarioDevolucionAdd(
          productId: item.productId!,
          units: item.quantity,
          note: 'Devolución N° ${devNum.toString().padLeft(4, '0')}',
        );
        continue;
      }
      final avgCost = provider.products
              .where((p) => p.id == item.productId)
              .firstOrNull
              ?.averageCost ??
          item.unitPrice;
      await provider.adjustStock(
        productId: item.productId!,
        quantityChange: item.quantity,
        type: 'Entrada',
        notes: 'Devolución N° ${devNum.toString().padLeft(4, '0')}',
        unitPrice: avgCost,
      );
    }
  }

  if (!context.mounted) return null;

  // La devolución se cruza sola con una nota de crédito: se descuenta del saldo de esa factura en Cuentas por cobrar
  // y, si la factura ya estaba pagada (o el monto es mayor que lo que debe), el resto queda como saldo a favor del cliente.
  String ncMsg = '';
  try {
    final ncId = await SupabaseService.emitNotaCredito(saved.id!, approverId: approverId, approverName: approverName);
    final notas = await SupabaseService.getNotasCredito();
    final n = notas.where((x) => (x['id'] as num).toInt() == ncId).firstOrNull;
    if (n != null) {
      final label = 'NC-${(n['nc_number'] as num).toInt().toString().padLeft(4, '0')}';
      final ap = (n['applied_amount'] as num?)?.toDouble() ?? 0;
      final cr = (n['credit_amount'] as num?)?.toDouble() ?? 0;
      ncMsg = ' · $label: ${ap > 0 ? '\$${ap.toStringAsFixed(2)} descontados de la factura' : ''}${ap > 0 && cr > 0 ? ' y ' : ''}${cr > 0 ? '\$${cr.toStringAsFixed(2)} a saldo a favor' : ''}';
    }
  } catch (e) {
    final t = '$e';
    final m = t.contains('message: ') ? t.split('message: ').last.split(', code').first : 'revisa la pestaña Notas de crédito';
    ncMsg = ' · La nota de crédito no se pudo emitir ($m). Emítela desde Notas de crédito.';
  }
  if (!context.mounted) return null;

  final clientName = devolucion.clientName ?? 'Sin cliente';
  final saleNum = devolucion.saleNumber != null
      ? ' • Venta N° ${devolucion.saleNumber!.toString().padLeft(4, '0')}'
      : '';
  NotificationHelper.showSuccess(context, message: 'Devolución registrada — $clientName$saleNum$ncMsg');

  onDevolucionCreated?.call();

  if (openInvoice) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => DevolucionInvoiceScreen(devolucion: saved),
      ),
    );
  }
  return (devolucion: saved, items: devItems);
}

// ─── Tab: Historial de Devoluciones ───────────────────────────────────────

class _HistorialDevolucionesTab extends StatefulWidget {
  const _HistorialDevolucionesTab();

  @override
  State<_HistorialDevolucionesTab> createState() =>
      _HistorialDevolucionesTabState();
}

class _HistorialDevolucionesTabState
    extends State<_HistorialDevolucionesTab> {
  String? _seller;
  List<Devolucion> _devoluciones = [];
  bool _loading = true;
  final _searchCtrl = TextEditingController();
  _DevSortField _sortField = _DevSortField.fecha;
  bool _sortAsc = false;
  DateTime? _fromDate;
  DateTime? _toDate;
  int _pageSize = 5; // siempre abre en 5
  int _page = 0;

  @override
  void initState() {
    super.initState();
    _load();
    _searchCtrl.addListener(() => setState(() => _page = 0));
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final data = await SupabaseService.getDevoluciones();
    if (!mounted) return;
    setState(() {
      _devoluciones = data;
      _loading = false;
    });
  }

  List<Devolucion> get _filtered {
    final q = _searchCtrl.text.toLowerCase().trim();
    Iterable<Devolucion> list = _devoluciones;

    if (q.isNotEmpty) {
      list = list.where((d) =>
          textMatches(d.clientName, q) ||
          rifMatches(d.clientRif, q) ||
          (d.saleNumber?.toString() ?? '').contains(q) ||
          d.devolucionNumber.toString().contains(q) ||
          (d.sellerName ?? '').toLowerCase().contains(q) ||
          (d.approvedByName ?? '').toLowerCase().contains(q) ||
          d.items.any((i) => i.productName.toLowerCase().contains(q) || (skuOfProduct(i.productId) ?? '').toLowerCase().contains(q)));
    }
    if (_seller != null) list = list.where((d) => (d.sellerName ?? '') == _seller);
    if (_fromDate != null) {
      list = list.where((d) => !d.createdAt
          .isBefore(DateTime(_fromDate!.year, _fromDate!.month, _fromDate!.day)));
    }
    if (_toDate != null) {
      list = list.where((d) => d.createdAt.isBefore(DateTime(
          _toDate!.year, _toDate!.month, _toDate!.day, 23, 59, 59)));
    }

    final result = list.toList();
    result.sort((a, b) {
      int cmp;
      switch (_sortField) {
        case _DevSortField.cliente:
          cmp = (a.clientName ?? '').compareTo(b.clientName ?? '');
        case _DevSortField.fecha:
          cmp = a.createdAt.compareTo(b.createdAt);
        case _DevSortField.total:
          cmp = a.totalAmount.compareTo(b.totalAmount);
        case _DevSortField.numeroVenta:
          cmp = (a.saleNumber ?? 0).compareTo(b.saleNumber ?? 0);
      }
      return _sortAsc ? cmp : -cmp;
    });
    return result;
  }

  void _showSortSheet() {
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (_) => StatefulBuilder(
        builder: (ctx, setModal) => Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Ordenar por',
                  style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
              const SizedBox(height: 12),
              ..._DevSortField.values.map((f) {
                final labels = {
                  _DevSortField.cliente: 'Cliente',
                  _DevSortField.fecha: 'Fecha',
                  _DevSortField.total: 'Total devuelto',
                  _DevSortField.numeroVenta: 'N° venta original',
                };
                final selected = _sortField == f;
                return ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    selected
                        ? (_sortAsc
                            ? Icons.arrow_upward_rounded
                            : Icons.arrow_downward_rounded)
                        : Icons.sort_rounded,
                    color: selected
                        ? Theme.of(context).colorScheme.primary
                        : null,
                  ),
                  title: Text(labels[f]!,
                      style: TextStyle(
                          fontWeight:
                              selected ? FontWeight.w700 : FontWeight.normal,
                          color: selected
                              ? Theme.of(context).colorScheme.primary
                              : null)),
                  trailing: selected
                      ? TextButton(
                          onPressed: () {
                            setModal(() {});
                            setState(() => _sortAsc = !_sortAsc);
                          },
                          child: Text(_sortAsc ? '↑ Asc' : '↓ Desc'))
                      : null,
                  onTap: () {
                    setState(() {
                      _sortField == f
                          ? _sortAsc = !_sortAsc
                          : _sortField = f;
                      _sortAsc = _sortField == f ? !_sortAsc : true;
                    });
                    setModal(() {});
                  },
                );
              }),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final cp = Provider.of<CurrencyProvider>(context, listen: false);
    final errorColor = colorScheme.error;
    final filtered = _filtered;
    final page = PagerBar.clampPage(_page, filtered.length, _pageSize);
    final paged = filtered.skip(page * _pageSize).take(_pageSize).toList();
    final totalDevuelto =
        _devoluciones.fold<double>(0, (s, d) => s + d.totalAmount);

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1240),
        child: Column(
      children: [
        // Resumen
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: const Color(0xFFFFEBEE),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: errorColor.withAlpha(60)),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Row(children: [
                  Icon(Icons.undo_rounded,
                      color: errorColor, size: 18),
                  const SizedBox(width: 8),
                  Text('${_devoluciones.length} devolución${_devoluciones.length != 1 ? 'es' : ''}',
                      style: TextStyle(
                          color: errorColor,
                          fontWeight: FontWeight.w600)),
                ]),
                Text(
                  _fmt4(cp, totalDevuelto),
                  style: TextStyle(
                      color: errorColor,
                      fontWeight: FontWeight.w800,
                      fontSize: 16),
                ),
              ],
            ),
          ),
        ),

        // Búsqueda + ordenar + fechas (se recogen en celular)
        CollapsibleHeader(
          summary: '${filtered.length} devolucion${filtered.length == 1 ? '' : 'es'}${_searchCtrl.text.trim().isEmpty ? '' : ' · "${_searchCtrl.text.trim()}"'}',
          child: _DevFilterBar(
            search: _searchCtrl,
            hint: 'Buscar código, producto, cliente, factura…',
            from: _fromDate,
            to: _toDate,
            onFrom: (d) => setState(() { _fromDate = d; _page = 0; }),
            onTo: (d) => setState(() { _toDate = d; _page = 0; }),
            onClearDates: () => setState(() { _fromDate = null; _toDate = null; _page = 0; }),
            sellers: {for (final d in _devoluciones) if ((d.sellerName ?? '').trim().isNotEmpty) d.sellerName!.trim()}.toList()..sort(),
            seller: _seller,
            onSeller: (v) => setState(() { _seller = v; _page = 0; }),
            trailing: OutlinedButton.icon(
              onPressed: _showSortSheet,
              icon: Icon(_sortAsc ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded, size: 16),
              label: const Text('Ordenar'),
              style: OutlinedButton.styleFrom(minimumSize: const Size(0, 48), padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10)),
            ),
          )),

        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : filtered.isEmpty
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.undo_rounded,
                              size: 64,
                              color: colorScheme.onSurfaceVariant.withAlpha(100)),
                          const SizedBox(height: 12),
                          Text('No hay devoluciones',
                              style: TextStyle(
                                  color: colorScheme.onSurfaceVariant)),
                        ],
                      ),
                    )
                  : RefreshIndicator(
                      onRefresh: _load,
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 1240),
                          child: ListView.builder(
                            padding: const EdgeInsets.fromLTRB(16, 4, 16, 80),
                            itemCount: paged.length,
                            itemBuilder: (ctx, i) =>
                                _DevolucionCard(dev: paged[i]),
                          ),
                        ),
                      ),
                    ),
        ),
        PagerBar(
            total: filtered.length,
            pageSize: _pageSize,
            page: page,
            itemsLabel: 'Devoluciones',
            sizes: const [5, 10, 20, 50],
            onPageSizeChanged: (v) => setState(() {
              _pageSize = v;
              _page = 0;
            }),
            onPageChanged: (pg) => setState(() => _page = pg),
          ),
      ],
        ),
      ),
    );
  }
}

class _DevolucionCard extends StatelessWidget {
  final Devolucion dev;
  const _DevolucionCard({required this.dev});

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final cp = Provider.of<CurrencyProvider>(context, listen: false);
    final errorColor = colorScheme.error;
    final numStr = dev.devolucionNumber.toString().padLeft(4, '0');

    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          border: Border(
              left: BorderSide(color: errorColor, width: 4)),
        ),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 2),
                        decoration: BoxDecoration(
                          color: errorColor.withAlpha(20),
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(
                              color: errorColor.withAlpha(80)),
                        ),
                        child: Text('DEV N° $numStr',
                            style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: errorColor)),
                      ),
                      if (dev.saleNumber != null) ...[
                        const SizedBox(width: 8),
                        Text(
                          '← Venta N° ${dev.saleNumber!.toString().padLeft(4, '0')}',
                          style: TextStyle(
                              fontSize: 11,
                              color: colorScheme.onSurfaceVariant),
                        ),
                      ],
                    ]),
                    const SizedBox(height: 4),
                    Text(dev.clientName ?? 'Sin cliente',
                        style: const TextStyle(
                            fontWeight: FontWeight.w700, fontSize: 14)),
                    if (dev.clientRif != null && dev.clientRif!.isNotEmpty)
                      Text(dev.clientRif!,
                          style: TextStyle(
                              fontSize: 11,
                              color: colorScheme.onSurfaceVariant)),
                    const SizedBox(height: 4),
                    Text(
                      '${_dateFmtDev.format(dev.createdAt)}  •  ${dev.items.length} ítem${dev.items.length != 1 ? 's' : ''}',
                      style: TextStyle(
                          fontSize: 12,
                          color: colorScheme.onSurfaceVariant),
                    ),
                    if (dev.notes != null && dev.notes!.isNotEmpty)
                      Text(dev.notes!,
                          style: TextStyle(
                              fontSize: 11,
                              color: colorScheme.onSurfaceVariant,
                              fontStyle: FontStyle.italic)),
                  ],
                ),
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    _fmt4(cp, dev.totalAmount),
                    style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                        color: errorColor),
                  ),
                  const SizedBox(height: 4),
                  IconButton(
                    icon: Icon(Icons.article_outlined,
                        color: errorColor),
                    tooltip: 'Ver comprobante',
                    onPressed: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                          builder: (_) =>
                              DevolucionInvoiceScreen(devolucion: dev)),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
