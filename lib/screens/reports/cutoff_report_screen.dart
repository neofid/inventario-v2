import 'package:inventario/utils/pdf_doc.dart';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:provider/provider.dart';
import '../../providers/inventory_provider.dart';
import '../../services/accounting_service.dart';
import '../../services/supabase_service.dart';

final _n2 = NumberFormat('#,##0.00', 'es');
final _day = DateFormat('dd/MM/yyyy');

/// Fotografía de los saldos a una fecha: lo que se entrega al contador en el cierre de cada mes.
class CutoffData {
  final DateTime at;
  final List<Map<String, dynamic>> inventory; // sku, name, marca, qty, cost, value
  final List<Map<String, dynamic>> cxc; // sale, client, seller, type, issued, total, paid, balance, transit
  final List<Map<String, dynamic>> cxp; // invoice, supplier, issued, due, total, paid, balance
  final Map<String, double> cash; // moneda -> saldo
  final List<Map<String, dynamic>> banks; // account, balance, usd, pending
  final List<Map<String, dynamic>> transit; // seller, status, usd, count
  final List<Map<String, dynamic>> inventoryTransit; // sku, name, marca, qty, cost, value — importaciones en pre-factura
  CutoffData(this.at, this.inventory, this.cxc, this.cxp, this.cash, this.banks, this.transit, [this.inventoryTransit = const []]);

  double get inventoryTotal => inventory.fold(0.0, (a, r) => a + (r['value'] as double));
  double get inventoryTransitTotal => inventoryTransit.fold(0.0, (a, r) => a + (r['value'] as double));
  double get cxcTotal => cxc.fold(0.0, (a, r) => a + (r['balance'] as double));
  double get cxcContado => cxc.where((r) => r['type'] == 'contado').fold(0.0, (a, r) => a + (r['balance'] as double));
  double get cxpTotal => cxp.fold(0.0, (a, r) => a + (r['balance'] as double));
  double get banksUsd => banks.fold(0.0, (a, r) => a + (r['usd'] as double));
  double get transitTotal => transit.fold(0.0, (a, r) => a + (r['usd'] as double));

  Map<String, dynamic> totals() => {
        'inventario': inventoryTotal,
        'inventario_transito': inventoryTransitTotal,
        'cxc': cxcTotal,
        'cxc_contado': cxcContado,
        'cxp': cxpTotal,
        'caja_usd': cash['USD'] ?? 0,
        'caja_cop': cash['COP'] ?? 0,
        'bancos_usd': banksUsd,
        'en_transito': transitTotal,
      };

  factory CutoffData.fromJson(Map<String, dynamic> j) {
    List<Map<String, dynamic>> l(dynamic v) => [for (final x in (v as List? ?? const [])) Map<String, dynamic>.from(x as Map)];
    return CutoffData(
      DateTime.parse('${j['at']}'),
      l(j['inventory']),
      l(j['cxc']),
      l(j['cxp']),
      {for (final e in ((j['cash'] as Map?) ?? const {}).entries) '${e.key}': (e.value as num).toDouble()},
      l(j['banks']),
      l(j['transit']),
      l(j['inventory_transit']),
    );
  }

  Map<String, dynamic> toJson() => {
        'at': at.toIso8601String(),
        'inventory': inventory,
        'cxc': cxc,
        'cxp': cxp,
        'cash': cash,
        'banks': banks,
        'transit': transit,
        'inventory_transit': inventoryTransit,
      };
}

/// "bs" junta Bancamiga y Provincial en una sola cuenta interna; aquí se muestran por separado. Las demás
/// quedan con un nombre simple en vez de la clave interna.
const _bankLabelOverrides = {'zelle': 'Zelle', 'bancolombia': 'Bancolombia', 'banco_usd': 'Bancamiga USD', 'binance_pay': 'Binance'};

