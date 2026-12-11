import '../widgets/esc_dialog.dart';
import '../services/role_session.dart';
import '../widgets/collapsible_header.dart';
import 'package:flutter/material.dart';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:image_picker/image_picker.dart';
import '../utils/safe_pick.dart';
import '../widgets/success_check.dart';
import '../utils/rif_search.dart' show textMatches;
import 'caja_mayor_view.dart';
import 'cambios_screen.dart';
import 'package:intl/intl.dart';
import '../models/seller.dart';
import '../models/petty_cash_movement.dart';
import '../services/supabase_service.dart';
import 'fleet_expenses_screen.dart';
import '../utils/amount_to_words.dart';
import '../utils/cash_denominations.dart';
import '../utils/notification_helper.dart';
import '../utils/thousands_formatter.dart';
import '../widgets/bill_breakdown_field.dart';
import '../widgets/cash_delivery.dart';
import '../widgets/flujo_export_sheet.dart';
import '../widgets/pager_bar.dart';
import '../services/catalog_url_web.dart' if (dart.library.io) '../services/catalog_url_stub.dart' as catalog_url;
import 'bank_view.dart';
import 'petty_cash_receipt_screen.dart';
import 'petty_cash_entrega_screen.dart';
import 'ingresos_efectivo_screen.dart';
import '../utils/cuadre_pdf.dart';
import 'cuadres_historial_screen.dart';

final _dateFmt = DateFormat('dd/MM/yyyy');
final _numFmt = NumberFormat('#,##0.00', 'es');
final _intFmt = NumberFormat('#,##0', 'es');

String _fmt(String currency, double amount) {
  final symbol = currency == 'COP' ? 'COP \$' : (currency == 'VES' ? 'Bs ' : '\$');
  return '$symbol${_numFmt.format(amount)}';
}

/// Ancho disponible por debajo del cual dos campos que normalmente van lado a lado
/// (moneda/tasa, entregado/recibido) pasan a apilarse en columna, para que no queden
/// angostos ni truncados. Se mide el ancho REAL que queda adentro del diálogo (con
/// LayoutBuilder), no el de toda la ventana/pantalla: un diálogo de escritorio de
/// 640px sigue siendo angosto para dos campos aunque la ventana del navegador sea
/// enorme, y comparar contra la ventana completa (como se hacía antes) nunca apilaba.
const double _kNarrowFieldBreakpoint = 600;

/// Junta dos campos en una fila cuando hay espacio real para los dos, o los apila en
/// columna cuando no (celular, o un diálogo angosto en escritorio), evitando que cada
/// campo quede demasiado estrecho para escribir cómodamente.
Widget _responsivePair(BuildContext context, Widget a, Widget b, {double gap = 12}) {
  return LayoutBuilder(builder: (context, constraints) {
    final isNarrow = constraints.maxWidth < _kNarrowFieldBreakpoint;
    if (isNarrow) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [a, SizedBox(height: gap), b],
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [Expanded(child: a), SizedBox(width: gap), Expanded(child: b)],
    );
  });
}

class PettyCashScreen extends StatefulWidget {
  /// Abre directamente en la vista de Bancos (submenú Flujo de caja → Bancos).
  final bool initialBank;
  final bool openPorConfirmar; // abre Bancos directo en los cobros por confirmar
  const PettyCashScreen({super.key, this.initialBank = false, this.openPorConfirmar = false});

  @override
  State<PettyCashScreen> createState() => _PettyCashScreenState();
}

enum _SortField { registered, date, amount }

class _PettyCashScreenState extends State<PettyCashScreen> {
  Map<String, double> _balances = {'USD': 0.0, 'COP': 0.0};
  List<PettyCashMovement> _movements = [];
  bool _loading = true;
  late bool _showBank = widget.initialBank;
  bool _showMayor = false; // pestaña Caja mayor

