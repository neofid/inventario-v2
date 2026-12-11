import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../providers/inventory_provider.dart';
import 'reports/cutoff_report_screen.dart' show loadCutoffData, CutoffReportScreen;
import '../services/accounting_export.dart';
import '../services/accounting_service.dart';
import '../utils/thousands_formatter.dart';
import '../widgets/pager_bar.dart';
import 'accounting_common.dart';
import 'accounting_reports.dart';
import 'accounting_setup.dart';

/// Módulo de Contabilidad: asientos (diario), mayor, balance de comprobación, estados financieros,
/// plan de cuentas, períodos, conciliación con los demás módulos y configuración.
class AccountingScreen extends StatefulWidget {
  const AccountingScreen({super.key});

  @override
  State<AccountingScreen> createState() => _AccountingScreenState();
}

class _AccountingScreenState extends State<AccountingScreen> with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(length: 8, vsync: this);
  final _tick = ValueNotifier<int>(0);
  Map<String, dynamic>? _settings;
  List<Map<String, dynamic>> _accounts = [];
  String? _error;

  @override
  void initState() {
    super.initState();
    _boot();
  }

  @override
  void dispose() {
    _tabs.dispose();
    _tick.dispose();
    super.dispose();
  }

  Future<void> _boot() async {
    try {
      final s = await AccountingService.init();
      final a = await AccountingService.accounts();
      if (!mounted) return;
      setState(() {
        _settings = s;
        _accounts = a;
        _error = null;
      });
      _tick.value++;
    } catch (e) {
      if (mounted) setState(() => _error = AccountingService.errorText(e));
    }
  }

  AcctShared get _sh => AcctShared(accounts: _accounts, settings: _settings ?? const {}, reload: _boot, tick: _tick);

  Future<void> _pickStart() async {
    final now = DateTime.now();
    final d = await showDatePicker(
      context: context,
      initialDate: _sh.start ?? DateTime(now.year, now.month, 1),
      firstDate: DateTime(2020),
      lastDate: DateTime(now.year + 1),
      helpText: 'Fecha de inicio de la contabilidad',
    );
    if (d == null) return;
    try {
      await AccountingService.setStartDate(d);
      await _boot();
    } catch (e) {
      if (mounted) acctSnack(context, AccountingService.errorText(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Contabilidad'),
        bottom: TabBar(
          controller: _tabs,
          isScrollable: true,
          tabAlignment: TabAlignment.start,
          tabs: const [
            Tab(text: 'Asientos'),
            Tab(text: 'Mayor'),
            Tab(text: 'Balance de comprobación'),
            Tab(text: 'Estados financieros'),
            Tab(text: 'Plan de cuentas'),
            Tab(text: 'Cierre mensual'),
            Tab(text: 'Conciliación'),
            Tab(text: 'Configuración'),
          ],
        ),
      ),
      body: _error != null
          ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(_error!, textAlign: TextAlign.center)))
          : _settings == null
              ? const Center(child: CircularProgressIndicator())
              : Column(children: [
                  if (_sh.start == null)
                    Container(
                      width: double.infinity,
                      margin: const EdgeInsets.fromLTRB(12, 10, 12, 0),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(color: cs.tertiaryContainer, borderRadius: BorderRadius.circular(12)),
                      child: Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 12, runSpacing: 6, children: [
                        const Icon(Icons.flag_rounded),
                        const Text('Para empezar, define desde qué fecha se lleva la contabilidad en el sistema.', style: TextStyle(fontWeight: FontWeight.w700)),
                        FilledButton.icon(onPressed: _pickStart, icon: const Icon(Icons.event_rounded, size: 18), label: const Text('Elegir fecha de inicio')),
                      ]),
                    ),
                  Expanded(
                    child: TabBarView(controller: _tabs, children: [
                      _AsientosTab(sh: _sh),
                      MayorTab(sh: _sh),
                      TrialTab(sh: _sh),
                      EstadosTab(sh: _sh),
                      PlanTab(sh: _sh),
                      _CierreMensualTab(sh: _sh),
                      ConciliacionTab(sh: _sh),
                      ConfigTab(sh: _sh, pickStart: _pickStart),
                    ]),
                  ),
                ]),
    );
  }
}

