import '../utils/document_email.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../models/cuenta_por_pagar.dart';
import '../utils/cxp_detail_pdf.dart';
import '../models/cpp_abono.dart';
import '../models/payment_setup.dart';
import '../services/supabase_service.dart';
import '../utils/receipt_picker.dart';
import '../utils/notification_helper.dart';
import '../services/cxc_export_service.dart';
import '../services/import_export_service.dart';
import 'package:printing/printing.dart';
import 'purchase_invoice_screen.dart';
import '../widgets/search_field_box.dart';
import '../widgets/filter_select_box.dart';
import '../widgets/pager_bar.dart';
import '../widgets/app_bar_action.dart';
import '../widgets/cpp_advance_payment.dart';

final _dateFmtP = DateFormat('dd/MM/yyyy');
final _currFmtP = NumberFormat('#,##0.00', 'es');

// Anchos de columna compartidos entre el encabezado y cada fila, para que
// N° Factura, Total, Saldo, etc. queden siempre alineados entre cuentas
// (el nombre del proveedor es más ancho).
// Proveedor · N° Factura · Total · Pagado · Saldo · Emisión · Vencimiento ·
// Vence en · Acciones
const List<int> _kColFlexP = [7, 4, 2, 2, 2, 2, 2, 2, 3]; // N° Factura más ancho: la descripción se ve completa

class CuentasPorPagarScreen extends StatefulWidget {
  const CuentasPorPagarScreen({super.key});

  @override
  State<CuentasPorPagarScreen> createState() => _CuentasPorPagarScreenState();
}

enum _SortFieldP { proveedor, factura, total, pagado, saldo, emision, vencimiento }

class _CuentasPorPagarScreenState extends State<CuentasPorPagarScreen> {
  List<CuentaPorPagar> _cuentas = [];
  bool _loading = true;
  String _filter = 'pendiente';
  final _searchCtrl = TextEditingController();
  _SortFieldP _sortField = _SortFieldP.vencimiento;
  bool _sortAsc = true;
  DateTime? _fromDate; // emisión desde
  DateTime? _toDate; // emisión hasta
  String? _supplierFilter;
  int _page = 0;
  int _pageSize = 10;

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

  List<CxcExportRow> _toExportRows(List<CuentaPorPagar> list) {
    return list
        .map((c) => CxcExportRow(
              groupName: c.supplierName ?? 'Sin proveedor',
              contactRif: null,
              saleNumber: c.invoiceNumber != null && c.invoiceNumber!.isNotEmpty ? c.invoiceNumber! : '—',
              total: c.totalAmount,
              paid: c.paidAmount,
              balance: c.balance,
              issueDate: c.issueDate,
              dueDate: c.dueDate ?? DateTime(2100),
              status: (!c.isPaid && c.isOverdue) ? c.daysText : c.statusLabel,
              seller: '',
            ))
        .toList();
  }