  /// Caja / Bancos: cada vista tiene su propio enlace (#/m/cajachica y #/m/bancos), para que al recargar vuelva a la misma.
  void _selectView(bool bank) {
    setState(() => _showBank = bank);
    catalog_url.setModuleHash(bank ? 'bancos' : 'cajachica');
  }
  String? _filterCurrency;
  String? _filterSeller; // vendedor (o persona que entregó): se elige de los que aparecen en los movimientos
  DateTime? _filterDate;
  final _searchCtrl = TextEditingController();
  String _searchQuery = '';
  _SortField _sortField = _SortField.registered; // lo último que se registró sale arriba, aunque su fecha sea anterior
  bool _sortAscending = false;
  int _page = 0;
  bool _cambioOpen = false; // cambio entre cuentas, dentro de esta misma pantalla
  int _pageSize = 5; // siempre abre en 5; configurable (5, 10, 20, 50)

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
    // los gastos en Bs (retiro desde Caja principal, moneda VES) salen de una cuenta bancaria y
    // viven en bank_movements, no en petty_cash_movements: se combinan aquí para que aparezcan
    // en la misma lista, el mismo filtro y la misma impresión.
    final includeBs = _filterCurrency == null || _filterCurrency == 'VES';
    final includeCash = _filterCurrency == null || _filterCurrency != 'VES';
    final (balances, movements, bsRows) = await (
      SupabaseService.getPettyCashBalances(),
      includeCash ? SupabaseService.getPettyCashMovements(currency: _filterCurrency, date: _filterDate) : Future.value(<PettyCashMovement>[]),
      includeBs ? SupabaseService.getBsGastoMovements(date: _filterDate) : Future.value(<Map<String, dynamic>>[]),
    ).wait;
    if (!mounted) return;
    setState(() {
      _balances = balances;
      _movements = [...movements, for (final r in bsRows) PettyCashMovement.fromBankGastoMap(r)];
      _loading = false;
      _page = 0;
    });
  }

  /// Personas asociadas a un movimiento (vendedor, quien entrega, quien recibe), para filtrar por vendedor.
  /// Se normalizan a una sola clave por persona (sin mayúsculas/espacios) porque el mismo nombre
  /// puede venir escrito con distinta capitalización según el origen del movimiento.
  Set<String> _peopleOf(PettyCashMovement m) => {
        for (final n in [m.sellerName, m.deliveredBySellerName, m.deliveredBy, m.receivedBySellerName, m.receivedBy])
          if ((n ?? '').trim().isNotEmpty) _normalizeName(n!.trim()),
      };

  static String _normalizeName(String n) => n.trim().toUpperCase().replaceAll(RegExp(r'\s+'), ' ');

  bool _personExistsInCatalog(String name, List<Seller> sellers, List<Map<String, dynamic>> people) {
    final k = _normalizeName(name);
    if (sellers.any((s) => _normalizeName(s.name) == k)) return true;
    if (people.any((p) => _normalizeName('${p['name']}') == k)) return true;
    return false;
  }

  /// Guarda en el catálogo (socios/empleados/clientes/otros) un nombre escrito a mano en "Otra persona",
  /// solo si no existe ya (comparando sin mayúsculas), para que la próxima vez se elija de la lista
  /// en vez de volver a escribirlo distinto y generar duplicados.
  Future<void> _autoSaveNewPerson(String name, List<Seller> sellers, List<Map<String, dynamic>> people, {String kind = 'otro'}) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty || _personExistsInCatalog(trimmed, sellers, people)) return;
    try {
      await SupabaseService.saveCashPerson(name: trimmed, kind: kind);
    } catch (_) {}
  }

  /// Chips para elegir si una "Otra persona" nueva se guarda como Cliente u Otro en el catálogo.
  Widget _newPersonKindChips(String kind, ValueChanged<String> onChanged) => Row(children: [
        const Text('Guardar como: ', style: TextStyle(fontSize: 12)),
        const SizedBox(width: 4),
        ChoiceChip(label: const Text('Cliente'), selected: kind == 'cliente', onSelected: (_) => onChanged('cliente')),
        const SizedBox(width: 6),
        ChoiceChip(label: const Text('Otro'), selected: kind == 'otro', onSelected: (_) => onChanged('otro')),
      ]);

  /// Nombre "bonito" para mostrar por cada persona normalizada: el primero que aparezca
  /// que no esté todo en mayúsculas (más legible), o el primero que haya si todos lo están.
  Map<String, String> get _sellerDisplayNames {
    final map = <String, String>{};
    for (final m in _movements) {
      for (final n in [m.sellerName, m.deliveredBySellerName, m.deliveredBy, m.receivedBySellerName, m.receivedBy]) {
        final raw = (n ?? '').trim();
        if (raw.isEmpty) continue;
        final key = _normalizeName(raw);
        final current = map[key];
        if (current == null || (current == current.toUpperCase() && raw != raw.toUpperCase())) {
          map[key] = raw;
        }
      }
    }
    return map;
  }

  List<String> get _sellerOptions {
    final keys = {for (final m in _movements) ..._peopleOf(m)}.toList();
    keys.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return keys;
  }

  /// Lo escrito en el buscador como monto, o null si no parece un número. Acepta 1.974,42 y 1,974.42.
  double? _parseQueryAmount(String q) {
    var t = q.replaceAll(RegExp(r'[\s\$]|usd|cop'), '');
    if (t.isEmpty || !RegExp(r'^[0-9][0-9.,]*$').hasMatch(t)) return null;
    final lastDot = t.lastIndexOf('.'), lastComma = t.lastIndexOf(',');
    if (lastDot >= 0 && lastComma >= 0) {
      t = lastComma > lastDot ? t.replaceAll('.', '').replaceAll(',', '.') : t.replaceAll(',', '');
    } else if (lastComma >= 0) {
      t = t.length - lastComma - 1 == 3 && t.indexOf(',') == lastComma ? t.replaceAll(',', '') : t.replaceAll(',', '.');
    } else if (lastDot >= 0 && t.length - lastDot - 1 == 3 && t.indexOf('.') == lastDot) {
      t = t.replaceAll('.', '');
    }
    return double.tryParse(t);
  }

  List<PettyCashMovement> get _filteredSortedMovements {
    var list = _movements;
    if (_filterSeller != null) list = list.where((m) => _peopleOf(m).contains(_filterSeller)).toList();
    final q = _searchQuery.trim().toLowerCase();
    // monto escrito como número (143, 143,00, 1.974,42, $143.5): coincide con el monto exacto o con parte de él
    final qNum = _parseQueryAmount(q);
    if (q.isNotEmpty) {
      list = list.where((m) {
        if (qNum != null && ((m.amount - qNum).abs() < 0.005 || m.amount.toStringAsFixed(2).replaceAll('.', '').contains(q.replaceAll(RegExp(r'[^0-9]'), '')) && q.replaceAll(RegExp(r'[^0-9]'), '').length >= 2)) return true;
        final fields = [
          _dateFmt.format(m.movementDate),
          m.sellerName ?? '',
          m.deliveredBy ?? '',
          m.deliveredBySellerName ?? '',
          m.receivedBy ?? '',
          m.receivedBySellerName ?? '',
          m.concept ?? '',
          m.amount.toString(),
          m.amount.toStringAsFixed(2),
          m.amount.toStringAsFixed(2).replaceAll('.', ','),
          _intFmt.format(m.amount),
        ].join(' ').toLowerCase();
        return fields.contains(q);
      }).toList();
    }
    final sorted = [...list];
    sorted.sort((a, b) {
      final cmp = _sortField == _SortField.registered
          ? (a.createdAt ?? a.movementDate).compareTo(b.createdAt ?? b.movementDate)
          : _sortField == _SortField.date
              ? a.movementDate.compareTo(b.movementDate)
              : a.amount.compareTo(b.amount);
      return _sortAscending ? cmp : -cmp;
    });
    return sorted;
  }

  void _toggleCurrency(String c) {
    setState(() {
      _filterCurrency = _filterCurrency == c ? null : c;
      _page = 0;
    });
    _load();
  }

  /// Ingreso, Retiro, Cuadre, Cambio, Gastos camión y Recibos. En computador van en una fila; en celular, tres por renglón
  /// para que cada botón tenga ancho suficiente y su texto no se parta letra por letra.
  Widget _actionButtons(BuildContext context, ColorScheme cs, bool narrow) {
    final items = <({IconData icon, Color? color, String label, VoidCallback onTap})>[
      (icon: Icons.add_circle_outline_rounded, color: Colors.green, label: 'Ingreso', onTap: () => _showIngresoDialog(context)),
      (icon: Icons.remove_circle_outline_rounded, color: cs.error, label: 'Retiro', onTap: () => _showRetiroDialog(context)),
      (icon: Icons.fact_check_outlined, color: null, label: 'Cuadre', onTap: () => _showCuadreDialog(context)),
      (icon: Icons.swap_horiz_rounded, color: null, label: 'Traspasos', onTap: () => setState(() => _cambioOpen = true)),
      (icon: Icons.local_shipping_outlined, color: null, label: 'Gastos camión', onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const FleetExpensesScreen()))),
      (icon: Icons.receipt_long_outlined, color: null, label: 'Recibos', onTap: () => showEntregasRecibos(context)),
    ];
    Widget btn(({IconData icon, Color? color, String label, VoidCallback onTap}) it) => OutlinedButton.icon(
          onPressed: it.onTap,
          icon: Icon(it.icon, size: narrow ? 18 : null, color: it.color),
          label: Text(it.label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: narrow ? 12.5 : null)),
          style: OutlinedButton.styleFrom(visualDensity: narrow ? VisualDensity.compact : null, padding: narrow ? const EdgeInsets.symmetric(horizontal: 6, vertical: 8) : null),
        );
    if (!narrow) {
      return Row(children: [
        for (var i = 0; i < items.length; i++) ...[if (i > 0) const SizedBox(width: 8), Expanded(child: btn(items[i]))],
      ]);
    }
    return Column(children: [
      for (var r = 0; r < items.length; r += 3) ...[
        if (r > 0) const SizedBox(height: 8),
        Row(children: [
          for (var i = r; i < r + 3 && i < items.length; i++) ...[if (i > r) const SizedBox(width: 8), Expanded(child: btn(items[i]))],
        ]),
      ],
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final narrow = MediaQuery.of(context).size.width < 700;
    return ValueListenableBuilder<({String label, VoidCallback close})?>(
      valueListenable: BankView.subView,
      builder: (context, sub, _) => _scaffold(
        context,
        narrow,
        _cambioOpen && !_showBank
            ? (
                label: 'Traspaso entre cuentas',
                close: () {
                  setState(() => _cambioOpen = false);
                  _load();
                }
              )
            : sub,
      ),
    );
  }

  Widget _scaffold(BuildContext context, bool narrow, ({String label, VoidCallback close})? sub) {
    final cs = Theme.of(context).colorScheme;
    final inSub = sub != null && (_showBank || _cambioOpen);
    return Scaffold(
      // barra delgada: flecha, pestañas al centro y acciones a la derecha (sin título)
      appBar: AppBar(
        toolbarHeight: 44,
        centerTitle: true,
        // dentro de una subpantalla de Bancos, la flecha vuelve a Bancos y el centro dice dónde estás
        leading: inSub ? IconButton(icon: const Icon(Icons.arrow_back_rounded), tooltip: _showBank ? 'Volver a Bancos' : 'Volver a Caja', onPressed: sub.close) : null,
        title: inSub
            ? Text(sub.label, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700))
            : SegmentedButton<int>(
                showSelectedIcon: false,
                style: SegmentedButton.styleFrom(visualDensity: VisualDensity.compact, padding: const EdgeInsets.symmetric(horizontal: 14)),
                segments: [
                  ButtonSegment(value: 0, label: Text(narrow ? 'Principal' : 'Caja principal')),
                  const ButtonSegment(value: 1, label: Text('Caja mayor')),
                  const ButtonSegment(value: 2, label: Text('Bancos')),
                ],
                selected: {_showMayor ? 1 : (_showBank ? 2 : 0)},
                onSelectionChanged: (s) {
                  final v = s.first;
                  setState(() => _showMayor = v == 1);
                  if (v == 1) {
                    catalog_url.setModuleHash('cajachica');
                  } else {
                    _selectView(v == 2);
                  }
                },
              ),
        actions: [
          IconButton(
            tooltip: 'Imprimir / Exportar',
            icon: const Icon(Icons.print_rounded),
            onPressed: () => showFlujoExport(context, bank: _showBank && !_showMayor, mayor: _showMayor),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: _showMayor
          ? const CajaMayorView()
          : _showBank
          ? BankView(initialSub: widget.openPorConfirmar ? 'porconfirmar' : null)
          : _cambioOpen
          ? const CambiosScreen(embedded: true)
          : _loading
          ? const Center(child: CircularProgressIndicator())
          : Builder(builder: (context) {
              final all = _filteredSortedMovements;
              final page = PagerBar.clampPage(_page, all.length, _pageSize);
              // la paginación queda fija abajo, siempre a la vista aunque la lista sea larga
              return Column(children: [
                Expanded(child: RefreshIndicator(
              onRefresh: _load,
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 1700),
                  child: ListView(
                    physics: const AlwaysScrollableScrollPhysics(), // deslizar hacia abajo siempre refresca
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                    children: [
                      // saldos + Ingreso/Retiro/Cuadre: en celular se recogen con la flecha de abajo
                      CollapsibleHeader(
                        summary: 'Efectivo · \$${(_balances['USD'] ?? 0).toStringAsFixed(2)} · COP ${(_balances['COP'] ?? 0).toStringAsFixed(0)}',
                        child: Column(children: [
                      Row(
                        children: [
                          Expanded(
                              child: _BalanceCard(
                                  currency: 'USD',
                                  amount: _balances['USD'] ?? 0,
                                  color: const Color(0xFF2E7D32), // verde del dólar
                                  selected: _filterCurrency == 'USD',
                                  dimmed: _filterCurrency != null && _filterCurrency != 'USD',
                                  onTap: () => _toggleCurrency('USD'))),
                          const SizedBox(width: 10),
                          Expanded(
                              child: _BalanceCard(
                                  currency: 'COP',
                                  amount: _balances['COP'] ?? 0,
                                  color: const Color(0xFF7E3FA0), // morado del billete de 50.000 pesos
                                  selected: _filterCurrency == 'COP',
                                  dimmed: _filterCurrency != null && _filterCurrency != 'COP',
                                  onTap: () => _toggleCurrency('COP'))),
                        ],
                      ),
                      SizedBox(height: narrow ? 10 : 18),
                      _actionButtons(context, cs, narrow),
                        ]),
                      ),
                      CashTransitStrip(onChanged: _load),
                      SizedBox(height: narrow ? 4 : 20),
                      if (!narrow) ...[
                        Text('Movimientos',
                            style: Theme.of(context)
                                .textTheme
                                .titleMedium
                                ?.copyWith(fontWeight: FontWeight.w700)),
                        const SizedBox(height: 10),
                      ],
                      Wrap(
                        spacing: narrow ? 6 : 8,
                        runSpacing: narrow ? 2 : 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          SizedBox(
                            width: narrow ? double.infinity : 420,
                            child: TextField(
                              controller: _searchCtrl,
                              decoration: InputDecoration(
                                isDense: true,
                                prefixIcon: const Icon(Icons.search_rounded, size: 20),
                                hintText: 'Buscar nombre, concepto o monto',
                                suffixIcon: _searchQuery.isEmpty
                                    ? null
                                    : IconButton(
                                        icon: const Icon(Icons.clear_rounded, size: 18),
                                        onPressed: () {
                                          _searchCtrl.clear();
                                          setState(() {
                                            _searchQuery = '';
                                            _page = 0;
                                          });
                                        },
                                      ),
                              ),
                              onChanged: (v) => setState(() {
                                _searchQuery = v;
                                _page = 0;
                              }),
                            ),
                          ),
                          if (!narrow)
                          DropdownButton<String?>(
                            value: _filterCurrency,
                            isDense: true,
                            underline: const SizedBox.shrink(),
                            hint: const Text('Todas'),
                            items: const [
                              DropdownMenuItem(value: null, child: Text('Todas')),
                              DropdownMenuItem(value: 'USD', child: Text('USD')),
                              DropdownMenuItem(value: 'COP', child: Text('COP')),
                              DropdownMenuItem(value: 'VES', child: Text('Bs')),
                            ],
                            onChanged: (v) {
                              setState(() => _filterCurrency = v);
                              _load();
                            },
                          ),
                          if (_sellerOptions.isNotEmpty)
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 220),
                              child: Autocomplete<String>(
                                displayStringForOption: (n) => _sellerDisplayNames[n] ?? n,
                                optionsBuilder: (v) {
                                  if (v.text.trim().isEmpty) return _sellerOptions;
                                  return _sellerOptions.where((n) => textMatches(_sellerDisplayNames[n] ?? n, v.text));
                                },
                                onSelected: (n) => setState(() {
                                  _filterSeller = n;
                                  _page = 0;
                                }),
                                fieldViewBuilder: (fCtx, ctrl, focusNode, onSubmit) => TextField(
                                  controller: ctrl,
                                  focusNode: focusNode,
                                  decoration: InputDecoration(
                                    isDense: true,
                                    hintText: 'Vendedor',
                                    border: const OutlineInputBorder(),
                                    suffixIcon: ctrl.text.isEmpty
                                        ? null
                                        : IconButton(
                                            icon: const Icon(Icons.clear_rounded, size: 16),
                                            onPressed: () => setState(() {
                                              ctrl.clear();
                                              _filterSeller = null;
                                              _page = 0;
                                            }),
                                          ),
                                  ),
                                ),
                                optionsViewBuilder: (octx, onSelected, options) => Align(
                                  alignment: Alignment.topLeft,
                                  child: Material(
                                    elevation: 4,
                                    borderRadius: BorderRadius.circular(8),
                                    child: ConstrainedBox(
                                      constraints: const BoxConstraints(minWidth: 260, maxWidth: 260, maxHeight: 280),
                                      child: ListView.builder(
                                        padding: EdgeInsets.zero,
                                        shrinkWrap: true,
                                        itemCount: options.length,
                                        itemBuilder: (lctx, i) {
                                          final n = options.elementAt(i);
                                          return InkWell(
                                            onTap: () => onSelected(n),
                                            child: Padding(
                                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                                              child: Text(_sellerDisplayNames[n] ?? n, overflow: TextOverflow.ellipsis),
                                            ),
                                          );
                                        },
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact, padding: const EdgeInsets.symmetric(horizontal: 10)),
                            icon: const Icon(Icons.calendar_today_rounded, size: 15),
                            label: Text(_filterDate == null
                                ? 'Fecha'
                                : _dateFmt.format(_filterDate!)),
                            onPressed: () async {
                              final picked = await showDatePicker(
                                context: context,
                                initialDate: _filterDate ?? DateTime.now(),
                                firstDate: DateTime(2020),
                                lastDate: DateTime.now(),
                              );
                              if (picked != null) {
                                setState(() => _filterDate = picked);
                                _load();
                              }
                            },
                          ),
                          if (_filterDate != null)
                            IconButton(
                              icon: const Icon(Icons.close_rounded, size: 18),
                              tooltip: 'Quitar filtro de fecha',
                              onPressed: () {
                                setState(() => _filterDate = null);
                                _load();
                              },
                            ),
                          DropdownButton<_SortField>(
                            value: _sortField,
                            isDense: true,
                            underline: const SizedBox.shrink(),
                            items: [
                              DropdownMenuItem(value: _SortField.registered, child: Text(narrow ? 'Más reciente' : 'Ordenar: registro reciente')),
                              DropdownMenuItem(value: _SortField.date, child: Text(narrow ? 'Por fecha' : 'Ordenar: fecha del movimiento')),
                              DropdownMenuItem(value: _SortField.amount, child: Text(narrow ? 'Por monto' : 'Ordenar: monto')),
                            ],
                            onChanged: (v) => setState(() {
                              _sortField = v ?? _SortField.registered;
                              _page = 0;
                            }),
                          ),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            tooltip: _sortAscending ? 'Ascendente' : 'Descendente',
                            icon: Icon(_sortAscending
                                ? Icons.arrow_upward_rounded
                                : Icons.arrow_downward_rounded),
                            onPressed: () => setState(() {
                              _sortAscending = !_sortAscending;
                              _page = 0;
                            }),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Builder(builder: (context) {
                        final pageItems = all.skip(page * _pageSize).take(_pageSize).toList();
                        if (all.isEmpty) {
                          return Padding(
                            padding: const EdgeInsets.symmetric(vertical: 40),
                            child: Center(
                              child: Text('Sin movimientos que coincidan',
                                  style: TextStyle(color: cs.onSurfaceVariant)),
                            ),
                          );
                        }
                        return Column(
                          children: [
                            ...pageItems.map((m) => _MovementTile(movement: m)),
                          ],
                        );
                      }),
                    ],
                  ),
                ),
              ),
            )),
                if (all.isNotEmpty)
                  Container(
                    width: double.infinity,
                    decoration: BoxDecoration(color: Theme.of(context).colorScheme.surface, border: Border(top: BorderSide(color: Theme.of(context).colorScheme.outlineVariant))),
                    padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 1700),
                        child: PagerBar(
                          total: all.length,
                          pageSize: _pageSize,
                          page: page,
                          itemsLabel: 'Movimientos',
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
              ]);
            }),
    );
  }

  void _openReceipt(PettyCashMovement movement) {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => PettyCashReceiptScreen(movement: movement)),
    );
  }

  Future<void> _showIngresoDialog(BuildContext context) async {
    final pre = await Future.wait<dynamic>([
      SupabaseService.getSellers(onlyActive: true),
      SupabaseService.getRetiroConcepts(onlyActive: true, kind: 'ingreso').catchError((_) => <Map<String, dynamic>>[]),
      RoleSession.displayName.isNotEmpty ? Future.value(RoleSession.displayName) : SupabaseService.currentUserLabel(),
      SupabaseService.getCashPeople().catchError((_) => <Map<String, dynamic>>[]),
    ]);
    final sellers = pre[0] as List<Seller>;
    var tipos = <String>[for (final c in (pre[1] as List)) (c as Map)['name'] as String];
    final me = pre[2] as String;
    var people = (pre[3] as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    if (!context.mounted) return;
    const porVendedor = '__vendedor__';
    String tipo = porVendedor;
    final amountCtrl = TextEditingController();
    final conceptCtrl = TextEditingController();
    final receivedByCtrl = TextEditingController(text: me);
    final notesCtrl = TextEditingController(); // observación opcional del ingreso
    final rateCtrl = TextEditingController();
    String currency = 'USD';
    int? sellerId; // vendedor asociado (sugerencia + entrega por defecto)
    int? deliveredBySellerId;
    bool useFreeTextDeliverer = sellers.isEmpty;
    bool fromMayor = false; // el dinero sale de la Caja mayor hacia esta caja
    final deliveredByCtrl = TextEditingController();
    String? delivererSel; // selección del catálogo (prefijo s:/e:/c:/o:) cuando no es vendedor
    String delivererNewKind = 'cliente';
    DateTime date = DateTime.now();
    bool loadingSuggestion = false;
    Map<int, int> breakdown = {};
    String? formError;
    bool isSubmitting = false;
    final billsExpansionController = ExpansibleController();
    void collapseBills() {
      if (billsExpansionController.isExpanded) billsExpansionController.collapse();
    }
    final isMobile = MediaQuery.of(context).size.width < 700;
    Uint8List? receiptBytes; // comprobante elegido aquí mismo (opcional): se sube al registrar el ingreso
    String? receiptExt;
    bool pickingReceipt = false;

    Future<void> pickReceipt(StateSetter setD, bool fromCamera) async {
      setD(() => pickingReceipt = true);
      try {
        if (fromCamera) {
          final x = await pickImageSafe(source: ImageSource.camera, imageQuality: 85, maxWidth: 2000);
          if (x != null) {
            final ext = x.name.contains('.') ? x.name.split('.').last.toLowerCase() : 'jpg';
            final bytes = await x.readAsBytes();
            setD(() {
              receiptBytes = bytes;
              receiptExt = ext;
            });
          }
        } else {
          final r = await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: const ['jpg', 'jpeg', 'png', 'webp', 'pdf'], withData: true);
          if (r != null && r.files.isNotEmpty && r.files.first.bytes != null) {
            final f = r.files.first;
            setD(() {
              receiptBytes = f.bytes;
              receiptExt = (f.extension ?? 'jpg').toLowerCase();
            });
          }
        }
      } finally {
        setD(() => pickingReceipt = false);
      }
    }

    Widget buildFields(BuildContext ctx, StateSetter setD) {
      return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SizedBox(height: 8), // aire arriba para que no se corten los rótulos de los campos
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: DropdownButtonFormField<String>(
                        initialValue: currency,
                        isExpanded: true,
                        decoration: const InputDecoration(labelText: 'Moneda'),
                        items: const [
                          DropdownMenuItem(value: 'USD', child: Text('USD')),
                          DropdownMenuItem(value: 'COP', child: Text('COP')),
                        ],
                        onChanged: (v) => setD(() => currency = v ?? 'USD'),
                      ),
                    ),
                    if (currency == 'COP') ...[
                      const SizedBox(width: 12),
                      Expanded(
                        child: TextField(
                          controller: rateCtrl,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          inputFormatters: [ThousandsInputFormatter()],
                          decoration: const InputDecoration(
                            labelText: 'Tasa recibida (COP/USD) *',
                            hintText: 'Ej: 3.100',
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: amountCtrl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  inputFormatters: [ThousandsInputFormatter()],
                  decoration: const InputDecoration(labelText: 'Monto *'),
                  onChanged: (_) => setD(() => formError = null),
                ),
                const SizedBox(height: 12),
                Row(children: [
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      key: ValueKey('tipo-$tipo-$fromMayor'),
                      initialValue: tipo,
                      isExpanded: true,
                      decoration: const InputDecoration(labelText: 'Tipo de ingreso'),
                      items: [
                        const DropdownMenuItem(value: porVendedor, child: Text('Por vendedor')),
                        for (final t in tipos) DropdownMenuItem(value: t, child: Text(t, overflow: TextOverflow.ellipsis)),
                      ],
                      onChanged: fromMayor ? null : (v) => setD(() {
                        tipo = v ?? porVendedor;
                        if (tipo != porVendedor) {
                          sellerId = null;
                          deliveredBySellerId = null;
                        }
                      }),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Configurar tipos de ingreso',
                    icon: const Icon(Icons.tune_rounded),
                    onPressed: () async {
                      await showEscDialog(context: ctx, builder: (_) => const _RetiroConceptsDialog(kind: 'ingreso'));
                      try {
                        final l = [for (final c in await SupabaseService.getRetiroConcepts(onlyActive: true, kind: 'ingreso')) c['name'] as String];
                        setD(() {
                          tipos = l;
                          if (tipo != porVendedor && !l.contains(tipo)) tipo = porVendedor;
                        });
                      } catch (_) {}
                    },
                  ),
                ]),
                const SizedBox(height: 12),
                if (sellers.isNotEmpty && tipo == porVendedor)
                  DropdownButtonFormField<int>(
                    initialValue: sellerId,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Vendedor (opcional, para sugerir monto)'),
                    items: sellers
                        .map((s) => DropdownMenuItem(
                            value: s.id, child: Text(s.name, overflow: TextOverflow.ellipsis)))
                        .toList(),
                    onChanged: (v) async {
                      setD(() {
                        sellerId = v;
                        if (!useFreeTextDeliverer) deliveredBySellerId = v;
                      });
                      if (v != null) {
                        setD(() => loadingSuggestion = true);
                        final suggested =
                            await SupabaseService.getSellerSalesTotalForDate(v, date);
                        setD(() {
                          loadingSuggestion = false;
                          if (suggested > 0) {
                            amountCtrl.text = formatNumberForInput(suggested);
                          }
                        });
                      }
                    },
                  ),
                if (loadingSuggestion)
                  const Padding(
                    padding: EdgeInsets.only(top: 6),
                    child: Text('Calculando ventas del día…', style: TextStyle(fontSize: 12)),
                  ),
                const SizedBox(height: 8),
                BillBreakdownField(
                  currency: currency,
                  amount: parseFormattedNumber(amountCtrl.text),
                  expansionController: billsExpansionController,
                  onChanged: (b) => setD(() {
                    breakdown = b;
                    formError = null;
                  }),
                  onUseTotal: (t) => setD(() => amountCtrl.text = formatNumberForInput(t)),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: conceptCtrl,
                  decoration: const InputDecoration(labelText: 'Nota / detalle (opcional)'),
                  onTap: collapseBills,
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  value: fromMayor,
                  title: const Text('Viene de la Caja mayor', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                  subtitle: const Text('Sale de la Caja mayor y entra aquí: se ve en las dos cajas.', style: TextStyle(fontSize: 11.5)),
                  onChanged: (v) => setD(() {
                    fromMayor = v;
                    // un traspaso entre cajas no es una venta ni un ingreso: el tipo queda fijo en «Desde caja mayor»
                    if (v && tipos.contains('Desde caja mayor')) {
                      tipo = 'Desde caja mayor';
                      sellerId = null;
                      deliveredBySellerId = null;
                    } else if (!v && tipo == 'Desde caja mayor') {
                      tipo = porVendedor;
                    }
                  }),
                ),
                const SizedBox(height: 12),
                _responsivePair(
                  context,
                  !useFreeTextDeliverer && sellers.isNotEmpty
                      ? DropdownButtonFormField<int>(
                          initialValue: deliveredBySellerId,
                          isExpanded: true,
                          decoration: const InputDecoration(labelText: 'Entregado por *'),
                          items: sellers
                              .map((s) => DropdownMenuItem(
                                  value: s.id,
                                  child: Text(s.name, overflow: TextOverflow.ellipsis)))
                              .toList(),
                          onTap: collapseBills,
                          onChanged: (v) => setD(() => deliveredBySellerId = v),
                        )
                      : Builder(builder: (bctx) {
                          final catalog = <String, String>{};
                          for (final p in people) {
                            if (p['active'] != true) continue;
                            final k = '${p['kind']}';
                            final prefix = k == 'socio' ? 's' : (k == 'empleado' ? 'e' : (k == 'cliente' ? 'c' : 'o'));
                            catalog['$prefix:${p['name']}'] = '${p['name']}';
                          }
                          void applySelection(String v) {
                            setD(() {
                              delivererSel = v;
                              deliveredByCtrl.text = v.substring(2);
                            });
                          }
                          return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Expanded(
                              child: Autocomplete<String>(
                                displayStringForOption: (v) => catalog[v] ?? v,
                                optionsBuilder: (val) {
                                  if (val.text.trim().isEmpty) return catalog.keys;
                                  return catalog.keys.where((k) => textMatches(catalog[k] ?? '', val.text));
                                },
                                onSelected: applySelection,
                                fieldViewBuilder: (fctx, ctrl, focusNode, onSubmit) => TextField(
                                  controller: ctrl,
                                  focusNode: focusNode,
                                  decoration: const InputDecoration(labelText: 'Entregado por *', hintText: 'Buscar...'),
                                  onTap: collapseBills,
                                ),
                                optionsViewBuilder: (octx, onSelected, options) => Align(
                                  alignment: Alignment.topLeft,
                                  child: Material(
                                    elevation: 4,
                                    borderRadius: BorderRadius.circular(8),
                                    child: ConstrainedBox(
                                      constraints: const BoxConstraints(minWidth: 260, maxWidth: 320, maxHeight: 280),
                                      child: ListView(
                                        padding: EdgeInsets.zero,
                                        shrinkWrap: true,
                                        children: [
                                          for (final k in options)
                                            InkWell(
                                              onTap: () => onSelected(k),
                                              child: Padding(
                                                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                                                child: Text(catalog[k] ?? k, overflow: TextOverflow.ellipsis),
                                              ),
                                            ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            IconButton(
                              tooltip: 'Otra persona (escribir)',
                              icon: const Icon(Icons.person_add_alt_1_outlined),
                              onPressed: () => setD(() {
                                delivererSel = '__otra__';
                                deliveredByCtrl.clear();
                              }),
                            ),
                            IconButton(
                              tooltip: 'Administrar personas',
                              icon: const Icon(Icons.settings_outlined, color: Color(0xFFF2600C)),
                              onPressed: () async {
                                final fresh = await _managePeople(bctx);
                                setD(() => people = fresh);
                              },
                            ),
                          ]);
                        }),
                  TextField(
                    controller: receivedByCtrl,
                    decoration: const InputDecoration(labelText: 'Recibido por (opcional)'),
                    onTap: collapseBills,
                  ),
                ),
                if (useFreeTextDeliverer && delivererSel == '__otra__') ...[
                  const SizedBox(height: 8),
                  TextField(
                    controller: deliveredByCtrl,
                    decoration: const InputDecoration(labelText: 'Nombre de quien entrega *'),
                    onTap: collapseBills,
                  ),
                  const SizedBox(height: 6),
                  _newPersonKindChips(delivererNewKind, (k) => setD(() => delivererNewKind = k)),
                ],
                if (sellers.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      ChoiceChip(
                        label: const Text('Vendedor de la lista'),
                        selected: !useFreeTextDeliverer,
                        onSelected: (_) => setD(() {
                          useFreeTextDeliverer = false;
                          deliveredBySellerId = sellerId;
                        }),
                      ),
                      const SizedBox(width: 8),
                      ChoiceChip(
                        label: const Text('Otra persona'),
                        selected: useFreeTextDeliverer,
                        onSelected: (_) {
                          collapseBills();
                          setD(() => useFreeTextDeliverer = true);
                        },
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: 8),
                TextField(
                  controller: notesCtrl,
                  minLines: 1,
                  maxLines: 3,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: const InputDecoration(labelText: 'Observación o nota (opcional)'),
                  onTap: collapseBills,
                ),
                const SizedBox(height: 12),
                Text('Comprobante (opcional)', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5, color: Theme.of(ctx).colorScheme.onSurfaceVariant)),
                const SizedBox(height: 6),
                if (receiptBytes != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Row(children: [
                      Container(
                        width: 44,
                        height: 44,
                        clipBehavior: Clip.antiAlias,
                        decoration: BoxDecoration(borderRadius: BorderRadius.circular(8), border: Border.all(color: Theme.of(ctx).colorScheme.outlineVariant)),
                        child: receiptExt == 'pdf'
                            ? const Icon(Icons.picture_as_pdf_rounded)
                            : Image.memory(receiptBytes!, fit: BoxFit.cover),
                      ),
                      const SizedBox(width: 10),
                      const Expanded(child: Text('Comprobante listo para adjuntar', style: TextStyle(fontSize: 12.5))),
                      IconButton(
                        tooltip: 'Quitar',
                        icon: const Icon(Icons.close_rounded, size: 18),
                        onPressed: () => setD(() {
                          receiptBytes = null;
                          receiptExt = null;
                        }),
                      ),
                    ]),
                  ),
                Wrap(spacing: 8, runSpacing: 6, children: [
                  OutlinedButton.icon(
                    onPressed: pickingReceipt ? null : () => pickReceipt(setD, false),
                    icon: const Icon(Icons.attach_file_rounded, size: 18),
                    label: const Text('Comprobante'),
                  ),
                  OutlinedButton.icon(
                    onPressed: pickingReceipt ? null : () => pickReceipt(setD, true),
                    icon: const Icon(Icons.photo_camera_outlined, size: 18),
                    label: const Text('Tomar foto'),
                  ),
                  if (pickingReceipt) const Padding(padding: EdgeInsets.all(8), child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))),
                ]),
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text('También puedes agregarlo o agregar más después, desde el comprobante ya registrado.', style: TextStyle(fontSize: 11.5, color: Theme.of(ctx).colorScheme.onSurfaceVariant)),
                ),
                if (formError != null) ...[
                  const SizedBox(height: 12),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      color: Theme.of(ctx).colorScheme.errorContainer,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      formError!,
                      style: TextStyle(
                          color: Theme.of(ctx).colorScheme.onErrorContainer,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ],
      );
    }

    String? conceptFinal() {
      final nota = conceptCtrl.text.trim();
      if (tipo == porVendedor) return nota.isEmpty ? null : nota;
      return nota.isEmpty ? tipo : '$tipo · $nota';
    }

    Future<void> submit(BuildContext ctx, StateSetter setD) async {
      final amount = parseFormattedNumber(amountCtrl.text);
      final rate = currency == 'COP' ? parseFormattedNumber(rateCtrl.text) : null;
      final delivererName = useFreeTextDeliverer
          ? deliveredByCtrl.text.trim()
          : sellers.firstWhere((s) => s.id == deliveredBySellerId,
              orElse: () => const Seller(name: '')).name;
      if (amount == null || amount <= 0) {
        setD(() => formError = 'Ingresa un monto válido');
        return;
      }
      if (currency == 'COP' && (rate == null || rate <= 0)) {
        setD(() => formError = 'Ingresa la tasa a la que se recibió');
        return;
      }
      if (delivererName.isEmpty) {
        setD(() => formError = 'Indica quién entrega el dinero');
        return;
      }
      if (breakdown.isEmpty) {
        setD(() => formError = 'Detalla el conteo de billetes recibidos');
        return;
      }
      final billTotal = breakdownTotal(breakdown);
      if ((billTotal - amount).abs() > 0.01) {
        setD(() => formError =
            'El monto (${_fmt(currency, amount)}) no coincide con el conteo de billetes (${_fmt(currency, billTotal)})');
        return;
      }
      if (fromMayor) {
        try {
          final mb = await SupabaseService.getCajaMayorBalances();
          if ((mb[currency] ?? 0) < amount - 0.005) {
            setD(() => formError = 'En la Caja mayor solo hay ${_fmt(currency, mb[currency] ?? 0)}');
            return;
          }
        } catch (_) {}
      }
      setD(() {
        formError = null;
        isSubmitting = true;
      });
      if (useFreeTextDeliverer && delivererSel == '__otra__') {
        await _autoSaveNewPerson(delivererName, sellers, people, kind: delivererNewKind);
      }
      final words = amountToWords(amount, currencyLabelForWords(currency));
      final PettyCashMovement movement;
      try {
        movement = await SupabaseService.insertPettyCashIngreso(
          currency: currency,
          amount: amount,
          amountInWords: words,
          concept: conceptFinal(),
          notes: notesCtrl.text.trim(),
          sellerId: sellerId,
          deliveredBy: useFreeTextDeliverer ? delivererName : null,
          deliveredBySellerId: useFreeTextDeliverer ? null : deliveredBySellerId,
          receivedBy:
              receivedByCtrl.text.trim().isEmpty ? null : receivedByCtrl.text.trim(),
          exchangeRate: rate,
          billBreakdown: breakdown.isEmpty ? null : breakdown,
          movementDate: date,
        );
      } catch (e) {
        setD(() {
          isSubmitting = false;
          formError = 'No se pudo registrar el ingreso. Intenta de nuevo.';
        });
        return;
      }
      if (fromMayor && movement.id != null) {
        try {
          await SupabaseService.cajaMayorLink(movement.id!);
        } catch (_) {}
      }
      String? uploadedReceiptUrl;
      if (receiptBytes != null && movement.id != null) {
        try {
          final url = await SupabaseService.uploadReceiptFile(receiptBytes!, receiptExt ?? 'jpg');
          if (url != null) {
            await SupabaseService.setMovementReceipts('caja', movement.id!, [url]);
            uploadedReceiptUrl = url;
            if (ctx.mounted) await flashSuccessCheck(ctx, 'Comprobante cargado');
          }
        } catch (_) {}
      }
      if (ctx.mounted) Navigator.pop(ctx);
      if (mounted) {
        _load();
        _openReceipt(PettyCashMovement(
          id: movement.id,
          type: PettyCashType.ingreso,
          currency: currency,
          amount: amount,
          amountInWords: words,
          concept: conceptFinal(),
          notes: notesCtrl.text.trim().isEmpty ? null : notesCtrl.text.trim(),
          sellerName: sellerId != null
              ? sellers
                  .firstWhere((s) => s.id == sellerId, orElse: () => const Seller(name: ''))
                  .name
              : null,
          deliveredBy: useFreeTextDeliverer ? delivererName : null,
          deliveredBySellerName: useFreeTextDeliverer ? null : delivererName,
          receivedBy:
              receivedByCtrl.text.trim().isEmpty ? null : receivedByCtrl.text.trim(),
          exchangeRate: rate,
          billBreakdown:
              breakdown.isEmpty ? null : breakdown.map((k, v) => MapEntry(k.toString(), v)),
          receiptNumber: movement.receiptNumber,
          movementDate: date,
          receipts: uploadedReceiptUrl == null ? const [] : [uploadedReceiptUrl],
        ));
      }
    }

    Widget submitLabel() => isSubmitting
        ? const SizedBox(
            width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
        : const Text('Registrar');

    if (isMobile) {
      await Navigator.of(context).push(MaterialPageRoute(
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setD) => Scaffold(
            appBar: AppBar(title: const Text('Registrar Ingreso')),
            body: SafeArea(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: buildFields(ctx, setD),
              ),
            ),
            bottomNavigationBar: SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => Navigator.pop(ctx),
                        child: const Text('Cancelar'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: ElevatedButton(
                        onPressed: isSubmitting ? null : () => submit(ctx, setD),
                        child: submitLabel(),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ));
    } else {
      await showEscDialog(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setD) => AlertDialog(
            insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 24),
            // AlertDialog limita el ancho a 560px por defecto sin importar lo que pida el
            // content de adentro: sin esto, el SizedBox(width:640) de abajo se recortaba.
            constraints: const BoxConstraints(maxWidth: 680),
            title: const Text('Registrar Ingreso'),
            content: SizedBox(
              width: 640,
              child: SingleChildScrollView(child: buildFields(ctx, setD)),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
              ElevatedButton(
                onPressed: isSubmitting ? null : () => submit(ctx, setD),
                child: submitLabel(),
              ),
            ],
          ),
        ),
      );
    }
  }

  /// Alta y baja de los socios, empleados, clientes y otros que pueden recibir o entregar dinero de caja chica.
  Future<List<Map<String, dynamic>>> _managePeople(BuildContext ctx) async {
    var people = await SupabaseService.getCashPeople().catchError((_) => <Map<String, dynamic>>[]);
    final sellers = await SupabaseService.getSellers(onlyActive: false).catchError((_) => <Seller>[]);
    final nameCtrl = TextEditingController();
    var kind = 'socio';
    var search = '';
    await showDialog<void>(
      context: ctx,
      builder: (dctx) => StatefulBuilder(builder: (dctx, setM) {
        Future<void> refresh() async {
          final p = await SupabaseService.getCashPeople();
          setM(() => people = p);
        }
        // Todos los nombres ya usados (vendedores y los de movimientos) que todavía no están en el
        // catálogo: así se puede clasificar a cualquiera, incluso a un vendedor, sin tener que
        // volver a escribir su nombre; se prefiere la grafía del vendedor cuando coincide con una.
        final combinedDisplay = <String, String>{..._sellerDisplayNames};
        for (final s in sellers) {
          combinedDisplay[_normalizeName(s.name)] = s.name;
        }
        final pendientes = [
          for (final e in combinedDisplay.entries)
            if (!people.any((p) => _normalizeName('${p['name']}') == e.key)) e.value,
        ]..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
        final filteredPeople = search.trim().isEmpty ? people : people.where((p) => textMatches('${p['name']}', search)).toList();
        final filteredPendientes = search.trim().isEmpty ? pendientes : pendientes.where((n) => textMatches(n, search)).toList();

        return AlertDialog(
          title: const Text('Socios, empleados, clientes y otros'),
          content: SizedBox(
            width: 480,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(
                decoration: const InputDecoration(isDense: true, prefixIcon: Icon(Icons.search_rounded, size: 18), hintText: 'Buscar persona', border: OutlineInputBorder()),
                onChanged: (v) => setM(() => search = v),
              ),
              const SizedBox(height: 8),
              Flexible(
                child: ListView(shrinkWrap: true, children: [
                  for (final p in filteredPeople)
                    ListTile(
                      dense: true,
                      title: Text('${p['name']}'),
                      subtitle: SizedBox(
                        width: 140,
                        child: DropdownButton<String>(
                          value: '${p['kind']}',
                          isDense: true,
                          isExpanded: true,
                          underline: const SizedBox.shrink(),
                          style: TextStyle(fontSize: 12.5, color: Theme.of(dctx).colorScheme.onSurfaceVariant),
                          items: const [
                            DropdownMenuItem(value: 'socio', child: Text('Socio')),
                            DropdownMenuItem(value: 'empleado', child: Text('Empleado')),
                            DropdownMenuItem(value: 'cliente', child: Text('Cliente')),
                            DropdownMenuItem(value: 'otro', child: Text('Otro')),
                          ],
                          onChanged: (v) async {
                            if (v == null || v == p['kind']) return;
                            await SupabaseService.saveCashPerson(id: (p['id'] as num).toInt(), name: '${p['name']}', kind: v, active: p['active'] == true);
                            await refresh();
                          },
                        ),
                      ),
                      trailing: Switch(
                        value: p['active'] == true,
                        onChanged: (v) async {
                          await SupabaseService.saveCashPerson(id: (p['id'] as num).toInt(), name: '${p['name']}', kind: '${p['kind']}', active: v);
                          await refresh();
                        },
                      ),
                    ),
                  if (filteredPendientes.isNotEmpty) ...[
                    const Divider(),
                    const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 16),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: Text('Usados antes, sin clasificar todavía (vendedores incluidos)', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12)),
                      ),
                    ),
                    for (final name in filteredPendientes)
                      ListTile(
                        dense: true,
                        title: Text(name),
                        trailing: SizedBox(
                          width: 190,
                          child: DropdownButtonFormField<String>(
                            initialValue: null,
                            isDense: true,
                            isExpanded: true,
                            decoration: const InputDecoration(isDense: true, hintText: 'Elegir grupo', border: OutlineInputBorder()),
                            items: const [
                              DropdownMenuItem(value: 'socio', child: Text('Socio')),
                              DropdownMenuItem(value: 'empleado', child: Text('Empleado')),
                              DropdownMenuItem(value: 'cliente', child: Text('Cliente')),
                              DropdownMenuItem(value: 'otro', child: Text('Otro')),
                            ],
                            onChanged: (v) async {
                              if (v == null) return;
                              await SupabaseService.saveCashPerson(name: name, kind: v);
                              await refresh();
                            },
                          ),
                        ),
                      ),
                  ],
                ]),
              ),
              const Divider(),
              Row(children: [
                Expanded(child: TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'Nueva persona', isDense: true))),
                const SizedBox(width: 8),
                DropdownButton<String>(
                  value: kind,
                  items: const [
                    DropdownMenuItem(value: 'socio', child: Text('Socio')),
                    DropdownMenuItem(value: 'empleado', child: Text('Empleado')),
                    DropdownMenuItem(value: 'cliente', child: Text('Cliente')),
                    DropdownMenuItem(value: 'otro', child: Text('Otro')),
                  ],
                  onChanged: (v) => setM(() => kind = v ?? kind),
                ),
              ]),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton(
                  onPressed: () async {
                    if (nameCtrl.text.trim().isEmpty) return;
                    await SupabaseService.saveCashPerson(name: nameCtrl.text.trim(), kind: kind);
                    nameCtrl.clear();
                    await refresh();
                  },
                  child: const Text('Agregar'),
                ),
              ),
            ]),
          ),
          actions: [TextButton(onPressed: () => Navigator.pop(dctx), child: const Text('Cerrar'))],
        );
      }),
    );
    return people;
  }

  Future<void> _showRetiroDialog(BuildContext context) async {
    final pre = await Future.wait<dynamic>([
      SupabaseService.getSellers(onlyActive: true),
      SupabaseService.getPettyCashBalances(),
      SupabaseService.getRetiroConcepts(onlyActive: true).catchError((_) => <Map<String, dynamic>>[]),
      RoleSession.displayName.isNotEmpty ? Future.value(RoleSession.displayName) : SupabaseService.currentUserLabel(),
      SupabaseService.getCashPeople().catchError((_) => <Map<String, dynamic>>[]),
      SupabaseService.getFleetTrucks().catchError((_) => <Map<String, dynamic>>[]),
      SupabaseService.getBsAccounts().catchError((_) => <String, dynamic>{}),
      SupabaseService.getBinanceAccounts().catchError((_) => <String, dynamic>{}),
      SupabaseService.getBancolombiaAccounts().catchError((_) => <String, dynamic>{}),
    ]);
    var people = (pre[4] as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    final trucks = (pre[5] as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    bool isTriton(Map<String, dynamic> t) => '${t['name']}'.toLowerCase().startsWith('trit');
    trucks.sort((a, b) => (isTriton(a) ? 0 : 1).compareTo(isTriton(b) ? 0 : 1)); // el Tritón primero en la lista
    int? truckSel = trucks.where(isTriton).map((t) => (t['id'] as num).toInt()).firstOrNull; // y elegido por defecto
    String? typeSel;
    bool isFleet(String c) => c == 'Gastos flota de carga pesada' || c == 'Viáticos';
    // préstamos a socios y personal: quien recibe el dinero puede ser distinto de quien queda debiendo (p. ej. un
    // empleado recibe el efectivo, pero la deuda se carga a un socio)
    bool isLoanConcept(String c) => c == 'Préstamos socios y tipo de personal';
    String? receiverSel;
    String receiverNewKind = 'cliente';
    final sellers = pre[0] as List<Seller>;
    final availableBalances = pre[1] as Map<String, double>;
    var concepts = <String>[for (final c in (pre[2] as List)) (c as Map)['name'] as String];
    final me = pre[3] as String;
    if (!context.mounted) return;
    final amountCtrl = TextEditingController();
    final conceptCtrl = TextEditingController();
    String? conceptSel;
    const otroConcepto = '__otro__';
    final deliveredByCtrl = TextEditingController(text: me);
    final receivedByCtrl = TextEditingController();
    final debtorCtrl = TextEditingController(); // préstamos: a quién se le carga la deuda, si es distinto de quien recibe
    final notesCtrl = TextEditingController(); // observación opcional del retiro
    final rateCtrl = TextEditingController();
    // gastos pagados en Bs desde una cuenta bancaria (p. ej. gasolina): salen del banco, no de la caja en efectivo
    final bsInfo = Map<String, dynamic>.from(pre[6] as Map);
    final bsAccounts = [for (final a in (bsInfo['accounts'] as List? ?? const [])) Map<String, dynamic>.from(a as Map)];
    final bsLastRate = (bsInfo['last_rate'] as num?)?.toDouble();
    int? bsAccountSel = bsAccounts.length == 1 ? (bsAccounts.first['id'] as num).toInt() : null;
    final bsCommissionCtrl = TextEditingController();
    // salidas de Binance (USDT): salen de la cuenta de Binance, sin conteo de billetes; llevan a quién se envía
    final binInfo = Map<String, dynamic>.from(pre[7] as Map);
    final binAccounts = [for (final a in (binInfo['accounts'] as List? ?? const [])) Map<String, dynamic>.from(a as Map)];
    final binBalance = (binInfo['balance'] as num?)?.toDouble() ?? 0;
    int? binSel = binAccounts.length == 1 ? (binAccounts.first['id'] as num).toInt() : null;
    // retiros en COP desde la cuenta de Bancolombia: igual que los de Bs, salen del banco, no de la caja en efectivo
    final copInfo = Map<String, dynamic>.from(pre[8] as Map);
    final copAccounts = [for (final a in (copInfo['accounts'] as List? ?? const [])) Map<String, dynamic>.from(a as Map)];
    final copLastRate = (copInfo['last_rate'] as num?)?.toDouble();
    int? copAccountSel = copAccounts.length == 1 ? (copAccounts.first['id'] as num).toInt() : null;
    final destCtrl = TextEditingController();
    final bsRefCtrl = TextEditingController();
    String currency = 'USD';
    int? receivedBySellerId;
    bool useFreeTextReceiver = sellers.isEmpty;
    bool toMayor = false; // el dinero va a la Caja mayor
    Map<int, int> breakdown = {};
    String? formError;
    bool isSubmitting = false;
    final billsExpansionController = ExpansibleController();
    void collapseBills() {
      if (billsExpansionController.isExpanded) billsExpansionController.collapse();
    }
    final isMobile = MediaQuery.of(context).size.width < 700;
    Uint8List? receiptBytes; // comprobante elegido aquí mismo (opcional): se sube al registrar el retiro
    String? receiptExt;
    bool pickingReceipt = false;

    Future<void> pickReceipt(StateSetter setD, bool fromCamera) async {
      setD(() => pickingReceipt = true);
      try {
        if (fromCamera) {
          final x = await pickImageSafe(source: ImageSource.camera, imageQuality: 85, maxWidth: 2000);
          if (x != null) {
            final ext = x.name.contains('.') ? x.name.split('.').last.toLowerCase() : 'jpg';
            final bytes = await x.readAsBytes();
            setD(() {
              receiptBytes = bytes;
              receiptExt = ext;
            });
          }
        } else {
          final r = await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: const ['jpg', 'jpeg', 'png', 'webp', 'pdf'], withData: true);
          if (r != null && r.files.isNotEmpty && r.files.first.bytes != null) {
            final f = r.files.first;
            setD(() {
              receiptBytes = f.bytes;
              receiptExt = (f.extension ?? 'jpg').toLowerCase();
            });
          }
        }
      } finally {
        setD(() => pickingReceipt = false);
      }
    }

    Widget buildFields(BuildContext ctx, StateSetter setD) {
      return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SizedBox(height: 8), // aire arriba para que no se corten los rótulos de los campos
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: DropdownButtonFormField<String>(
                        initialValue: currency,
                        isExpanded: true,
                        decoration: const InputDecoration(labelText: 'Moneda'),
                        items: const [
                          DropdownMenuItem(value: 'USD', child: Text('USD')),
                          DropdownMenuItem(value: 'COP', child: Text('COP')),
                          DropdownMenuItem(value: 'VES', child: Text('Bs (desde una cuenta)')),
                          DropdownMenuItem(value: 'COP_BANCO', child: Text('COP (desde Bancolombia)')),
                          DropdownMenuItem(value: 'USDT', child: Text('USDT (Binance)')),
                        ],
                        onChanged: (v) => setD(() {
                          final prev = currency;
                          currency = v ?? 'USD';
                          if (prev != currency) rateCtrl.clear(); // la tasa de pesos y la de bolívares no se parecen
                          if (currency == 'USDT') toMayor = false; // una salida de Binance sale de la cuenta, no de la caja
                          if (currency == 'VES') {
                            toMayor = false; // un gasto en Bs sale del banco, no de la caja
                            if (bsLastRate != null) rateCtrl.text = formatNumberForInput(bsLastRate);
                          }
                          if (currency == 'COP_BANCO') {
                            toMayor = false; // un gasto pagado desde Bancolombia sale del banco, no de la caja
                            if (copLastRate != null) rateCtrl.text = formatNumberForInput(copLastRate);
                          }
                          formError = null;
                        }),
                      ),
                    ),
                    if (currency == 'COP' || currency == 'VES' || currency == 'COP_BANCO') ...[
                      const SizedBox(width: 12),
                      Expanded(
                        child: TextField(
                          controller: rateCtrl,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          inputFormatters: [ThousandsInputFormatter()],
                          decoration: InputDecoration(
                            labelText: currency == 'VES' ? 'Tasa (Bs por USD) *' : 'Tasa entregada (COP/USD) *',
                            hintText: currency == 'VES' ? 'Ej: 970' : 'Ej: 3.100',
                          ),
                          onChanged: (_) => setD(() {}),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 12),
                if (currency == 'VES') ...[
                  DropdownButtonFormField<int>(
                    key: ValueKey('cuenta-bs-$bsAccountSel'),
                    initialValue: bsAccountSel,
                    isExpanded: true,
                    decoration: InputDecoration(
                      labelText: 'Cuenta en Bs de donde sale el pago *',
                      helperText: bsAccounts.isEmpty ? 'No hay cuentas en Bs activas (créalas en Bancos).' : null,
                    ),
                    items: [
                      for (final a in bsAccounts)
                        DropdownMenuItem(value: (a['id'] as num).toInt(), child: Text('${a['label']} · Bs ${NumberFormat('#,##0.00', 'es').format((a['balance'] as num).toDouble())}', overflow: TextOverflow.ellipsis)),
                    ],
                    onChanged: (v) => setD(() {
                      bsAccountSel = v;
                      formError = null;
                    }),
                  ),
                  const SizedBox(height: 12),
                ],
                if (currency == 'COP_BANCO') ...[
                  DropdownButtonFormField<int>(
                    key: ValueKey('cuenta-cop-$copAccountSel'),
                    initialValue: copAccountSel,
                    isExpanded: true,
                    decoration: InputDecoration(
                      labelText: 'Cuenta de Bancolombia de donde sale el pago *',
                      helperText: copAccounts.isEmpty ? 'No hay cuentas de Bancolombia activas (créalas en Bancos).' : null,
                    ),
                    items: [
                      for (final a in copAccounts)
                        DropdownMenuItem(value: (a['id'] as num).toInt(), child: Text('${a['label']} · COP ${NumberFormat('#,##0.00', 'es').format((a['balance'] as num).toDouble())}', overflow: TextOverflow.ellipsis)),
                    ],
                    onChanged: (v) => setD(() {
                      copAccountSel = v;
                      formError = null;
                    }),
                  ),
                  const SizedBox(height: 12),
                ],
                if (currency == 'USDT') ...[
                  DropdownButtonFormField<int>(
                    key: ValueKey('cuenta-bin-$binSel'),
                    initialValue: binSel,
                    isExpanded: true,
                    decoration: InputDecoration(
                      labelText: 'Cuenta de Binance de donde sale *',
                      helperText: binAccounts.isEmpty ? 'No hay cuentas de Binance activas (créalas en Métodos de pago).' : null,
                    ),
                    items: [for (final a in binAccounts) DropdownMenuItem(value: (a['id'] as num).toInt(), child: Text('${a['label']}', overflow: TextOverflow.ellipsis))],
                    onChanged: (v) => setD(() {
                      binSel = v;
                      formError = null;
                    }),
                  ),
                  const SizedBox(height: 12),
                ],
                TextField(
                  controller: amountCtrl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  inputFormatters: [ThousandsInputFormatter()],
                  decoration: InputDecoration(
                    labelText: currency == 'VES' ? 'Monto del gasto (Bs) *' : (currency == 'USDT' ? 'Monto (USDT) *' : 'Monto *'),
                    helperText: currency == 'VES' || currency == 'COP_BANCO' ? null : (currency == 'USDT' ? 'Disponible en Binance: ${NumberFormat('#,##0.00', 'es').format(binBalance)} USDT' : 'Disponible: ${_fmt(currency, availableBalances[currency] ?? 0)}'),
                  ),
                  onChanged: (_) => setD(() => formError = null),
                ),
                if (currency == 'VES') ...[
                  const SizedBox(height: 12),
                  TextField(
                    controller: bsCommissionCtrl,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    inputFormatters: [ThousandsInputFormatter()],
                    decoration: const InputDecoration(labelText: 'Comisión del banco (Bs, opcional)', hintText: '0'),
                    onChanged: (_) => setD(() => formError = null),
                  ),
                  Builder(builder: (_) {
                    final a = parseFormattedNumber(amountCtrl.text) ?? 0;
                    final c = parseFormattedNumber(bsCommissionCtrl.text) ?? 0;
                    final r = parseFormattedNumber(rateCtrl.text) ?? 0;
                    if (a <= 0) return const SizedBox.shrink();
                    return Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(
                        'Sale de la cuenta: Bs ${NumberFormat('#,##0.00', 'es').format(a + c)}'
                        '${r > 0 ? '  ·  ≈ \$${NumberFormat('#,##0.00', 'es').format((a + c) / r)}' : ''}'
                        '${c > 0 ? '  (gasto + comisión)' : ''}',
                        style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                      ),
                    );
                  }),
                ],
                if (currency == 'USDT') ...[
                  const SizedBox(height: 12),
                  TextField(
                    controller: destCtrl,
                    keyboardType: TextInputType.emailAddress,
                    autocorrect: false,
                    decoration: const InputDecoration(labelText: 'Correo electrónico / ID de usuario de Binance *', hintText: 'A quién se le envía'),
                    onChanged: (_) => setD(() => formError = null),
                  ),
                ],
                if (currency != 'VES' && currency != 'USDT' && currency != 'COP_BANCO') ...[
                  const SizedBox(height: 8),
                  BillBreakdownField(
                    currency: currency,
                    amount: parseFormattedNumber(amountCtrl.text),
                    expansionController: billsExpansionController,
                    onChanged: (b) => setD(() {
                      breakdown = b;
                      formError = null;
                    }),
                    onUseTotal: (t) => setD(() => amountCtrl.text = formatNumberForInput(t)),
                  ),
                ],
                const SizedBox(height: 8),
                Row(children: [
                  Expanded(
                    child: concepts.isEmpty
                        ? TextField(
                            controller: conceptCtrl,
                            decoration: const InputDecoration(labelText: 'Concepto / motivo *'),
                            onTap: collapseBills,
                          )
                        : DropdownButtonFormField<String>(
                            key: ValueKey('concepto-$conceptSel-$toMayor'),
                            initialValue: conceptSel,
                            isExpanded: true,
                            decoration: const InputDecoration(labelText: 'Concepto *'),
                            items: [
                              for (final c in concepts) DropdownMenuItem(value: c, child: Text(c, overflow: TextOverflow.ellipsis)),
                              const DropdownMenuItem(value: otroConcepto, child: Text('Otro (escribir)…')),
                            ],
                            onTap: collapseBills,
                            onChanged: toMayor ? null : (v) => setD(() {
                              conceptSel = v;
                              conceptCtrl.text = (v == null || v == otroConcepto) ? '' : v;
                              formError = null;
                            }),
                          ),
                  ),
                  IconButton(
                    tooltip: 'Configurar conceptos',
                    icon: const Icon(Icons.tune_rounded),
                    onPressed: () async {
                      await showEscDialog(context: ctx, builder: (_) => const _RetiroConceptsDialog());
                      try {
                        final l = [for (final c in await SupabaseService.getRetiroConcepts(onlyActive: true)) c['name'] as String];
                        setD(() {
                          concepts = l;
                          if (conceptSel != null && conceptSel != otroConcepto && !l.contains(conceptSel)) {
                            conceptSel = null;
                            conceptCtrl.text = '';
                          }
                        });
                      } catch (_) {}
                    },
                  ),
                ]),
                if (concepts.isNotEmpty && conceptSel == otroConcepto) ...[
                  const SizedBox(height: 8),
                  TextField(
                    controller: conceptCtrl,
                    autofocus: true,
                    decoration: const InputDecoration(labelText: 'Escribe el concepto *'),
                    onTap: collapseBills,
                  ),
                ],
                if (isFleet(conceptCtrl.text.trim())) ...[
                  const SizedBox(height: 8),
                  _responsivePair(
                    context,
                    DropdownButtonFormField<int>(
                      initialValue: truckSel,
                      isExpanded: true,
                      decoration: const InputDecoration(labelText: 'Camión *'),
                      items: [for (final t in trucks) DropdownMenuItem(value: (t['id'] as num).toInt(), child: Text('${t['name']}'))],
                      onTap: collapseBills,
                      onChanged: (v) => setD(() => truckSel = v),
                    ),
                    conceptCtrl.text.trim() == 'Viáticos'
                        ? const InputDecorator(decoration: InputDecoration(labelText: 'Tipo de gasto'), child: Text('Viáticos del chofer'))
                        : DropdownButtonFormField<String>(
                            initialValue: typeSel,
                            isExpanded: true,
                            decoration: const InputDecoration(labelText: 'Tipo de gasto *'),
                            items: [for (final t in kFleetExpenseTypes) DropdownMenuItem(value: t, child: Text(t))],
                            onTap: collapseBills,
                            onChanged: (v) => setD(() => typeSel = v),
                          ),
                  ),
                ],
                if (currency != 'VES' && currency != 'USDT' && currency != 'COP_BANCO') ...[
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  value: toMayor,
                  title: const Text('Va a la Caja mayor', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                  subtitle: const Text('Sale de esta caja y entra a la Caja mayor: se ve en las dos cajas.', style: TextStyle(fontSize: 11.5)),
                  onChanged: (v) => setD(() {
                    toMayor = v;
                    // un traspaso entre cajas no es un gasto: el concepto queda fijo en «Hacia caja mayor»
                    if (v && concepts.contains('Hacia caja mayor')) {
                      conceptSel = 'Hacia caja mayor';
                      conceptCtrl.text = 'Hacia caja mayor';
                    } else if (!v && conceptSel == 'Hacia caja mayor') {
                      conceptSel = null;
                      conceptCtrl.text = '';
                    }
                  }),
                ),
                const SizedBox(height: 12),
                _responsivePair(
                  context,
                  // quien entrega es siempre la persona con la sesión iniciada: no se puede cambiar
                  TextField(
                    controller: deliveredByCtrl,
                    readOnly: true,
                    enableInteractiveSelection: false,
                    decoration: const InputDecoration(labelText: 'Entregado por (tu usuario)', suffixIcon: Icon(Icons.lock_outline_rounded, size: 16)),
                    onTap: collapseBills,
                  ),
                  Builder(builder: (bctx) {
                    final catalog = <String, String>{};
                    for (final s in sellers) {
                      catalog['v:${s.id}'] = s.name;
                    }
                    for (final p in people) {
                      if (p['active'] != true) continue;
                      final k = '${p['kind']}';
                      final prefix = k == 'socio' ? 's' : (k == 'empleado' ? 'e' : (k == 'cliente' ? 'c' : 'o'));
                      catalog['$prefix:${p['name']}'] = '${p['name']}';
                    }
                    void applySelection(String v) {
                      setD(() {
                        receiverSel = v;
                        if (v.startsWith('v:')) {
                          useFreeTextReceiver = false;
                          receivedBySellerId = int.tryParse(v.substring(2));
                        } else {
                          useFreeTextReceiver = true;
                          receivedByCtrl.text = v.substring(2);
                        }
                      });
                    }
                    return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Expanded(
                        child: Autocomplete<String>(
                          displayStringForOption: (v) => catalog[v] ?? v,
                          optionsBuilder: (val) {
                            if (val.text.trim().isEmpty) return catalog.keys;
                            return catalog.keys.where((k) => textMatches(catalog[k] ?? '', val.text));
                          },
                          onSelected: applySelection,
                          fieldViewBuilder: (fctx, ctrl, focusNode, onSubmit) => TextField(
                            controller: ctrl,
                            focusNode: focusNode,
                            decoration: const InputDecoration(labelText: 'Recibido por *', hintText: 'Buscar...'),
                            onTap: collapseBills,
                          ),
                          optionsViewBuilder: (octx, onSelected, options) => Align(
                            alignment: Alignment.topLeft,
                            child: Material(
                              elevation: 4,
                              borderRadius: BorderRadius.circular(8),
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(minWidth: 260, maxWidth: 320, maxHeight: 280),
                                child: ListView(
                                  padding: EdgeInsets.zero,
                                  shrinkWrap: true,
                                  children: [
                                    for (final k in options)
                                      InkWell(
                                        onTap: () => onSelected(k),
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                                          child: Text(catalog[k] ?? k, overflow: TextOverflow.ellipsis),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Otra persona (escribir)',
                        icon: const Icon(Icons.person_add_alt_1_outlined),
                        onPressed: () => setD(() {
                          receiverSel = '__otra__';
                          useFreeTextReceiver = true;
                          receivedByCtrl.clear();
                        }),
                      ),
                      IconButton(
                        tooltip: 'Administrar personas',
                        icon: const Icon(Icons.settings_outlined, color: Color(0xFFF2600C)),
                        onPressed: () async {
                          final fresh = await _managePeople(bctx);
                          setD(() => people = fresh);
                        },
                      ),
                    ]);
                  }),
                ),
                if (receiverSel == '__otra__') ...[
                  const SizedBox(height: 8),
                  TextField(
                    controller: receivedByCtrl,
                    decoration: const InputDecoration(labelText: 'Nombre de quien recibe *'),
                    onTap: collapseBills,
                  ),
                  const SizedBox(height: 6),
                  _newPersonKindChips(receiverNewKind, (k) => setD(() => receiverNewKind = k)),
                ],
                if (isLoanConcept(conceptCtrl.text.trim())) ...[
                  const SizedBox(height: 8),
                  Builder(builder: (bctx) {
                    final catalog = <String, String>{};
                    for (final s in sellers) {
                      catalog['v:${s.id}'] = s.name;
                    }
                    for (final p in people) {
                      if (p['active'] != true) continue;
                      final k = '${p['kind']}';
                      final prefix = k == 'socio' ? 's' : (k == 'empleado' ? 'e' : (k == 'cliente' ? 'c' : 'o'));
                      catalog['$prefix:${p['name']}'] = '${p['name']}';
                    }
                    return Autocomplete<String>(
                      textEditingController: debtorCtrl,
                      displayStringForOption: (v) => catalog[v] ?? v,
                      optionsBuilder: (val) {
                        if (val.text.trim().isEmpty) return catalog.keys;
                        return catalog.keys.where((k) => textMatches(catalog[k] ?? '', val.text));
                      },
                      onSelected: (v) => setD(() => debtorCtrl.text = catalog[v] ?? v.substring(2)),
                      fieldViewBuilder: (fctx, ctrl, focusNode, onSubmit) => TextField(
                        controller: ctrl,
                        focusNode: focusNode,
                        decoration: const InputDecoration(labelText: 'Cargado a (quién queda debiendo)', hintText: 'Si es distinto de quien recibe el dinero...'),
                        onTap: collapseBills,
                      ),
                      optionsViewBuilder: (octx, onSelected, options) => Align(
                        alignment: Alignment.topLeft,
                        child: Material(
                          elevation: 4,
                          borderRadius: BorderRadius.circular(8),
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(minWidth: 260, maxWidth: 320, maxHeight: 280),
                            child: ListView(
                              padding: EdgeInsets.zero,
                              shrinkWrap: true,
                              children: [
                                for (final k in options)
                                  InkWell(
                                    onTap: () => onSelected(k),
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                                      child: Text(catalog[k] ?? k, overflow: TextOverflow.ellipsis),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    );
                  }),
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text('Déjalo vacío si el préstamo queda a nombre de quien recibe el dinero.', style: TextStyle(fontSize: 11.5, color: Theme.of(ctx).colorScheme.onSurfaceVariant)),
                  ),
                ],
                ],
                if (currency == 'USDT') ...[
                  const SizedBox(height: 12),
                  TextField(
                    controller: deliveredByCtrl,
                    readOnly: true,
                    enableInteractiveSelection: false,
                    decoration: const InputDecoration(labelText: 'Entregado por (tu usuario)', suffixIcon: Icon(Icons.lock_outline_rounded, size: 16)),
                  ),
                ],
                if (currency == 'VES' || currency == 'COP_BANCO') ...[
                  const SizedBox(height: 8),
                  TextField(
                    controller: bsRefCtrl,
                    decoration: const InputDecoration(labelText: 'Referencia bancaria (opcional)'),
                  ),
                ],
                const SizedBox(height: 8),
                TextField(
                  controller: notesCtrl,
                  minLines: 1,
                  maxLines: 3,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: const InputDecoration(labelText: 'Observación o nota (opcional)'),
                  onTap: collapseBills,
                ),
                const SizedBox(height: 12),
                Text('Comprobante (opcional)', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5, color: Theme.of(ctx).colorScheme.onSurfaceVariant)),
                const SizedBox(height: 6),
                if (receiptBytes != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Row(children: [
                      Container(
                        width: 44,
                        height: 44,
                        clipBehavior: Clip.antiAlias,
                        decoration: BoxDecoration(borderRadius: BorderRadius.circular(8), border: Border.all(color: Theme.of(ctx).colorScheme.outlineVariant)),
                        child: receiptExt == 'pdf'
                            ? const Icon(Icons.picture_as_pdf_rounded)
                            : Image.memory(receiptBytes!, fit: BoxFit.cover),
                      ),
                      const SizedBox(width: 10),
                      const Expanded(child: Text('Comprobante listo para adjuntar', style: TextStyle(fontSize: 12.5))),
                      IconButton(
                        tooltip: 'Quitar',
                        icon: const Icon(Icons.close_rounded, size: 18),
                        onPressed: () => setD(() {
                          receiptBytes = null;
                          receiptExt = null;
                        }),
                      ),
                    ]),
                  ),
                Wrap(spacing: 8, runSpacing: 6, children: [
                  OutlinedButton.icon(
                    onPressed: pickingReceipt ? null : () => pickReceipt(setD, false),
                    icon: const Icon(Icons.attach_file_rounded, size: 18),
                    label: const Text('Comprobante'),
                  ),
                  OutlinedButton.icon(
                    onPressed: pickingReceipt ? null : () => pickReceipt(setD, true),
                    icon: const Icon(Icons.photo_camera_outlined, size: 18),
                    label: const Text('Tomar foto'),
                  ),
                  if (pickingReceipt) const Padding(padding: EdgeInsets.all(8), child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))),
                ]),
                if (formError != null) ...[
                  const SizedBox(height: 12),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      color: Theme.of(ctx).colorScheme.errorContainer,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      formError!,
                      style: TextStyle(
                          color: Theme.of(ctx).colorScheme.onErrorContainer,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ],
      );
    }

    Future<void> submit(BuildContext ctx, StateSetter setD) async {
      if (currency == 'VES') {
        // gasto pagado en Bs desde una cuenta bancaria: sale del banco (gasto + comisión), no de la caja en efectivo
        final amountBs = parseFormattedNumber(amountCtrl.text);
        final rateBs = parseFormattedNumber(rateCtrl.text);
        final commBs = parseFormattedNumber(bsCommissionCtrl.text) ?? 0;
        final concept = conceptCtrl.text.trim();
        if (bsAccountSel == null) {
          setD(() => formError = 'Elige la cuenta en Bs de donde sale el pago');
          return;
        }
        if (amountBs == null || amountBs <= 0 || concept.isEmpty) {
          setD(() => formError = 'Completa todos los campos obligatorios');
          return;
        }
        if (rateBs == null || rateBs <= 0) {
          setD(() => formError = 'Ingresa la tasa (Bs por dólar)');
          return;
        }
        if (concept == 'Hacia caja mayor') {
          setD(() => formError = 'Un traspaso a la Caja mayor sale de la caja en efectivo: usa USD o COP.');
          return;
        }
        if (isFleet(concept) && (truckSel == null || (concept != 'Viáticos' && typeSel == null))) {
          setD(() => formError = 'Elige el camión y el tipo de gasto');
          return;
        }
        final fleetBs = isFleet(concept);
        final typeBs = fleetBs ? (concept == 'Viáticos' ? 'Viáticos del chofer' : typeSel) : null;
        final truckNameBs = fleetBs ? '${trucks.firstWhere((t) => (t['id'] as num).toInt() == truckSel, orElse: () => {'name': ''})['name']}' : '';
        final conceptBs = fleetBs ? '$concept · $truckNameBs · $typeBs' : concept;
        setD(() {
          formError = null;
          isSubmitting = true;
        });
        try {
          await SupabaseService.registerBsGasto(
            accountId: bsAccountSel!,
            amount: amountBs,
            commission: commBs,
            rate: rateBs,
            concept: conceptBs,
            truckId: fleetBs ? truckSel : null,
            expenseType: typeBs,
            reference: bsRefCtrl.text.trim(),
            notes: notesCtrl.text.trim(),
          );
        } catch (e) {
          final msg = '$e'.replaceFirst(RegExp(r'^.*?message: '), '').replaceAll(RegExp(r', code:.*$'), '');
          setD(() {
            isSubmitting = false;
            formError = msg.contains('supera el saldo') || msg.contains('Indica') || msg.contains('monto') ? msg : 'No se pudo registrar el gasto. Intenta de nuevo.';
          });
          return;
        }
        if (ctx.mounted) Navigator.pop(ctx);
        if (mounted) {
          final f = NumberFormat('#,##0.00', 'es');
          NotificationHelper.showSuccess(context, message: 'Gasto registrado en la cuenta: Bs ${f.format(amountBs)}${commBs > 0 ? ' + comisión Bs ${f.format(commBs)}' : ''}');
          _load();
        }
        return;
      }
      if (currency == 'COP_BANCO') {
        // gasto pagado en COP desde la cuenta de Bancolombia: sale del banco, no de la caja en efectivo
        final amountCop = parseFormattedNumber(amountCtrl.text);
        final rateCop = parseFormattedNumber(rateCtrl.text);
        final concept = conceptCtrl.text.trim();
        if (copAccountSel == null) {
          setD(() => formError = 'Elige la cuenta de Bancolombia de donde sale el pago');
          return;
        }
        if (amountCop == null || amountCop <= 0 || concept.isEmpty) {
          setD(() => formError = 'Completa todos los campos obligatorios');
          return;
        }
        if (rateCop == null || rateCop <= 0) {
          setD(() => formError = 'Ingresa la tasa a la que se entregó');
          return;
        }
        if (concept == 'Hacia caja mayor') {
          setD(() => formError = 'Un traspaso a la Caja mayor sale de la caja en efectivo: usa USD o COP.');
          return;
        }
        if (isFleet(concept) && (truckSel == null || (concept != 'Viáticos' && typeSel == null))) {
          setD(() => formError = 'Elige el camión y el tipo de gasto');
          return;
        }
        final fleetCop = isFleet(concept);
        final typeCop = fleetCop ? (concept == 'Viáticos' ? 'Viáticos del chofer' : typeSel) : null;
        final truckNameCop = fleetCop ? '${trucks.firstWhere((t) => (t['id'] as num).toInt() == truckSel, orElse: () => {'name': ''})['name']}' : '';
        final conceptCop = fleetCop ? '$concept · $truckNameCop · $typeCop' : concept;
        setD(() {
          formError = null;
          isSubmitting = true;
        });
        try {
          await SupabaseService.registerBancolombiaGasto(
            accountId: copAccountSel!,
            amount: amountCop,
            rate: rateCop,
            concept: conceptCop,
            truckId: fleetCop ? truckSel : null,
            expenseType: typeCop,
            reference: bsRefCtrl.text.trim(),
            notes: notesCtrl.text.trim(),
          );
        } catch (e) {
          final msg = '$e'.replaceFirst(RegExp(r'^.*?message: '), '').replaceAll(RegExp(r', code:.*$'), '');
          setD(() {
            isSubmitting = false;
            formError = msg.contains('supera el saldo') || msg.contains('Indica') || msg.contains('monto') ? msg : 'No se pudo registrar el gasto. Intenta de nuevo.';
          });
          return;
        }
        if (ctx.mounted) Navigator.pop(ctx);
        if (mounted) {
          NotificationHelper.showSuccess(context, message: 'Gasto registrado en la cuenta: ${_fmt('COP', amountCop)}');
          _load();
        }
        return;
      }
      if (currency == 'USDT') {
        // salida de Binance: sale de la cuenta de Binance (sin conteo de billetes) y guarda a quién se envió
        final amountU = parseFormattedNumber(amountCtrl.text);
        final dest = destCtrl.text.trim();
        final concept = conceptCtrl.text.trim();
        if (binSel == null) {
          setD(() => formError = 'Elige la cuenta de Binance de donde sale');
          return;
        }
        if (amountU == null || amountU <= 0 || concept.isEmpty) {
          setD(() => formError = 'Completa todos los campos obligatorios');
          return;
        }
        if (dest.isEmpty) {
          setD(() => formError = 'Escribe el correo electrónico o el ID de usuario de Binance de quien recibe');
          return;
        }
        if (concept == 'Hacia caja mayor') {
          setD(() => formError = 'Un traspaso a la Caja mayor sale de la caja en efectivo: usa USD o COP.');
          return;
        }
        if (isFleet(concept) && (truckSel == null || (concept != 'Viáticos' && typeSel == null))) {
          setD(() => formError = 'Elige el camión y el tipo de gasto');
          return;
        }
        final fleetU = isFleet(concept);
        final typeU = fleetU ? (concept == 'Viáticos' ? 'Viáticos del chofer' : typeSel) : null;
        final truckNameU = fleetU ? '${trucks.firstWhere((t) => (t['id'] as num).toInt() == truckSel, orElse: () => {'name': ''})['name']}' : '';
        final conceptU = fleetU ? '$concept · $truckNameU · $typeU' : concept;
        setD(() {
          formError = null;
          isSubmitting = true;
        });
        try {
          await SupabaseService.registerBinanceSalida(
            accountId: binSel!,
            amount: amountU,
            recipient: dest,
            concept: conceptU,
            truckId: fleetU ? truckSel : null,
            expenseType: typeU,
            notes: notesCtrl.text.trim(),
          );
        } catch (e) {
          final msg = '$e'.replaceFirst(RegExp(r'^.*?message: '), '').replaceAll(RegExp(r', code:.*$'), '');
          setD(() {
            isSubmitting = false;
            formError = msg.contains('supera el saldo') || msg.contains('Indica') || msg.contains('monto') ? msg : 'No se pudo registrar la salida. Intenta de nuevo.';
          });
          return;
        }
        if (ctx.mounted) Navigator.pop(ctx);
        if (mounted) {
          NotificationHelper.showSuccess(context, message: 'Salida de Binance registrada: ${NumberFormat('#,##0.00', 'es').format(amountU)} USDT a $dest');
          _load();
        }
        return;
      }
      final amount = parseFormattedNumber(amountCtrl.text);
      final rate = currency == 'COP' ? parseFormattedNumber(rateCtrl.text) : null;
      final receiverName = useFreeTextReceiver
          ? receivedByCtrl.text.trim()
          : sellers.firstWhere((s) => s.id == receivedBySellerId,
              orElse: () => const Seller(name: '')).name;
      if (amount == null ||
          amount <= 0 ||
          conceptCtrl.text.trim().isEmpty ||
          deliveredByCtrl.text.trim().isEmpty ||
          receiverName.isEmpty) {
        setD(() => formError = 'Completa todos los campos obligatorios');
        return;
      }
      if (currency == 'COP' && (rate == null || rate <= 0)) {
        setD(() => formError = 'Ingresa la tasa a la que se entregó');
        return;
      }
      if (isFleet(conceptCtrl.text.trim()) && (truckSel == null || (conceptCtrl.text.trim() != 'Viáticos' && typeSel == null))) {
        setD(() => formError = 'Elige el camión y el tipo de gasto');
        return;
      }
      final available = availableBalances[currency] ?? 0;
      if (amount > available + 0.01) {
        setD(() => formError =
            'El retiro (${_fmt(currency, amount)}) supera el saldo disponible en caja '
            '(${_fmt(currency, available)})');
        return;
      }
      if (breakdown.isEmpty) {
        setD(() => formError = 'Detalla el conteo de billetes entregados');
        return;
      }
      final billTotal = breakdownTotal(breakdown);
      if ((billTotal - amount).abs() > 0.01) {
        setD(() => formError =
            'El monto (${_fmt(currency, amount)}) no coincide con el conteo de billetes (${_fmt(currency, billTotal)})');
        return;
      }
      setD(() {
        formError = null;
        isSubmitting = true;
      });
      if (useFreeTextReceiver && receiverSel == '__otra__') {
        await _autoSaveNewPerson(receiverName, sellers, people, kind: receiverNewKind);
      }
      final fleetNow = isFleet(conceptCtrl.text.trim());
      final typeFinal = fleetNow ? (conceptCtrl.text.trim() == 'Viáticos' ? 'Viáticos del chofer' : typeSel) : null;
      final truckName = fleetNow ? '${trucks.firstWhere((t) => (t['id'] as num).toInt() == truckSel, orElse: () => {'name': ''})['name']}' : '';
      final conceptFinal = fleetNow ? '${conceptCtrl.text.trim()} · $truckName · $typeFinal' : conceptCtrl.text.trim();
      final words = amountToWords(amount, currencyLabelForWords(currency));
      final PettyCashMovement movement;
      try {
        movement = await SupabaseService.insertPettyCashRetiro(
          currency: currency,
          amount: amount,
          amountInWords: words,
          concept: conceptFinal,
          truckId: fleetNow ? truckSel : null,
          expenseType: typeFinal,
          notes: notesCtrl.text.trim(),
          deliveredBy: deliveredByCtrl.text.trim(),
          receivedBy: useFreeTextReceiver ? receiverName : null,
          receivedBySellerId: useFreeTextReceiver ? null : receivedBySellerId,
          debtorName: isLoanConcept(conceptCtrl.text.trim()) ? debtorCtrl.text.trim() : null,
          exchangeRate: rate,
          billBreakdown: breakdown.isEmpty ? null : breakdown,
          movementDate: DateTime.now(),
        );
      } catch (e) {
        setD(() {
          isSubmitting = false;
          formError = 'No se pudo registrar el retiro. Intenta de nuevo.';
        });
        return;
      }
      if (toMayor && movement.id != null) {
        try {
          await SupabaseService.cajaMayorLink(movement.id!);
        } catch (_) {}
      }
      String? uploadedReceiptUrl;
      if (receiptBytes != null && movement.id != null) {
        try {
          final url = await SupabaseService.uploadReceiptFile(receiptBytes!, receiptExt ?? 'jpg');
          if (url != null) {
            await SupabaseService.setMovementReceipts('caja', movement.id!, [url]);
            uploadedReceiptUrl = url;
            if (ctx.mounted) await flashSuccessCheck(ctx, 'Comprobante cargado');
          }
        } catch (_) {}
      }
      if (ctx.mounted) Navigator.pop(ctx);
      if (mounted) {
        _load();
        _openReceipt(PettyCashMovement(
          id: movement.id,
          type: PettyCashType.retiro,
          currency: currency,
          amount: amount,
          concept: conceptFinal,
          notes: notesCtrl.text.trim().isEmpty ? null : notesCtrl.text.trim(),
          amountInWords: words,
          deliveredBy: deliveredByCtrl.text.trim(),
          receivedBy: useFreeTextReceiver ? receiverName : null,
          receivedBySellerName: useFreeTextReceiver ? null : receiverName,
          debtorName: isLoanConcept(conceptCtrl.text.trim()) && debtorCtrl.text.trim().isNotEmpty ? debtorCtrl.text.trim() : null,
          exchangeRate: rate,
          billBreakdown:
              breakdown.isEmpty ? null : breakdown.map((k, v) => MapEntry(k.toString(), v)),
          receiptNumber: movement.receiptNumber,
          movementDate: DateTime.now(),
          receipts: uploadedReceiptUrl == null ? const [] : [uploadedReceiptUrl],
        ));
      }
    }

    Widget submitLabel() => isSubmitting
        ? const SizedBox(
            width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
        : const Text('Registrar');

    if (isMobile) {
      await Navigator.of(context).push(MaterialPageRoute(
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setD) => Scaffold(
            appBar: AppBar(title: const Text('Registrar Retiro')),
            body: SafeArea(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: buildFields(ctx, setD),
              ),
            ),
            bottomNavigationBar: SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => Navigator.pop(ctx),
                        child: const Text('Cancelar'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: ElevatedButton(
                        onPressed: isSubmitting ? null : () => submit(ctx, setD),
                        child: submitLabel(),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ));
    } else {
      await showEscDialog(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setD) => AlertDialog(
            insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 24),
            // AlertDialog limita el ancho a 560px por defecto sin importar lo que pida el
            // content de adentro: sin esto, el SizedBox(width:640) de abajo se recortaba.
            constraints: const BoxConstraints(maxWidth: 680),
            title: const Text('Registrar Retiro'),
            content: SizedBox(
              width: 640,
              child: SingleChildScrollView(child: buildFields(ctx, setD)),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
              ElevatedButton(
                onPressed: isSubmitting ? null : () => submit(ctx, setD),
                child: submitLabel(),
              ),
            ],
          ),
        ),
      );
    }
  }

  /// Cuadre de caja: (1) lo que dice el sistema, (2) lo que realmente hay en la caja contado billete por billete, con su diferencia,
  /// y (3) opcionalmente, cuánto de eso se lleva a caja mayor. Cuadrar y retirar son cosas distintas: se puede cuadrar sin retirar nada.
  Future<void> _showCuadreDialog(BuildContext context) async {
    DateTime date = DateTime.now();
    const currencies = ['USD', 'COP'];

    Future<Map<String, Map<String, dynamic>>> loadAll() async {
      final opening = await SupabaseService.getPettyCashBalanceBefore(date);
      final res = await Future.wait<Object?>([
        for (final c in currencies) SupabaseService.getPettyCashMovements(date: date, currency: c),
        SupabaseService.getIngresosEfectivo(from: date, to: date).catchError((_) => <Map<String, dynamic>>[]),
      ]);
      final ing = res.last as List<Map<String, dynamic>>;
      final savedRows = await Future.wait([for (final c in currencies) SupabaseService.getCashReconciliation(date, c).catchError((_) => null)]);
      final out = <String, Map<String, dynamic>>{};
      for (var i = 0; i < currencies.length; i++) {
        final c = currencies[i];
        final movements = res[i] as List<PettyCashMovement>;
        final ingresos = movements.where((m) => m.type == PettyCashType.ingreso).fold<double>(0, (s, m) => s + m.amount);
        final retiros = movements.where((m) => m.type != PettyCashType.ingreso).fold<double>(0, (s, m) => s + m.amount);
        final open = opening[c] ?? 0;
        final origins = <String, double>{};
        for (final r in ing) {
          if (r['currency'] != c) continue;
          final o = r['origen'] as String? ?? 'Otros';
          origins[o] = (origins[o] ?? 0) + ((r['amount'] as num?)?.toDouble() ?? 0);
        }
        out[c] = {'opening': open, 'ingresos': ingresos, 'retiros': retiros, 'closing': open + ingresos - retiros, 'origins': origins, 'saved': savedRows[i]};
      }
      return out;
    }

    var summaries = loadAll();
    Map<String, Map<String, dynamic>>? loaded;
    final amountCtrl = {for (final c in currencies) c: TextEditingController()}; // lo que se lleva a caja mayor (opcional)
    final billCtrl = {
      for (final c in currencies) c: {for (final d in denominationsFor(c)) d: TextEditingController()},
    };
    final receivedCtrl = TextEditingController();
    final notesCtrl = TextEditingController();
    final me = RoleSession.displayName.isNotEmpty ? RoleSession.displayName : await SupabaseService.currentUserLabel();
    final deliveredCtrl = TextEditingController(text: me);
    var tab = 'USD';
    bool isSubmitting = false;

    double retiro(String c) => parseFormattedNumber(amountCtrl[c]!.text) ?? 0;
    double expected(String c) => (loaded?[c]?['closing'] as num?)?.toDouble() ?? 0;
    String name(String c) => c == 'USD' ? 'Dólares' : 'Pesos';
    Map<int, int> counts(String c) {
      final out = <int, int>{};
      billCtrl[c]!.forEach((d, ctrl) {
        final n = int.tryParse(ctrl.text.replaceAll('.', '').trim()) ?? 0;
        if (n > 0) out[d] = n;
      });
      return out;
    }

    double counted(String c) => breakdownTotal(counts(c));
    bool touched(String c) => billCtrl[c]!.values.any((t) => t.text.trim().isNotEmpty);
    double diff(String c) => counted(c) - expected(c);
    bool hasDiff(String c) => touched(c) && diff(c).abs() > 0.004;
    // una moneda se cuadra si tiene saldo o si se contó algo; si no hay nada en ella, se salta
    bool active(String c) => expected(c).abs() > 0.004 || touched(c) || retiro(c) > 0;

    String? problem(String c) {
      if (!active(c)) return null;
      if (!touched(c)) return 'Cuenta lo que hay en la caja (escribe 0 donde no haya billetes)';
      if (retiro(c) > counted(c) + 0.004) return 'Lo que se lleva a caja mayor (${_fmt(c, retiro(c))}) supera lo contado (${_fmt(c, counted(c))})';
      return null;
    }

    // secciones para imprimir: lo que se está cuadrando ahora (borrador o recién guardado)
    List<CuadreSection> draftSections() => [
          for (final c in currencies)
            if (active(c) && loaded?[c] != null)
              CuadreSection(
                currency: c,
                opening: (loaded![c]!['opening'] as num).toDouble(),
                ingresos: (loaded![c]!['ingresos'] as num).toDouble(),
                retiros: (loaded![c]!['retiros'] as num).toDouble(),
                expected: expected(c),
                counted: touched(c) ? counted(c) : null,
                toSafe: retiro(c),
                origins: Map<String, double>.from(loaded![c]!['origins'] as Map),
                breakdown: counts(c),
              ),
        ];

    String? generalProblem() {
      if (!currencies.any(active)) return 'No hay nada que cuadrar: cuenta la caja.';
      for (final c in currencies) {
        final p = problem(c);
        if (p != null) return '${name(c)}: $p';
      }
      if (currencies.any(hasDiff) && notesCtrl.text.trim().isEmpty) return 'Hay diferencia: explícala en Notas.';
      if (currencies.any((c) => retiro(c) > 0) && receivedCtrl.text.trim().isEmpty) return 'Escribe quién recibe lo que va a caja mayor.';
      return null;
    }

    // Pantalla propia (no un cuadro flotante): pestaña «Cuadrar» para hacer el cuadre y pestaña «Historial» con los ya guardados
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => DefaultTabController(
          length: 2,
          child: Scaffold(
          appBar: AppBar(
            title: const Text('Cuadre de caja'),
            bottom: const TabBar(tabs: [Tab(text: 'Cuadrar'), Tab(text: 'Historial')]),
          ),
          body: TabBarView(children: [
            Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 780),
                child: Column(children: [
            Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  OutlinedButton.icon(
                    icon: const Icon(Icons.calendar_today_rounded, size: 16),
                    label: Text(_dateFmt.format(date)),
                    onPressed: () async {
                      final picked = await showDatePicker(context: ctx, initialDate: date, firstDate: DateTime(2020), lastDate: DateTime.now());
                      if (picked != null) {
                        setD(() {
                          date = picked;
                          loaded = null;
                          summaries = loadAll();
                        });
                      }
                    },
                  ),
                  const SizedBox(height: 10),
                  FutureBuilder<Map<String, Map<String, dynamic>>>(
                    future: summaries,
                    builder: (context, snap) {
                      if (!snap.hasData) {
                        return const Padding(padding: EdgeInsets.symmetric(vertical: 20), child: Center(child: CircularProgressIndicator()));
                      }
                      final firstLoad = loaded == null;
                      loaded = snap.data;
                      // los botones de abajo (Imprimir, Guardar) dependen de lo ya cargado: se refrescan apenas llega
                      if (firstLoad) WidgetsBinding.instance.addPostFrameCallback((_) { if (ctx.mounted) setD(() {}); });
                      final cs = Theme.of(context).colorScheme;
                      final s = snap.data![tab]!;
                      final origins = (s['origins'] as Map<String, double>);

                      final savedRows = [for (final c in currencies) if (snap.data![c]!['saved'] != null) Map<String, dynamic>.from(snap.data![c]!['saved'] as Map)];

                      Widget tabButton(String c) {
                        final sel = tab == c;
                        final bad = problem(c) != null && (touched(c) || retiro(c) > 0); // en rojo solo si ya se empezó y hay un error
                        final ok = active(c) && touched(c) && !bad;
                        return Expanded(
                          child: InkWell(
                            borderRadius: BorderRadius.circular(12),
                            onTap: () => setD(() => tab = c),
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                              decoration: BoxDecoration(
                                color: sel ? cs.primaryContainer : null,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(color: bad ? cs.error : (sel ? cs.primary : cs.outlineVariant), width: sel || bad ? 1.5 : 1),
                              ),
                              child: Row(children: [
                                Expanded(
                                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                    Text(name(c), style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13, color: sel ? cs.onPrimaryContainer : null)),
                                    Text('Debe haber ${_fmt(c, snap.data![c]!['closing'])}', style: TextStyle(fontSize: 11.5, color: sel ? cs.onPrimaryContainer : cs.onSurfaceVariant)),
                                  ]),
                                ),
                                if (bad) Icon(Icons.error_outline_rounded, size: 18, color: cs.error) else if (ok) Icon(Icons.check_circle_rounded, size: 18, color: hasDiff(c) ? Colors.orange.shade700 : Colors.green.shade600),
                              ]),
                            ),
                          ),
                        );
                      }

                      Widget line(String label, double v, {bool bold = false, bool sub = false, String sign = ''}) => Padding(
                            padding: EdgeInsets.only(top: 3, left: sub ? 14 : 0),
                            child: Row(children: [
                              Expanded(child: Text(label, style: TextStyle(fontSize: sub ? 12 : 13, fontWeight: bold ? FontWeight.w800 : FontWeight.w500, color: sub ? cs.onSurfaceVariant : null))),
                              Text('$sign${_fmt(tab, v)}', style: TextStyle(fontSize: sub ? 12 : 13, fontWeight: bold ? FontWeight.w800 : FontWeight.w600, color: sub ? cs.onSurfaceVariant : null)),
                            ]),
                          );

                      Widget header(String n, String t) => Padding(
                            padding: const EdgeInsets.only(bottom: 4),
                            child: Row(children: [
                              CircleAvatar(radius: 10, backgroundColor: cs.primary, child: Text(n, style: const TextStyle(fontSize: 11, color: Colors.white, fontWeight: FontWeight.w800))),
                              const SizedBox(width: 8),
                              Text(t, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800)),
                            ]),
                          );

                      final cnt = counted(tab);
                      final d = diff(tab);
                      final exp = expected(tab);
                      final isTouched = touched(tab);
                      final good = isTouched && d.abs() <= 0.004;
                      final r = retiro(tab);
                      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        if (savedRows.isNotEmpty) ...[
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                            decoration: BoxDecoration(color: Colors.green.withAlpha(26), borderRadius: BorderRadius.circular(10), border: Border.all(color: Colors.green.shade600)),
                            child: Row(children: [
                              Icon(Icons.check_circle_rounded, size: 20, color: Colors.green.shade700),
                              const SizedBox(width: 8),
                              const Expanded(child: Text('Este día ya tiene un cuadre guardado. Si guardas otro, lo reemplaza.', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600))),
                              TextButton.icon(
                                onPressed: () => showCuadrePrintSheet(
                                  context,
                                  date: date,
                                  by: '${savedRows.first['reconciled_by'] ?? ''}',
                                  notes: savedRows.first['notes'] as String?,
                                  sections: [for (final r in savedRows) CuadreSection.fromSaved(r)],
                                ),
                                icon: const Icon(Icons.print_rounded, size: 18),
                                label: const Text('Imprimir el guardado'),
                              ),
                            ]),
                          ),
                          const SizedBox(height: 10),
                        ],
                        Row(children: [for (final c in currencies) ...[tabButton(c), if (c != currencies.last) const SizedBox(width: 8)]]),
                        const SizedBox(height: 12),
                        // 1. lo que dice el sistema
                        header('1', 'Lo que dice el sistema'),
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(color: cs.surfaceContainerHighest.withAlpha(110), borderRadius: BorderRadius.circular(12)),
                          child: Column(children: [
                            line('Saldo inicial del día', (s['opening'] as num).toDouble()),
                            line('Ingresos del día', (s['ingresos'] as num).toDouble(), sign: '+ '),
                            for (final e in (origins.entries.toList()..sort((a, b) => b.value.compareTo(a.value)))) line(e.key, e.value, sub: true),
                            line('Retiros del día', (s['retiros'] as num).toDouble(), sign: '− '),
                            const Divider(height: 14),
                            line('Debe haber en caja', exp, bold: true),
                            Align(
                              alignment: Alignment.centerLeft,
                              child: TextButton.icon(
                                style: TextButton.styleFrom(padding: EdgeInsets.zero, minimumSize: const Size(0, 28), tapTargetSize: MaterialTapTargetSize.shrinkWrap),
                                onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => IngresosEfectivoScreen(initialDate: date))),
                                icon: const Icon(Icons.list_alt_rounded, size: 16),
                                label: const Text('Ver cada ingreso en efectivo'),
                              ),
                            ),
                          ]),
                        ),
                        const SizedBox(height: 14),
                        // 2. lo que hay en la caja
                        header('2', 'Lo que hay en la caja (cuenta los billetes)'),
                        LayoutBuilder(builder: (context, cons) {
                          final ds = denominationsFor(tab);
                          Widget cell(int dn) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                Row(children: [
                                  Container(
                                    width: 30,
                                    height: 20,
                                    alignment: Alignment.center,
                                    decoration: BoxDecoration(color: colorForDenomination(tab, dn), borderRadius: BorderRadius.circular(4)),
                                    child: Text(dn >= 1000 ? '${dn ~/ 1000}K' : '$dn', style: const TextStyle(color: Colors.white, fontSize: 9, fontWeight: FontWeight.w800)),
                                  ),
                                  const SizedBox(width: 4),
                                  Expanded(
                                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                      Text(NumberFormat('#,##0', 'es').format(dn), style: const TextStyle(fontSize: 11), overflow: TextOverflow.ellipsis),
                                      if (denominationNote(tab, dn).isNotEmpty) Text(denominationNote(tab, dn), style: const TextStyle(fontSize: 9, color: Color(0xFF6B6B66)), overflow: TextOverflow.ellipsis),
                                    ]),
                                  ),
                                ]),
                                const SizedBox(height: 3),
                                TextField(
                                  controller: billCtrl[tab]![dn],
                                  keyboardType: TextInputType.number,
                                  textAlign: TextAlign.center,
                                  inputFormatters: [ThousandsInputFormatter(allowDecimal: false)],
                                  decoration: const InputDecoration(isDense: true, hintText: '0', contentPadding: EdgeInsets.symmetric(vertical: 9, horizontal: 4)),
                                  onChanged: (_) => setD(() {}),
                                ),
                              ]);
                          if (cons.maxWidth >= ds.length * 84) {
                            return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              for (var k = 0; k < ds.length; k++) ...[Expanded(child: cell(ds[k])), if (k < ds.length - 1) const SizedBox(width: 8)],
                            ]);
                          }
                          return Wrap(spacing: 8, runSpacing: 8, children: [for (final dn in ds) SizedBox(width: 86, child: cell(dn))]);
                        }),
                        const SizedBox(height: 10),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                          decoration: BoxDecoration(
                            color: (!isTouched ? cs.outline : (good ? Colors.green : Colors.orange)).withAlpha(30),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: !isTouched ? cs.outlineVariant : (good ? Colors.green.shade600 : Colors.orange.shade700)),
                          ),
                          child: Row(children: [
                            Icon(!isTouched ? Icons.calculate_outlined : (good ? Icons.check_circle_rounded : Icons.warning_amber_rounded),
                                size: 22, color: !isTouched ? cs.onSurfaceVariant : (good ? Colors.green.shade700 : Colors.orange.shade800)),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                Text('Contado ${_fmt(tab, cnt)}  ·  Debe haber ${_fmt(tab, exp)}', style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
                                Text(
                                  !isTouched
                                      ? 'Cuenta los billetes para comparar con el sistema.'
                                      : good
                                          ? 'La caja cuadra.'
                                          : (d > 0 ? 'SOBRAN ${_fmt(tab, d)} en la caja.' : 'FALTAN ${_fmt(tab, d.abs())} en la caja.'),
                                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: !isTouched ? cs.onSurfaceVariant : (good ? Colors.green.shade800 : Colors.orange.shade900)),
                                ),
                              ]),
                            ),
                          ]),
                        ),
                        const SizedBox(height: 14),
                        // 3. retiro opcional
                        header('3', 'Llevar a caja mayor (opcional)'),
                        TextField(
                          controller: amountCtrl[tab],
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          inputFormatters: [ThousandsInputFormatter()],
                          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                          decoration: InputDecoration(
                            isDense: true,
                            labelText: 'Monto que se lleva a caja mayor (${name(tab).toLowerCase()})',
                            hintText: '0 = no se retira nada',
                            errorText: r > cnt + 0.004 && isTouched ? 'Supera lo contado (${_fmt(tab, cnt)})' : null,
                            suffixIcon: cnt > 0 ? TextButton(onPressed: () => setD(() => amountCtrl[tab]!.text = formatNumberForInput(cnt)), child: const Text('Todo')) : null,
                          ),
                          onChanged: (_) => setD(() {}),
                        ),
                        if (isTouched)
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Text('Queda en caja: ${_fmt(tab, (cnt - r).clamp(0, double.infinity))}', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: Colors.green.shade800)),
                          ),
                      ]);
                    },
                  ),
                  const SizedBox(height: 10),
                  Row(children: [
                    Icon(Icons.lock_outline_rounded, size: 14, color: Theme.of(context).colorScheme.onSurfaceVariant),
                    const SizedBox(width: 4),
                    Expanded(child: ListenableBuilder(listenable: deliveredCtrl, builder: (_, __) => Text('Cuadra: ${deliveredCtrl.text}', style: TextStyle(fontSize: 11.5, color: Theme.of(context).colorScheme.onSurfaceVariant)))),
                  ]),
                  const SizedBox(height: 8),
                  Row(children: [
                    if (currencies.any((c) => retiro(c) > 0)) ...[
                      Expanded(
                        child: TextField(
                          controller: receivedCtrl,
                          textCapitalization: TextCapitalization.words,
                          decoration: const InputDecoration(isDense: true, labelText: 'Quién recibe en caja mayor *'),
                          onChanged: (_) => setD(() {}),
                        ),
                      ),
                      const SizedBox(width: 10),
                    ],
                    Expanded(
                      child: TextField(
                        controller: notesCtrl,
                        decoration: InputDecoration(isDense: true, labelText: currencies.any(hasDiff) ? 'Notas * (explica la diferencia)' : 'Notas (opcional)'),
                        onChanged: (_) => setD(() {}),
                      ),
                    ),
                  ]),
                  if (loaded != null && generalProblem() != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text('No se puede guardar. ${generalProblem()}', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Theme.of(context).colorScheme.error)),
                    ),
                ],
              ),
            ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
              child: Row(mainAxisAlignment: MainAxisAlignment.end, children: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
            TextButton.icon(
              onPressed: loaded == null || draftSections().isEmpty
                  ? null
                  : () => showCuadrePrintSheet(ctx, date: date, by: deliveredCtrl.text.trim(), receivedBy: receivedCtrl.text.trim(), notes: notesCtrl.text, sections: draftSections(), saved: false),
              icon: const Icon(Icons.print_rounded, size: 18),
              label: const Text('Imprimir'),
            ),
            ElevatedButton(
              onPressed: isSubmitting || loaded == null || generalProblem() != null
                  ? null
                  : () async {
                      setD(() => isSubmitting = true);
                      final entregas = <PettyCashMovement>[];
                      final resumen = <String>[];
                      final toPrint = draftSections(); // lo cuadrado, para imprimirlo al terminar
                      final printBy = deliveredCtrl.text.trim();
                      final printReceived = receivedCtrl.text.trim();
                      final printNotes = notesCtrl.text;
                      try {
                        final all = await summaries;
                        for (final c in currencies) {
                          if (!active(c)) continue;
                          final s = all[c]!;
                          final toSafe = retiro(c);
                          final m = await SupabaseService.insertCashReconciliation(
                            date: date,
                            currency: c,
                            openingBalance: s['opening'],
                            totalIngresos: s['ingresos'],
                            totalRetiros: s['retiros'],
                            closingBalance: s['closing'],
                            amountToSafe: toSafe,
                            deliveredBy: deliveredCtrl.text.trim(),
                            receivedBy: receivedCtrl.text.trim(),
                            notes: notesCtrl.text.trim().isEmpty ? null : notesCtrl.text.trim(),
                            countedAmount: counted(c),
                            countedBreakdown: counts(c),
                            ingresosBreakdown: s['origins'] as Map<String, double>,
                          );
                          if (m != null) entregas.add(m);
                          final dd = diff(c);
                          resumen.add('${name(c)}: ${dd.abs() <= 0.004 ? 'cuadra' : (dd > 0 ? 'sobran ${_fmt(c, dd)}' : 'faltan ${_fmt(c, dd.abs())}')}');
                        }
                      } catch (e) {
                        setD(() => isSubmitting = false);
                        if (ctx.mounted) NotificationHelper.showError(ctx, message: 'No se pudo registrar el cuadre. Intenta de nuevo.');
                        return;
                      }
                      if (ctx.mounted) Navigator.pop(ctx);
                      if (mounted) {
                        NotificationHelper.showSuccess(context, message: 'Cuadre registrado · ${resumen.join(' · ')}');
                        _load();
                        // el cuadre se puede imprimir de una vez; y si se llevó algo a caja mayor, también su comprobante
                        await showCuadrePrintSheet(context, date: date, by: printBy, receivedBy: printReceived, notes: printNotes, sections: toPrint);
                        if (entregas.isNotEmpty && mounted) Navigator.push(context, MaterialPageRoute(builder: (_) => PettyCashEntregaScreen(movements: entregas)));
                      }
                    },
              child: isSubmitting
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Text('Guardar cuadre'),
            ),
              ]),
            ),
                ]),
              ),
            ),
            const CuadresHistorialView(),
          ]),
          ),
        ),
      ),
    ));
  }
}