// ───────────────────────── Asientos (Libro Diario) ─────────────────────────

/// Cierre mensual: primero se revisan los saldos al corte (y se cierra el mes), después se ve qué meses están abiertos o bloqueados.
class _CierreMensualTab extends StatefulWidget {
  final AcctShared sh;
  const _CierreMensualTab({required this.sh});

  @override
  State<_CierreMensualTab> createState() => _CierreMensualTabState();
}

class _CierreMensualTabState extends State<_CierreMensualTab> {
  String _view = 'saldos';

  @override
  Widget build(BuildContext context) {
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
        child: Align(
          alignment: Alignment.centerLeft,
          child: SegmentedButton<String>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: 'saldos', label: Text('1. Saldos al corte'), icon: Icon(Icons.fact_check_outlined, size: 18)),
              ButtonSegment(value: 'meses', label: Text('2. Meses'), icon: Icon(Icons.lock_clock_outlined, size: 18)),
            ],
            selected: {_view},
            onSelectionChanged: (s) => setState(() => _view = s.first),
          ),
        ),
      ),
      Expanded(
        child: IndexedStack(index: _view == 'saldos' ? 0 : 1, children: [
          CutoffReportScreen(embedded: true, onClosed: () => widget.sh.reload()),
          PeriodosTab(sh: widget.sh),
        ]),
      ),
    ]);
  }
}

class _AsientosTab extends StatefulWidget {
  final AcctShared sh;
  const _AsientosTab({required this.sh});

  @override
  State<_AsientosTab> createState() => _AsientosTabState();
}

class _AsientosTabState extends State<_AsientosTab> {
  List<Map<String, dynamic>> _rows = [];
  int _total = 0;
  int _page = 0;
  int _pageSize = PagerBar.initialSize(20);
  String _kind = '';
  DateTime? _from, _to;
  final _search = TextEditingController();
  bool _loading = true;
  bool _syncing = false;

  @override
  void initState() {
    super.initState();
    widget.sh.tick.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    widget.sh.tick.removeListener(_load);
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (!mounted) return;
    setState(() => _loading = true);
    try {
      final r = await AccountingService.entries(from: _from, to: _to, search: _search.text, kind: _kind, limit: _pageSize, offset: _page * _pageSize);
      if (!mounted) return;
      setState(() {
        _rows = [for (final x in (r['rows'] as List)) Map<String, dynamic>.from(x as Map)];
        _total = (r['total'] as num).toInt();
        _loading = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() => _loading = false);
        acctSnack(context, AccountingService.errorText(e));
      }
    }
  }

  void _filtersChanged() {
    _page = 0;
    _load();
  }