  void _showPrintSheet(List<CuentaPorPagar> list) {
    var groupBy = CxcGroupBy.cliente; // aquí representa "Proveedor"
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModal) {
          Future<void> run(Future<void> Function(List<CxcExportRow>, CxcGroupBy) action) async {
            Navigator.pop(ctx);
            final rows = _toExportRows(list);
            try {
              await action(rows, groupBy);
            } catch (_) {
              if (!mounted) return;
              NotificationHelper.showError(context, message: 'No se pudo completar la acción');
            }
          }

          Widget groupOption(CxcGroupBy g, String label, IconData icon) {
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

          return Padding(
            padding: EdgeInsets.fromLTRB(20, 16, 20, 20 + MediaQuery.of(ctx).viewInsets.bottom),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Imprimir / Exportar', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
                const SizedBox(height: 4),
                Text('${list.length} cuentas en esta lista (según el filtro y búsqueda actuales)',
                    style: TextStyle(fontSize: 12, color: Theme.of(ctx).colorScheme.onSurfaceVariant)),
                const SizedBox(height: 16),
                const Text('Agrupar por', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                const SizedBox(height: 8),
                groupOption(CxcGroupBy.cliente, 'Proveedor', Icons.local_shipping_outlined),
                groupOption(CxcGroupBy.ninguno, 'Sin agrupar (lista simple)', Icons.list_alt_rounded),
                const SizedBox(height: 12),
                const Text('Acción', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    actionButton(Icons.print_outlined, 'Imprimir',
                        () => run((rows, g) => CxcExportService.printPdf(
                            title: 'Cuentas por Pagar', rows: rows, groupBy: g, clienteLabel: 'Proveedor'))),
                    actionButton(Icons.picture_as_pdf_outlined, 'Exportar PDF', () => run((rows, g) =>
                        CxcExportService.sharePdf(
                            title: 'Cuentas por Pagar', rows: rows, groupBy: g, filename: 'cuentas_por_pagar.pdf',
                            clienteLabel: 'Proveedor'))),
                    actionButton(Icons.grid_on_outlined, 'Exportar Excel', () => run((rows, g) =>
                        CxcExportService.exportCsv(rows: rows, groupBy: g, filename: 'cuentas_por_pagar.csv',
                            clienteLabel: 'Proveedor'))),
                    actionButton(Icons.description_outlined, 'Exportar TXT', () => run((rows, g) =>
                        CxcExportService.exportTxt(
                            title: 'Cuentas por Pagar', rows: rows, groupBy: g, filename: 'cuentas_por_pagar.txt',
                            clienteLabel: 'Proveedor'))),
                    actionButton(Icons.chat_outlined, 'Enviar por WhatsApp', () => run((rows, g) =>
                        CxcExportService.shareWhatsApp(
                            context: context, title: 'Cuentas por Pagar', rows: rows, groupBy: g, clienteLabel: 'Proveedor'))),
                    actionButton(Icons.mail_outline_rounded, 'Enviar por correo', () => run((rows, g) async {
                          final pdf = CxcExportService.pdfBytes(title: 'Cuentas por Pagar', rows: rows, groupBy: g, clienteLabel: 'Proveedor')..ignore();
                          if (!mounted) return;
                          await showEmailPdf(context,
                              docTitle: 'Cuentas por Pagar', pdf: pdf, filename: 'cuentas_por_pagar.pdf', summary: [['Cuentas', '${rows.length}']]);
                        })),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    // las dos consultas van en paralelo (cada viaje a Supabase pesa su latencia; una tras otra se suman).
    final results = await Future.wait([
      SupabaseService.getCuentasPorPagar(),
      SupabaseService.getImportCopRates().catchError((_) => <int, double>{}), // sin las tasas solo se ven los dólares
    ]);
    final data = results[0] as List<CuentaPorPagar>;
    CuentaPorPagar.copRates
      ..clear()
      ..addAll(results[1] as Map<int, double>);
    if (!mounted) return;
    setState(() { _cuentas = data; _loading = false; });
  }

  List<CuentaPorPagar> get _filtered {
    var list = _cuentas.where((c) {
      if (_filter == 'pendiente') return !c.isPaid; // todo lo que aún no se pagó completo (incluye abonos parciales y vencidas)
      if (_filter == 'vencido') return c.isOverdue;
      if (_filter == 'pagado') return c.isPaid;
      return true;
    }).toList();
    if (_supplierFilter != null) list = list.where((c) => c.supplierName == _supplierFilter).toList();
    if (_fromDate != null) {
      final f = DateTime(_fromDate!.year, _fromDate!.month, _fromDate!.day);
      list = list.where((c) => !c.issueDate.isBefore(f)).toList();
    }
    if (_toDate != null) {
      final t = DateTime(_toDate!.year, _toDate!.month, _toDate!.day, 23, 59, 59);
      list = list.where((c) => !c.issueDate.isAfter(t)).toList();
    }
    final q = _searchCtrl.text.toLowerCase();
    if (q.isNotEmpty) {
      list = list.where((c) =>
        (c.supplierName ?? '').toLowerCase().contains(q) ||
        (c.invoiceNumber ?? '').toLowerCase().contains(q)).toList();
    }
    list.sort((a, b) {
      int cmp;
      switch (_sortField) {
        case _SortFieldP.proveedor: cmp = (a.supplierName ?? '').compareTo(b.supplierName ?? ''); break;
        case _SortFieldP.factura: cmp = (a.invoiceNumber ?? '').compareTo(b.invoiceNumber ?? ''); break;
        case _SortFieldP.pagado: cmp = a.paidAmount.compareTo(b.paidAmount); break;
        case _SortFieldP.emision: cmp = a.issueDate.compareTo(b.issueDate); break;
        case _SortFieldP.vencimiento: cmp = (a.dueDate ?? DateTime(2200)).compareTo(b.dueDate ?? DateTime(2200)); break;
        case _SortFieldP.total: cmp = a.totalAmount.compareTo(b.totalAmount); break;
        case _SortFieldP.saldo: cmp = a.balance.compareTo(b.balance); break;
      }
      return _sortAsc ? cmp : -cmp;
    });
    return list;
  }

  // lo que se debe (sin restar los saldos a favor, que van en su propia tarjeta)
  double get _totalPorPagar => _cuentas.where((c) => !c.isPaid && c.balance > 0).fold(0, (s, c) => s + c.balance);
  double get _totalAFavor => _cuentas.where((c) => c.balance < -0.005 && !(c.purchaseId ?? '').startsWith('gasto-')).fold(0, (s, c) => s - c.balance);
  /// Saldo a favor de cada proveedor (sumado si tiene varias facturas pagadas de más), de mayor a menor.
  List<({String supplier, double amount})> get _aFavorPorProveedor {
    final porProveedor = <String, double>{};
    for (final c in _cuentas) {
      if (c.balance < -0.005 && !(c.purchaseId ?? '').startsWith('gasto-')) {
        final nombre = (c.supplierName ?? '').isEmpty ? 'Sin proveedor' : c.supplierName!;
        porProveedor[nombre] = (porProveedor[nombre] ?? 0) - c.balance;
      }
    }
    final list = [for (final e in porProveedor.entries) (supplier: e.key, amount: e.value)];
    list.sort((a, b) => b.amount.compareTo(a.amount));
    return list;
  }

  Future<void> _mostrarSaldoAFavor() async {
    final items = _aFavorPorProveedor;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Proveedores con saldo a favor'),
        content: SizedBox(
          width: 380,
          child: items.isEmpty
              ? const Text('No hay saldo a favor con ningún proveedor.')
              : SingleChildScrollView(
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    for (final it in items)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: Row(children: [
                          Expanded(child: Text(it.supplier, style: const TextStyle(fontWeight: FontWeight.w600))),
                          Text('\$${NumberFormat('#,##0.00', 'es').format(it.amount)}', style: const TextStyle(fontWeight: FontWeight.w800, color: Color(0xFF00897B))),
                        ]),
                      ),
                  ]),
                ),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cerrar'))],
      ),
    );
  }
  double get _totalVencido => _cuentas.where((c) => c.isOverdue).fold(0, (s, c) => s + c.balance);
  double get _totalPagado => _cuentas.where((c) => c.balance >= -0.005).fold(0, (s, c) => s + c.paidAmount);
  int get _proveedoresConDeuda => {for (final c in _cuentas) if (!c.isPaid && (c.supplierName ?? '').isNotEmpty) c.supplierName!}.length;
  List<String> get _allSupplierNames => ({for (final c in _cuentas) if ((c.supplierName ?? '').isNotEmpty) c.supplierName!}.toList()..sort());

  void _setFilter(String f) => setState(() {
        _filter = f;
        _page = 0;
      });

  void _sortBy(_SortFieldP f) => setState(() {
        _page = 0;
        if (_sortField == f) {
          _sortAsc = !_sortAsc;
        } else {
          _sortField = f;
          _sortAsc = true;
        }
      });

  Widget _sortButton() {
    final cs = Theme.of(context).colorScheme;
    const names = {
      _SortFieldP.proveedor: 'Proveedor',
      _SortFieldP.factura: 'N° de factura',
      _SortFieldP.total: 'Total',
      _SortFieldP.pagado: 'Pagado',
      _SortFieldP.saldo: 'Saldo',
      _SortFieldP.emision: 'Fecha de emisión',
      _SortFieldP.vencimiento: 'Fecha de vencimiento',
    };
    return PopupMenuButton<_SortFieldP>(
      tooltip: 'Ordenar',
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      onSelected: _sortBy,
      itemBuilder: (_) => [
        for (final e in names.entries)
          HoverMenuItem.popupItem(
            e.key,
            Row(children: [
              Icon(_sortField == e.key ? (_sortAsc ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded) : Icons.sort_rounded, size: 16, color: _sortField == e.key ? cs.primary : cs.onSurfaceVariant),
              const SizedBox(width: 8),
              Text(e.value, style: TextStyle(fontWeight: _sortField == e.key ? FontWeight.w700 : FontWeight.w500)),
            ]),
          ),
      ],
      child: FilterChipShell(icon: _sortAsc ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded, label: 'Ordenar'),
    );
  }

  Widget _printButton(List<CuentaPorPagar> filtered) => Tooltip(
        message: 'Imprimir / Exportar',
        child: IconButton(onPressed: filtered.isEmpty ? null : () => _showPrintSheet(filtered), icon: const Icon(Icons.print_rounded)),
      );

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final filtered = _filtered;
    final isDesktop = MediaQuery.of(context).size.width >= 760;
    final page = PagerBar.clampPage(_page, filtered.length, _pageSize);
    final pageItems = filtered.skip(page * _pageSize).take(_pageSize).toList();

    return Scaffold(
      appBar: AppBar(
        title: const Text('Cuentas por Pagar'),
        actions: [
          appBarAction(
            context,
            icon: Icons.savings_outlined,
            label: 'Pago adelantado',
            tooltip: 'Adelantarle a un proveedor que aún no tiene factura (queda como saldo a favor)',
            onPressed: () async {
              if (await startCppAdvancePayment(context) && mounted) {
                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Anticipo registrado. Queda como saldo a favor del proveedor.')));
                _load();
              }
            },
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1650),
                child: Column(children: [
                  Expanded(
                child: SelectionArea(
                child: RefreshIndicator(
              onRefresh: _load,
              child: CustomScrollView(
                slivers: [
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                      child: Column(children: [
                        if (isDesktop) ...[
                        Row(children: [
                          _SummaryCard(label: 'Por pagar', amount: _totalPorPagar, color: cs.primary, selected: _filter == 'pendiente', onTap: () => _setFilter('pendiente')),
                          const SizedBox(width: 12),
                          _SummaryCard(label: 'Vencido', amount: _totalVencido, color: const Color(0xFFD32F2F), selected: _filter == 'vencido', onTap: () => _setFilter('vencido')),
                          const SizedBox(width: 12),
                          _SummaryCard(label: 'Pagado', amount: _totalPagado, color: const Color(0xFF388E3C), selected: _filter == 'pagado', onTap: () => _setFilter('pagado')),
                          const SizedBox(width: 12),
                          if (_totalAFavor > 0) ...[
                            _SummaryCard(label: 'Con saldo a favor', amount: _totalAFavor, color: const Color(0xFF00897B), selected: false, onTap: _mostrarSaldoAFavor),
                            const SizedBox(width: 12),
                          ],
                          _SummaryCard(label: 'Proveedores con deuda', amount: _proveedoresConDeuda.toDouble(), color: const Color(0xFF6C4FC7), isCount: true, selected: false, onTap: () => _setFilter('pendiente')),
                        ]),
                        const SizedBox(height: 12),
                        // búsqueda, fechas, estado, proveedor, ordenar e imprimir: todo en una sola franja
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                          decoration: BoxDecoration(color: cs.surfaceContainerLow, borderRadius: BorderRadius.circular(16)),
                          // todo a la vista: si no cabe en una línea, baja a la siguiente (antes se desplazaba de lado y escondía Ordenar e Imprimir)
                          // Ordenar e Imprimir quedan fijos a la derecha, fuera de lo que baja de línea
                          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                           Expanded(
                            child: Wrap(
                            crossAxisAlignment: WrapCrossAlignment.center,
                            runSpacing: 8,
                            children: [
                              SizedBox(width: 280, child: SearchFieldBox(controller: _searchCtrl, hintText: 'Buscar proveedor o factura...')),
                              if (_allSupplierNames.isNotEmpty) ...[
                                const SizedBox(width: 8),
                                FilterIconMenuButton<String>(
                                  icon: Icons.storefront_outlined,
                                  tooltip: 'Elegir proveedor',
                                  selected: _supplierFilter,
                                  items: [
                                    const DropdownMenuItem<String?>(value: null, child: Text('Todos los proveedores', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600))),
                                    for (final n in _allSupplierNames) DropdownMenuItem<String?>(value: n, child: Text(n, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600))),
                                  ],
                                  onChanged: (v) => setState(() {
                                    _supplierFilter = v;
                                    _page = 0;
                                  }),
                                ),
                              ],
                              const SizedBox(width: 8),
                              DateRangeFilterButton(
                                from: _fromDate,
                                to: _toDate,
                                onChanged: (f, t) => setState(() {
                                  _fromDate = f;
                                  _toDate = t;
                                  _page = 0;
                                }),
                              ),
                              const SizedBox(width: 10),
                              _FilterChipP(label: 'Por Pagar', value: 'pendiente', current: _filter, color: const Color(0xFFF57C00), onTap: _setFilter),
                              const SizedBox(width: 8),
                              _FilterChipP(label: 'Vencido', value: 'vencido', current: _filter, color: const Color(0xFFD32F2F), onTap: _setFilter),
                              const SizedBox(width: 8),
                              _FilterChipP(label: 'Pagado', value: 'pagado', current: _filter, color: const Color(0xFF388E3C), onTap: _setFilter),
                              const SizedBox(width: 8),
                              _FilterChipP(label: 'Todos', value: 'todos', current: _filter, onTap: _setFilter),
                            ],
                           ),
                           ),
                           const SizedBox(width: 10),
                           _sortButton(),
                           const SizedBox(width: 8),
                           _printButton(filtered),
                          ]),
                        ),
                        const SizedBox(height: 8),
                        if (filtered.isNotEmpty) _CuentasPPTableHeader(sortField: _sortField, sortAsc: _sortAsc, onSort: _sortBy),
                        const SizedBox(height: 4),
                        ] else ...[
                        Row(children: [
                          _SummaryCard(label: 'Por pagar', amount: _totalPorPagar, color: cs.primary),
                          const SizedBox(width: 12),
                          _SummaryCard(label: 'Vencido', amount: _totalVencido, color: cs.error),
                          if (_totalAFavor > 0) ...[
                            const SizedBox(width: 12),
                            _SummaryCard(label: 'Con saldo a favor', amount: _totalAFavor, color: const Color(0xFF00897B), onTap: _mostrarSaldoAFavor),
                          ],
                        ]),
                        const SizedBox(height: 12),
                        SearchFieldBox(
                          controller: _searchCtrl,
                          hintText: 'Buscar proveedor o factura...',
                        ),
                        const SizedBox(height: 10),
                        SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(children: [
                            for (final f in ['pendiente', 'vencido', 'pagado', 'todos'])
                              Padding(
                                padding: const EdgeInsets.only(right: 6),
                                child: FilterChip(
                                  label: Text(switch (f) {
                                    'pendiente' => 'Por Pagar',
                                    'vencido' => 'Vencido',
                                    'pagado' => 'Pagado',
                                    _ => 'Todos',
                                  }),
                                  selected: _filter == f,
                                  onSelected: (_) => setState(() {
                                    _filter = f;
                                    _page = 0;
                                  }),
                                  visualDensity: VisualDensity.compact,
                                ),
                              ),
                          ]),
                        ),
                        const SizedBox(height: 8),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            PopupMenuButton<_SortFieldP>(
                              tooltip: 'Ordenar',
                              icon: Icon(_sortAsc ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded),
                              onSelected: (f) => setState(() {
                                _page = 0;
                                if (_sortField == f) { _sortAsc = !_sortAsc; } else { _sortField = f; _sortAsc = true; }
                              }),
                              itemBuilder: (_) => [
                                for (final e in const {_SortFieldP.proveedor: 'Proveedor', _SortFieldP.emision: 'Emisión', _SortFieldP.vencimiento: 'Vencimiento', _SortFieldP.total: 'Total', _SortFieldP.saldo: 'Saldo'}.entries)
                                  CheckedPopupMenuItem(value: e.key, checked: _sortField == e.key, child: Text('${e.value}${_sortField == e.key ? (_sortAsc ? '  ↑' : '  ↓') : ''}')),
                              ],
                            ),
                            Tooltip(
                              message: 'Imprimir / Exportar',
                              child: IconButton(
                                onPressed: filtered.isEmpty ? null : () => _showPrintSheet(filtered),
                                icon: const Icon(Icons.print_rounded),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        ],
                      ]),
                    ),
                  ),
                  filtered.isEmpty
                      ? SliverFillRemaining(
                          child: Center(
                            child: Text('Sin cuentas por pagar', style: TextStyle(color: cs.onSurfaceVariant)),
                          ),
                        )
                      : SliverList(
                          delegate: SliverChildBuilderDelegate(
                            (ctx, i) => Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                              child: isDesktop
                                  ? _CuentaRow(cuenta: pageItems[i], onRefresh: _load)
                                  : _CuentaCardMobile(cuenta: pageItems[i], onRefresh: _load),
                            ),
                            childCount: pageItems.length,
                          ),
                        ),
                ],
              ),
            ),
                ),
                  ),
                  if (filtered.isNotEmpty)
                    isDesktop
                        // en escritorio los totales van alineados bajo cada columna de la tabla,
                        // en la misma franja que la paginación (a la derecha)
                        ? _PPTotalsAndPagerDesktop(
                            total: filtered.length,
                            pageSize: _pageSize,
                            page: page,
                            totalAmount: filtered.fold<double>(0, (s, c) => s + c.totalAmount),
                            paidAmount: filtered.fold<double>(0, (s, c) => s + c.paidAmount),
                            balance: filtered.fold<double>(0, (s, c) => s + c.balance),
                            onPageSizeChanged: (v) => setState(() {
                              _pageSize = v;
                              _page = 0;
                            }),
                            onPageChanged: (pg) => setState(() => _page = pg),
                          )
                        : Container(
                            width: double.infinity,
                            decoration: BoxDecoration(color: cs.surface, border: Border(top: BorderSide(color: cs.outlineVariant))),
                            padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
                            child: Column(mainAxisSize: MainAxisSize.min, children: [
                              _CuentasPPTotalsRow(
                                compact: true,
                                totalAmount: filtered.fold<double>(0, (s, c) => s + c.totalAmount),
                                paidAmount: filtered.fold<double>(0, (s, c) => s + c.paidAmount),
                                balance: filtered.fold<double>(0, (s, c) => s + c.balance),
                              ),
                              const SizedBox(height: 6),
                              PagerBar(
                                total: filtered.length,
                                pageSize: _pageSize,
                                page: page,
                                itemsLabel: 'Cuentas',
                                sizes: const [5, 10, 20, 50],
                                onPageSizeChanged: (v) => setState(() {
                                  _pageSize = v;
                                  _page = 0;
                                }),
                                onPageChanged: (pg) => setState(() => _page = pg),
                              ),
                            ]),
                          ),
                ]),
              ),
            ),
    );
  }
}