Future<CutoffData> loadCutoffData(InventoryProvider inv) async {
  if (inv.products.isEmpty) await inv.loadProducts();
  final (cxc, cxp, cash, banks, detalle, pagos, transito) = await (
    SupabaseService.getCuentasPorCobrar(),
    SupabaseService.getCuentasPorPagar(),
    SupabaseService.getPettyCashBalances(),
    SupabaseService.getBankBalances().catchError((_) => <String, ({double balance, double usd, double disponible, double disponibleUsd, double pending})>{}),
    SupabaseService.getBankBalancesByAccount().catchError((_) => <Map<String, dynamic>>[]),
    SupabaseService.getRoleCobranzas().catchError((_) => []),
    SupabaseService.getInventarioEnTransito().catchError((_) => <Map<String, dynamic>>[]),
  ).wait;
  final marcaById = {for (final p in inv.products) p.id: p.marca};
  final transitByCuenta = <int, double>{};
  final transitBySeller = <String, ({double usd, int n})>{};
  for (final p in pagos) {
    if (p.status != 'en_transito' && p.status != 'por_confirmar') continue;
    transitByCuenta[p.cuentaId] = (transitByCuenta[p.cuentaId] ?? 0) + p.amountUsd;
    final k = '${p.sellerName ?? 'Sin vendedor'}|${p.status}';
    final cur = transitBySeller[k] ?? (usd: 0.0, n: 0);
    transitBySeller[k] = (usd: cur.usd + p.amountUsd, n: cur.n + 1);
  }
  return CutoffData(
    DateTime.now(),
    [
      for (final p in inv.products)
        if (p.active && p.quantity != 0)
          {'sku': p.sku, 'name': p.name, 'marca': p.marca, 'qty': p.quantity, 'cost': p.averageCost, 'value': p.averageCost * p.quantity},
    ]..sort((a, b) => (b['value'] as double).compareTo(a['value'] as double)),
    [
      for (final c in cxc)
        if (!c.isPaid || (transitByCuenta[c.id] ?? 0) > 0.004)
          {
            'sale': c.saleNumber,
            'client': c.clientName ?? 'Sin cliente',
            'seller': c.sellerName ?? '',
            'type': c.paymentType,
            'issued': c.issueDate.toIso8601String(),
            'total': c.totalAmount,
            'paid': c.paidAmount,
            'balance': c.balance,
            'transit': transitByCuenta[c.id] ?? 0.0,
          },
    ],
    [
      for (final c in cxp)
        if (!c.isPaid)
          {
            'invoice': c.invoiceNumber ?? '',
            'supplier': c.supplierName ?? 'Sin proveedor',
            'issued': c.issueDate.toIso8601String(),
            'due': c.dueDate?.toIso8601String(),
            'total': c.totalAmount,
            'paid': c.paidAmount,
            'balance': c.balance,
          },
    ],
    cash,
    [
      for (final e in banks.entries)
        if (e.key != 'bs')
          {
            // Binance Pay: el saldo real disponible ya le resta lo "recibido" que salió de verdad aunque no
            // esté confirmado (p. ej. un pago enviado sin asignar todavía); en las demás cuentas es lo mismo
            // que el confirmado, porque normalmente no tienen egresos pendientes de ese tipo.
            'account': _bankLabelOverrides[e.key] ?? e.key,
            'balance': e.key == 'binance_pay' ? e.value.disponible : e.value.balance,
            'usd': e.key == 'binance_pay' ? e.value.disponibleUsd : e.value.usd,
            'pending': e.value.pending,
          },
      for (final r in detalle)
        if (r['account'] == 'bs')
          {
            'account': '${r['label']}',
            'balance': (r['balance'] as num).toDouble(),
            'usd': (r['balance_usd'] as num).toDouble(),
            'pending': (r['pending_usd'] as num).toDouble(),
          },
    ],
    [for (final e in transitBySeller.entries) {'seller': e.key.split('|').first, 'status': e.key.split('|').last, 'usd': e.value.usd, 'count': e.value.n}],
    [
      for (final r in transito)
        if (r['status'] == 'prefactura')
          {
            'sku': '${r['sku'] ?? ''}',
            'name': '${r['product_name'] ?? ''}',
            'marca': marcaById[(r['product_id'] as num?)?.toInt()] ?? '',
            'qty': ((r['quantity'] as num?) ?? 0).toInt(),
            'cost': ((r['landed_unit_cost'] as num?) ?? (r['unit_cost'] as num?) ?? 0).toDouble(),
            'value': ((r['quantity'] as num?) ?? 0).toDouble() * ((r['landed_unit_cost'] as num?) ?? (r['unit_cost'] as num?) ?? 0).toDouble(),
          },
    ]..sort((a, b) => (b['value'] as double).compareTo(a['value'] as double)),
  );
}

