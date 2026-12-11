import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import '../services/supabase_service.dart';
import '../utils/thousands_formatter.dart';
import '../utils/rif_search.dart' show textMatches;
import '../widgets/pager_bar.dart';
import 'cobranza_register_screen.dart' show fmtMoney;

enum _SortField { registered, date, amount }

/// Caja mayor: el efectivo que se lleva desde la Caja principal (o a ella). Todo traspaso queda reflejado en las dos cajas.
class CajaMayorView extends StatefulWidget {
  const CajaMayorView({super.key});

  @override
  State<CajaMayorView> createState() => _CajaMayorViewState();
}

class _CajaMayorViewState extends State<CajaMayorView> {
  static final _date = DateFormat('dd/MM/yyyy');
  bool _loading = true;
  String? _error;
  double _usd = 0, _cop = 0;
  List<Map<String, dynamic>> _rows = const [];
  String? _currency; // filtro
  int _pageSize = 10;
  int _page = 0;
  final _searchCtrl = TextEditingController();
  String _searchQuery = '';
  String? _filterPerson;
  DateTime? _filterDate;
  _SortField _sortField = _SortField.registered;
  bool _sortAscending = false;
  static final _dateFmt = DateFormat('dd/MM/yyyy');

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
    try {
      final d = await SupabaseService.getCajaMayor();
      if (!mounted) return;
      setState(() {
        _usd = (d['usd'] as num?)?.toDouble() ?? 0;
        _cop = (d['cop'] as num?)?.toDouble() ?? 0;
        _rows = [for (final m in (d['movements'] as List? ?? const [])) Map<String, dynamic>.from(m as Map)];
        _loading = false;
        _error = null;
      });
    } catch (e) {
      if (mounted) setState(() { _loading = false; _error = 'No se pudo cargar la Caja mayor'; });
    }
  }

  void _msg(String t) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t)));
  }

  String _err(Object e) {
    final t = '$e';
    final m = RegExp(r'message: ([^,}]+)').firstMatch(t);
    return m?.group(1)?.trim() ?? 'No se pudo completar la acción';
  }

  Future<void> _dialog(bool ingreso) async {
    final amount = TextEditingController();
    final rate = TextEditingController();
    final person = TextEditingController();
    final note = TextEditingController();
    double? companyRate;
    try {
      companyRate = (await SupabaseService.getCobranzaRates()).cop;
    } catch (_) {}
    if (!mounted) return;
    var currency = 'USD';
    var withPrincipal = true;
    var date = DateTime.now();
    String? error;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: Text(ingreso ? 'Ingreso a la Caja mayor' : 'Retiro de la Caja mayor'),
          content: SizedBox(
            width: 400,
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                SegmentedButton<String>(
                  showSelectedIcon: false,
                  segments: const [ButtonSegment(value: 'USD', label: Text('Dólares')), ButtonSegment(value: 'COP', label: Text('Pesos'))],
                  selected: {currency},
                  onSelectionChanged: (s) => setD(() => currency = s.first),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: amount,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')), ThousandsInputFormatter()],
                  decoration: InputDecoration(labelText: 'Monto (${currency == 'USD' ? 'USD' : 'COP'})', border: const OutlineInputBorder(), isDense: true),
                ),
                // entre las dos cajas no hay cambio de moneda: la tasa solo sirve para valorar los pesos en dólares y se toma sola; si no hay, se pide.
                if (currency == 'COP' && withPrincipal && companyRate != null && companyRate! > 0)
                  const SizedBox.shrink() // la tasa del día se toma sola: no hace falta mostrar nada
                else if (currency == 'COP') ...[
                  const SizedBox(height: 10),
                  TextField(
                    controller: rate,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: InputDecoration(
                      labelText: 'Tasa del día (pesos por \$1)',
                      helperText: withPrincipal ? 'Solo para valorar estos pesos en dólares: no se cambian a dólares' : null,
                      border: const OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ],
                const SizedBox(height: 6),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  value: withPrincipal,
                  title: Text(ingreso ? 'Viene de la Caja principal' : 'Va a la Caja principal', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                  subtitle: Text(ingreso ? 'Sale de la Caja principal y entra aquí: se ve en las dos cajas.' : 'Sale de aquí y entra a la Caja principal: se ve en las dos cajas.', style: const TextStyle(fontSize: 11.5)),
                  onChanged: (v) => setD(() => withPrincipal = v),
                ),
                const SizedBox(height: 6),
                TextField(controller: person, decoration: InputDecoration(labelText: ingreso ? 'Quién entrega (opcional)' : 'Quién recibe (opcional)', border: const OutlineInputBorder(), isDense: true)),
                const SizedBox(height: 10),
                TextField(controller: note, decoration: const InputDecoration(labelText: 'Nota (opcional)', border: OutlineInputBorder(), isDense: true)),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: () async {
                    final d = await showDatePicker(context: ctx, initialDate: date, firstDate: DateTime(2020), lastDate: DateTime.now().add(const Duration(days: 1)));
                    if (d != null) setD(() => date = d);
                  },
                  icon: const Icon(Icons.calendar_today_rounded, size: 16),
                  label: Text(_date.format(date)),
                ),
                if (error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(error!, style: TextStyle(color: Theme.of(ctx).colorScheme.error, fontSize: 12.5))),
              ]),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
            FilledButton(
              onPressed: () {
                final a = parseFormattedNumber(amount.text);
                final r = parseFormattedNumber(rate.text) ?? ((withPrincipal && companyRate != null && companyRate! > 0) ? companyRate : null);
                if (a == null || a <= 0) return setD(() => error = 'Escribe el monto');
                if (currency == 'COP' && (r == null || r <= 0)) return setD(() => error = 'Escribe la tasa de los pesos');
                Navigator.pop(ctx, true);
              },
              child: const Text('Guardar'),
            ),
          ],
        ),
      ),
    );
    if (ok != true) return;
    try {
      await SupabaseService.cajaMayorAdd(
        type: ingreso ? 'ingreso' : 'retiro',
        currency: currency,
        amount: parseFormattedNumber(amount.text)!,
        rate: currency == 'COP' ? (parseFormattedNumber(rate.text) ?? ((withPrincipal && companyRate != null && companyRate! > 0) ? companyRate : null)) : null,
        concept: note.text,
        person: person.text,
        date: date,
        withPrincipal: withPrincipal,
      );
      _msg(ingreso ? 'Ingreso registrado' : 'Retiro registrado');
      await _load();
    } catch (e) {
      _msg(_err(e));
    }
  }

  Future<void> _delete(Map<String, dynamic> m) async {
    final linked = m['petty_cash_id'] != null;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('¿Eliminar este movimiento?'),
        content: Text(linked ? 'Es un traspaso con la Caja principal: también se elimina su otra cara allá y los saldos de las dos cajas vuelven a como estaban.' : 'El saldo de la Caja mayor vuelve a como estaba.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('No')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Eliminar')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await SupabaseService.cajaMayorDelete((m['id'] as num).toInt());
      _msg('Movimiento eliminado');
      await _load();
    } catch (e) {
      _msg(_err(e));
    }
  }

  String? _personOf(Map<String, dynamic> m) {
    final p = (m['person'] ?? (m['type'] == 'ingreso' ? m['delivered_by'] : m['received_by']))?.toString();
    return (p ?? '').trim().isEmpty ? null : p;
  }

  bool _sameDay(DateTime? a, DateTime? b) => a != null && b != null && a.year == b.year && a.month == b.month && a.day == b.day;

  bool _matchesSearch(Map<String, dynamic> m) {
    final q = _searchQuery.trim();
    final haystack = [m['concept'], _personOf(m), m['amount']].where((v) => v != null).join(' ');
    return textMatches(haystack, q);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) return Center(child: Text(_error!));
    final personOptions = {for (final m in _rows) if (_personOf(m) != null) _personOf(m)!}.toList()..sort();
    var list = [
      for (final m in _rows)
        if (_currency == null || m['currency'] == _currency)
          if (_filterPerson == null || _personOf(m) == _filterPerson)
            if (_filterDate == null || _sameDay(DateTime.tryParse('${m['movement_date']}'), _filterDate))
              if (_searchQuery.trim().isEmpty || _matchesSearch(m))
                m
    ];
    switch (_sortField) {
      case _SortField.registered:
        // ya viene ordenado por registro (más reciente primero) desde get_caja_mayor: ascendente = al revés.
        if (_sortAscending) list = list.reversed.toList();
      case _SortField.date:
        list.sort((a, b) => '${a['movement_date']}'.compareTo('${b['movement_date']}'));
        if (!_sortAscending) list = list.reversed.toList();
      case _SortField.amount:
        list.sort((a, b) => (a['amount'] as num).compareTo(b['amount'] as num));
        if (!_sortAscending) list = list.reversed.toList();
    }
    final page = PagerBar.clampPage(_page, list.length, _pageSize);
    final from = page * _pageSize;
    final shown = list.skip(from).take(_pageSize).toList();
    Widget card(String label, String value, List<Color> colors, String cur) => Expanded(
          child: GestureDetector(
            onTap: () => setState(() { _currency = _currency == cur ? null : cur; _page = 0; }),
            child: Container(
              height: 80,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              decoration: BoxDecoration(
                gradient: LinearGradient(colors: colors),
                borderRadius: BorderRadius.circular(14),
                border: _currency == cur ? Border.all(color: Colors.white, width: 3) : null,
              ),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.center, children: [
                Text(label, style: const TextStyle(color: Colors.white70, fontSize: 12)),
                const SizedBox(height: 2),
                FittedBox(fit: BoxFit.scaleDown, child: Text(value, style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w800))),
              ]),
            ),
          ),
        );
    return Column(children: [
      Expanded(
        child: RefreshIndicator(
          onRefresh: _load,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1100),
              child: ListView(physics: const AlwaysScrollableScrollPhysics(), padding: const EdgeInsets.fromLTRB(16, 12, 16, 24), children: [
                Row(children: [
                  card('Caja mayor · Dólares', fmtMoney(_usd, 'USD'), const [Color(0xFF1B5E20), Color(0xFF66A36B)], 'USD'),
                  const SizedBox(width: 10),
                  card('Caja mayor · Pesos colombianos', fmtMoney(_cop, 'COP'), const [Color(0xFF5E2B7A), Color(0xFFA56BC4)], 'COP'),
                ]),
                const SizedBox(height: 12),
                Row(children: [
                  Expanded(child: OutlinedButton.icon(onPressed: () => _dialog(true), icon: const Icon(Icons.add_circle_outline_rounded), label: const Text('Ingreso'))),
                  const SizedBox(width: 10),
                  Expanded(child: OutlinedButton.icon(onPressed: () => _dialog(false), icon: const Icon(Icons.remove_circle_outline_rounded), label: const Text('Retiro'))),
                ]),
                const SizedBox(height: 16),
                const Text('Movimientos', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
                const SizedBox(height: 10),
                Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                  SizedBox(
                    width: 280,
                    child: TextField(
                      controller: _searchCtrl,
                      decoration: InputDecoration(
                        isDense: true,
                        prefixIcon: const Icon(Icons.search_rounded, size: 20),
                        hintText: 'Buscar concepto, persona o monto',
                        suffixIcon: _searchQuery.isEmpty
                            ? null
                            : IconButton(
                                icon: const Icon(Icons.clear_rounded, size: 18),
                                onPressed: () {
                                  _searchCtrl.clear();
                                  setState(() { _searchQuery = ''; _page = 0; });
                                },
                              ),
                      ),
                      onChanged: (v) => setState(() { _searchQuery = v; _page = 0; }),
                    ),
                  ),
                  if (personOptions.isNotEmpty)
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 200),
                      child: DropdownButtonFormField<String?>(
                        initialValue: _filterPerson,
                        isDense: true,
                        isExpanded: true,
                        decoration: const InputDecoration(isDense: true, border: OutlineInputBorder(), hintText: 'Persona'),
                        items: [
                          const DropdownMenuItem<String?>(value: null, child: Text('Todas')),
                          for (final p in personOptions) DropdownMenuItem<String?>(value: p, child: Text(p, overflow: TextOverflow.ellipsis)),
                        ],
                        onChanged: (v) => setState(() { _filterPerson = v; _page = 0; }),
                      ),
                    ),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact, padding: const EdgeInsets.symmetric(horizontal: 10)),
                    icon: const Icon(Icons.calendar_today_rounded, size: 15),
                    label: Text(_filterDate == null ? 'Fecha' : _dateFmt.format(_filterDate!)),
                    onPressed: () async {
                      final picked = await showDatePicker(context: context, initialDate: _filterDate ?? DateTime.now(), firstDate: DateTime(2020), lastDate: DateTime.now());
                      if (picked != null) setState(() { _filterDate = picked; _page = 0; });
                    },
                  ),
                  if (_filterDate != null)
                    IconButton(
                      icon: const Icon(Icons.close_rounded, size: 18),
                      tooltip: 'Quitar filtro de fecha',
                      onPressed: () => setState(() { _filterDate = null; _page = 0; }),
                    ),
                  DropdownButton<_SortField>(
                    value: _sortField,
                    isDense: true,
                    underline: const SizedBox.shrink(),
                    items: const [
                      DropdownMenuItem(value: _SortField.registered, child: Text('Ordenar: registro reciente')),
                      DropdownMenuItem(value: _SortField.date, child: Text('Ordenar: fecha del movimiento')),
                      DropdownMenuItem(value: _SortField.amount, child: Text('Ordenar: monto')),
                    ],
                    onChanged: (v) => setState(() { _sortField = v ?? _SortField.registered; _page = 0; }),
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: _sortAscending ? 'Ascendente' : 'Descendente',
                    icon: Icon(_sortAscending ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded),
                    onPressed: () => setState(() => _sortAscending = !_sortAscending),
                  ),
                ]),
                const SizedBox(height: 8),
                if (list.isEmpty) Padding(padding: const EdgeInsets.all(24), child: Center(child: Text('Sin movimientos que coincidan', style: TextStyle(color: cs.onSurfaceVariant)))),
                for (final m in shown)
                  Builder(builder: (_) {
                    final ing = m['type'] == 'ingreso';
                    final cur = '${m['currency']}';
                    final amt = (m['amount'] as num).toDouble();
                    final d = DateTime.tryParse('${m['movement_date']}');
                    final other = ing ? m['delivered_by'] : m['received_by'];
                    return Card(
                      margin: const EdgeInsets.only(bottom: 8),
                      child: ListTile(
                        dense: true,
                        leading: Icon(ing ? Icons.add_circle_outline_rounded : Icons.remove_circle_outline_rounded, color: ing ? const Color(0xFF2E7D32) : cs.error),
                        title: Text('${ing ? 'Ingreso' : 'Retiro'} · ${m['concept'] ?? ''}', style: const TextStyle(fontWeight: FontWeight.w700), maxLines: 2, overflow: TextOverflow.ellipsis),
                        subtitle: Text([
                          if (d != null) _date.format(d),
                          if (m['exchange_rate'] != null) 'Tasa ${NumberFormat('#,##0.##', 'es').format(m['exchange_rate'])}',
                          if ((other ?? '').toString().isNotEmpty) '${ing ? 'De' : 'A'}: $other',
                          if (m['petty_cash_id'] != null) (ing ? 'Desde Caja principal' : 'Hacia Caja principal'),
                          if (m['cambio_id'] != null) 'Cambio N° ${m['cambio_id']}',
                        ].join(' · '), style: const TextStyle(fontSize: 12)),
                        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                          Text('${ing ? '+' : '-'}${fmtMoney(amt, cur)}', style: TextStyle(fontWeight: FontWeight.w800, color: ing ? const Color(0xFF2E7D32) : cs.error)),
                          if (m['cambio_id'] == null)
                            IconButton(tooltip: 'Eliminar', icon: const Icon(Icons.delete_outline_rounded, size: 19), onPressed: () => _delete(m)),
                        ]),
                      ),
                    );
                  }),
              ]),
            ),
          ),
        ),
      ),
      if (list.isNotEmpty)
        PagerBar(
          total: list.length,
          pageSize: _pageSize,
          page: page,
          itemsLabel: 'Movimientos',
          sizes: const [5, 10, 20, 50],
          onPageSizeChanged: (v) => setState(() { _pageSize = v; _page = 0; }),
          onPageChanged: (p) => setState(() => _page = p),
        ),
    ]);
  }
}
