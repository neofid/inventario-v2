import 'package:flutter/material.dart';
import '../services/accounting_export.dart';
import '../services/accounting_service.dart';
import 'accounting_common.dart';

Widget _hdr(String t, {double? w, bool right = false, bool flex = false}) {
  final txt = Text(t, textAlign: right ? TextAlign.right : TextAlign.left, style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800));
  return flex ? Expanded(child: txt) : SizedBox(width: w, child: txt);
}

Widget _cell(String t, {double? w, bool right = false, bool bold = false, Color? color}) =>
    SizedBox(width: w, child: Text(t, textAlign: right ? TextAlign.right : TextAlign.left, style: TextStyle(fontSize: 12.5, fontWeight: bold ? FontWeight.w800 : FontWeight.w500, color: color)));

/// Saldo con su naturaleza: "1.234,00 D" (deudor) o "1.234,00 H" (acreedor).
String _bal(double v) => v.abs() < 0.005 ? '' : '${am(v.abs())} ${v > 0 ? 'D' : 'H'}';

// ───────────────────────── Libro Mayor ─────────────────────────

class MayorTab extends StatefulWidget {
  final AcctShared sh;
  const MayorTab({super.key, required this.sh});

  @override
  State<MayorTab> createState() => _MayorTabState();
}

class _MayorTabState extends State<MayorTab> {
  int? _acc;
  DateTime? _from, _to;
  Map<String, dynamic>? _r;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    widget.sh.tick.addListener(_load);
  }

  @override
  void dispose() {
    widget.sh.tick.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    final a = _acc;
    if (a == null || !mounted) return;
    setState(() => _loading = true);
    try {
      final r = await AccountingService.mayor(a, _from, _to);
      if (mounted) setState(() => _r = r);
    } catch (e) {
      if (mounted) acctSnack(context, AccountingService.errorText(e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _print() async {
    final r = _r;
    if (r == null) return;
    final acc = r['account'] as Map;
    final rows = <List<String>>[
      ['', '', 'Saldo inicial', '', '', am(an(r['opening']))],
      for (final x in (r['rows'] as List)) [adate(x['entry_date']), '${x['number']}', '${x['description']}', an(x['debit']) > 0 ? am(an(x['debit'])) : '', an(x['credit']) > 0 ? am(an(x['credit'])) : '', am(an(x['balance']))],
      ['', '', 'Totales / saldo final', am(an(r['debit'])), am(an(r['credit'])), am(an(r['closing']))],
    ];
    await AccountingExport.show(context,
        title: 'Libro Mayor · ${acc['code']} ${acc['name']}',
        subtitle: '${_from == null ? 'inicio' : adm(_from!)} al ${_to == null ? 'hoy' : adm(_to!)}',
        filename: 'mayor-${acc['code']}',
        headers: const ['Fecha', 'N°', 'Descripción', 'Debe', 'Haber', 'Saldo'],
        rows: rows,
        firstRightCol: 3);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final r = _r;
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
        child: Wrap(spacing: 8, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
          AccountPicker(
            accounts: widget.sh.accounts,
            value: _acc,
            onlyPostable: false,
            label: 'Cuenta',
            width: 360,
            onChanged: (v) {
              _acc = v;
              _load();
            },
          ),
          DateBtn(label: 'Desde', date: _from, onChanged: (d) {
            _from = d;
            _load();
          }),
          DateBtn(label: 'Hasta', date: _to, onChanged: (d) {
            _to = d;
            _load();
          }),
          IconButton(tooltip: 'Imprimir / exportar', onPressed: r == null ? null : _print, icon: const Icon(Icons.print_rounded)),
        ]),
      ),
      Expanded(
        child: _acc == null
            ? const Center(child: Text('Elige una cuenta para ver su movimiento.'))
            : _loading || r == null
                ? const Center(child: CircularProgressIndicator())
                : ListView(padding: const EdgeInsets.fromLTRB(12, 0, 12, 16), children: [
                    Wrap(spacing: 8, runSpacing: 8, children: [
                      _stat('Saldo inicial', am(an(r['opening'])), cs),
                      _stat('Debe', am(an(r['debit'])), cs),
                      _stat('Haber', am(an(r['credit'])), cs),
                      _stat('Saldo final', am(an(r['closing'])), cs, strong: true),
                    ]),
                    const SizedBox(height: 10),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: SizedBox(
                        width: 860,
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Row(children: [_hdr('Fecha', w: 80), _hdr('N°', w: 50), _hdr('Descripción', w: 380), _hdr('Debe', w: 110, right: true), _hdr('Haber', w: 110, right: true), _hdr('Saldo', w: 110, right: true)]),
                          const Divider(height: 8),
                          for (final x in (r['rows'] as List))
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 3),
                              child: Row(children: [
                                _cell(adate(x['entry_date']), w: 80),
                                _cell('${x['number']}', w: 50),
                                _cell('${x['description']}', w: 380),
                                _cell(an(x['debit']) > 0 ? am(an(x['debit'])) : '', w: 110, right: true),
                                _cell(an(x['credit']) > 0 ? am(an(x['credit'])) : '', w: 110, right: true),
                                _cell(am(an(x['balance'])), w: 110, right: true, bold: true),
                              ]),
                            ),
                          if ((r['rows'] as List).isEmpty) const Padding(padding: EdgeInsets.all(16), child: Text('Sin movimientos en este rango.')),
                        ]),
                      ),
                    ),
                  ]),
      ),
    ]);
  }

  Widget _stat(String l, String v, ColorScheme cs, {bool strong = false}) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(color: strong ? cs.primaryContainer : cs.surfaceContainerHighest, borderRadius: BorderRadius.circular(10)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(l, style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
          Text('\$$v', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
        ]),
      );
}