class CutoffReportScreen extends StatefulWidget {
  /// Dentro de Contabilidad (pestaña Cierre del mes): sin barra propia; los botones van en el cuerpo.
  final bool embedded;
  /// Se llama después de cerrar un mes (para refrescar la lista de meses).
  final VoidCallback? onClosed;
  /// Si se indica, muestra ese cierre ya guardado (solo lectura, tal como quedó).
  final int? snapshotId;
  final String? snapshotLabel;
  const CutoffReportScreen({super.key, this.embedded = false, this.onClosed, this.snapshotId, this.snapshotLabel});

  @override
  State<CutoffReportScreen> createState() => _CutoffReportScreenState();
}

class _CutoffReportScreenState extends State<CutoffReportScreen> {
  CutoffData? _data;
  bool _loading = true;
  String? _error;
  List<Map<String, dynamic>> _saved = [];
  String _tab = 'resumen';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      CutoffData d;
      if (widget.snapshotId != null) {
        final snap = await SupabaseService.getCierreData(widget.snapshotId!);
        if (snap == null) throw 'No se encontró el cierre';
        d = CutoffData.fromJson(Map<String, dynamic>.from(snap['data'] as Map));
      } else {
        d = await loadCutoffData(Provider.of<InventoryProvider>(context, listen: false));
      }
      List<Map<String, dynamic>> saved = [];
      try {
        saved = await SupabaseService.getCierres();
      } catch (_) {}
      if (mounted) {
        setState(() {
          _data = d;
          _saved = saved;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = '$e';
          _loading = false;
        });
      }
    }
  }

  /// Cierra el mes: guarda una copia de los saldos al corte y, si se elige, bloquea el mes en Contabilidad.
  Future<void> _save() async {
    final d = _data;
    if (d == null) return;
    final now = d.at;
    var month = DateTime(now.year, now.month, 1);
    var lock = true;
    final ctrl = TextEditingController(text: _monthName(month));
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: const Text('Cerrar mes'),
          content: SizedBox(
            width: 440,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Se guarda una copia de los saldos que ves ahora (inventario, por cobrar, por pagar, caja y bancos) para consultarla después.'),
              const SizedBox(height: 12),
              DropdownButtonFormField<DateTime>(
                initialValue: month,
                decoration: const InputDecoration(labelText: 'Mes que se cierra', border: OutlineInputBorder(), isDense: true),
                items: [
                  for (var i = 0; i < 4; i++)
                    DropdownMenuItem(value: DateTime(now.year, now.month - i, 1), child: Text(_monthName(DateTime(now.year, now.month - i, 1)))),
                ],
                onChanged: (v) => setD(() {
                  month = v ?? month;
                  ctrl.text = _monthName(month);
                }),
              ),
              const SizedBox(height: 10),
              TextField(controller: ctrl, decoration: const InputDecoration(labelText: 'Nombre del cierre', border: OutlineInputBorder(), isDense: true)),
              const SizedBox(height: 6),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                value: lock,
                onChanged: (v) => setD(() => lock = v ?? true),
                title: const Text('Bloquear el mes en Contabilidad'),
                subtitle: const Text('Ya no admite asientos manuales con fecha de ese mes. Se puede reabrir en la pestaña Meses.'),
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Cerrar mes')),
          ],
        ),
      ),
    );
    if (ok != true) return;
    try {
      await SupabaseService.saveCierre(ctrl.text.trim(), d.at, d.totals(), d.toJson(), year: month.year, month: month.month);
      if (lock) await AccountingService.setPeriod(month.year, month.month, true);
      await _load();
      widget.onClosed?.call();
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('${_monthName(month)} cerrado${lock ? ' y bloqueado' : ''}')));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('No se pudo cerrar el mes: ${AccountingService.errorText(e)}')));
    }
  }

  double _prev(String key) => ((_saved.first['totals'] as Map?)?[key] as num?)?.toDouble() ?? 0;

  /// Variación contra el último cierre guardado (vacío si no hay cierre previo o se está viendo un cierre).
  String _vs(double now, String key) {
    if (widget.snapshotId != null || _saved.isEmpty) return '';
    final prev = _prev(key);
    final diff = now - prev;
    final change = diff.abs() < 0.005 ? 'sin cambio' : '${diff > 0 ? '▲' : '▼'} \$${_n2.format(diff.abs())}';
    return '\nInicial \$${_n2.format(prev)} (cierre ${_saved.first['label']}) · $change';
  }

  static const _meses = ['enero', 'febrero', 'marzo', 'abril', 'mayo', 'junio', 'julio', 'agosto', 'septiembre', 'octubre', 'noviembre', 'diciembre'];
  String _monthName(DateTime m) => '${_meses[m.month - 1][0].toUpperCase()}${_meses[m.month - 1].substring(1)} ${m.year}';

  Future<void> _pdf() async {
    final d = _data;
    if (d == null) return;
    final bytes = await buildCutoffPdf(d);
    await Printing.layoutPdf(onLayout: (_) async => bytes, name: 'cierre-${DateFormat('yyyy-MM-dd').format(d.at)}.pdf');
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final d = _data;
    final readOnly = widget.snapshotId != null;
    final actions = <Widget>[
      if (!readOnly) IconButton(tooltip: 'Actualizar', onPressed: _loading ? null : _load, icon: const Icon(Icons.refresh_rounded)),
      TextButton.icon(onPressed: d == null ? null : _pdf, icon: const Icon(Icons.picture_as_pdf_outlined), label: const Text('PDF')),
      if (!readOnly) Padding(
        padding: const EdgeInsets.only(right: 8),
        child: FilledButton.icon(onPressed: d == null ? null : _save, icon: const Icon(Icons.lock_outline_rounded, size: 18), label: const Text('Cerrar mes')),
      ),
    ];
    final body = _buildBody(cs, d);
    if (widget.embedded) {
      return Column(children: [
        Padding(padding: const EdgeInsets.fromLTRB(16, 8, 8, 0), child: Row(mainAxisAlignment: MainAxisAlignment.end, children: actions)),
        Expanded(child: body),
      ]);
    }
    return Scaffold(appBar: AppBar(title: Text(widget.snapshotLabel == null ? 'Saldos al corte' : 'Cierre de ${widget.snapshotLabel}'), actions: actions), body: body);
  }

  Widget _buildBody(ColorScheme cs, CutoffData? d) {
    return _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null || d == null
              ? Center(child: Text(_error ?? 'Sin datos'))
              : Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 1300),
                    child: ListView(padding: const EdgeInsets.all(16), children: [
                      if (widget.snapshotId != null)
                        Container(
                          width: double.infinity,
                          margin: const EdgeInsets.only(bottom: 8),
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(color: cs.surfaceContainerHighest.withAlpha(140), borderRadius: BorderRadius.circular(10)),
                          child: Row(children: [
                            const Icon(Icons.lock_rounded, size: 18),
                            const SizedBox(width: 8),
                            Expanded(child: Text('Cierre guardado: los saldos son los de ese momento y no se pueden modificar. El mes siguiente parte de estos saldos.', style: TextStyle(fontSize: 12.5, color: cs.onSurface))),
                          ]),
                        )
                      else if (_saved.isNotEmpty)
                        Container(
                          width: double.infinity,
                          margin: const EdgeInsets.only(bottom: 8),
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(color: cs.primaryContainer.withAlpha(90), borderRadius: BorderRadius.circular(10)),
                          child: Text(
                              'Saldos de apertura: cierre de ${_saved.first['label']} · inventario \$${_n2.format(_prev('inventario'))} · por cobrar \$${_n2.format(_prev('cxc'))} · por pagar \$${_n2.format(_prev('cxp'))}. En cada recuadro se ve el saldo inicial del cierre y cuánto cambió desde entonces.',
                              style: const TextStyle(fontSize: 12.5)),
                        ),
                      Text('Saldos al ${DateFormat('dd/MM/yyyy HH:mm').format(d.at)}', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
                      const SizedBox(height: 10),
                      Wrap(spacing: 10, runSpacing: 10, children: [
                        _tile(cs, 'Inventario valorado', '\$${_n2.format(d.inventoryTotal)}', '${d.inventory.length} productos con existencia${_vs(d.inventoryTotal, 'inventario')}'),
                        _tile(cs, 'Inventario en tránsito', '\$${_n2.format(d.inventoryTransitTotal)}', '${d.inventoryTransit.length} líneas en pre-factura${_vs(d.inventoryTransitTotal, 'inventario_transito')}'),
                        _tile(cs, 'Cuentas por cobrar', '\$${_n2.format(d.cxcTotal)}', '${d.cxc.length} facturas · contado \$${_n2.format(d.cxcContado)}${_vs(d.cxcTotal, 'cxc')}'),
                        _tile(cs, 'Cuentas por pagar', '\$${_n2.format(d.cxpTotal)}', '${d.cxp.length} facturas${_vs(d.cxpTotal, 'cxp')}'),
                        _tile(cs, 'Caja', '\$${_n2.format(d.cash['USD'] ?? 0)}', 'COP ${NumberFormat('#,##0', 'es').format(d.cash['COP'] ?? 0)}${_vs(d.cash['USD'] ?? 0, 'caja_usd')}'),
                        _tile(cs, 'Bancos (equiv. USD)', '\$${_n2.format(d.banksUsd)}', '${d.banks.length} cuentas${_vs(d.banksUsd, 'bancos_usd')}'),
                        _tile(cs, 'Dinero en tránsito / por confirmar', '\$${_n2.format(d.transitTotal)}', 'aún sin recibir Cobranza${_vs(d.transitTotal, 'en_transito')}'),
                      ]),
                      const SizedBox(height: 16),
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: SegmentedButton<String>(
                          showSelectedIcon: false,
                          segments: const [
                            ButtonSegment(value: 'resumen', label: Text('Caja y bancos')),
                            ButtonSegment(value: 'inventario', label: Text('Inventario')),
                            ButtonSegment(value: 'inventario_transito', label: Text('Inventario en tránsito')),
                            ButtonSegment(value: 'cxc', label: Text('Por cobrar')),
                            ButtonSegment(value: 'cxp', label: Text('Por pagar')),
                            ButtonSegment(value: 'transito', label: Text('En tránsito')),
                            ButtonSegment(value: 'guardados', label: Text('Cierres anteriores')),
                          ],
                          selected: {_tab},
                          onSelectionChanged: (s) => setState(() => _tab = s.first),
                        ),
                      ),
                      const SizedBox(height: 10),
                      switch (_tab) {
                        'inventario' => _table(cs, ['CÓDIGO', 'PRODUCTO', 'MARCA', 'EXISTENCIA', 'COSTO PROM.', 'VALOR'], [
                            for (final r in d.inventory) [r['sku'], r['name'], r['marca'], '${r['qty']}', _n2.format(r['cost']), _n2.format(r['value'])]
                          ], const [110, 360, 130, 100, 110, 120], footer: ['', '', '', '', 'TOTAL', _n2.format(d.inventoryTotal)]),
                        'inventario_transito' => d.inventoryTransit.isEmpty
                            ? const Padding(padding: EdgeInsets.all(24), child: Text('No hay importaciones en pre-factura en este momento.'))
                            : _table(cs, ['CÓDIGO', 'PRODUCTO', 'MARCA', 'CANTIDAD', 'COSTO', 'VALOR'], [
                                for (final r in d.inventoryTransit) [r['sku'], r['name'], r['marca'], '${r['qty']}', _n2.format(r['cost']), _n2.format(r['value'])]
                              ], const [110, 360, 130, 100, 110, 120], footer: ['', '', '', '', 'TOTAL', _n2.format(d.inventoryTransitTotal)]),
                        'cxc' => _table(cs, ['NOTA', 'CLIENTE', 'VENDEDOR', 'TIPO', 'EMISIÓN', 'TOTAL', 'COBRADO', 'SALDO', 'EN TRÁNSITO'], [
                            for (final r in d.cxc)
                              ['${r['sale'] ?? ''}', r['client'], r['seller'], r['type'] == 'contado' ? 'Contado' : 'Crédito', _day.format(DateTime.parse(r['issued'])), _n2.format(r['total']), _n2.format(r['paid']), _n2.format(r['balance']), _n2.format(r['transit'])]
                          ], const [70, 280, 130, 80, 95, 100, 100, 100, 100], footer: ['', '', '', '', '', '', 'TOTAL', _n2.format(d.cxcTotal), '']),
                        'cxp' => _table(cs, ['FACTURA', 'PROVEEDOR', 'EMISIÓN', 'VENCE', 'TOTAL', 'PAGADO', 'SALDO'], [
                            for (final r in d.cxp)
                              [r['invoice'], r['supplier'], _day.format(DateTime.parse(r['issued'])), (r['due'] == null ? '—' : _day.format(DateTime.parse(r['due']))), _n2.format(r['total']), _n2.format(r['paid']), _n2.format(r['balance'])]
                          ], const [110, 300, 100, 100, 110, 110, 110], footer: ['', '', '', '', '', 'TOTAL', _n2.format(d.cxpTotal)]),
                        'transito' => _table(cs, ['VENDEDOR', 'ESTADO', 'COBROS', 'MONTO USD'], [
                            for (final r in d.transit) [r['seller'], r['status'] == 'en_transito' ? 'Efectivo en tránsito' : 'Por confirmar', '${r['count']}', _n2.format(r['usd'])]
                          ], const [260, 200, 90, 130], footer: ['', '', 'TOTAL', _n2.format(d.transitTotal)]),
                        'guardados' => _saved.isEmpty
                            ? const Padding(padding: EdgeInsets.all(24), child: Text('Todavía no has cerrado ningún mes.'))
                            : Column(children: [
                                for (final s in _saved)
                                  ListTile(
                                    onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => CutoffReportScreen(snapshotId: (s['id'] as num).toInt(), snapshotLabel: '${s['label']}'))),
                                    leading: const Icon(Icons.lock_rounded),
                                    title: Text('${s['label']}'),
                                    subtitle: Text(
                                        'Corte ${_day.format(DateTime.parse('${s['cut_date']}'))} · inventario \$${_n2.format(((s['totals'] as Map?)?['inventario'] as num?) ?? 0)} · por cobrar \$${_n2.format(((s['totals'] as Map?)?['cxc'] as num?) ?? 0)} · por pagar \$${_n2.format(((s['totals'] as Map?)?['cxp'] as num?) ?? 0)}'),
                                    trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                                      Text('${s['created_by_name'] ?? ''}', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                                      const Icon(Icons.chevron_right_rounded),
                                    ]),
                                  ),
                              ]),
                        _ => _table(cs, ['CUENTA', 'SALDO', 'EQUIV. USD', 'SIN CONFIRMAR USD'], [
                            ['Caja USD (efectivo)', _n2.format(d.cash['USD'] ?? 0), _n2.format(d.cash['USD'] ?? 0), ''],
                            ['Caja COP (efectivo)', NumberFormat('#,##0', 'es').format(d.cash['COP'] ?? 0), '', ''],
                            for (final b in d.banks) [b['account'], _n2.format(b['balance']), _n2.format(b['usd']), _n2.format(b['pending'])],
                          ], const [320, 140, 140, 160]),
                      },
                    ]),
                  ),
                );
  }

  Widget _tile(ColorScheme cs, String label, String value, String sub) => Container(
        width: 330,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(color: cs.surfaceContainerHighest.withAlpha(120), borderRadius: BorderRadius.circular(14)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
          const SizedBox(height: 4),
          Text(value, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
          Text(sub, style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
        ]),
      );

  Widget _table(ColorScheme cs, List<String> heads, List<List<dynamic>> rows, List<double> w, {List<String>? footer}) {
    Widget cell(dynamic t, int i, {bool head = false, bool bold = false}) => SizedBox(
          width: w[i],
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Text('$t', maxLines: 2, overflow: TextOverflow.ellipsis, textAlign: i == 0 || (i < 3 && w[i] > 120) ? TextAlign.left : TextAlign.right,
                style: TextStyle(fontSize: head ? 11.5 : 12.5, fontWeight: head || bold ? FontWeight.w800 : FontWeight.w500, color: head ? cs.onSurfaceVariant : null)),
          ),
        );
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Column(children: [
        Container(color: cs.surfaceContainerHighest.withAlpha(140), padding: const EdgeInsets.symmetric(vertical: 10), child: Row(children: [for (var i = 0; i < heads.length; i++) cell(heads[i], i, head: true)])),
        for (final r in rows)
          Container(
            padding: const EdgeInsets.symmetric(vertical: 8),
            decoration: BoxDecoration(border: Border(bottom: BorderSide(color: cs.outlineVariant.withAlpha(120)))),
            child: Row(children: [for (var i = 0; i < r.length; i++) cell(r[i], i)]),
          ),
        if (footer != null)
          Container(padding: const EdgeInsets.symmetric(vertical: 10), child: Row(children: [for (var i = 0; i < footer.length; i++) cell(footer[i], i, bold: true)])),
      ]),
    );
  }
}