  Future<void> _sync() async {
    setState(() => _syncing = true);
    try {
      final r = await AccountingService.sync();
      if (!mounted) return;
      final n = (r['nuevos'] as num).toInt(), a = (r['anulados'] as num).toInt();
      acctSnack(context, n == 0 && a == 0 ? 'Todo está al día: no hay asientos nuevos.' : 'Se generaron $n asientos nuevos${a > 0 ? ' y se anularon $a que cambiaron en su documento' : ''}.');
      await widget.sh.reload();
    } catch (e) {
      if (mounted) acctSnack(context, AccountingService.errorText(e));
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  Future<void> _new() async {
    final ok = await showDialog<bool>(context: context, builder: (_) => _EntryDialog(accounts: widget.sh.accounts));
    if (ok == true) {
      await widget.sh.reload();
    }
  }

  /// Asistente de saldos iniciales: arma el asiento de apertura con los saldos de hoy (caja, bancos, cuentas por cobrar, inventario y cuentas por pagar).
  /// La diferencia va a "Saldos iniciales por conciliar" para que la revise el contador. Todo se puede editar antes de registrar.
  Future<void> _opening() async {
    final inv = Provider.of<InventoryProvider>(context, listen: false);
    acctSnack(context, 'Calculando los saldos de hoy…');
    try {
      final d = await loadCutoffData(inv);
      final accts = widget.sh.accounts;
      int? byCode(String code) {
        for (final a in accts) {
          if ('${a['code']}' == code) return (a['id'] as num).toInt();
        }
        return null;
      }

      int? byName(String label) {
        final l = label.toLowerCase();
        for (final a in accts) {
          if ('${a['code']}'.startsWith('1.1.02.') && '${a['name']}'.toLowerCase().contains(l)) return (a['id'] as num).toInt();
        }
        return null;
      }

      final lines = <Map<String, dynamic>>[];
      void add(int? acc, double debit, double credit) {
        if (debit.abs() < 0.005 && credit.abs() < 0.005) return;
        lines.add({'a': acc, 'd': debit, 'c': credit});
      }

      add(byCode('1.1.01.01'), d.cash['USD'] ?? 0, 0);
      for (final b in d.banks) {
        final usd = b['usd'] as double;
        add(byName('${b['account']}') ?? byCode('1.1.02.94'), usd > 0 ? usd : 0, usd < 0 ? -usd : 0);
      }
      add(byCode('1.1.03.01'), d.cxcTotal, 0);
      add(byCode('1.1.04.01'), d.inventoryTotal, 0);
      add(byCode('2.1.01.01'), 0, d.cxpTotal);
      final debit = lines.fold<double>(0, (s, l) => s + (l['d'] as double));
      final credit = lines.fold<double>(0, (s, l) => s + (l['c'] as double));
      final diff = debit - credit;
      add(byCode('3.1.02'), diff < 0 ? -diff : 0, diff > 0 ? diff : 0);
      if (!mounted) return;
      final ok = await showDialog<bool>(
        context: context,
        builder: (_) => _EntryDialog(
          accounts: accts,
          initialKind: 'apertura',
          initialDescription: 'Saldos iniciales al ${DateFormat('dd/MM/yyyy').format(d.at)}',
          initialLines: lines,
        ),
      );
      if (ok == true) await widget.sh.reload();
    } catch (e) {
      if (mounted) acctSnack(context, AccountingService.errorText(e));
    }
  }

  Future<void> _reverse(Map<String, dynamic> e) async {
    final c = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Anular el asiento N° ${e['number']}'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('El asiento no se borra: se crea un asiento contrario que lo deja en cero, y los dos quedan a la vista.', style: TextStyle(fontSize: 13)),
          const SizedBox(height: 10),
          TextField(controller: c, autofocus: true, decoration: const InputDecoration(labelText: 'Motivo')),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Anular')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await AccountingService.reverse((e['id'] as num).toInt(), c.text.trim());
      await widget.sh.reload();
    } catch (err) {
      if (mounted) acctSnack(context, AccountingService.errorText(err));
    }
  }

  Future<void> _print() async {
    try {
      final r = await AccountingService.entries(from: _from, to: _to, search: _search.text, kind: _kind, limit: 5000, offset: 0, asc: true);
      final rows = <List<String>>[];
      for (final e in (r['rows'] as List)) {
        final m = Map<String, dynamic>.from(e as Map);
        var first = true;
        for (final l in (m['lines'] as List)) {
          final ln = Map<String, dynamic>.from(l as Map);
          rows.add([
            first ? '${m['number']}' : '',
            first ? adate(m['entry_date']) : '',
            first ? '${m['description']}${m['reversed'] == true ? ' (ANULADO)' : ''}' : '',
            '${ln['code']} ${ln['name']}',
            an(ln['debit']) > 0 ? am(an(ln['debit'])) : '',
            an(ln['credit']) > 0 ? am(an(ln['credit'])) : '',
          ]);
          first = false;
        }
      }
      if (!mounted) return;
      final range = '${_from == null ? 'inicio' : adm(_from!)} al ${_to == null ? 'hoy' : adm(_to!)}';
      await AccountingExport.show(context, title: 'Libro Diario', subtitle: range, filename: 'libro-diario', headers: const ['N°', 'Fecha', 'Descripción', 'Cuenta', 'Debe', 'Haber'], rows: rows, firstRightCol: 4, landscape: true);
    } catch (e) {
      if (mounted) acctSnack(context, AccountingService.errorText(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final info = widget.sh.settings['last_sync_info'] as Map?;
    final lastSync = apd(widget.sh.settings['last_sync'])?.toLocal();
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
        child: Wrap(spacing: 8, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
          SizedBox(
            width: 210,
            height: 38,
            child: TextField(
              controller: _search,
              style: const TextStyle(fontSize: 13),
              decoration: const InputDecoration(isDense: true, prefixIcon: Icon(Icons.search_rounded, size: 18), hintText: 'Buscar asiento o cuenta', border: OutlineInputBorder()),
              onSubmitted: (_) => _filtersChanged(),
            ),
          ),
          DropdownButtonHideUnderline(
            child: DropdownButton<String>(
              value: _kind,
              isDense: true,
              items: [
                const DropdownMenuItem(value: '', child: Text('Todos los tipos')),
                for (final e in kindLabels.entries) DropdownMenuItem(value: e.key, child: Text(e.value)),
              ],
              onChanged: (v) {
                _kind = v ?? '';
                _filtersChanged();
              },
            ),
          ),
          DateBtn(label: 'Desde', date: _from, onChanged: (d) {
            _from = d;
            _filtersChanged();
          }),
          DateBtn(label: 'Hasta', date: _to, onChanged: (d) {
            _to = d;
            _filtersChanged();
          }),
          FilledButton.tonalIcon(
            onPressed: _syncing ? null : _sync,
            icon: _syncing ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.sync_rounded, size: 18),
            label: const Text('Generar asientos'),
          ),
          OutlinedButton.icon(onPressed: _opening, icon: const Icon(Icons.flag_outlined, size: 18), label: const Text('Saldos iniciales')),
          FilledButton.icon(onPressed: _new, icon: const Icon(Icons.add_rounded, size: 18), label: const Text('Nuevo asiento')),
          IconButton(tooltip: 'Imprimir / exportar', onPressed: _print, icon: const Icon(Icons.print_rounded)),
        ]),
      ),
      if (lastSync != null)
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 0, 14, 4),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text('Última generación: ${adm(lastSync)} ${TimeOfDay.fromDateTime(lastSync).format(context)}${info == null ? '' : ' · ${info['nuevos']} nuevos'}',
                style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
          ),
        ),
      Expanded(
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : _rows.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        widget.sh.start == null ? 'Define la fecha de inicio y toca "Generar asientos".' : 'No hay asientos con este filtro. Toca "Generar asientos" para traer lo que ya está en Ventas, Bancos, Caja e Importaciones.',
                        textAlign: TextAlign.center,
                      ),
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                    itemCount: _rows.length,
                    itemBuilder: (_, i) => _EntryCard(e: _rows[i], onReverse: () => _reverse(_rows[i])),
                  ),
      ),
      Container(
        decoration: BoxDecoration(color: cs.surface, border: Border(top: BorderSide(color: cs.outlineVariant))),
        padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
        child: PagerBar(
          total: _total,
          pageSize: _pageSize,
          page: PagerBar.clampPage(_page, _total, _pageSize),
          itemsLabel: 'Asientos',
          sizes: const [5, 10, 20, 50],
          onPageSizeChanged: (v) {
            _pageSize = v;
            _page = 0;
            _load();
          },
          onPageChanged: (pg) {
            _page = pg;
            _load();
          },
        ),
      ),
    ]);
  }
}