// ───────────────────────── Balance de comprobación ─────────────────────────

class TrialTab extends StatefulWidget {
  final AcctShared sh;
  const TrialTab({super.key, required this.sh});

  @override
  State<TrialTab> createState() => _TrialTabState();
}

class _TrialTabState extends State<TrialTab> {
  DateTime? _from, _to;
  bool _onlyMove = true;
  bool _onlyDetail = false;
  List<Map<String, dynamic>> _rows = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    final n = DateTime.now();
    _from = DateTime(n.year, n.month, 1);
    _to = n;
    widget.sh.tick.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    widget.sh.tick.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    if (!mounted) return;
    setState(() => _loading = true);
    try {
      final r = await AccountingService.trial(_from, _to);
      if (mounted) setState(() => _rows = r);
    } catch (e) {
      if (mounted) acctSnack(context, AccountingService.errorText(e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  List<Map<String, dynamic>> get _shown => [
        for (final r in _rows)
          if ((!_onlyDetail || r['postable'] == true) && (!_onlyMove || an(r['opening']).abs() > 0.004 || an(r['debit']) > 0.004 || an(r['credit']) > 0.004)) r
      ];

  ({double d, double c, double op, double cl}) get _totals {
    double d = 0, c = 0, op = 0, cl = 0;
    for (final r in _rows) {
      if (r['postable'] != true) continue;
      d += an(r['debit']);
      c += an(r['credit']);
      op += an(r['opening']);
      cl += an(r['closing']);
    }
    return (d: d, c: c, op: op, cl: cl);
  }

  Future<void> _print() async {
    final t = _totals;
    final rows = [
      for (final r in _shown) ['${r['code']}', '${r['name']}', _bal(an(r['opening'])), am(an(r['debit'])), am(an(r['credit'])), _bal(an(r['closing']))],
      ['', 'TOTALES', _bal(t.op), am(t.d), am(t.c), _bal(t.cl)],
    ];
    await AccountingExport.show(context,
        title: 'Balance de comprobación',
        subtitle: '${_from == null ? 'inicio' : adm(_from!)} al ${_to == null ? 'hoy' : adm(_to!)}',
        filename: 'balance-comprobacion',
        headers: const ['Código', 'Cuenta', 'Saldo inicial', 'Debe', 'Haber', 'Saldo final'],
        rows: rows,
        firstRightCol: 2);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final t = _totals;
    final balanced = (t.d - t.c).abs() < 0.005;
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
        child: Wrap(spacing: 8, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
          DateBtn(label: 'Desde', date: _from, onChanged: (d) {
            _from = d;
            _load();
          }),
          DateBtn(label: 'Hasta', date: _to, onChanged: (d) {
            _to = d;
            _load();
          }),
          FilterChip(label: const Text('Solo con movimiento'), selected: _onlyMove, visualDensity: VisualDensity.compact, onSelected: (v) => setState(() => _onlyMove = v)),
          FilterChip(label: const Text('Solo cuentas de detalle'), selected: _onlyDetail, visualDensity: VisualDensity.compact, onSelected: (v) => setState(() => _onlyDetail = v)),
          IconButton(tooltip: 'Imprimir / exportar', onPressed: _rows.isEmpty ? null : _print, icon: const Icon(Icons.print_rounded)),
        ]),
      ),
      Expanded(
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : _rows.isEmpty
                ? const Center(child: Text('No hay cuentas.'))
                : SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: SizedBox(
                      width: 900,
                      child: Column(children: [
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          child: Row(children: [_hdr('Código', w: 100), _hdr('Cuenta', w: 300), _hdr('Saldo inicial', w: 130, right: true), _hdr('Debe', w: 120, right: true), _hdr('Haber', w: 120, right: true), _hdr('Saldo final', w: 130, right: true)]),
                        ),
                        const Divider(height: 8),
                        Expanded(
                          child: ListView(padding: const EdgeInsets.fromLTRB(12, 0, 12, 12), children: [
                            for (final r in _shown)
                              Container(
                                color: r['postable'] == true ? null : cs.surfaceContainerHighest.withAlpha(110),
                                padding: const EdgeInsets.symmetric(vertical: 3),
                                child: Row(children: [
                                  _cell('${r['code']}', w: 100, bold: r['postable'] != true),
                                  Container(width: 300, padding: EdgeInsets.only(left: 8.0 * AcctShared.depth('${r['code']}')), child: Text('${r['name']}', overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, fontWeight: r['postable'] == true ? FontWeight.w500 : FontWeight.w800))),
                                  _cell(_bal(an(r['opening'])), w: 130, right: true, bold: r['postable'] != true),
                                  _cell(an(r['debit']) > 0 ? am(an(r['debit'])) : '', w: 120, right: true, bold: r['postable'] != true),
                                  _cell(an(r['credit']) > 0 ? am(an(r['credit'])) : '', w: 120, right: true, bold: r['postable'] != true),
                                  _cell(_bal(an(r['closing'])), w: 130, right: true, bold: true),
                                ]),
                              ),
                            const Divider(),
                            Row(children: [
                              _cell('', w: 100),
                              _cell('TOTALES (cuentas de detalle)', w: 300, bold: true),
                              _cell(_bal(t.op), w: 130, right: true, bold: true),
                              _cell(am(t.d), w: 120, right: true, bold: true),
                              _cell(am(t.c), w: 120, right: true, bold: true),
                              _cell(_bal(t.cl), w: 130, right: true, bold: true),
                            ]),
                            Padding(
                              padding: const EdgeInsets.only(top: 8),
                              child: Text(balanced ? 'Las sumas del debe y del haber son iguales.' : 'Atención: el debe y el haber no son iguales (diferencia \$${am((t.d - t.c).abs())}).',
                                  style: TextStyle(fontWeight: FontWeight.w700, color: balanced ? const Color(0xFF16A34A) : cs.error)),
                            ),
                          ]),
                        ),
                      ]),
                    ),
                  ),
      ),
    ]);
  }
}