class _SummaryCard extends StatelessWidget {
  final String label;
  final double amount;
  final Color color;
  final bool isCount;
  final bool selected;
  final VoidCallback? onTap;
  const _SummaryCard({required this.label, required this.amount, required this.color, this.isCount = false, this.selected = false, this.onTap});

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final textColor = isDark ? Colors.white : color;
    final valueText = isCount ? amount.toInt().toString() : '\$${_currFmtP.format(amount)}';
    return Expanded(
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(16),
          child: Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: isDark ? color.withAlpha(40) : color.withAlpha(20),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: selected ? color : color.withAlpha(isDark ? 100 : 60), width: selected ? 2 : 1),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(label, style: TextStyle(color: textColor, fontSize: 12, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 4),
                  Text(valueText, style: TextStyle(color: textColor, fontSize: 18, fontWeight: FontWeight.w800)),
                ]),
                if (onTap != null) Icon(Icons.chevron_right_rounded, color: textColor.withAlpha(150), size: 20),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Filtro de estado con el color del estado que representa (verde pagado, rojo vencido, naranja pendiente).
class _FilterChipP extends StatelessWidget {
  const _FilterChipP({required this.label, required this.value, required this.current, required this.onTap, this.color});
  final String label;
  final String value;
  final String current;
  final ValueChanged<String> onTap;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final selected = current == value;
    final cs = Theme.of(context).colorScheme;
    final bg = color?.withAlpha(35) ?? cs.primaryContainer;
    final fg = color ?? cs.onPrimaryContainer;
    return GestureDetector(
      onTap: () => onTap(value),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
        decoration: BoxDecoration(color: selected ? bg : cs.surfaceContainerHighest, borderRadius: BorderRadius.circular(20)),
        child: Text(label, style: TextStyle(color: selected ? fg : cs.onSurfaceVariant, fontWeight: FontWeight.w600, fontSize: 13)),
      ),
    );
  }
}