class _EntryCard extends StatelessWidget {
  final Map<String, dynamic> e;
  final VoidCallback onReverse;
  const _EntryCard({required this.e, required this.onReverse});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final lines = [for (final l in (e['lines'] as List)) Map<String, dynamic>.from(l as Map)];
    final total = lines.fold<double>(0, (s, l) => s + an(l['debit']));
    final reversed = e['reversed'] == true;
    final kind = '${e['kind']}';
    final strike = TextStyle(decoration: reversed ? TextDecoration.lineThrough : null, fontWeight: FontWeight.w700, fontSize: 13.5);
    Widget chip(String t, Color c) => Container(
          margin: const EdgeInsets.only(left: 6),
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
          decoration: BoxDecoration(color: c.withAlpha(28), borderRadius: BorderRadius.circular(8)),
          child: Text(t, style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: c)),
        );
    return Card(
      margin: const EdgeInsets.only(bottom: 6),
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          tilePadding: const EdgeInsets.symmetric(horizontal: 12),
          childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
          dense: true,
          title: Row(children: [
            Text('N° ${e['number']}', style: strike),
            const SizedBox(width: 8),
            Text(adate(e['entry_date']), style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
            const SizedBox(width: 8),
            Expanded(child: Text('${e['description']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, decoration: reversed ? TextDecoration.lineThrough : null))),
            Text('\$${am(total)}', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
          ]),
          subtitle: Row(children: [
            chip(kindLabels[kind] ?? kind, kind == 'auto' ? cs.primary : (kind == 'reversal' ? cs.error : cs.tertiary)),
            if (reversed) chip('Anulado por N° ${e['reversed_by_number']}', cs.error),
            if (e['reverses_number'] != null) chip('Anula el N° ${e['reverses_number']}', cs.error),
          ]),
          children: [
            Row(children: [
              const Expanded(child: Text('Cuenta', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700))),
              SizedBox(width: 100, child: Text('Debe', textAlign: TextAlign.right, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: cs.onSurfaceVariant))),
              SizedBox(width: 100, child: Text('Haber', textAlign: TextAlign.right, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: cs.onSurfaceVariant))),
            ]),
            const Divider(height: 8),
            for (final l in lines)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Row(children: [
                  Expanded(child: Padding(padding: EdgeInsets.only(left: an(l['debit']) > 0 ? 0 : 18), child: Text('${l['code']} · ${l['name']}', style: const TextStyle(fontSize: 12.5)))),
                  SizedBox(width: 100, child: Text(an(l['debit']) > 0 ? am(an(l['debit'])) : '', textAlign: TextAlign.right, style: const TextStyle(fontSize: 12.5))),
                  SizedBox(width: 100, child: Text(an(l['credit']) > 0 ? am(an(l['credit'])) : '', textAlign: TextAlign.right, style: const TextStyle(fontSize: 12.5))),
                ]),
              ),
            if (e['source_key'] != null)
              Padding(padding: const EdgeInsets.only(top: 6), child: Text('Origen: ${e['source_key']}', style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant))),
            if ((kind == 'manual' || kind == 'apertura') && !reversed)
              Align(alignment: Alignment.centerRight, child: TextButton.icon(onPressed: onReverse, icon: const Icon(Icons.undo_rounded, size: 17), label: const Text('Anular asiento'))),
          ],
        ),
      ),
    );
  }
}