class _BalanceCard extends StatelessWidget {
  final String currency;
  final double amount;
  final Color color;
  final bool selected; // es el filtro activo
  final bool dimmed; // hay otro filtro activo
  final VoidCallback? onTap;
  const _BalanceCard({required this.currency, required this.amount, required this.color, this.selected = false, this.dimmed = false, this.onTap});

  @override
  Widget build(BuildContext context) {
    return Opacity(
      opacity: dimmed ? 0.55 : 1,
      child: GestureDetector(onTap: onTap, child: _card(context)),
    );
  }

  Widget _card(BuildContext context) {
    final compact = MediaQuery.of(context).size.width < 700;
    return Container(
      height: compact ? 62 : 80, // las dos tarjetas siempre del mismo tamaño
      padding: EdgeInsets.symmetric(horizontal: compact ? 12 : 16, vertical: compact ? 8 : 12),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [color, color.withAlpha(180)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(compact ? 12 : 16),
        border: selected ? Border.all(color: Colors.white, width: 3) : null,
        boxShadow: selected ? [BoxShadow(color: color.withAlpha(140), blurRadius: 10, offset: const Offset(0, 3))] : null,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(currency == 'USD' ? 'Dólares' : 'Pesos colombianos',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white70, fontSize: 11)),
          const SizedBox(height: 2),
          // una sola línea: si el monto es largo se reduce en vez de pasar a otro renglón
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(_fmt(currency, amount),
                maxLines: 1,
                style: TextStyle(color: Colors.white, fontSize: compact ? 18 : 20, fontWeight: FontWeight.w800)),
          ),
        ],
      ),
    );
  }
}

