import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../services/accounting_service.dart';
import '../services/cxc_export_service.dart';
import '../utils/amount_to_words.dart';
import 'petty_cash_screen.dart';
import 'accounting_common.dart';

const _kKinds = {
  'prestamo_socio': 'Préstamos a socios',
  'prestamo_empleado': 'Préstamos a personal',
  'consumo_interno': 'Consumo interno (gasto)',
};


const _kMovLabels = {
  'pago': 'Pago recibido',
  'cruce_capital': 'Cruce con el capital del socio',
  'descuento_nomina': 'Descuento de nómina',
  'gasto': 'Cancelar como gasto',
  'ajuste': 'Ajuste',
};

/// Préstamos y cuentas por cobrar NO comerciales: socios, personal, consumo interno y anticipos de clientes.
/// Quedan fuera de la cartera de clientes (no cuentan en Por cobrar, saldos de vendedores ni mora).
class CxcInternasTab extends StatefulWidget {
  final AcctShared? sh;
  const CxcInternasTab({super.key, this.sh});

  @override
  State<CxcInternasTab> createState() => _CxcInternasTabState();
}

class _CxcInternasTabState extends State<CxcInternasTab> {
  static final _money = NumberFormat('#,##0.00', 'es');
  static final _date = DateFormat('dd/MM/yyyy');
  List<Map<String, dynamic>> _rows = [];
  List<Map<String, dynamic>> _movs = [];
  double _clientes = 0;
  List<Map<String, dynamic>> _origenes = []; // caja chica y cuentas de Bancos
  double _adelantos = 0; // saldos a favor que vienen de los adelantos del otro sistema
  bool _loading = true;
  String? _error;
  String _kind = 'todos';
  bool _onlyOpen = true;
  String? _person; // filtro por persona
  String _origenF = 'todos'; // todos | caja | banco | otro | sin

  @override
  void initState() {
    super.initState();
    _load();
  }