// ───────────────────────── Nuevo asiento manual ─────────────────────────

class _Ln {
  int? account;
  final d = TextEditingController();
  final c = TextEditingController();
}

class _EntryDialog extends StatefulWidget {
  final List<Map<String, dynamic>> accounts;
  final String initialKind;
  final String initialDescription;
  final List<Map<String, dynamic>> initialLines;
  const _EntryDialog({required this.accounts, this.initialKind = 'manual', this.initialDescription = '', this.initialLines = const []});

  @override
  State<_EntryDialog> createState() => _EntryDialogState();
}

class _EntryDialogState extends State<_EntryDialog> {
  DateTime _date = DateTime.now();
  late String _kind = widget.initialKind;
  late final _descr = TextEditingController(text: widget.initialDescription);
  late final List<_Ln> _lines = widget.initialLines.isEmpty
      ? [_Ln(), _Ln()]
      : [
          for (final l in widget.initialLines)
            _Ln()
              ..account = (l['a'] as int?)
              ..d.text = (l['d'] as double) > 0 ? am(l['d'] as double) : ''
              ..c.text = (l['c'] as double) > 0 ? am(l['c'] as double) : '',
        ];
  bool _saving = false;
  String? _err;

  double _sum(bool debit) => _lines.fold<double>(0, (s, l) => s + (parseFormattedNumber((debit ? l.d : l.c).text) ?? 0));