/// PDF del cierre para entregar al contador.
Future<Uint8List> buildCutoffPdf(CutoffData d) async {
  final doc = newPdfDoc();
  String money(num v) => _n2.format(v);
  pw.Widget table(List<String> heads, List<List<String>> rows, {List<String>? footer, Map<int, pw.TableColumnWidth>? widths}) => pw.TableHelper.fromTextArray(
        headers: heads,
        data: [...rows, if (footer != null) footer],
        headerStyle: pw.TextStyle(fontSize: 8, fontWeight: pw.FontWeight.bold),
        cellStyle: const pw.TextStyle(fontSize: 8),
        headerDecoration: const pw.BoxDecoration(color: PdfColors.grey200),
        cellAlignments: {for (var i = 0; i < heads.length; i++) i: i < 2 ? pw.Alignment.centerLeft : pw.Alignment.centerRight},
        columnWidths: widths,
        cellPadding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 2),
      );
  pw.Widget title(String t) => pw.Padding(padding: const pw.EdgeInsets.only(top: 12, bottom: 4), child: pw.Text(t, style: pw.TextStyle(fontSize: 13, fontWeight: pw.FontWeight.bold)));
  doc.addPage(pw.MultiPage(
    pageFormat: PdfPageFormat.letter.landscape,
    margin: const pw.EdgeInsets.all(28),
    header: (_) => pw.Text('Diservenca · Saldos al corte al ${DateFormat('dd/MM/yyyy HH:mm').format(d.at)}', style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey700)),
    footer: (c) => pw.Align(alignment: pw.Alignment.centerRight, child: pw.Text('Página ${c.pageNumber} de ${c.pagesCount}', style: const pw.TextStyle(fontSize: 8))),
    build: (_) => [
      pw.Text('Saldos al corte', style: pw.TextStyle(fontSize: 20, fontWeight: pw.FontWeight.bold)),
      title('Resumen'),
      table(['CONCEPTO', 'MONTO'], [
        ['Inventario valorado (costo promedio)', '\$${money(d.inventoryTotal)}'],
        ['Inventario en tránsito (importaciones en pre-factura)', '\$${money(d.inventoryTransitTotal)}'],
        ['Cuentas por cobrar (saldo)', '\$${money(d.cxcTotal)}'],
        ['   de las cuales, ventas de contado sin cobrar', '\$${money(d.cxcContado)}'],
        ['Cuentas por pagar (saldo)', '\$${money(d.cxpTotal)}'],
        ['Caja USD (efectivo)', '\$${money(d.cash['USD'] ?? 0)}'],
        ['Caja COP (efectivo)', 'COP ${NumberFormat('#,##0', 'es').format(d.cash['COP'] ?? 0)}'],
        ['Bancos y plataformas (equiv. USD)', '\$${money(d.banksUsd)}'],
        ['Dinero en tránsito / por confirmar (sin recibir Cobranza)', '\$${money(d.transitTotal)}'],
      ]),
      title('Caja y bancos por cuenta'),
      table(['CUENTA', 'SALDO', 'EQUIV. USD', 'SIN CONFIRMAR USD'], [
        for (final b in d.banks) [b['account'] as String, money(b['balance'] as double), money(b['usd'] as double), money(b['pending'] as double)],
      ]),
      title('Dinero en tránsito y por confirmar, por vendedor'),
      table(['VENDEDOR', 'ESTADO', 'COBROS', 'MONTO USD'], [
        for (final r in d.transit) [r['seller'] as String, r['status'] == 'en_transito' ? 'Efectivo en tránsito' : 'Por confirmar', '${r['count']}', money(r['usd'] as double)],
      ], footer: ['', '', 'TOTAL', money(d.transitTotal)]),
      title('Cuentas por cobrar por factura'),
      table(['NOTA', 'CLIENTE', 'VENDEDOR', 'TIPO', 'EMISIÓN', 'TOTAL', 'COBRADO', 'SALDO'], [
        for (final r in d.cxc)
          ['${r['sale'] ?? ''}', r['client'] as String, r['seller'] as String, r['type'] == 'contado' ? 'Contado' : 'Crédito', _day.format(DateTime.parse(r['issued'] as String)), money(r['total'] as double), money(r['paid'] as double), money(r['balance'] as double)],
      ], footer: ['', '', '', '', '', '', 'TOTAL', money(d.cxcTotal)]),
      title('Cuentas por pagar por factura'),
      table(['FACTURA', 'PROVEEDOR', 'EMISIÓN', 'VENCE', 'TOTAL', 'PAGADO', 'SALDO'], [
        for (final r in d.cxp)
          [r['invoice'] as String, r['supplier'] as String, _day.format(DateTime.parse(r['issued'] as String)), (r['due'] == null ? '—' : _day.format(DateTime.parse(r['due'] as String))), money(r['total'] as double), money(r['paid'] as double), money(r['balance'] as double)],
      ], footer: ['', '', '', '', '', 'TOTAL', money(d.cxpTotal)]),
      title('Inventario valorado'),
      table(['CÓDIGO', 'PRODUCTO', 'MARCA', 'EXISTENCIA', 'COSTO PROM.', 'VALOR'], [
        for (final r in d.inventory) [r['sku'] as String, r['name'] as String, r['marca'] as String, '${r['qty']}', money(r['cost'] as double), money(r['value'] as double)],
      ], footer: ['', '', '', '', 'TOTAL', money(d.inventoryTotal)]),
      if (d.inventoryTransit.isNotEmpty) ...[
        title('Inventario en tránsito (importaciones en pre-factura)'),
        table(['CÓDIGO', 'PRODUCTO', 'MARCA', 'CANTIDAD', 'COSTO', 'VALOR'], [
          for (final r in d.inventoryTransit) [r['sku'] as String, r['name'] as String, r['marca'] as String, '${r['qty']}', money(r['cost'] as double), money(r['value'] as double)],
        ], footer: ['', '', '', '', 'TOTAL', money(d.inventoryTransitTotal)]),
      ],
    ],
  ));
  return doc.save();
}