  String _m(num v) => '\$${_money.format(v)}';
  double _n(dynamic v) => (v as num?)?.toDouble() ?? 0;

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final r = await AccountingService.cxcInternas();
      try {
        _origenes = await AccountingService.cxcInternaOrigenes();
      } catch (_) {}
      if (!mounted) return;
      setState(() {
        _rows = [for (final x in (r['rows'] as List? ?? const [])) Map<String, dynamic>.from(x as Map)];
        _movs = [for (final x in (r['movs'] as List? ?? const [])) Map<String, dynamic>.from(x as Map)];
        _clientes = _n(r['clientes_pendiente']);
        _adelantos = _n(r['adelantos']);
        _error = null;
        _loading = false;
      });
    } catch (e) {
      if (mounted) setState(() { _error = AccountingService.errorText(e); _loading = false; });
    }
  }

  double _saldo(Map<String, dynamic> r) => _n(r['amount']) - _n(r['paid_amount']);

  String _originOf(Map<String, dynamic> r) {
    final m = r['source_method'] as String?;
    if (m == null || m.isEmpty) return 'sin';
    if (m.startsWith('Caja chica')) return 'caja';
    if (m.startsWith('Otro')) return 'otro';
    return 'banco';
  }

  List<Map<String, dynamic>> get _filteredRows => _rows
      .where((r) =>
          (_kind == 'todos' || r['kind'] == _kind) &&
          (_person == null || r['person'] == _person) &&
          (_origenF == 'todos' || _originOf(r) == _origenF) &&
          (!_onlyOpen || _saldo(r) > 0.005 || _kind == 'consumo_interno'))
      .toList();
  double _sum(String kind, {bool saldo = true}) => _rows.where((r) => r['kind'] == kind).fold<double>(0, (s, r) => s + (saldo ? _saldo(r) : _n(r['amount'])));
  double get _gasto => _movs.where((m) => m['kind'] == 'gasto').fold<double>(0, (s, m) => s + _n(m['amount']));

  Future<void> _run(Future<void> Function() action, String ok) async {
    try {
      await action();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(ok)));
      await _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(AccountingService.errorText(e))));
    }
  }

  // ---------- diálogos ----------
  List<String> get _origenLabels => [for (final o in _origenes) o['label'] as String];

  /// Los préstamos salen siempre por Caja chica (Retiro con el concepto "Préstamos socios y tipo de personal") y se crea solos su cuenta por cobrar.
  Future<void> _openCaja() async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => const PettyCashScreen()));
    if (mounted) _load();
  }

  Future<void> _mov(Map<String, dynamic> r) async {
    final kind = r['kind'] as String;
    final opts = kind == 'prestamo_socio'
        ? ['cruce_capital', 'ajuste']
        : kind == 'prestamo_empleado'
            ? ['descuento_nomina', 'ajuste']
            : kind == 'consumo_interno'
                ? ['gasto', 'pago']
                : ['ajuste'];
    var mk = opts.first;
    final amount = TextEditingController(text: _saldo(r).toStringAsFixed(2));
    final srcAmount = TextEditingController();
    final rate = TextEditingController();
    final receiver = TextEditingController();
    final ref = TextEditingController();
    final note = TextEditingController();
    var date = DateTime.now();
    final dests = <Map<String, dynamic>>[
      {'label': 'Ya está registrado (no crear movimiento)', 'kind': 'otro', 'currency': 'USD'},
      ..._origenes.where((o) => o['kind'] != 'otro'),
    ];
    var di = 0;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) {
          final d = dests[di];
          final cur = (d['currency'] as String?) ?? 'USD';
          final pay = mk == 'pago';
          final sa = double.tryParse(srcAmount.text.trim().replaceAll(',', '.'));
          final rt = double.tryParse(rate.text.trim().replaceAll(',', '.'));
          final usd = (pay && cur != 'USD') ? (sa != null && rt != null && rt > 0 ? sa / rt : null) : null;
          return AlertDialog(
            title: Text('${r['person']} · saldo ${_m(_saldo(r))}'),
            content: SizedBox(
              width: 420,
              child: SingleChildScrollView(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  DropdownButtonFormField<String>(
                    initialValue: mk,
                    decoration: const InputDecoration(labelText: 'Movimiento', isDense: true, border: OutlineInputBorder()),
                    items: [for (final o in opts) DropdownMenuItem(value: o, child: Text(_kMovLabels[o]!))],
                    onChanged: (v) => setD(() => mk = v ?? mk),
                  ),
                  if (pay) ...[
                    const SizedBox(height: 10),
                    DropdownButtonFormField<int>(
                      initialValue: di,
                      isExpanded: true,
                      decoration: const InputDecoration(labelText: 'A dónde entra el dinero', isDense: true, border: OutlineInputBorder()),
                      items: [for (var i = 0; i < dests.length; i++) DropdownMenuItem(value: i, child: Text('${dests[i]['label']}${dests[i]['currency'] != 'USD' && dests[i]['kind'] != 'otro' ? '  (${dests[i]['currency']})' : ''}'))],
                      onChanged: (v) => setD(() => di = v ?? 0),
                    ),
                    if (d['kind'] != 'otro')
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Align(alignment: Alignment.centerLeft, child: Text('Se crea el ingreso en ${d['kind'] == 'caja' ? 'la caja chica' : 'Bancos'} para que siga cuadrando.', style: TextStyle(fontSize: 11.5, color: Theme.of(ctx).colorScheme.onSurfaceVariant))),
                      ),
                  ],
                  const SizedBox(height: 10),
                  if (pay && cur != 'USD') ...[
                    TextField(controller: srcAmount, onChanged: (_) => setD(() {}), keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: InputDecoration(labelText: 'Monto recibido en $cur', isDense: true, border: const OutlineInputBorder())),
                    const SizedBox(height: 10),
                    TextField(controller: rate, onChanged: (_) => setD(() {}), keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: InputDecoration(labelText: 'Tasa del día ($cur por 1 USD)', isDense: true, border: const OutlineInputBorder())),
                    const SizedBox(height: 6),
                    Align(alignment: Alignment.centerLeft, child: Text(usd == null ? 'Equivalente en dólares: —' : 'Equivalente en dólares: ${_m(double.parse(usd.toStringAsFixed(2)))}', style: const TextStyle(fontWeight: FontWeight.w700))),
                  ] else
                    TextField(controller: amount, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'Monto (USD)', prefixText: '\$ ', isDense: true, border: OutlineInputBorder())),
                  if (pay && d['kind'] == 'caja') ...[
                    const SizedBox(height: 10),
                    TextField(controller: receiver, decoration: const InputDecoration(labelText: 'Quién recibe el dinero (caja chica)', isDense: true, border: OutlineInputBorder())),
                  ],
                  if (pay && d['kind'] == 'banco') ...[
                    const SizedBox(height: 10),
                    TextField(controller: ref, decoration: const InputDecoration(labelText: 'Referencia del depósito', isDense: true, border: OutlineInputBorder())),
                  ],
                  const SizedBox(height: 10),
                  TextField(controller: note, decoration: const InputDecoration(labelText: 'Nota (opcional)', isDense: true, border: OutlineInputBorder())),
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    onPressed: () async {
                      final dd = await showDatePicker(context: ctx, initialDate: date, firstDate: DateTime(2020), lastDate: DateTime.now().add(const Duration(days: 400)));
                      if (dd != null) setD(() => date = dd);
                    },
                    icon: const Icon(Icons.calendar_today_rounded, size: 16),
                    label: Text('Fecha: ${_date.format(date)}'),
                  ),
                ]),
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Registrar')),
            ],
          );
        },
      ),
    );
    if (ok != true) return;
    final d = dests[di];
    final cur = (d['currency'] as String?) ?? 'USD';
    final foreign = mk == 'pago' && cur != 'USD';
    final sa = double.tryParse(srcAmount.text.trim().replaceAll(',', '.'));
    final rt = double.tryParse(rate.text.trim().replaceAll(',', '.'));
    double? a = double.tryParse(amount.text.trim().replaceAll(',', '.'));
    if (foreign) {
      if (sa == null || sa <= 0 || rt == null || rt <= 0) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Indica el monto recibido y la tasa')));
        return;
      }
      a = double.parse((sa / rt).toStringAsFixed(2));
    }
    if (a == null || a <= 0) return;
    await _run(
      () => AccountingService.cxcInternaMov(
        id: (r['id'] as num).toInt(),
        kind: mk,
        amount: a!,
        date: date,
        notes: note.text.trim(),
        dest: mk == 'pago' ? d : null,
        srcAmount: foreign ? sa : null,
        rate: foreign ? rt : null,
        receivedBy: receiver.text.trim(),
        words: (mk == 'pago' && d['kind'] == 'caja') ? amountToWords(foreign ? sa! : a!, currencyLabelForWords(cur)) : null,
        ref: ref.text.trim(),
      ),
      mk == 'pago' && d['kind'] != 'otro' ? 'Cobro registrado y enlazado a su movimiento' : 'Movimiento registrado',
    );
  }

  /// Cruce de fin de año con el capital del socio.
  Future<void> _cruce() async {
    final socios = {for (final r in _rows) if (r['kind'] == 'prestamo_socio' && _saldo(r) > 0.005) r['person'] as String}.toList()..sort();
    if (socios.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No hay préstamos a socios con saldo')));
      return;
    }
    double owed(String p) => _rows.where((r) => r['kind'] == 'prestamo_socio' && r['person'] == p).fold<double>(0, (s, r) => s + _saldo(r));
    var who = socios.first;
    final amount = TextEditingController(text: owed(who).toStringAsFixed(2));
    final note = TextEditingController();
    var date = DateTime(DateTime.now().year, 12, 31);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: const Text('Cruce con el capital del socio'),
          content: SizedBox(
            width: 420,
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Se descuenta de lo que el socio debe por préstamos, del más antiguo al más nuevo, contra su deuda de capital.', style: TextStyle(fontSize: 12, color: Theme.of(ctx).colorScheme.onSurfaceVariant)),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: who,
                  decoration: const InputDecoration(labelText: 'Socio', isDense: true, border: OutlineInputBorder()),
                  items: [for (final p in socios) DropdownMenuItem(value: p, child: Text('$p · debe ${_m(owed(p))}'))],
                  onChanged: (v) => setD(() {
                    who = v ?? who;
                    amount.text = owed(who).toStringAsFixed(2);
                  }),
                ),
                const SizedBox(height: 10),
                TextField(controller: amount, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'Monto del cruce (USD)', prefixText: '\$ ', isDense: true, border: OutlineInputBorder())),
                const SizedBox(height: 10),
                TextField(controller: note, decoration: const InputDecoration(labelText: 'Nota (opcional)', isDense: true, border: OutlineInputBorder())),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: () async {
                    final dd = await showDatePicker(context: ctx, initialDate: date, firstDate: DateTime(2020), lastDate: DateTime.now().add(const Duration(days: 400)));
                    if (dd != null) setD(() => date = dd);
                  },
                  icon: const Icon(Icons.calendar_today_rounded, size: 16),
                  label: Text('Fecha del cruce: ${_date.format(date)}'),
                ),
              ]),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Aplicar cruce')),
          ],
        ),
      ),
    );
    if (ok != true) return;
    final a = double.tryParse(amount.text.trim().replaceAll(',', '.'));
    if (a == null || a <= 0) return;
    try {
      final res = await AccountingService.cxcInternaCruce(person: who, amount: a, date: date, notes: note.text.trim());
      await _load();
      if (!mounted) return;
      final lines = [for (final x in (res['asiento_sugerido'] as List? ?? const [])) Map<String, dynamic>.from(x as Map)];
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Cruce aplicado'),
          content: SizedBox(
            width: 440,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Aplicado a ${who}: ${_m(_n(res['aplicado']))}. Le queda por cruzar ${_m(_n(res['pendiente_socio']))}.'),
              const SizedBox(height: 12),
              const Text('Asiento sugerido para el contador', style: TextStyle(fontWeight: FontWeight.w800)),
              const SizedBox(height: 6),
              for (final l in lines) Text('${l['cuenta']}   Debe ${_m(_n(l['debe']))}   Haber ${_m(_n(l['haber']))}', style: const TextStyle(fontSize: 12.5)),
            ]),
          ),
          actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Entendido'))],
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(AccountingService.errorText(e))));
    }
  }

  // ---------- impresión ----------
  static const _kStatusLabel = {'abierta': 'Abierta', 'parcial': 'Parcial', 'cerrada': 'Cerrada', 'gasto': 'Gasto'};

  List<CxcExportRow> _exportRows() => [
        for (final r in _filteredRows)
          CxcExportRow(
            groupName: '${r['person']}',
            contactRif: null,
            saleNumber: r['doc_number'] != null ? '#${r['doc_number']}' : '—',
            total: _n(r['amount']),
            paid: _n(r['paid_amount']),
            balance: _saldo(r),
            issueDate: DateTime.parse('${r['issue_date']}'),
            dueDate: DateTime.parse('${r['issue_date']}'),
            status: _kStatusLabel[r['status']] ?? '${r['status']}',
            seller: _kKinds[r['kind']] ?? '${r['kind']}',
          ),
      ];

  String get _reportTitle {
    final parts = <String>['Socios, personal y otras cuentas por cobrar'];
    if (_kind != 'todos') parts.add(_kKinds[_kind] ?? '');
    if (_person != null) parts.add(_person!);
    return parts.join(' · ');
  }

  Future<void> _print() async {
    if (_filteredRows.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No hay registros con ese filtro')));
      return;
    }
    var g = CxcGroupBy.cliente;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: const Text('Imprimir / exportar'),
          content: SizedBox(
            width: 380,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${_filteredRows.length} registros (según los filtros de la pantalla)', style: TextStyle(fontSize: 12, color: Theme.of(ctx).colorScheme.onSurfaceVariant)),
              const SizedBox(height: 12),
              const Text('Agrupar por', style: TextStyle(fontWeight: FontWeight.w600)),
              RadioListTile<CxcGroupBy>(dense: true, contentPadding: EdgeInsets.zero, title: const Text('Persona'), value: CxcGroupBy.cliente, groupValue: g, onChanged: (v) => setD(() => g = v ?? g)),
              RadioListTile<CxcGroupBy>(dense: true, contentPadding: EdgeInsets.zero, title: const Text('Sin agrupar (lista simple)'), value: CxcGroupBy.ninguno, groupValue: g, onChanged: (v) => setD(() => g = v ?? g)),
              const SizedBox(height: 8),
              Wrap(spacing: 8, runSpacing: 8, children: [
                OutlinedButton.icon(
                  onPressed: () async {
                    Navigator.pop(ctx);
                    await CxcExportService.printPdf(title: _reportTitle, rows: _exportRows(), groupBy: g, clienteLabel: 'Persona', sellerLabel: 'Tipo');
                  },
                  icon: const Icon(Icons.print_outlined, size: 18),
                  label: const Text('Imprimir'),
                ),
                OutlinedButton.icon(
                  onPressed: () async {
                    Navigator.pop(ctx);
                    await CxcExportService.sharePdf(title: _reportTitle, rows: _exportRows(), groupBy: g, filename: 'socios_personal_y_otras.pdf', clienteLabel: 'Persona', sellerLabel: 'Tipo');
                  },
                  icon: const Icon(Icons.picture_as_pdf_outlined, size: 18),
                  label: const Text('Exportar PDF'),
                ),
                OutlinedButton.icon(
                  onPressed: () async {
                    Navigator.pop(ctx);
                    await CxcExportService.exportCsv(rows: _exportRows(), groupBy: g, filename: 'socios_personal_y_otras.csv');
                  },
                  icon: const Icon(Icons.grid_on_outlined, size: 18),
                  label: const Text('Exportar Excel'),
                ),
              ]),
            ]),
          ),
          actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cerrar'))],
        ),
      ),
    );
  }

  Future<void> _origen(Map<String, dynamic> r) async {
    final labels = _origenLabels;
    String? origen = labels.contains(r['source_method']) ? r['source_method'] as String : null;
    final ref = TextEditingController(text: (r['source_ref'] as String?) ?? '');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: const Text('De dónde salió el dinero'),
          content: SizedBox(
            width: 380,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              DropdownButtonFormField<String>(
                initialValue: origen,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Origen', isDense: true, border: OutlineInputBorder()),
                items: [for (final o in labels) DropdownMenuItem(value: o, child: Text(o))],
                onChanged: (v) => setD(() => origen = v),
              ),
              const SizedBox(height: 10),
              TextField(controller: ref, decoration: const InputDecoration(labelText: 'N° de recibo o referencia', isDense: true, border: OutlineInputBorder())),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Guardar')),
          ],
        ),
      ),
    );
    if (ok != true) return;
    await _run(() => AccountingService.cxcInternaSource(id: (r['id'] as num).toInt(), source: origen, ref: ref.text.trim()), 'Origen guardado');
  }

  // ---------- vista ----------
  // Todas las tarjetas del mismo tamaño
  Widget _card(String label, double v, Color c, {String? sub}) => Container(
        width: 240,
        height: 118,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: c.withAlpha(24), borderRadius: BorderRadius.circular(12), border: Border.all(color: c.withAlpha(90))),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: TextStyle(fontSize: 12.5, color: c, fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
          FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text(_m(v), style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: c))),
          const SizedBox(height: 4),
          Text(sub ?? '', style: const TextStyle(fontSize: 11.5)),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) return Center(child: Text(_error!));
    final socios = _sum('prestamo_socio');
    final personal = _sum('prestamo_empleado');
    final cuadre = _clientes + socios + personal - _adelantos + _gasto;
    final list = _filteredRows;
    final byPerson = <String, List<Map<String, dynamic>>>{};
    for (final r in list) {
      byPerson.putIfAbsent('${r['person']}', () => []).add(r);
    }
    final people = byPerson.keys.toList()..sort();
    return ListView(padding: const EdgeInsets.all(16), children: [
      Wrap(spacing: 10, runSpacing: 10, children: [
        _card('Préstamos a socios', socios, const Color(0xFF6C4FC7), sub: 'Se cruzan con su capital a fin de año'),
        _card('Préstamos a personal', personal, const Color(0xFF1976D2), sub: 'Se recuperan por nómina'),
        _card('Saldos a favor (adelantos)', _adelantos, const Color(0xFF388E3C), sub: 'Ya están en la ficha de cada cliente'),
        _card('Consumo interno como gasto', _gasto, const Color(0xFFF57C00), sub: 'Camión, colaboraciones y daños'),
      ]),
      const SizedBox(height: 12),
      Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: cs.surfaceContainerHigh.withAlpha(120), borderRadius: BorderRadius.circular(12)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Cuadre con el otro sistema', style: TextStyle(fontWeight: FontWeight.w800)),
          const SizedBox(height: 6),
          Text('Clientes ${_m(_clientes)} + socios ${_m(socios)} + personal ${_m(personal)} − saldos a favor por adelantos ${_m(_adelantos)} + gasto regularizado ${_m(_gasto)}', style: const TextStyle(fontSize: 12.5)),
          const SizedBox(height: 4),
          Text('Total: ${_m(cuadre)}', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w900, color: cs.primary)),
        ]),
      ),
      const SizedBox(height: 8),
      Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(color: cs.primaryContainer.withAlpha(60), borderRadius: BorderRadius.circular(10)),
        child: const Text(
            'Cómo se alimenta: un préstamo se registra en Caja chica → Retiro, con el concepto "Préstamos socios y tipo de personal" y quien recibe el dinero. Se crea solo su cuenta por cobrar, con la tasa y el equivalente en USD si salió en pesos. Cuando devuelven dinero, se registra en Caja chica → Ingreso, con el concepto "Cobro de préstamos a socios y personal", y descuenta del préstamo más antiguo.',
            style: TextStyle(fontSize: 12)),
      ),
      const SizedBox(height: 12),
      Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
        for (final e in {'todos': 'Todos', ..._kKinds}.entries)
          ChoiceChip(label: Text(e.value), selected: _kind == e.key, onSelected: (_) => setState(() => _kind = e.key)),
        FilterChip(label: const Text('Solo con saldo'), selected: _onlyOpen, onSelected: (v) => setState(() => _onlyOpen = v)),
        SizedBox(
          height: 36,
          child: DropdownButtonHideUnderline(
            child: DropdownButton<String?>(
              value: _person,
              hint: const Text('Todas las personas', style: TextStyle(fontSize: 13)),
              items: [
                const DropdownMenuItem<String?>(value: null, child: Text('Todas las personas', style: TextStyle(fontSize: 13))),
                for (final p in ({for (final r in _rows) r['person'] as String}.toList()..sort())) DropdownMenuItem<String?>(value: p, child: Text(p, style: const TextStyle(fontSize: 13))),
              ],
              onChanged: (v) => setState(() => _person = v),
            ),
          ),
        ),
        SizedBox(
          height: 36,
          child: DropdownButtonHideUnderline(
            child: DropdownButton<String>(
              value: _origenF,
              items: const [
                DropdownMenuItem(value: 'todos', child: Text('Cualquier origen', style: TextStyle(fontSize: 13))),
                DropdownMenuItem(value: 'caja', child: Text('Salió de caja chica', style: TextStyle(fontSize: 13))),
                DropdownMenuItem(value: 'banco', child: Text('Salió de un banco', style: TextStyle(fontSize: 13))),
                DropdownMenuItem(value: 'otro', child: Text('Otro origen', style: TextStyle(fontSize: 13))),
                DropdownMenuItem(value: 'sin', child: Text('Sin origen indicado', style: TextStyle(fontSize: 13))),
              ],
              onChanged: (v) => setState(() => _origenF = v ?? 'todos'),
            ),
          ),
        ),
        OutlinedButton.icon(onPressed: _cruce, icon: const Icon(Icons.swap_horiz_rounded, size: 18), label: const Text('Cruzar con capital')),
        OutlinedButton.icon(onPressed: _print, icon: const Icon(Icons.print_outlined, size: 18), label: const Text('Imprimir')),
        FilledButton.icon(onPressed: _openCaja, icon: const Icon(Icons.payments_outlined, size: 18), label: const Text('Nuevo préstamo (en Caja chica)')),
      ]),
      const SizedBox(height: 12),
      if (people.isEmpty) const Padding(padding: EdgeInsets.all(24), child: Center(child: Text('No hay registros con ese filtro'))),
      for (final p in people)
        Card(
          margin: const EdgeInsets.only(bottom: 10),
          child: ExpansionTile(
            title: Text(p, style: const TextStyle(fontWeight: FontWeight.w800)),
            subtitle: Text('${byPerson[p]!.length} registros · saldo ${_m(byPerson[p]!.fold<double>(0, (s, r) => s + _saldo(r)))} · ${_kKinds[byPerson[p]!.first['kind']]}'),
            children: [
              for (final r in byPerson[p]!)
                ListTile(
                  dense: true,
                  title: Text('${_date.format(DateTime.parse('${r['issue_date']}'))}${r['doc_number'] != null ? ' · N° ${r['doc_number']}' : ''}  —  ${_m(_n(r['amount']))}'),
                  subtitle: Text([
                    if ((r['description'] as String?)?.isNotEmpty == true) r['description'],
                    'Saldo ${_m(_saldo(r))}',
                    if (r['source_method'] != null) 'Origen: ${r['source_method']}${r['source_ref'] != null ? ' (${r['source_ref']})' : ''}',
                    if (r['source_currency'] != null) 'Salió ${_money.format(_n(r['source_amount']))} ${r['source_currency']} · tasa ${_money.format(_n(r['source_rate']))} = ${_m(_n(r['amount']))}',
                    if (r['petty_cash_id'] != null) 'Retiro de caja chica enlazado',
                    if (r['bank_movement_id'] != null) 'Salida de banco enlazada',
                    if (r['status'] == 'gasto') 'Gasto · cuenta ${r['expense_account_code']}',
                  ].join(' · ')),
                  trailing: Wrap(spacing: 4, children: [
                    if (r['kind'] == 'prestamo_socio' || r['kind'] == 'prestamo_empleado')
                      IconButton(tooltip: 'De dónde salió el dinero', icon: const Icon(Icons.account_balance_wallet_outlined, size: 20), onPressed: () => _origen(r)),
                    if (_saldo(r) > 0.005)
                      IconButton(tooltip: 'Registrar pago o cruce', icon: const Icon(Icons.payments_outlined, size: 20), onPressed: () => _mov(r)),
                  ]),
                ),
            ],
          ),
        ),
    ]);
  }
}