class _MovementTile extends StatelessWidget {
  final PettyCashMovement movement;
  const _MovementTile({required this.movement});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isIngreso = movement.type == PettyCashType.ingreso;
    final color = isIngreso
        ? Colors.green
        : movement.type == PettyCashType.retiro
            ? cs.error
            : Colors.blueGrey;
    final icon = isIngreso
        ? Icons.add_circle_outline_rounded
        : movement.type == PettyCashType.retiro
            ? Icons.remove_circle_outline_rounded
            : Icons.lock_outline_rounded;
    final delivererName =
        movement.deliveredBy ?? movement.deliveredBySellerName ?? movement.sellerName;
    final receiverName = movement.receivedBy ?? movement.receivedBySellerName;

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        leading: Icon(icon, color: color),
        title: Text(
          movement.type.label +
              (movement.receiptNumber != null ? ' N° ${movement.receiptNumber!.toString().padLeft(4, '0')}' : ''),
          style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
        ),
        subtitle: Text(
          [
            _dateFmt.format(movement.movementDate),
            if (movement.currency == 'COP' && movement.exchangeRate != null)
              'Tasa: ${_intFmt.format(movement.exchangeRate)}',
            if (delivererName != null && delivererName.isNotEmpty) 'De: $delivererName',
            if (receiverName != null && receiverName.isNotEmpty) 'A: $receiverName',
            if (movement.fromBank && movement.bankAccountLabel != null) 'Cuenta: ${movement.bankAccountLabel}',
            if (movement.concept != null && movement.concept!.isNotEmpty) movement.concept!,
            if (movement.notes != null && movement.notes!.isNotEmpty) 'Nota: ${movement.notes}',
          ].join(' · '),
          style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
        ),
        trailing: Text(
          '${isIngreso ? '+' : '-'}${_fmt(movement.currency, movement.amount)}',
          style: TextStyle(fontWeight: FontWeight.w800, color: color, fontSize: 13),
        ),
        onTap: movement.fromBank
            ? () => showDialog(
                  context: context,
                  builder: (_) => AlertDialog(
                    title: const Text('Gasto en Bs'),
                    content: Text(
                      'Este gasto se pagó desde una cuenta de Bancos, no desde la caja en efectivo.\n\n'
                      '${_dateFmt.format(movement.movementDate)}\n'
                      '${movement.bankAccountLabel != null ? 'Cuenta: ${movement.bankAccountLabel}\n' : ''}'
                      '${movement.concept ?? ''}\n'
                      '${_fmt('VES', movement.amount)}'
                      '${movement.notes != null && movement.notes!.isNotEmpty ? '\nNota: ${movement.notes}' : ''}',
                    ),
                    actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cerrar'))],
                  ),
                )
            : () async {
          if (movement.type != PettyCashType.depositoCajaFuerte) {
            Navigator.push(context, MaterialPageRoute(builder: (_) => PettyCashReceiptScreen(movement: movement)));
            return;
          }
          // la entrega de la otra moneda del mismo cuadre (guardadas casi al mismo tiempo) va en el mismo comprobante
          final day = await SupabaseService.getPettyCashMovements(date: movement.movementDate);
          final mine = movement.createdAt;
          final same = [
            for (final m in day)
              if (m.type == PettyCashType.depositoCajaFuerte &&
                  (m.id == movement.id || (mine != null && m.createdAt != null && m.createdAt!.difference(mine).inMinutes.abs() < 2 && m.receivedBy == movement.receivedBy)))
                m,
          ];
          if (context.mounted) Navigator.push(context, MaterialPageRoute(builder: (_) => PettyCashEntregaScreen(movements: same.isEmpty ? [movement] : same)));
        },
      ),
    );
  }
}