  Future<void> _save() async {
    final d = _sum(true), h = _sum(false);
    if (_descr.text.trim().isEmpty) return setState(() => _err = 'Escribe la descripción del asiento');
    if ((d - h).abs() > 0.004 || d <= 0) return setState(() => _err = 'El asiento no cuadra: el debe y el haber deben ser iguales');
    final lines = <Map<String, dynamic>>[];
    for (final l in _lines) {
      final dv = parseFormattedNumber(l.d.text) ?? 0, cv = parseFormattedNumber(l.c.text) ?? 0;
      if (dv == 0 && cv == 0) continue;
      if (l.account == null) return setState(() => _err = 'Elige la cuenta en todas las líneas con monto');
      lines.add({'a': l.account, 'd': dv, 'c': cv});
    }
    setState(() {
      _saving = true;
      _err = null;
    });
    try {
      await AccountingService.manualEntry(date: _date, description: _descr.text.trim(), lines: lines, kind: _kind);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _err = AccountingService.errorText(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final d = _sum(true), h = _sum(false), diff = d - h;
    final ok = diff.abs() < 0.005 && d > 0;
    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 24),
      title: const Text('Nuevo asiento'),
      content: SizedBox(
        width: 640,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Wrap(spacing: 10, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
              DateBtn(label: 'Fecha', date: _date, clearable: false, onChanged: (v) => setState(() => _date = v ?? _date)),
              SegmentedButton<String>(
                showSelectedIcon: false,
                segments: const [ButtonSegment(value: 'manual', label: Text('Manual')), ButtonSegment(value: 'apertura', label: Text('Apertura (saldo inicial)'))],
                selected: {_kind},
                onSelectionChanged: (s) => setState(() => _kind = s.first),
              ),
            ]),
            const SizedBox(height: 10),
            TextField(controller: _descr, decoration: const InputDecoration(labelText: 'Descripción *', isDense: true)),
            const SizedBox(height: 12),
            for (var i = 0; i < _lines.length; i++)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Wrap(spacing: 6, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
                  SizedBox(width: 300, child: AccountPicker(accounts: widget.accounts, value: _lines[i].account, onChanged: (v) => setState(() => _lines[i].account = v), label: 'Cuenta ${i + 1}', width: 300)),
                  SizedBox(
                    width: 105,
                    child: TextField(
                      controller: _lines[i].d,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      inputFormatters: [ThousandsInputFormatter()],
                      decoration: const InputDecoration(labelText: 'Debe', isDense: true, border: OutlineInputBorder()),
                      onChanged: (v) => setState(() {
                        if (v.isNotEmpty) _lines[i].c.clear();
                      }),
                    ),
                  ),
                  SizedBox(
                    width: 105,
                    child: TextField(
                      controller: _lines[i].c,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      inputFormatters: [ThousandsInputFormatter()],
                      decoration: const InputDecoration(labelText: 'Haber', isDense: true, border: OutlineInputBorder()),
                      onChanged: (v) => setState(() {
                        if (v.isNotEmpty) _lines[i].d.clear();
                      }),
                    ),
                  ),
                  if (_lines.length > 2) IconButton(visualDensity: VisualDensity.compact, onPressed: () => setState(() => _lines.removeAt(i)), icon: const Icon(Icons.close_rounded, size: 18)),
                ]),
              ),
            TextButton.icon(onPressed: () => setState(() => _lines.add(_Ln())), icon: const Icon(Icons.add_rounded, size: 18), label: const Text('Agregar línea')),
            const Divider(),
            Row(children: [
              Expanded(child: Text('Debe \$${am(d)}   ·   Haber \$${am(h)}', style: const TextStyle(fontWeight: FontWeight.w700))),
              Text(ok ? 'Cuadrado' : 'Diferencia \$${am(diff.abs())}', style: TextStyle(fontWeight: FontWeight.w800, color: ok ? const Color(0xFF16A34A) : cs.error)),
            ]),
            if (_err != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_err!, style: TextStyle(color: cs.error, fontWeight: FontWeight.w600, fontSize: 12.5))),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: _saving ? null : () => Navigator.pop(context, false), child: const Text('Cancelar')),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: _saving ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Text('Registrar'),
        ),
      ],
    );
  }
}