class _CuentasPPTableHeader extends StatelessWidget {
  const _CuentasPPTableHeader({required this.sortField, required this.sortAsc, required this.onSort});
  final _SortFieldP sortField;
  final bool sortAsc;
  final void Function(_SortFieldP) onSort;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final style = TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800, color: cs.onSurface);
    Widget cell(int flex, String text, {TextAlign align = TextAlign.left, _SortFieldP? field}) {
      if (field == null) {
        return Expanded(flex: flex, child: Padding(padding: const EdgeInsets.only(right: 20), child: Text(text, style: style, textAlign: align, maxLines: 1, softWrap: false, overflow: TextOverflow.visible)));
      }
      final active = sortField == field;
      return Expanded(
        flex: flex,
        child: Padding(
          padding: const EdgeInsets.only(right: 12),
          child: InkWell(
            borderRadius: BorderRadius.circular(6),
            onTap: () => onSort(field),
            child: Row(
              mainAxisAlignment: align == TextAlign.center ? MainAxisAlignment.center : (align == TextAlign.right ? MainAxisAlignment.end : MainAxisAlignment.start),
              children: [
                Flexible(child: FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text(text, style: style, maxLines: 1, softWrap: false))),
                const SizedBox(width: 3),
                Icon(active ? (sortAsc ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded) : Icons.unfold_more_rounded, size: 16, color: active ? cs.primary : cs.onSurfaceVariant.withAlpha(110)),
              ],
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(color: cs.surfaceContainerHighest.withAlpha(120), borderRadius: BorderRadius.circular(10)),
      child: Row(
        children: [
          cell(_kColFlexP[0], 'Proveedor', field: _SortFieldP.proveedor),
          cell(_kColFlexP[1], 'N° Factura', field: _SortFieldP.factura),
          cell(_kColFlexP[2], 'Total', field: _SortFieldP.total),
          cell(_kColFlexP[3], 'Pagado', field: _SortFieldP.pagado),
          cell(_kColFlexP[4], 'Saldo', field: _SortFieldP.saldo),
          cell(_kColFlexP[5], 'Emisión', field: _SortFieldP.emision),
          cell(_kColFlexP[6], 'Vencimiento', field: _SortFieldP.vencimiento),
          cell(_kColFlexP[7], 'Vence en', field: _SortFieldP.vencimiento),
          cell(_kColFlexP[8], 'Acciones', align: TextAlign.right),
        ],
      ),
    );
  }
}

class _CuentasPPTotalsRow extends StatelessWidget {
  const _CuentasPPTotalsRow({
    required this.totalAmount,
    required this.paidAmount,
    required this.balance,
    this.compact = false,
  });
  final double totalAmount;
  final double paidAmount;
  final double balance;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final labelStyle = TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: cs.onSurfaceVariant);
    final valueStyle = TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800, color: cs.onSurface);

    if (compact) {
      // Igual que en Cuentas por Cobrar: una línea discreta, sin caja de
      // color (el paginador, debajo, es lo que más llama la atención aquí).
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 4),
        child: Wrap(
          spacing: 18,
          runSpacing: 6,
          children: [
            Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Text('Total', style: labelStyle),
              Text('\$${_currFmtP.format(totalAmount)}', style: valueStyle),
            ]),
            Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Text('Pagado', style: labelStyle),
              Text('\$${_currFmtP.format(paidAmount)}', style: valueStyle),
            ]),
            Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Text('Saldo', style: labelStyle),
              Text('\$${_currFmtP.format(balance)}', style: valueStyle.copyWith(color: cs.error)),
            ]),
          ],
        ),
      );
    }

    Widget cell(int flex, Widget child) =>
        Expanded(flex: flex, child: Padding(padding: const EdgeInsets.only(right: 20), child: child));
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: cs.primaryContainer.withAlpha(70),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: cs.primary.withAlpha(60)),
      ),
      child: Row(
        children: [
          cell(_kColFlexP[0], Text('Total de esta selección', style: labelStyle)),
          cell(_kColFlexP[1], const SizedBox.shrink()),
          cell(_kColFlexP[2], FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text('\$${_currFmtP.format(totalAmount)}', style: valueStyle, maxLines: 1))),
          cell(_kColFlexP[3], FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text('\$${_currFmtP.format(paidAmount)}', style: valueStyle, maxLines: 1))),
          cell(_kColFlexP[4], FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text('\$${_currFmtP.format(balance)}', style: valueStyle.copyWith(color: cs.error), maxLines: 1))),
          cell(_kColFlexP[5], const SizedBox.shrink()),
          cell(_kColFlexP[6], const SizedBox.shrink()),
          cell(_kColFlexP[7], const SizedBox.shrink()),
          cell(_kColFlexP[8], const SizedBox.shrink()),
        ],
      ),
    );
  }
}