/// Conceptos que aparecen al registrar un retiro: agregar, renombrar, desactivar o eliminar.
class _RetiroConceptsDialog extends StatefulWidget {
  final String kind;
  const _RetiroConceptsDialog({this.kind = 'retiro'});

  @override
  State<_RetiroConceptsDialog> createState() => _RetiroConceptsDialogState();
}

class _RetiroConceptsDialogState extends State<_RetiroConceptsDialog> {
  List<Map<String, dynamic>> _items = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final l = await SupabaseService.getRetiroConcepts(kind: widget.kind);
      if (mounted) setState(() { _items = l; _loading = false; });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _run(Future<void> Function() f) async {
    try {
      await f();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No se pudo guardar el cambio')));
    }
    await _load();
  }

  Future<void> _edit([Map<String, dynamic>? t]) async {
    final c = TextEditingController(text: t?['name'] as String? ?? '');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(t == null ? 'Nuevo concepto' : 'Editar concepto'),
        content: TextField(controller: c, autofocus: true, textCapitalization: TextCapitalization.sentences, decoration: const InputDecoration(labelText: 'Nombre')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Guardar')),
        ],
      ),
    );
    if (ok != true || c.text.trim().isEmpty) return;
    await _run(() => SupabaseService.saveRetiroConcept(id: (t?['id'] as num?)?.toInt(), name: c.text.trim(), kind: widget.kind));
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return AlertDialog(
      title: Text(widget.kind == 'ingreso' ? 'Tipos de ingreso' : 'Conceptos de retiro'),
      content: SizedBox(
        width: 420,
        child: _loading
            ? const SizedBox(height: 80, child: Center(child: CircularProgressIndicator()))
            : Column(mainAxisSize: MainAxisSize.min, children: [
                Flexible(
                  child: ListView(shrinkWrap: true, children: [
                    for (final t in _items)
                      ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text(t['name'] as String, style: TextStyle(fontWeight: FontWeight.w600, color: t['active'] == true ? null : cs.onSurfaceVariant)),
                        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                          IconButton(tooltip: 'Editar', icon: const Icon(Icons.edit_outlined, size: 19), onPressed: () => _edit(t)),
                          IconButton(
                            tooltip: 'Eliminar',
                            icon: Icon(Icons.delete_outline_rounded, size: 19, color: cs.error),
                            onPressed: () => _run(() => SupabaseService.deleteRetiroConcept((t['id'] as num).toInt())),
                          ),
                          Switch(value: t['active'] == true, onChanged: (v) => _run(() => SupabaseService.setRetiroConceptActive((t['id'] as num).toInt(), v))),
                        ]),
                      ),
                  ]),
                ),
                const SizedBox(height: 8),
                Align(alignment: Alignment.centerLeft, child: TextButton.icon(onPressed: () => _edit(), icon: const Icon(Icons.add_rounded), label: const Text('Agregar concepto'))),
              ]),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cerrar'))],
    );
  }
}