// ───────────────────────── Estados financieros ─────────────────────────

class _Stmt {
  final String label;
  final double? value;
  final int level;
  final bool bold;
  const _Stmt(this.label, this.value, {this.level = 0, this.bold = false});
}

class EstadosTab extends StatefulWidget {
  final AcctShared sh;
  const EstadosTab({super.key, required this.sh});

  @override
  State<EstadosTab> createState() => _EstadosTabState();
}

class _EstadosTabState extends State<EstadosTab> {
  bool _balance = true;
  DateTime? _from, _to;
  List<Map<String, dynamic>> _rows = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    final n = DateTime.now();
    _from = DateTime(n.year, n.month, 1);
    _to = n;
    widget.sh.tick.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    widget.sh.tick.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    if (!mounted) return;
    setState(() => _loading = true);
    try {
      final r = await AccountingService.trial(_balance ? null : _from, _to);
      if (mounted) setState(() => _rows = r);
    } catch (e) {
      if (mounted) acctSnack(context, AccountingService.errorText(e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Map<String, dynamic>? _row(String code) {
    for (final r in _rows) {
      if (r['code'] == code) return r;
    }
    return null;
  }

  double _closing(String code) => an(_row(code)?['closing']);
  double _period(String code, bool credit) => credit ? an(_row(code)?['credit']) - an(_row(code)?['debit']) : an(_row(code)?['debit']) - an(_row(code)?['credit']);

  List<_Stmt> _section(String top, double Function(Map<String, dynamic>) val, {bool nonZeroOnly = true}) {
    final out = <_Stmt>[];
    for (final r in _rows) {
      final code = '${r['code']}';
      if (code == top || !code.startsWith('$top.')) continue;
      final v = val(r);
      if (nonZeroOnly && v.abs() < 0.005) continue;
      out.add(_Stmt('$code  ${r['name']}', v, level: AcctShared.depth(code) - 1, bold: r['postable'] != true));
    }
    return out;
  }

  List<_Stmt> _balanceLines() {
    final activo = _closing('1'), pasivo = -_closing('2'), patr = -_closing('3');
    final resultado = -(_closing('4') + _closing('5') + _closing('6'));
    final diff = activo - (pasivo + patr + resultado);
    return [
      const _Stmt('ACTIVO', null, bold: true),
      ..._section('1', (r) => an(r['closing'])),
      _Stmt('TOTAL ACTIVO', activo, bold: true),
      const _Stmt('PASIVO', null, bold: true),
      ..._section('2', (r) => -an(r['closing'])),
      _Stmt('TOTAL PASIVO', pasivo, bold: true),
      const _Stmt('PATRIMONIO', null, bold: true),
      ..._section('3', (r) => -an(r['closing'])),
      _Stmt('Resultado acumulado del ejercicio', resultado, level: 0),
      _Stmt('TOTAL PATRIMONIO', patr + resultado, bold: true),
      _Stmt('TOTAL PASIVO + PATRIMONIO', pasivo + patr + resultado, bold: true),
      if (diff.abs() >= 0.005) _Stmt('Diferencia (el balance no cuadra)', diff, bold: true),
    ];
  }

  List<_Stmt> _resultLines() {
    final ing = _period('4', true), cos = _period('5', false), gas = _period('6', false);
    return [
      const _Stmt('INGRESOS', null, bold: true),
      ..._section('4', (r) => an(r['credit']) - an(r['debit'])),
      _Stmt('TOTAL INGRESOS', ing, bold: true),
      const _Stmt('COSTOS', null, bold: true),
      ..._section('5', (r) => an(r['debit']) - an(r['credit'])),
      _Stmt('TOTAL COSTOS', cos, bold: true),
      _Stmt('UTILIDAD BRUTA', ing - cos, bold: true),
      const _Stmt('GASTOS', null, bold: true),
      ..._section('6', (r) => an(r['debit']) - an(r['credit'])),
      _Stmt('TOTAL GASTOS', gas, bold: true),
      _Stmt('RESULTADO DEL PERÍODO', ing - cos - gas, bold: true),
    ];
  }

  Future<void> _print(List<_Stmt> lines) async {
    final rows = [for (final l in lines) ['${'   ' * l.level}${l.label}', l.value == null ? '' : am(l.value!)]];
    final title = _balance ? 'Balance General' : 'Estado de Resultados';
    await AccountingExport.show(context,
        title: title,
        subtitle: _balance ? 'Al ${_to == null ? 'hoy' : adm(_to!)}' : 'Del ${_from == null ? 'inicio' : adm(_from!)} al ${_to == null ? 'hoy' : adm(_to!)}',
        filename: _balance ? 'balance-general' : 'estado-resultados',
        headers: const ['Concepto', 'USD'],
        rows: rows,
        firstRightCol: 1);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final lines = _loading ? <_Stmt>[] : (_balance ? _balanceLines() : _resultLines());
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
        child: Wrap(spacing: 8, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
          SegmentedButton<bool>(
            showSelectedIcon: false,
            segments: const [ButtonSegment(value: true, label: Text('Balance General')), ButtonSegment(value: false, label: Text('Estado de Resultados'))],
            selected: {_balance},
            onSelectionChanged: (s) {
              _balance = s.first;
              _load();
            },
          ),
          if (!_balance)
            DateBtn(label: 'Desde', date: _from, onChanged: (d) {
              _from = d;
              _load();
            }),
          DateBtn(label: _balance ? 'Al' : 'Hasta', date: _to, clearable: false, onChanged: (d) {
            _to = d ?? _to;
            _load();
          }),
          IconButton(tooltip: 'Imprimir / exportar', onPressed: lines.isEmpty ? null : () => _print(lines), icon: const Icon(Icons.print_rounded)),
        ]),
      ),
      Expanded(
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 760),
                  child: ListView(padding: const EdgeInsets.fromLTRB(14, 0, 14, 20), children: [
                    for (final l in lines)
                      Container(
                        padding: EdgeInsets.fromLTRB(8.0 + l.level * 14, l.bold ? 6 : 3, 8, l.bold ? 6 : 3),
                        decoration: BoxDecoration(
                          color: l.value == null ? cs.surfaceContainerHighest : null,
                          border: l.bold && l.value != null ? Border(top: BorderSide(color: cs.outlineVariant)) : null,
                        ),
                        child: Row(children: [
                          Expanded(child: Text(l.label, style: TextStyle(fontSize: 13, fontWeight: l.bold ? FontWeight.w800 : FontWeight.w500))),
                          if (l.value != null) Text(am(l.value!), style: TextStyle(fontSize: 13, fontWeight: l.bold ? FontWeight.w800 : FontWeight.w500, color: l.label.startsWith('Diferencia') ? cs.error : null)),
                        ]),
                      ),
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Text(
                        _balance
                            ? 'Cifras en USD, acumuladas hasta la fecha. El resultado del ejercicio suma ingresos menos costos y gastos de todos los asientos.'
                            : 'Cifras en USD del rango elegido.',
                        style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
                      ),
                    ),
                  ]),
                ),
              ),
      ),
    ]);
  }
}