/// Franja única de escritorio que fusiona los totales de la selección con
/// el paginador: "Total"/"Pagado"/"Saldo" quedan exactamente debajo de su
/// encabezado en la tabla (misma grilla _kColFlexP, sin caja de color) y
/// la paginación queda a la derecha, igual que en Cuentas por Cobrar.
class _PPTotalsAndPagerDesktop extends StatelessWidget {
  const _PPTotalsAndPagerDesktop({
    required this.totalAmount,
    required this.paidAmount,
    required this.balance,
    required this.total,
    required this.pageSize,
    required this.page,
    required this.onPageSizeChanged,
    required this.onPageChanged,
  });
  final double totalAmount;
  final double paidAmount;
  final double balance;
  final int total;
  final int pageSize;
  final int page;
  final ValueChanged<int> onPageSizeChanged;
  final ValueChanged<int> onPageChanged;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final valueStyle = TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800, color: cs.onSurface);
    final textStyle = TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant);
    final totalPages = PagerBar.totalPagesFor(total, pageSize);
    final p = PagerBar.clampPage(page, total, pageSize);
    final start = total == 0 ? 0 : p * pageSize + 1;
    final end = ((p + 1) * pageSize).clamp(0, total);

    Widget cell(int flex, Widget child) =>
        Expanded(flex: flex, child: Padding(padding: const EdgeInsets.only(right: 20), child: child));

    Widget roundArrow(IconData icon, VoidCallback? onTap) => InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(17),
          child: Container(
            width: 32,
            height: 32,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: cs.surface,
              border: Border.all(color: cs.outlineVariant),
            ),
            child: Icon(icon, size: 18, color: onTap == null ? cs.onSurfaceVariant.withAlpha(90) : cs.primary),
          ),
        );

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: cs.surface,
        border: Border(top: BorderSide(color: cs.outlineVariant.withAlpha(120))),
      ),
      child: Row(
        children: [
          cell(_kColFlexP[0], const SizedBox.shrink()),
          cell(_kColFlexP[1], const SizedBox.shrink()),
          cell(_kColFlexP[2], FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text('\$${_currFmtP.format(totalAmount)}', style: valueStyle))),
          cell(_kColFlexP[3], FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text('\$${_currFmtP.format(paidAmount)}', style: valueStyle))),
          cell(_kColFlexP[4], FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text('\$${_currFmtP.format(balance)}', style: valueStyle.copyWith(color: cs.error)))),
          Expanded(
            flex: _kColFlexP[5] + _kColFlexP[6] + _kColFlexP[7] + _kColFlexP[8],
            child: Align(
              alignment: Alignment.centerRight,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  roundArrow(Icons.chevron_left_rounded, p > 0 ? () => onPageChanged(p - 1) : null),
                  const SizedBox(width: 12),
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('Página ${p + 1} de $totalPages', style: textStyle.copyWith(fontWeight: FontWeight.w700, color: cs.onSurface)),
                      const SizedBox(height: 2),
                      InkWell(
                        onTap: () => _showPPPageSizeSheet(context, pageSize, onPageSizeChanged),
                        borderRadius: BorderRadius.circular(20),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          child: Row(mainAxisSize: MainAxisSize.min, children: [
                            Text('$start–$end de $total · Ver $pageSize', style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
                            const SizedBox(width: 2),
                            Icon(Icons.keyboard_arrow_down_rounded, size: 14, color: cs.onSurfaceVariant),
                          ]),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(width: 12),
                  roundArrow(Icons.chevron_right_rounded, p < totalPages - 1 ? () => onPageChanged(p + 1) : null),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

void _showPPPageSizeSheet(BuildContext context, int current, ValueChanged<int> onChanged) {
  showModalBottomSheet(
    context: context,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
    builder: (ctx) => Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 28),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Cuentas por página', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
          const SizedBox(height: 12),
          for (final n in const [5, 10, 20, 50])
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text('$n'),
              trailing: current == n ? Icon(Icons.check_circle_rounded, color: Theme.of(ctx).colorScheme.primary) : null,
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

/// Tarjeta apilada para pantallas angostas (móvil): la tabla de columnas
/// fijas no cabe en un teléfono, así que aquí cada dato va en su propia
/// línea con etiqueta y valor.
class _CuentaCardMobile extends StatelessWidget {
  const _CuentaCardMobile({required this.cuenta, required this.onRefresh});
  final CuentaPorPagar cuenta;
  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) {
    final c = cuenta;
    final cs = Theme.of(context).colorScheme;
    final labelStyle = TextStyle(fontSize: 10.5, color: cs.onSurfaceVariant, fontWeight: FontWeight.w600);
    const valueStyle = TextStyle(fontSize: 13, fontWeight: FontWeight.w700);

    Widget field(String label, String value, {Color? color}) => SizedBox(
          width: 108,
          child: Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: labelStyle),
                Text(value, style: valueStyle.copyWith(color: color), overflow: TextOverflow.ellipsis),
              ],
            ),
          ),
        );

    final helper = _CuentaRow(cuenta: cuenta, onRefresh: onRefresh);

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: Theme.of(context).cardColor,
        borderRadius: BorderRadius.circular(12),
        border: Border(left: BorderSide(color: c.statusColor, width: 4)),
        boxShadow: [BoxShadow(color: Colors.black.withAlpha(10), blurRadius: 2, offset: const Offset(0, 1))],
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Text(c.supplierName ?? 'Sin proveedor',
                      style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14, height: 1.25)),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: c.statusColor.withAlpha(30),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: c.statusColor.withAlpha(130)),
                  ),
                  child: Text(
                      c.isPaid ? c.statusLabel : '${c.statusLabel} · \$${_currFmtP.format(c.balance)}',
                      style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: c.statusColor)),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              children: [
                field('N° Factura', c.invoiceNumber != null && c.invoiceNumber!.isNotEmpty ? c.invoiceNumber! : '—'),
                field('Total', '\$${_currFmtP.format(c.totalAmount)}'),
                field('Pagado', '\$${_currFmtP.format(c.paidAmount)}'),
                field('Saldo', '\$${_currFmtP.format(c.balance)}', color: c.isPaid ? Colors.grey : c.statusColor),
                field('Emisión', _dateFmtP.format(c.issueDate)),
                field('Vencimiento', c.sinVencimiento ? 'Sin vencimiento' : _dateFmtP.format(c.dueDate!), color: c.statusColor),
                field(
                    'Días',
                    c.isPaid ? '—' : c.daysText,
                    color: c.statusColor),
              ],
            ),
            const Divider(height: 1),
            const SizedBox(height: 6),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                if (c.abonos.isNotEmpty)
                  TextButton.icon(
                    onPressed: () => helper._showAbonosSheet(context),
                    icon: const Icon(Icons.list_alt_rounded, size: 16),
                    label: const Text('Pagos', style: TextStyle(fontSize: 12)),
                  ),
                if (c.purchaseId != null && c.purchaseId!.isNotEmpty && !c.purchaseId!.startsWith('gasto-'))
                  helper._rowIcon(context, Icons.receipt_long_outlined, 'Ver comprobante',
                      () => helper._verComprobante(context)),
                if (!c.isPaid) ...[
                  helper._rowIcon(context, Icons.calendar_month_outlined, 'Extender días',
                      () => helper._showExtendDialog(context)),
                  helper._rowIcon(context, Icons.payments_outlined, 'Abonar', () => helper._showAbonoDialog(context)),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _CuentaRow extends StatelessWidget {
  final CuentaPorPagar cuenta;
  final VoidCallback onRefresh;
  const _CuentaRow({required this.cuenta, required this.onRefresh});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final c = cuenta;
    // Estilo invertido: el dato ahora se ve pequeño y discreto (como se
    // veía antes el título de la columna), a pedido del usuario.
    final valueStyle = TextStyle(
      fontSize: 11,
      fontWeight: FontWeight.w600,
      letterSpacing: .2,
      color: cs.onSurfaceVariant,
    );

    // facturas en pesos: debajo de cada monto en dólares va el monto en pesos (a la tasa en que se cargó o abonó)
    String? pesos(double? v) => v == null ? null : 'COP ${_currFmtP.format(v)}';
    Widget valueCell(int flex, String text, {Color? color, String? sub}) => Expanded(
          flex: flex,
          child: Padding(
            padding: const EdgeInsets.only(right: 20),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                Text(text, style: valueStyle.copyWith(color: color), maxLines: 1),
                if (sub != null) Text(sub, style: valueStyle.copyWith(color: color, fontSize: 9.5, fontWeight: FontWeight.w500), maxLines: 1),
              ]),
            ),
          ),
        );

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: Theme.of(context).cardColor,
        borderRadius: BorderRadius.circular(10),
        border: Border(left: BorderSide(color: c.statusColor, width: 4)),
        boxShadow: [BoxShadow(color: Colors.black.withAlpha(10), blurRadius: 2, offset: const Offset(0, 1))],
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              flex: _kColFlexP[0],
              child: Padding(
                padding: const EdgeInsets.only(right: 20),
                child: Tooltip(
                  message: c.supplierName ?? 'Sin proveedor',
                  child: Text(c.supplierName ?? 'Sin proveedor',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
                ),
              ),
            ),
            Expanded(
              flex: _kColFlexP[1],
              child: Padding(
                padding: const EdgeInsets.only(right: 20),
                child: Text(
                    c.invoiceNumber != null && c.invoiceNumber!.isNotEmpty ? c.invoiceNumber! : '—',
                    style: valueStyle),
              ),
            ),
            valueCell(_kColFlexP[2], '\$${_currFmtP.format(c.totalAmount)}', sub: pesos(c.copTotal)),
            c.abonos.isNotEmpty
                ? Expanded(
                    flex: _kColFlexP[3],
                    child: GestureDetector(
                      onTap: () => _showAbonosSheet(context),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                            Text('\$${_currFmtP.format(c.paidAmount)}', style: valueStyle, overflow: TextOverflow.ellipsis),
                            if (c.copPaid != null) Text(pesos(c.copPaid)!, style: valueStyle.copyWith(fontSize: 9.5, fontWeight: FontWeight.w500), overflow: TextOverflow.ellipsis),
                          ])),
                          Icon(Icons.info_outline_rounded, size: 13, color: cs.primary),
                        ],
                      ),
                    ),
                  )
                : valueCell(_kColFlexP[3], '\$${_currFmtP.format(c.paidAmount)}', sub: pesos(c.copPaid)),
            valueCell(_kColFlexP[4], '\$${_currFmtP.format(c.balance)}',
                color: c.isPaid ? Colors.grey : c.statusColor, sub: pesos(c.copBalance)),
            valueCell(_kColFlexP[5], _dateFmtP.format(c.issueDate)),
            valueCell(_kColFlexP[6], c.sinVencimiento ? '—' : _dateFmtP.format(c.dueDate!), color: c.statusColor),
            valueCell(
                _kColFlexP[7],
                c.isPaid
                    ? 'Pagado'
                    : c.isOverdue
                        ? c.daysText
                        : c.daysText,
                color: c.isPaid ? Colors.green : c.statusColor),
            Expanded(
              flex: _kColFlexP[8],
              child: c.isPaid
                  ? Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        _rowIcon(context, Icons.print_outlined, 'Imprimir detalle (factura, abonos y pagos a gastos)', () => printCppDetail(context, c)),
                        if (c.purchaseId != null && c.purchaseId!.isNotEmpty && !c.purchaseId!.startsWith('gasto-'))
                          _rowIcon(context, Icons.receipt_long_outlined, 'Ver comprobante',
                              () => _verComprobante(context)),
                      ],
                    )
                  : Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        _rowIcon(context, Icons.print_outlined, 'Imprimir detalle (factura, abonos y pagos a gastos)', () => printCppDetail(context, c)),
                        if (c.purchaseId != null && c.purchaseId!.isNotEmpty && !c.purchaseId!.startsWith('gasto-'))
                          _rowIcon(context, Icons.receipt_long_outlined, 'Ver comprobante',
                              () => _verComprobante(context)),
                        _rowIcon(context, Icons.calendar_month_outlined, 'Extender días',
                            () => _showExtendDialog(context)),
                        _rowIcon(context, Icons.payments_outlined, 'Abonar', () => _showAbonoDialog(context)),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _rowIcon(BuildContext context, IconData icon, String tooltip, VoidCallback onTap, {Color? color}) {
    return IconButton(
      icon: Icon(icon, size: 18, color: color ?? Theme.of(context).colorScheme.primary),
      tooltip: tooltip,
      onPressed: onTap,
      visualDensity: VisualDensity.compact,
      padding: const EdgeInsets.all(6),
      constraints: const BoxConstraints(),
    );
  }

  /// Todos los pagos de la factura con su detalle: de qué cuenta salió el dinero, el monto en su moneda y la tasa, quién lo registró,
  /// la nota y los comprobantes. Desde aquí también se edita el detalle o se anula un abono.
  void _showAbonosSheet(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final future = cuenta.id == null ? Future.value(<Map<String, dynamic>>[]) : SupabaseService.getCppAbonoDetails(cuenta.id!).catchError((_) => <Map<String, dynamic>>[]);
    String moneyOf(double v, String cur) => cur == 'VES' ? 'Bs ${_currFmtP.format(v)}' : (cur == 'COP' ? 'COP ${_currFmtP.format(v)}' : '\$${_currFmtP.format(v)}');
    void viewImage(BuildContext ctx, String url) => showDialog(
          context: ctx,
          builder: (dctx) => Dialog(
            child: Stack(children: [
              InteractiveViewer(child: Image.network(url)),
              Positioned(top: 4, right: 4, child: IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(dctx))),
            ]),
          ),
        );
    showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        insetPadding: const EdgeInsets.all(16),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 860, maxHeight: 720),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(
                  child: Text('Pagos a ${cuenta.supplierName ?? ''}', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
                ),
                IconButton(tooltip: 'Imprimir detalle', icon: const Icon(Icons.print_outlined), onPressed: () => printCppDetail(context, cuenta)),
                IconButton(tooltip: 'Cerrar', icon: const Icon(Icons.close), onPressed: () => Navigator.pop(ctx)),
              ]),
              Text(
                '${cuenta.invoiceNumber != null && cuenta.invoiceNumber!.isNotEmpty ? 'Factura ${cuenta.invoiceNumber} · ' : ''}Total \$${_currFmtP.format(cuenta.totalAmount)} · Abonado \$${_currFmtP.format(cuenta.paidAmount)} · ${cuenta.balance < -0.005 ? 'Saldo a favor' : 'Saldo'} \$${_currFmtP.format(cuenta.balance.abs())}',
                style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
              ),
              const SizedBox(height: 10),
              Flexible(
                child: FutureBuilder<List<Map<String, dynamic>>>(
                  future: future,
                  builder: (fctx, snap) {
                    final det = {for (final d in (snap.data ?? const <Map<String, dynamic>>[])) (d['id'] as num).toInt(): d};
                    final loading = snap.connectionState != ConnectionState.done;
                    return ListView(shrinkWrap: true, children: [
                      if (loading) const Padding(padding: EdgeInsets.only(bottom: 8), child: LinearProgressIndicator(minHeight: 2)),
                      for (final a in cuenta.abonos)
                        Builder(builder: (_) {
                          final d = a.id == null ? null : det[a.id];
                          final cur = (d?['currency'] as String?) ?? 'USD';
                          final native = (d?['amount_native'] as num?)?.toDouble();
                          final rate = (d?['rate'] as num?)?.toDouble();
                          var source = (d?['source'] as String?) ?? '';
                          final fromCredit = source.startsWith('Saldo a favor');
                          if (fromCredit) source = 'Saldo a favor del proveedor (no sale dinero de Bancos ni de Caja)';
                          final by = (d?['by'] as String?) ?? '';
                          final expense = (d?['expense'] as String?) ?? '';
                          final imgs = <String>[
                            for (final u in ((d?['receipts'] as List?) ?? const [])) '$u',
                            if (a.receiptUrl != null && a.receiptUrl!.isNotEmpty) a.receiptUrl!,
                          ].where((u) => u.startsWith('http')).toSet().toList();
                          return Container(
                            margin: const EdgeInsets.only(bottom: 10),
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(color: cs.surfaceContainerHighest.withAlpha(90), borderRadius: BorderRadius.circular(12), border: Border.all(color: cs.outlineVariant)),
                            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                // el texto va en un Wrap (en vez de forzarlo todo en una sola línea): si el
                                // modal queda angosto, el monto/fecha/etiqueta pasan a la línea de abajo en
                                // vez de empujar los botones de editar/eliminar fuera del modal.
                                Expanded(
                                  child: Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 8, runSpacing: 4, children: [
                                    Text(_dateFmtP.format(a.paymentDate), style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant, fontWeight: FontWeight.w600)),
                                    Text('\$${_currFmtP.format(a.amount)}', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
                                    if (expense.isNotEmpty)
                                      Container(padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1.5), decoration: BoxDecoration(color: cs.primaryContainer, borderRadius: BorderRadius.circular(7)), child: Text('Pago de $expense', style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800))),
                                  ]),
                                ),
                                if (a.id != null)
                                  IconButton(
                                    tooltip: 'Editar el detalle',
                                    visualDensity: VisualDensity.compact,
                                    icon: Icon(Icons.edit_outlined, size: 18, color: cs.primary),
                                    onPressed: () {
                                      Navigator.pop(ctx);
                                      _editAbonoNote(context, a);
                                    },
                                  ),
                                IconButton(
                                  tooltip: 'Anular este abono',
                                  visualDensity: VisualDensity.compact,
                                  icon: Icon(Icons.delete_outline_rounded, size: 18, color: cs.error),
                                  onPressed: () {
                                    Navigator.pop(ctx);
                                    _deleteAbono(context, a);
                                  },
                                ),
                              ]),
                              const SizedBox(height: 6),
                              if (source.isNotEmpty) _abonoLine(cs, 'Sale de', source),
                              if (!fromCredit && cur != 'USD' && native != null)
                                _abonoLine(cs, 'Monto pagado', '${moneyOf(native, cur)}${rate != null && rate > 0 ? ' · tasa ${_currFmtP.format(rate)}' : ''}'),
                              if (by.isNotEmpty) _abonoLine(cs, 'Registrado por', by),
                              if ((a.notes ?? '').isNotEmpty) _abonoLine(cs, 'Detalle', a.notes!),
                              if (imgs.isNotEmpty) ...[
                                const SizedBox(height: 8),
                                Wrap(spacing: 8, runSpacing: 8, children: [
                                  for (final u in imgs)
                                    InkWell(
                                      onTap: () => viewImage(ctx, u),
                                      child: Container(
                                        width: 64,
                                        height: 64,
                                        decoration: BoxDecoration(borderRadius: BorderRadius.circular(8), border: Border.all(color: cs.outlineVariant)),
                                        clipBehavior: Clip.antiAlias,
                                        child: Image.network(u, fit: BoxFit.cover, errorBuilder: (_, __, ___) => const Icon(Icons.receipt_long_outlined)),
                                      ),
                                    ),
                                ]),
                              ],
                            ]),
                          );
                        }),
                      if (cuenta.abonos.isEmpty) const Padding(padding: EdgeInsets.all(12), child: Text('Todavía no hay pagos en esta factura.')),
                    ]);
                  },
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _abonoLine(ColorScheme cs, String label, String value) => Padding(
        padding: const EdgeInsets.only(bottom: 3),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(width: 108, child: Text(label, style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant))),
          Expanded(child: Text(value, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, height: 1.25))),
        ]),
      );

  /// Cambia el detalle (la nota) de un abono. Solo el texto: el monto, la fecha y los saldos no se tocan.
  Future<void> _editAbonoNote(BuildContext context, CppAbono a) async {
    final ctrl = TextEditingController(text: a.notes ?? '');
    final ok = await showDialog<bool>(
      context: context,
      builder: (dctx) => AlertDialog(
        title: const Text('Detalle del abono'),
        content: SizedBox(
          width: 460,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${_dateFmtP.format(a.paymentDate)} · \$${_currFmtP.format(a.amount)}', style: const TextStyle(fontWeight: FontWeight.w700)),
            const SizedBox(height: 12),
            TextField(
              controller: ctrl,
              autofocus: true,
              maxLines: 3,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(labelText: 'Detalle', border: OutlineInputBorder()),
            ),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dctx, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(dctx, true), child: const Text('Guardar')),
        ],
      ),
    );
    if (ok != true || a.id == null) return;
    try {
      await SupabaseService.editCppAbonoNote(a.id!, ctrl.text.trim());
      onRefresh();
    } catch (e) {
      if (context.mounted) NotificationHelper.showError(context, message: '${e is Exception ? e.toString().replaceFirst('Exception: ', '') : e}');
    }
  }

  Future<void> _verComprobante(BuildContext context) async {
    if (cuenta.purchaseId == null || cuenta.purchaseId!.isEmpty) return;
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => const Center(child: CircularProgressIndicator()),
    );
    try {
      // factura de una importación: todavía no hay entrada de inventario (entra al recibirla), así que el comprobante es el de la importación
      if (cuenta.purchaseId!.startsWith('imp-')) {
        final impId = int.tryParse(cuenta.purchaseId!.substring(4));
        final d = impId == null ? null : await SupabaseService.getImport(impId);
        if (!context.mounted) return;
        Navigator.pop(context);
        if (d == null) {
          NotificationHelper.showError(context, message: 'No se encontró la importación de esta factura');
          return;
        }
        await Printing.layoutPdf(onLayout: (_) => ImportExportService.detailPdf(d), name: 'Importación N°$impId');
        return;
      }
      final items = await SupabaseService.getStockMovementsByPurchaseId(
          cuenta.purchaseId!);
      if (!context.mounted) return;
      Navigator.pop(context);
      if (items.isEmpty) {
        NotificationHelper.showError(context,
            message: 'No se encontró el comprobante de esta compra');
        return;
      }
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => PurchaseInvoiceScreen(items: items),
        ),
      );
    } catch (_) {
      if (!context.mounted) return;
      Navigator.pop(context);
      NotificationHelper.showError(context,
          message: 'Error al cargar el comprobante');
    }
  }

  Future<void> _showAbonoDialog(BuildContext context) async {
    // de dónde puede salir el dinero: Caja (efectivo) o una cuenta de Bancos, con lo disponible de cada una
    List<_PaySrc> sources;
    try {
      final r = await Future.wait([SupabaseService.getPaymentSetup(), SupabaseService.getCambioAvailable()]);
      final setup = r[0] as PaymentSetup;
      final av = r[1] as List<({String kind, int? accountId, String currency, double available})>;
      double availOf(String kind, int? id, String cur) => av.where((x) => x.kind == kind && x.accountId == id && x.currency == cur).firstOrNull?.available ?? 0;
      final isImport = (cuenta.purchaseId ?? '').startsWith('imp-');
      sources = [
        if (!isImport) ...[
          _PaySrc('caja', null, 'USD', 'Caja (efectivo) · Dólares', availOf('caja', null, 'USD')),
          _PaySrc('caja', null, 'COP', 'Caja (efectivo) · Pesos', availOf('caja', null, 'COP')),
        ],
        for (final m in setup.methods)
          // desactivar una cuenta solo la oculta a vendedores y clientes: para pagar se ve toda cuenta activa, marcada «seguir cobrando» o con saldo
          if (m.base != 'efectivo')
            for (final acc in m.accounts)
              for (final cur in m.currencies)
                if ((m.active && acc.active) || acc.keepRegistrable || availOf('bank', acc.id, cur) > 0.004)
                  _PaySrc('bank', acc.id, cur, '${m.label} · ${acc.label}', availOf('bank', acc.id, cur)),
      ];
    } catch (e) {
      if (context.mounted) NotificationHelper.showError(context, message: 'No se pudieron cargar las cuentas: $e');
      return;
    }
    if (!context.mounted) return;
    final amountCtrl = TextEditingController();
    final rateCtrl = TextEditingController();
    final copRateCtrl = TextEditingController(text: cuenta.copRate == null ? '' : cuenta.copRate!.toStringAsFixed(2).replaceAll('.', ','));
    final notesCtrl = TextEditingController();
    final balance = cuenta.balance;
    String? receiptUrl;
    _PaySrc? src;

    double num_(String t) => double.tryParse(t.replaceAll(',', '.')) ?? 0.0;
    String money(double v, String cur) => cur == 'VES' ? 'Bs ${_currFmtP.format(v)}' : (cur == 'COP' ? 'COP \$${_currFmtP.format(v)}' : '\$${_currFmtP.format(v)}');

    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setState) {
        final cs = Theme.of(ctx).colorScheme;
        final entered = num_(amountCtrl.text);
        final rate = num_(rateCtrl.text);
        // lo que este pago cubre de la deuda, en dólares
        final usd = src == null ? 0.0 : (src!.currency == 'USD' ? entered : (rate > 0 ? entered / rate : 0.0));
        final remaining = balance - usd;
        // pagar de más está permitido: lo que sobra queda como saldo a favor del proveedor
        final isExcess = usd > balance + 0.005;
        final alreadyCredit = balance < -0.005;
        final noFunds = src != null && entered > src!.available + 0.005;
        final needsRate = src != null && src!.currency != 'USD';
        // factura en pesos que se paga en dólares: se escribe la tasa de pesos de este pago para descontar también los pesos
        final copInvoice = cuenta.copRate != null && src != null && src!.currency == 'USD';
        final copRateEntered = num_(copRateCtrl.text);
        final canPay = src != null && entered > 0 && !noFunds && (!needsRate || rate > 0);
        return AlertDialog(
          title: const Text('Registrar Pago'),
          content: SizedBox(
            width: (MediaQuery.of(context).size.width - 96).clamp(300.0, 780.0),
            child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                decoration: BoxDecoration(
                  color: cs.secondaryContainer.withAlpha(80),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: cs.secondary),
                ),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(remaining < -0.005 ? 'Saldo a favor del proveedor' : 'Saldo pendiente', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: cs.secondary)),
                  const SizedBox(height: 2),
                  Text('\$${_currFmtP.format(remaining.abs())}', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: cs.secondary)),
                  if (isExcess && !alreadyCredit)
                    Padding(padding: const EdgeInsets.only(top: 2), child: Text('Este pago pasa de lo que se debe: la diferencia queda a favor del proveedor.', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant))),
                ]),
              ),
              const SizedBox(height: 14),
              DropdownButtonFormField<_PaySrc>(
                initialValue: src,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Sale de'),
                items: [
                  for (final x in sources)
                    DropdownMenuItem(
                      value: x,
                      child: Row(children: [
                        Expanded(child: Text(x.label, overflow: TextOverflow.ellipsis)),
                        const SizedBox(width: 10),
                        // lo que hay disponible en esa cuenta, en su moneda
                        Text(money(x.available, x.currency), style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: x.available > 0.004 ? cs.primary : cs.onSurfaceVariant)),
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                          decoration: BoxDecoration(color: cs.surfaceContainerHighest, borderRadius: BorderRadius.circular(6)),
                          child: Text(x.currency == 'VES' ? 'Bs' : x.currency, style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800)),
                        ),
                      ]),
                    ),
                ],
                onChanged: (v) => setState(() => src = v),
              ),
              if (src != null)
                Padding(
                  padding: const EdgeInsets.only(top: 6, left: 2),
                  child: Text('Disponible: ${money(src!.available, src!.currency)}', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: noFunds ? cs.error : cs.onSurfaceVariant)),
                ),
              const SizedBox(height: 12),
              TextField(
                controller: amountCtrl,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                autofocus: true,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  labelText: 'Monto a pagar',
                  suffixText: src == null ? null : (src!.currency == 'VES' ? 'Bs' : src!.currency),
                  errorText: noFunds ? 'Supera lo disponible en esa cuenta' : null,
                ),
              ),
              if (needsRate) ...[
                const SizedBox(height: 12),
                TextField(
                  controller: rateCtrl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(labelText: src!.currency == 'VES' ? 'Tasa (Bs por \$1)' : 'Tasa (pesos por \$1)'),
                ),
                if (usd > 0) Padding(padding: const EdgeInsets.only(top: 6, left: 2), child: Text('Equivale a \$${_currFmtP.format(usd)}', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant))),
              ],
              if (copInvoice) ...[
                const SizedBox(height: 12),
                TextField(
                  controller: copRateCtrl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(labelText: 'Tasa en pesos de este pago (pesos por \$1)', helperText: 'Con esta tasa también se descuentan los pesos de la deuda'),
                ),
                if (entered > 0 && copRateEntered > 0)
                  Padding(padding: const EdgeInsets.only(top: 6, left: 2), child: Text('Descuenta COP \$${_currFmtP.format(entered * copRateEntered)} de la deuda en pesos', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: cs.primary))),
              ],
              const SizedBox(height: 12),
              TextField(controller: notesCtrl, decoration: const InputDecoration(labelText: 'Nota (opcional)')),
              ReceiptPickerWidget(
                currentUrl: receiptUrl,
                onUploaded: (url) => setState(() => receiptUrl = url),
                onRemoved: () => setState(() => receiptUrl = null),
              ),
            ])),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
            ElevatedButton(onPressed: canPay ? () => Navigator.pop(ctx, true) : null, child: const Text('Registrar')),
          ],
        );
      }),
    );
    if (result == true && cuenta.id != null && src != null) {
      final amount = num_(amountCtrl.text);
      if (amount <= 0) return;
      try {
        await SupabaseService.payCpp(
          cuentaId: cuenta.id!,
          kind: src!.kind,
          accountId: src!.accountId,
          currency: src!.currency,
          amount: amount,
          rate: src!.currency == 'USD' ? (cuenta.copRate != null && num_(copRateCtrl.text) > 0 ? num_(copRateCtrl.text) : null) : num_(rateCtrl.text),
          note: notesCtrl.text.trim().isEmpty ? null : notesCtrl.text.trim(),
          receiptUrl: receiptUrl,
        );
        onRefresh();
      } catch (e) {
        if (context.mounted) NotificationHelper.showError(context, message: '${e is Exception ? e.toString().replaceFirst('Exception: ', '') : e}');
      }
    }
  }

  Future<void> _showExtendDialog(BuildContext context) async {
    final ctrl = TextEditingController(text: '15');
    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Extender Plazo'),
        content: TextField(
          controller: ctrl,
          keyboardType: TextInputType.number,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Dias adicionales', suffixText: 'dias'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Extender')),
        ],
      ),
    );
    if (result == true && cuenta.id != null) {
      final days = int.tryParse(ctrl.text) ?? 0;
      if (days > 0) { await SupabaseService.extendCppDays(cuenta.id!, days); onRefresh(); }
    }
  }

  Future<void> _deleteAbono(BuildContext context, CppAbono abono) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Eliminar abono'),
        content: Text(
            '¿Eliminar el abono de \$${abono.amount.toStringAsFixed(2)}? Esta acción no se puede deshacer.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancelar')),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
              foregroundColor: Theme.of(ctx).colorScheme.onError,
            ),
            child: const Text('Eliminar'),
          ),
        ],
      ),
    );
    if (confirm == true && abono.id != null && cuenta.id != null) {
      await SupabaseService.deleteCppAbono(abono.id!, cuenta.id!);
      onRefresh();
    }
  }
}


/// De dónde sale el dinero de un pago: Caja en una moneda o una cuenta de Bancos.
class _PaySrc {
  final String kind; // caja | bank
  final int? accountId;
  final String currency;
  final String label;
  final double available;
  const _PaySrc(this.kind, this.accountId, this.currency, this.label, this.available);
}
