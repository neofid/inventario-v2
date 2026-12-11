import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../services/supabase_service.dart';
import '../widgets/desk_kit.dart';
import 'nomina_horas_extras_tab.dart';
import 'nomina_pago_screen.dart';
import 'nomina_utilidades_tab.dart';

final _n2 = NumberFormat('#,##0.00', 'es');
String _usd(Object? v) => '\$${_n2.format(_num(v))}';
String _bsf(Object? v) => 'Bs ${_n2.format(_num(v))}';
double _num(Object? v) => ((v as num?) ?? 0).toDouble();
String _err(Object e) => '$e'.replaceAll('PostgrestException(message: ', '').replaceAll(RegExp(r', code:.*'), '').replaceAll('Exception: ', '');
String _fecha(Object? v) {
  final d = DateTime.tryParse('$v');
  return d == null ? '' : DateFormat('dd/MM/yyyy').format(d);
}

String _iso(DateTime d) => DateFormat('yyyy-MM-dd').format(d);

double? _parse(String s) {
  var t = s.trim().replaceAll(RegExp(r'[^\d,.\-]'), '');
  if (t.isEmpty) return null;
  if (t.contains(',')) t = t.replaceAll('.', '').replaceAll(',', '.');
  return double.tryParse(t);
}

String _antig(Object? ingreso, Object? egreso) {
  final a = DateTime.tryParse('$ingreso');
  if (a == null) return '—';
  final b = DateTime.tryParse('$egreso') ?? DateTime.now();
  var m = (b.year - a.year) * 12 + b.month - a.month;
  if (b.day < a.day) m--;
  if (m < 0) m = 0;
  final y = m ~/ 12;
  final r = m % 12;
  return y > 0 ? '$y a${r > 0 ? ' $r m' : ''}' : '$r m';
}

const _tipoLabel = {'asignacion': 'Asignación', 'deduccion': 'Deducción', 'aporte_patronal': 'Aporte patronal'};
const _calcLabel = {'fijo': 'Monto fijo', 'porcentaje': 'Porcentaje', 'por_unidad': 'Por unidad', 'manual': 'Manual (cada corrida)', 'automatico': 'Automático'};
const _baseLabel = {'sueldo': 'sueldo', 'sueldo_ves': 'sueldo en Bs', 'asignaciones': 'asignaciones'};
Color _tipoColor(String t) => switch (t) { 'asignacion' => Colors.green.shade700, 'deduccion' => Colors.red.shade700, _ => Colors.blueGrey };

/// Nómina: empleados, conceptos (asignaciones, deducciones y aportes) y parámetros, todo configurable.
/// El "modo de prueba" usa datos ficticios aparte, sin tocar los reales.
class NominaScreen extends StatefulWidget {
  const NominaScreen({super.key});
  @override
  State<NominaScreen> createState() => _NominaScreenState();
}

class _NominaScreenState extends State<NominaScreen> {
  bool? _prueba;
  bool _busy = false;
  int _gen = 0;

  @override
  void initState() {
    super.initState();
    SupabaseService.getNominaModo().then((v) {
      if (mounted) setState(() => _prueba = v);
    }).catchError((_) {
      if (mounted) setState(() => _prueba = false);
    });
  }

  Future<void> _toggle() async {
    setState(() => _busy = true);
    try {
      final v = await SupabaseService.setNominaModo(!(_prueba ?? false));
      if (mounted) {
        setState(() {
          _prueba = v;
          _gen++;
        });
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_err(e))));
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final test = _prueba == true;
    return DefaultTabController(
      length: 6,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Nómina'),
          actions: [
            if (_prueba != null)
              Tooltip(
                message: 'Datos ficticios aparte: no tocan los empleados ni los pagos reales',
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  const Text('Modo prueba', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
                  Switch(value: test, onChanged: _busy ? null : (_) => _toggle()),
                  const SizedBox(width: 6),
                ]),
              ),
          ],
          bottom: const TabBar(tabs: [Tab(text: 'Empleados'), Tab(text: 'Conceptos'), Tab(text: 'Parámetros'), Tab(text: 'Horas extras'), Tab(text: 'Utilidades'), Tab(text: 'Pago')]),
        ),
        body: _prueba == null
            ? const Center(child: CircularProgressIndicator())
            : Column(children: [
                if (test)
                  Container(
                    width: double.infinity,
                    color: Colors.amber.shade200,
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    child: const Text('MODO DE PRUEBA · Datos ficticios aparte: no tocan los empleados, conceptos ni pagos reales. Lo que cargues aquí es independiente.', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                  ),
                Expanded(child: TabBarView(key: ValueKey(_gen), children: const [_EmpleadosTab(), _ConceptosTab(), _ParametrosTab(), NominaHorasExtrasTab(), NominaUtilidadesTab(), NominaPagoTab()])),
              ]),
      ),
    );
  }
}

// ───────────────────────── Empleados ─────────────────────────

class _EmpleadosTab extends StatefulWidget {
  const _EmpleadosTab();
  @override
  State<_EmpleadosTab> createState() => _EmpleadosTabState();
}

class _EmpleadosTabState extends State<_EmpleadosTab> with AutomaticKeepAliveClientMixin {
  List<Map<String, dynamic>>? _rows;
  String? _error;
  bool _retirados = false;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await SupabaseService.getNominaEmpleados();
      if (mounted) setState(() => _rows = r);
    } catch (e) {
      if (mounted) setState(() => _error = _err(e));
    }
  }

  Future<void> _edit([Map<String, dynamic>? e]) async {
    final ok = await showDialog<bool>(context: context, builder: (_) => _EmpleadoDialog(empleado: e));
    if (ok == true) _load();
  }

  Future<void> _conceptos(Map<String, dynamic> e) async {
    await showDialog<void>(context: context, builder: (_) => _EmpleadoConceptosDialog(empleado: e));
    _load();
  }

  Future<void> _delete(Map<String, dynamic> e) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Eliminar empleado'),
        content: Text('Se elimina la ficha de ${e['nombre']} y sus conceptos asignados. Si solo dejó de trabajar, mejor cambia su estado a «Retirado» para conservar el historial.'),
        actions: [TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancelar')), FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Eliminar'))],
      ),
    );
    if (ok != true) return;
    try {
      await SupabaseService.deleteNominaEmpleado((e['id'] as num).toInt());
      _load();
    } catch (x) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_err(x))));
    }
  }

  String _sueldo(Map<String, dynamic> e) => switch ('${e['sueldo_moneda']}') {
        'VES' => _bsf(e['sueldo_ves']),
        'MIXTO' => '${_usd(e['sueldo_usd'])} + ${_bsf(e['sueldo_ves'])}',
        _ => _usd(e['sueldo_usd']),
      };

  String _esquema(Map<String, dynamic> e) {
    final m = e['esquema_pago'];
    if (m is! Map || m.isEmpty) return 'Se decide en cada pago';
    final p = <String>[
      if (_num(m['USD']) > 0) '${_num(m['USD']).toStringAsFixed(0)} % \$',
      if (_num(m['COP']) > 0) '${_num(m['COP']).toStringAsFixed(0)} % COP',
      if (_num(m['VES']) > 0) '${_num(m['VES']).toStringAsFixed(0)} % Bs',
    ];
    return p.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    if (_error != null) return Center(child: Text(_error!));
    final all = _rows;
    if (all == null) return const Center(child: CircularProgressIndicator());
    final cs = Theme.of(context).colorScheme;
    final wide = deskWide(context);
    final rows = all.where((e) => _retirados || e['estado'] != 'retirado').toList();
    final activos = all.where((e) => e['estado'] != 'retirado').toList();
    final baseUsd = activos.fold<double>(0, (s, e) => s + _num(e['sueldo_usd']));
    final baseVes = activos.fold<double>(0, (s, e) => s + _num(e['sueldo_ves']));
    (String, Color) est(String s) => switch (s) { 'vacaciones' => ('Vacaciones', Colors.indigo), 'suspendido' => ('Suspendido', Colors.orange.shade800), 'retirado' => ('Retirado', Colors.grey), _ => ('Activo', Colors.green.shade700) };
    return DeskPage(
      child: RefreshIndicator(
        onRefresh: _load,
        child: ListView(padding: EdgeInsets.fromLTRB(wide ? 24 : 12, 16, wide ? 24 : 12, 40), children: [
          Row(children: [
            const Expanded(child: Text('Empleados', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w900))),
            if (all.any((e) => e['estado'] == 'retirado'))
              Padding(padding: const EdgeInsets.only(right: 8), child: FilterChip(label: const Text('Ver retirados'), selected: _retirados, onSelected: (v) => setState(() => _retirados = v))),
            FilledButton.icon(onPressed: () => _edit(), icon: const Icon(Icons.person_add_alt_1), label: const Text('Nuevo empleado')),
          ]),
          const SizedBox(height: 14),
          DeskKpiRow([
            DeskKpi('Empleados activos', '${activos.length}', cs.primary),
            DeskKpi('Sueldos mensuales en dólares', _usd(baseUsd), Colors.green.shade700),
            DeskKpi('Sueldos mensuales en bolívares', _bsf(baseVes), Colors.indigo),
          ]),
          const SizedBox(height: 18),
          DeskPanel(
            title: 'Personal (${rows.length})',
            subtitle: 'Toca una fila para editar la ficha. El sueldo es el mensual; la corrida lo reparte según la periodicidad.',
            padding: EdgeInsets.zero,
            child: rows.isEmpty
                ? Padding(
                    padding: const EdgeInsets.all(32),
                    child: Column(children: [
                      const Text('Todavía no hay empleados.', textAlign: TextAlign.center),
                      const SizedBox(height: 10),
                      FilledButton.icon(onPressed: () => _edit(), icon: const Icon(Icons.person_add_alt_1), label: const Text('Agregar el primero')),
                    ]),
                  )
                : wide
                    ? DeskTable(
                        cols: const [
                          DeskCol('EMPLEADO', flex: 3),
                          DeskCol('CARGO', flex: 2),
                          DeskCol('INGRESO', width: 130),
                          DeskCol('SUELDO MENSUAL', width: 170, right: true),
                          DeskCol('PERIODO', width: 90),
                          DeskCol('FORMA DE PAGO', flex: 2),
                          DeskCol('ESTADO', width: 100),
                          DeskCol('', width: 156),
                        ],
                        colors: [for (final e in rows) e['estado'] == 'retirado' ? Colors.grey.withValues(alpha: .08) : null],
                        onTap: [for (final e in rows) () => _edit(e)],
                        rows: [
                          for (final e in rows)
                            [
                              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                deskText('${e['nombre']}', bold: true, size: 13.5),
                                if ((e['cedula'] ?? '').toString().isNotEmpty) deskText('${e['cedula']}', size: 11.5, color: cs.onSurfaceVariant),
                              ]),
                              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                deskText('${e['cargo'] ?? '—'}'),
                                if ((e['departamento'] ?? '').toString().isNotEmpty) deskText('${e['departamento']}', size: 11.5, color: cs.onSurfaceVariant),
                              ]),
                              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                deskText(e['fecha_ingreso'] == null ? '—' : _fecha(e['fecha_ingreso'])),
                                if (e['fecha_ingreso'] != null) deskText(_antig(e['fecha_ingreso'], e['fecha_egreso']), size: 11.5, color: cs.onSurfaceVariant),
                              ]),
                              deskText(_sueldo(e), bold: true),
                              deskText(e['periodicidad'] == null ? 'General' : '${e['periodicidad']}'.replaceFirstMapped(RegExp('^.'), (m) => m[0]!.toUpperCase())),
                              deskText(_esquema(e), size: 12.5),
                              DeskPill(est('${e['estado']}').$1, est('${e['estado']}').$2),
                              Row(mainAxisSize: MainAxisSize.min, children: [
                                IconButton(tooltip: 'Conceptos asignados (${e['n_conceptos']})', visualDensity: VisualDensity.compact, onPressed: () => _conceptos(e), icon: Badge(isLabelVisible: (e['n_conceptos'] as num? ?? 0) > 0, label: Text('${e['n_conceptos']}'), child: const Icon(Icons.tune_rounded, size: 20))),
                                IconButton(tooltip: 'Editar', visualDensity: VisualDensity.compact, onPressed: () => _edit(e), icon: const Icon(Icons.edit_outlined, size: 20)),
                                IconButton(tooltip: 'Eliminar', visualDensity: VisualDensity.compact, onPressed: () => _delete(e), icon: const Icon(Icons.delete_outline, size: 20)),
                              ]),
                            ],
                        ],
                      )
                    : Column(children: [
                        for (final e in rows)
                          ListTile(
                            onTap: () => _edit(e),
                            title: Text('${e['nombre']}', style: const TextStyle(fontWeight: FontWeight.w700)),
                            subtitle: Text('${e['cargo'] ?? ''} · ${_sueldo(e)}\nIngreso ${e['fecha_ingreso'] == null ? '—' : _fecha(e['fecha_ingreso'])} (${_antig(e['fecha_ingreso'], e['fecha_egreso'])})'),
                            isThreeLine: true,
                            trailing: PopupMenuButton<String>(
                              onSelected: (v) => v == 'c' ? _conceptos(e) : (v == 'e' ? _edit(e) : _delete(e)),
                              itemBuilder: (_) => const [PopupMenuItem(value: 'c', child: Text('Conceptos')), PopupMenuItem(value: 'e', child: Text('Editar')), PopupMenuItem(value: 'x', child: Text('Eliminar'))],
                            ),
                          ),
                      ]),
          ),
        ]),
      ),
    );
  }
}

InputDecoration _dec(String label, {String? suffix, String? prefix, String? helper}) => InputDecoration(
      labelText: label,
      suffixText: suffix,
      prefixText: prefix,
      helperText: helper,
      helperMaxLines: 2,
      isDense: true,
      floatingLabelBehavior: FloatingLabelBehavior.always,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
      border: const OutlineInputBorder(),
    );

Future<String?> _pedirNombre(BuildContext context, String titulo, {String inicial = ''}) {
  final ctrl = TextEditingController(text: inicial);
  return showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(titulo),
      content: SizedBox(width: 360, child: TextField(controller: ctrl, autofocus: true, decoration: _dec('Nombre'), onSubmitted: (v) => Navigator.pop(ctx, v.trim()))),
      actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')), FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text.trim()), child: const Text('Guardar'))],
    ),
  );
}

class _DateBox extends StatelessWidget {
  final String label;
  final DateTime? value;
  final ValueChanged<DateTime?> onChanged;
  final double width;
  const _DateBox({required this.label, required this.value, required this.onChanged, this.width = 250});
  @override
  Widget build(BuildContext context) => SizedBox(
        width: width,
        child: InkWell(
          onTap: () async {
            final d = await showDatePicker(context: context, initialDate: value ?? DateTime.now(), firstDate: DateTime(1990), lastDate: DateTime(2100));
            if (d != null) onChanged(d);
          },
          child: InputDecorator(
            decoration: _dec(label).copyWith(suffixIcon: value == null ? const Icon(Icons.event, size: 20) : IconButton(icon: const Icon(Icons.clear, size: 18), onPressed: () => onChanged(null))),
            child: Text(value == null ? '—' : DateFormat('dd/MM/yyyy').format(value!)),
          ),
        ),
      );
}

class _EmpleadoDialog extends StatefulWidget {
  final Map<String, dynamic>? empleado;
  const _EmpleadoDialog({this.empleado});
  @override
  State<_EmpleadoDialog> createState() => _EmpleadoDialogState();
}

class _EmpleadoDialogState extends State<_EmpleadoDialog> {
  final _c = <String, TextEditingController>{};
  String _estado = 'activo', _period = '';
  DateTime? _ingreso, _egreso;
  List<Map<String, dynamic>> _cargos = [], _deptos = [];
  String _cargo = '', _depto = '';
  bool _decide = true;
  bool _saving = false;
  String? _error;

  TextEditingController _t(String k, [Object? v]) => _c.putIfAbsent(k, () => TextEditingController(text: v == null ? '' : '$v'));

  @override
  void initState() {
    super.initState();
    final e = widget.empleado;
    for (final k in ['nombre', 'cedula', 'cargo', 'departamento', 'telefono', 'email', 'banco', 'cuenta', 'pago_movil', 'nota']) {
      _t(k, e?[k]);
    }
    _t('sueldo_usd', e == null || _num(e['sueldo_usd']) == 0 ? '' : _n2.format(_num(e['sueldo_usd'])));
    _t('sueldo_ves', e == null || _num(e['sueldo_ves']) == 0 ? '' : _n2.format(_num(e['sueldo_ves'])));
    _cargo = (e?['cargo'] ?? '').toString().trim();
    _depto = (e?['departamento'] ?? '').toString().trim();
    _loadCat();
    final m = e?['esquema_pago'];
    _decide = m is! Map || m.isEmpty;
    _t('p_usd', m is Map && _num(m['USD']) > 0 ? _num(m['USD']).toStringAsFixed(0) : '');
    _t('p_cop', m is Map && _num(m['COP']) > 0 ? _num(m['COP']).toStringAsFixed(0) : '');
    _t('p_ves', m is Map && _num(m['VES']) > 0 ? _num(m['VES']).toStringAsFixed(0) : '');
    if (e != null) {
      _estado = '${e['estado']}';
      _period = '${e['periodicidad'] ?? ''}';
      _ingreso = DateTime.tryParse('${e['fecha_ingreso']}');
      _egreso = DateTime.tryParse('${e['fecha_egreso']}');
    }
  }

  Future<void> _loadCat() async {
    try {
      final r = await SupabaseService.getNominaCatalogo();
      if (!mounted) return;
      setState(() {
        _cargos = [for (final x in r) if (x['tipo'] == 'cargo') x];
        _deptos = [for (final x in r) if (x['tipo'] == 'departamento') x];
      });
    } catch (_) {}
  }

  /// Lista desplegable de cargos o departamentos (configurable); «Agregar nuevo…» lo crea y lo deja elegido.
  Widget _catDrop(String tipo, String label) {
    final list = tipo == 'cargo' ? _cargos : _deptos;
    final cur = tipo == 'cargo' ? _cargo : _depto;
    final names = <String>[for (final c in list) if (c['activo'] == true || '${c['nombre']}' == cur) '${c['nombre']}'];
    if (cur.isNotEmpty && !names.contains(cur)) names.add(cur);
    return SizedBox(
      width: 250,
      child: DropdownButtonFormField<String>(
        key: ValueKey('$tipo|$cur|${names.length}'),
        initialValue: cur,
        isExpanded: true,
        decoration: _dec(label),
        items: [
          const DropdownMenuItem(value: '', child: Text('Sin definir', overflow: TextOverflow.ellipsis)),
          for (final n in names) DropdownMenuItem(value: n, child: Text(n, overflow: TextOverflow.ellipsis)),
          const DropdownMenuItem(value: '__nuevo__', child: Row(children: [Icon(Icons.add, size: 18), SizedBox(width: 6), Text('Agregar nuevo…')])),
        ],
        onChanged: (v) async {
          if (v == '__nuevo__') {
            final n = await _pedirNombre(context, 'Nuevo ${tipo == 'cargo' ? 'cargo' : 'departamento'}');
            if (n == null || n.isEmpty) {
              setState(() {});
              return;
            }
            try {
              await SupabaseService.saveNominaCatalogoItem({'tipo': tipo, 'nombre': n});
            } catch (e) {
              if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_err(e))));
            }
            await _loadCat();
            if (mounted) {
              setState(() {
                if (tipo == 'cargo') {
                  _cargo = n;
                } else {
                  _depto = n;
                }
              });
            }
            return;
          }
          setState(() {
            if (tipo == 'cargo') {
              _cargo = v ?? '';
            } else {
              _depto = v ?? '';
            }
          });
        },
      ),
    );
  }

  @override
  void dispose() {
    for (final c in _c.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    String v(String k) => _c[k]!.text.trim();
    if (v('nombre').isEmpty) return setState(() => _error = 'Escribe el nombre del empleado');
    final usd = _parse(v('sueldo_usd')) ?? 0;
    Map<String, dynamic>? esq;
    if (!_decide) {
      final a = _parse(v('p_usd')) ?? 0, b = _parse(v('p_cop')) ?? 0, d = _parse(v('p_ves')) ?? 0;
      if ((a + b + d - 100).abs() > 0.01) return setState(() => _error = 'Los porcentajes de la forma de pago deben sumar 100 (suman ${(a + b + d).toStringAsFixed(0)})');
      esq = {'USD': a, 'COP': b, 'VES': d};
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await SupabaseService.saveNominaEmpleado({
        if (widget.empleado != null) 'id': widget.empleado!['id'],
        'nombre': v('nombre'),
        'cedula': v('cedula'),
        'cargo': _cargo,
        'departamento': _depto,
        'telefono': v('telefono'),
        'email': v('email'),
        'fecha_ingreso': _ingreso == null ? null : _iso(_ingreso!),
        'fecha_egreso': _egreso == null ? null : _iso(_egreso!),
        'estado': _estado,
        'periodicidad': _period.isEmpty ? null : _period,
        // el sueldo se fija siempre en dólares; lo que va en bolívares y en pesos lo define el reparto del pago
        'sueldo_moneda': 'USD',
        'sueldo_usd': usd,
        'sueldo_ves': 0,
        'esquema_pago': esq,
        'banco': v('banco'),
        'cuenta': v('cuenta'),
        'pago_movil': v('pago_movil'),
        'nota': v('nota'),
      });
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = _err(e);
          _saving = false;
        });
      }
    }
  }

  Widget _f(String k, String label, {double width = 250, TextInputType? kt, String? suffix, String? prefix, String? helper}) =>
      SizedBox(width: width, child: TextField(controller: _t(k), keyboardType: kt, decoration: _dec(label, suffix: suffix, prefix: prefix, helper: helper)));

  Widget _h(String t) => Padding(padding: const EdgeInsets.only(top: 18, bottom: 8), child: Text(t, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14)));

  @override
  Widget build(BuildContext context) {
    final money = const TextInputType.numberWithOptions(decimal: true);
    return AlertDialog(
      title: Text(widget.empleado == null ? 'Nuevo empleado' : 'Ficha de ${widget.empleado!['nombre']}'),
      content: SizedBox(
        width: 580,
        child: SingleChildScrollView(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const SizedBox(height: 6),
            Wrap(spacing: 12, runSpacing: 14, children: [
              _f('nombre', 'Nombre completo', width: 360),
              _f('cedula', 'Cédula', width: 170),
              _catDrop('cargo', 'Cargo'),
              _catDrop('departamento', 'Departamento'),
              _f('telefono', 'Teléfono', kt: TextInputType.phone),
              _f('email', 'Correo', kt: TextInputType.emailAddress),
            ]),
            _h('Relación laboral'),
            Wrap(spacing: 12, runSpacing: 14, children: [
              _DateBox(label: 'Fecha de ingreso', value: _ingreso, onChanged: (d) => setState(() => _ingreso = d)),
              SizedBox(
                width: 250,
                child: DropdownButtonFormField<String>(
                  isExpanded: true,
                  initialValue: _estado,
                  decoration: _dec('Estado'),
                  items: const [
                    DropdownMenuItem(value: 'activo', child: Text('Activo', overflow: TextOverflow.ellipsis)),
                    DropdownMenuItem(value: 'vacaciones', child: Text('De vacaciones', overflow: TextOverflow.ellipsis)),
                    DropdownMenuItem(value: 'suspendido', child: Text('Suspendido', overflow: TextOverflow.ellipsis)),
                    DropdownMenuItem(value: 'retirado', child: Text('Retirado', overflow: TextOverflow.ellipsis)),
                  ],
                  onChanged: (v) => setState(() => _estado = v ?? 'activo'),
                ),
              ),
              if (_estado == 'retirado') _DateBox(label: 'Fecha de egreso', value: _egreso, onChanged: (d) => setState(() => _egreso = d)),
              SizedBox(
                width: 250,
                child: DropdownButtonFormField<String>(
                  isExpanded: true,
                  initialValue: _period,
                  decoration: _dec('Periodicidad de pago'),
                  items: const [
                    DropdownMenuItem(value: '', child: Text('La general (Parámetros)', overflow: TextOverflow.ellipsis)),
                    DropdownMenuItem(value: 'semanal', child: Text('Semanal', overflow: TextOverflow.ellipsis)),
                    DropdownMenuItem(value: 'quincenal', child: Text('Quincenal', overflow: TextOverflow.ellipsis)),
                    DropdownMenuItem(value: 'mensual', child: Text('Mensual', overflow: TextOverflow.ellipsis)),
                  ],
                  onChanged: (v) => setState(() => _period = v ?? ''),
                ),
              ),
            ]),
            _h('Sueldo mensual pactado'),
            _f('sueldo_usd', 'Sueldo mensual en dólares', width: 250, kt: money, prefix: '\$ ', helper: 'El sueldo se fija en dólares; en el pago se reparte entre bolívares, pesos y dólares'),
            _h('Cómo se le paga'),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              controlAffinity: ListTileControlAffinity.leading,
              value: _decide,
              onChanged: (v) => setState(() => _decide = v ?? true),
              title: const Text('Decidir en cada pago cuánto va en cada moneda'),
              subtitle: const Text('Si lo desmarcas, queda una preferencia que se propone en cada pago; allí se puede cambiar según lo que haya en caja o lo que pida el empleado'),
            ),
            if (!_decide) ...[
              Wrap(spacing: 12, runSpacing: 14, children: [
                _f('p_ves', 'En bolívares', width: 150, kt: money, suffix: '%'),
                _f('p_cop', 'En pesos', width: 150, kt: money, suffix: '%'),
                _f('p_usd', 'En dólares', width: 150, kt: money, suffix: '%'),
              ]),
              Builder(builder: (_) {
                final t = (_parse(_t('p_ves').text) ?? 0) + (_parse(_t('p_cop').text) ?? 0) + (_parse(_t('p_usd').text) ?? 0);
                final ok = (t - 100).abs() < 0.01;
                return Padding(padding: const EdgeInsets.only(top: 6), child: Text(ok ? 'Suma 100 %' : 'Suma ${t.toStringAsFixed(0)} % (debe sumar 100)', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: ok ? Colors.green.shade700 : Colors.red.shade700)));
              }),
            ],
            const SizedBox(height: 14),
            Wrap(spacing: 12, runSpacing: 14, children: [
              _f('banco', 'Banco'),
              _f('cuenta', 'Número de cuenta'),
              _f('pago_movil', 'Pago móvil (teléfono)'),
            ]),
            const SizedBox(height: 14),
            TextField(controller: _t('nota'), maxLines: 2, decoration: _dec('Nota')),
            if (_error != null) Padding(padding: const EdgeInsets.only(top: 10), child: Text(_error!, style: const TextStyle(color: Colors.red))),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: _saving ? null : () => Navigator.pop(context), child: const Text('Cancelar')),
        FilledButton(onPressed: _saving ? null : _save, child: const Text('Guardar')),
      ],
    );
  }
}

/// Conceptos que se le asignan a un empleado (cada uno se enciende o se apaga, con un valor propio si hace falta).
class _EmpleadoConceptosDialog extends StatefulWidget {
  final Map<String, dynamic> empleado;
  const _EmpleadoConceptosDialog({required this.empleado});
  @override
  State<_EmpleadoConceptosDialog> createState() => _EmpleadoConceptosDialogState();
}

class _EmpleadoConceptosDialogState extends State<_EmpleadoConceptosDialog> {
  List<Map<String, dynamic>>? _rows;
  String? _error;

  int get _id => (widget.empleado['id'] as num).toInt();

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await SupabaseService.getNominaEmpleadoConceptos(_id);
      if (mounted) setState(() => _rows = r);
    } catch (e) {
      if (mounted) setState(() => _error = _err(e));
    }
  }

  Future<void> _set(Map<String, dynamic> c, bool activo, {double? valor, bool keepValor = true}) async {
    try {
      await SupabaseService.setNominaEmpleadoConcepto(
        empleado: _id,
        concepto: (c['concepto_id'] as num).toInt(),
        activo: activo,
        valor: keepValor ? (valor ?? (c['valor'] == null ? null : _num(c['valor']))) : valor,
      );
      await _load();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_err(e))));
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final rows = _rows;
    return AlertDialog(
      title: Text('Conceptos de ${widget.empleado['nombre']}'),
      content: SizedBox(
        width: 620,
        child: _error != null
            ? Text(_error!)
            : rows == null
                ? const SizedBox(height: 80, child: Center(child: CircularProgressIndicator()))
                : rows.isEmpty
                    ? const Text('Todavía no hay conceptos. Créalos (o carga las plantillas) en la pestaña Conceptos.')
                    : SingleChildScrollView(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text('Enciende los que le corresponden a este empleado. Los marcados «a todos» aplican siempre; el valor propio reemplaza al del concepto.', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
                          const SizedBox(height: 10),
                          for (final tipo in const ['asignacion', 'deduccion', 'aporte_patronal']) ...[
                            if (rows.any((r) => r['tipo'] == tipo)) Padding(padding: const EdgeInsets.only(top: 10, bottom: 4), child: DeskPill(_tipoLabel[tipo]!, _tipoColor(tipo))),
                            for (final c in rows.where((r) => r['tipo'] == tipo))
                              Container(
                                padding: const EdgeInsets.symmetric(vertical: 4),
                                decoration: BoxDecoration(border: Border(bottom: BorderSide(color: cs.outlineVariant.withValues(alpha: .4)))),
                                child: Row(children: [
                                  Switch(value: c['aplica_a_todos'] == true || c['asignado'] == true, onChanged: c['aplica_a_todos'] == true ? null : (v) => _set(c, v)),
                                  Expanded(
                                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                      Text('${c['nombre']}', style: TextStyle(fontWeight: FontWeight.w700, color: c['activo_concepto'] == true ? null : cs.onSurfaceVariant)),
                                      Text(
                                        c['aplica_a_todos'] == true
                                            ? 'Aplica a todos${c['activo_concepto'] == true ? '' : ' (concepto desactivado)'}'
                                            : '${_calcLabel[c['calculo']]}${c['activo_concepto'] == true ? '' : ' · concepto desactivado'}',
                                        style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
                                      ),
                                    ]),
                                  ),
                                  if (c['asignado'] == true && c['aplica_a_todos'] != true && c['calculo'] != 'automatico' && c['calculo'] != 'manual')
                                    _ValorField(
                                      key: ValueKey('v${c['concepto_id']}_${c['valor']}'),
                                      value: c['valor'] == null ? null : _num(c['valor']),
                                      hint: _n2.format(_num(c['valor_concepto'])),
                                      suffix: c['calculo'] == 'porcentaje' ? '%' : (c['moneda'] == 'VES' ? 'Bs' : (c['moneda'] == 'COP' ? 'COP' : '\$')),
                                      onCommit: (v) => _set(c, true, valor: v, keepValor: false),
                                    ),
                                ]),
                              ),
                          ],
                        ]),
                      ),
      ),
      actions: [FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Listo'))],
    );
  }
}

class _ValorField extends StatefulWidget {
  final double? value;
  final String hint, suffix;
  final ValueChanged<double?> onCommit;
  const _ValorField({super.key, required this.value, required this.hint, required this.suffix, required this.onCommit});
  @override
  State<_ValorField> createState() => _ValorFieldState();
}

class _ValorFieldState extends State<_ValorField> {
  late final TextEditingController _c = TextEditingController(text: widget.value == null ? '' : _n2.format(widget.value));
  final FocusNode _f = FocusNode();

  @override
  void initState() {
    super.initState();
    _f.addListener(() {
      if (!_f.hasFocus) _commit();
    });
  }

  @override
  void dispose() {
    _c.dispose();
    _f.dispose();
    super.dispose();
  }

  void _commit() {
    final v = _parse(_c.text);
    if (v != widget.value) widget.onCommit(v);
  }

  @override
  Widget build(BuildContext context) => SizedBox(
        width: 130,
        child: TextField(
          controller: _c,
          focusNode: _f,
          textAlign: TextAlign.right,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(isDense: true, border: const OutlineInputBorder(), hintText: widget.hint, suffixText: widget.suffix),
          onSubmitted: (_) => _commit(),
        ),
      );
}

// ───────────────────────── Conceptos ─────────────────────────

class _ConceptosTab extends StatefulWidget {
  const _ConceptosTab();
  @override
  State<_ConceptosTab> createState() => _ConceptosTabState();
}

class _ConceptosTabState extends State<_ConceptosTab> with AutomaticKeepAliveClientMixin {
  List<Map<String, dynamic>>? _rows;
  String? _error;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await SupabaseService.getNominaConceptos();
      if (mounted) setState(() => _rows = r);
    } catch (e) {
      if (mounted) setState(() => _error = _err(e));
    }
  }

  Future<void> _edit([Map<String, dynamic>? c]) async {
    final ok = await showDialog<bool>(context: context, builder: (_) => _ConceptoDialog(concepto: c));
    if (ok == true) _load();
  }

  Future<void> _plantillas() async {
    try {
      final n = await SupabaseService.sembrarPlantillasNomina();
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(n == 0 ? 'Las plantillas ya estaban cargadas' : '$n plantillas cargadas (están desactivadas: actívalas y revisa sus valores)')));
      _load();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_err(e))));
    }
  }

  Future<void> _toggle(Map<String, dynamic> c, bool v) async {
    try {
      await SupabaseService.saveNominaConcepto({...c, 'activo': v});
      _load();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_err(e))));
    }
  }

  Future<void> _delete(Map<String, dynamic> c) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (x) => AlertDialog(
        title: const Text('Eliminar concepto'),
        content: Text('Se elimina «${c['nombre']}» y se quita de los empleados que lo tienen asignado. Si solo quieres dejar de usarlo, mejor desactívalo.'),
        actions: [TextButton(onPressed: () => Navigator.pop(x, false), child: const Text('Cancelar')), FilledButton(onPressed: () => Navigator.pop(x, true), child: const Text('Eliminar'))],
      ),
    );
    if (ok != true) return;
    try {
      await SupabaseService.deleteNominaConcepto((c['id'] as num).toInt());
      _load();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_err(e))));
    }
  }

  String _valor(Map<String, dynamic> c) {
    String m(num v) => switch ('${c['moneda']}') { 'VES' => _bsf(v), 'COP' => 'COP ${NumberFormat('#,##0', 'es').format(v)}', _ => _usd(v) };
    return switch ('${c['calculo']}') {
      'fijo' => m(_num(c['valor'])),
      'porcentaje' => '${_n2.format(_num(c['valor']))} % del ${_baseLabel[c['base']] ?? 'sueldo'}',
      'por_unidad' => '${m(_num(c['valor']))} por unidad',
      'manual' => 'Se escribe en cada corrida',
      _ => 'Automático',
    };
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    if (_error != null) return Center(child: Text(_error!));
    final rows = _rows;
    if (rows == null) return const Center(child: CircularProgressIndicator());
    final cs = Theme.of(context).colorScheme;
    final wide = deskWide(context);
    return DeskPage(
      child: RefreshIndicator(
        onRefresh: _load,
        child: ListView(padding: EdgeInsets.fromLTRB(wide ? 24 : 12, 16, wide ? 24 : 12, 40), children: [
          Row(children: [
            const Expanded(child: Text('Conceptos de nómina', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w900))),
            OutlinedButton.icon(onPressed: _plantillas, icon: const Icon(Icons.library_add_outlined), label: const Text('Cargar plantillas')),
            const SizedBox(width: 8),
            FilledButton.icon(onPressed: () => _edit(), icon: const Icon(Icons.add), label: const Text('Nuevo concepto')),
          ]),
          const SizedBox(height: 6),
          Text('Asignaciones suman, deducciones restan y los aportes patronales solo cuentan para el costo. Todo se agrega, modifica o elimina; los porcentajes de ley vienen como plantillas desactivadas para que los confirmes con tu contador.',
              style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
          const SizedBox(height: 16),
          DeskPanel(
            title: 'Conceptos (${rows.length})',
            padding: EdgeInsets.zero,
            child: rows.isEmpty
                ? const Padding(padding: EdgeInsets.all(32), child: Center(child: Text('Sin conceptos. Carga las plantillas o crea el primero.', textAlign: TextAlign.center)))
                : wide
                    ? DeskTable(
                        cols: const [
                          DeskCol('TIPO', width: 130),
                          DeskCol('CONCEPTO', flex: 3),
                          DeskCol('CÁLCULO', flex: 2),
                          DeskCol('VALOR', flex: 2),
                          DeskCol('APLICA A', width: 110),
                          DeskCol('ACTIVO', width: 70),
                          DeskCol('', width: 112),
                        ],
                        onTap: [for (final c in rows) () => _edit(c)],
                        rows: [
                          for (final c in rows)
                            [
                              DeskPill(_tipoLabel['${c['tipo']}'] ?? '${c['tipo']}', _tipoColor('${c['tipo']}')),
                              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                deskText('${c['nombre']}', bold: true, size: 13.5, color: c['activo'] == true ? null : cs.onSurfaceVariant),
                                if ((c['nota'] ?? '').toString().isNotEmpty) deskText('${c['nota']}', size: 11.5, color: cs.onSurfaceVariant),
                              ]),
                              deskText(_calcLabel['${c['calculo']}'] ?? '${c['calculo']}'),
                              deskText(_valor(c), size: 12.5),
                              deskText(c['aplica_a_todos'] == true ? 'Todos' : '${c['n_empleados']} empleados', size: 12.5),
                              Switch(value: c['activo'] == true, onChanged: (v) => _toggle(c, v)),
                              Row(mainAxisSize: MainAxisSize.min, children: [
                                IconButton(tooltip: 'Editar', visualDensity: VisualDensity.compact, onPressed: () => _edit(c), icon: const Icon(Icons.edit_outlined, size: 20)),
                                IconButton(tooltip: 'Eliminar', visualDensity: VisualDensity.compact, onPressed: () => _delete(c), icon: const Icon(Icons.delete_outline, size: 20)),
                              ]),
                            ],
                        ],
                      )
                    : Column(children: [
                        for (final c in rows)
                          ListTile(
                            onTap: () => _edit(c),
                            title: Text('${c['nombre']}', style: const TextStyle(fontWeight: FontWeight.w700)),
                            subtitle: Text('${_tipoLabel['${c['tipo']}']} · ${_valor(c)}'),
                            trailing: Switch(value: c['activo'] == true, onChanged: (v) => _toggle(c, v)),
                          ),
                      ]),
          ),
        ]),
      ),
    );
  }
}

class _ConceptoDialog extends StatefulWidget {
  final Map<String, dynamic>? concepto;
  const _ConceptoDialog({this.concepto});
  @override
  State<_ConceptoDialog> createState() => _ConceptoDialogState();
}

class _ConceptoDialogState extends State<_ConceptoDialog> {
  final _nombre = TextEditingController(), _codigo = TextEditingController(), _valor = TextEditingController(), _tope = TextEditingController(), _nota = TextEditingController(), _orden = TextEditingController(text: '100');
  String _tipo = 'asignacion', _calculo = 'fijo', _moneda = 'USD', _base = 'sueldo';
  bool _todos = false, _imponible = true, _activo = true, _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final c = widget.concepto;
    if (c != null) {
      _nombre.text = '${c['nombre']}';
      _codigo.text = '${c['codigo']}';
      _tipo = '${c['tipo']}';
      _calculo = '${c['calculo']}';
      _moneda = '${c['moneda']}';
      _base = '${c['base'] ?? 'sueldo'}';
      _valor.text = _num(c['valor']) == 0 ? '' : _n2.format(_num(c['valor']));
      _tope.text = c['tope'] == null ? '' : _n2.format(_num(c['tope']));
      _nota.text = '${c['nota'] ?? ''}';
      _orden.text = '${c['orden'] ?? 100}';
      _todos = c['aplica_a_todos'] == true;
      _imponible = c['imponible'] == true;
      _activo = c['activo'] == true;
    }
  }

  @override
  void dispose() {
    for (final c in [_nombre, _codigo, _valor, _tope, _nota, _orden]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    if (_nombre.text.trim().isEmpty) return setState(() => _error = 'Escribe el nombre del concepto');
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await SupabaseService.saveNominaConcepto({
        if (widget.concepto != null) 'id': widget.concepto!['id'],
        'nombre': _nombre.text.trim(),
        'codigo': _codigo.text.trim(),
        'tipo': _tipo,
        'calculo': _calculo,
        'valor': (_calculo == 'manual' || _calculo == 'automatico') ? 0 : (_parse(_valor.text) ?? 0),
        'moneda': _moneda,
        'base': _calculo == 'porcentaje' ? _base : null,
        'tope': _calculo == 'porcentaje' ? _parse(_tope.text) : null,
        'aplica_a_todos': _todos,
        'imponible': _imponible,
        'activo': _activo,
        'orden': int.tryParse(_orden.text.trim()) ?? 100,
        'nota': _nota.text.trim(),
      });
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = _err(e);
          _saving = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final money = const TextInputType.numberWithOptions(decimal: true);
    final sym = switch (_moneda) { 'VES' => 'Bs', 'COP' => 'COP', _ => '\$' };
    return AlertDialog(
      title: Text(widget.concepto == null ? 'Nuevo concepto' : 'Editar concepto'),
      content: SizedBox(
        width: 540,
        child: SingleChildScrollView(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const SizedBox(height: 6),
            Wrap(spacing: 12, runSpacing: 14, children: [
              SizedBox(width: 320, child: TextField(controller: _nombre, decoration: _dec('Nombre'))),
              SizedBox(width: 170, child: TextField(controller: _codigo, decoration: _dec('Código', helper: 'Opcional'))),
              SizedBox(
                width: 250,
                child: DropdownButtonFormField<String>(
                  isExpanded: true,
                  initialValue: _tipo,
                  decoration: _dec('Tipo'),
                  items: [for (final e in _tipoLabel.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
                  onChanged: (v) => setState(() => _tipo = v ?? 'asignacion'),
                ),
              ),
              SizedBox(
                width: 250,
                child: DropdownButtonFormField<String>(
                  isExpanded: true,
                  initialValue: _calculo,
                  decoration: _dec('Cómo se calcula'),
                  items: [for (final e in _calcLabel.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
                  onChanged: (v) => setState(() => _calculo = v ?? 'fijo'),
                ),
              ),
              if (_calculo != 'manual' && _calculo != 'automatico')
                SizedBox(width: 250, child: TextField(controller: _valor, keyboardType: money, decoration: _dec(_calculo == 'porcentaje' ? 'Porcentaje' : (_calculo == 'por_unidad' ? 'Valor por unidad' : 'Monto'), suffix: _calculo == 'porcentaje' ? '%' : null, prefix: _calculo == 'porcentaje' ? null : '$sym '))),
              if (true)
                SizedBox(
                  width: 250,
                  child: DropdownButtonFormField<String>(
                    isExpanded: true,
                    initialValue: _moneda,
                    decoration: _dec('Moneda'),
                    items: const [DropdownMenuItem(value: 'USD', child: Text('Dólares', overflow: TextOverflow.ellipsis)), DropdownMenuItem(value: 'VES', child: Text('Bolívares', overflow: TextOverflow.ellipsis)), DropdownMenuItem(value: 'COP', child: Text('Pesos', overflow: TextOverflow.ellipsis))],
                    onChanged: (v) => setState(() => _moneda = v ?? 'USD'),
                  ),
                ),
              if (_calculo == 'porcentaje') ...[
                SizedBox(
                  width: 250,
                  child: DropdownButtonFormField<String>(
                    isExpanded: true,
                    initialValue: _base,
                    decoration: _dec('Se calcula sobre'),
                    items: [for (final e in _baseLabel.entries) DropdownMenuItem(value: e.key, child: Text(e.value[0].toUpperCase() + e.value.substring(1)))],
                    onChanged: (v) => setState(() => _base = v ?? 'sueldo'),
                  ),
                ),
                SizedBox(width: 250, child: TextField(controller: _tope, keyboardType: money, decoration: _dec('Tope de la base', helper: 'Opcional, en la moneda del concepto'))),
              ],
              SizedBox(width: 120, child: TextField(controller: _orden, keyboardType: TextInputType.number, decoration: _dec('Orden'))),
            ]),
            const SizedBox(height: 8),
            SwitchListTile(contentPadding: EdgeInsets.zero, dense: true, value: _todos, onChanged: (v) => setState(() => _todos = v), title: const Text('Aplica a todos los empleados'), subtitle: const Text('Si no, se asigna empleado por empleado')),
            SwitchListTile(contentPadding: EdgeInsets.zero, dense: true, value: _imponible, onChanged: (v) => setState(() => _imponible = v), title: const Text('Cuenta para prestaciones, vacaciones y utilidades'), subtitle: const Text('Forma parte del salario con el que se calculan')),
            SwitchListTile(contentPadding: EdgeInsets.zero, dense: true, value: _activo, onChanged: (v) => setState(() => _activo = v), title: const Text('Activo')),
            const SizedBox(height: 8),
            TextField(controller: _nota, maxLines: 2, decoration: _dec('Nota')),
            if (_error != null) Padding(padding: const EdgeInsets.only(top: 10), child: Text(_error!, style: const TextStyle(color: Colors.red))),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: _saving ? null : () => Navigator.pop(context), child: const Text('Cancelar')),
        FilledButton(onPressed: _saving ? null : _save, child: const Text('Guardar')),
      ],
    );
  }
}

// ───────────────────────── Parámetros ─────────────────────────

class _ParametrosTab extends StatefulWidget {
  const _ParametrosTab();
  @override
  State<_ParametrosTab> createState() => _ParametrosTabState();
}

class _ParametrosTabState extends State<_ParametrosTab> with AutomaticKeepAliveClientMixin {
  List<Map<String, dynamic>>? _rows;
  String? _error;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await SupabaseService.getNominaParametros();
      if (mounted) setState(() => _rows = r);
    } catch (e) {
      if (mounted) setState(() => _error = _err(e));
    }
  }

  Future<void> _set(String clave, String valor) async {
    try {
      await SupabaseService.setNominaParametro(clave, valor);
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(duration: Duration(seconds: 1), content: Text('Guardado')));
      _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_err(e))));
        _load();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    if (_error != null) return Center(child: Text(_error!));
    final rows = _rows;
    if (rows == null) return const Center(child: CircularProgressIndicator());
    final cs = Theme.of(context).colorScheme;
    final wide = deskWide(context);
    final grupos = <String>[];
    for (final r in rows) {
      if (!grupos.contains(r['grupo'])) grupos.add('${r['grupo']}');
    }
    return DeskPage(
      child: RefreshIndicator(
        onRefresh: _load,
        child: ListView(padding: EdgeInsets.fromLTRB(wide ? 24 : 12, 16, wide ? 24 : 12, 40), children: [
          const Text('Parámetros', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w900)),
          const SizedBox(height: 6),
          Text('Estos valores alimentan los cálculos de la nómina, las vacaciones, las utilidades y las prestaciones. Cámbialos aquí cuando cambie la ley o tu política; se guardan al salir del campo.', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
          const SizedBox(height: 16),
          const _ListasPanel(),
          for (final g in grupos)
            DeskPanel(
              title: g,
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Column(children: [
                for (final r in rows.where((x) => x['grupo'] == g))
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                    child: Row(children: [
                      Expanded(child: Text('${r['descripcion'] ?? r['clave']}', style: const TextStyle(fontSize: 13.5))),
                      const SizedBox(width: 12),
                      if (r['tipo'] == 'opcion')
                        DropdownButton<String>(
                          value: '${r['valor']}',
                          items: [for (final o in (r['opciones'] as List? ?? const [])) DropdownMenuItem(value: '$o', child: Text('$o'[0].toUpperCase() + '$o'.substring(1)))],
                          onChanged: (v) {
                            if (v != null) _set('${r['clave']}', v);
                          },
                        )
                      else
                        _ValorField(key: ValueKey('${r['clave']}_${r['valor']}'), value: _parse('${r['valor'] ?? ''}'), hint: '', suffix: '', onCommit: (v) => _set('${r['clave']}', v == null ? '' : '$v')),
                    ]),
                  ),
              ]),
            ),
        ]),
      ),
    );
  }
}

/// Listas configurables de cargos y departamentos (las que aparecen como desplegables en la ficha del empleado).
class _ListasPanel extends StatefulWidget {
  const _ListasPanel();
  @override
  State<_ListasPanel> createState() => _ListasPanelState();
}

class _ListasPanelState extends State<_ListasPanel> {
  List<Map<String, dynamic>>? _rows;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await SupabaseService.getNominaCatalogo();
      if (mounted) setState(() => _rows = r);
    } catch (_) {
      if (mounted) setState(() => _rows = []);
    }
  }

  void _msg(Object e) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_err(e))));
  }

  Future<void> _add(String tipo) async {
    final n = await _pedirNombre(context, 'Nuevo ${tipo == 'cargo' ? 'cargo' : 'departamento'}');
    if (n == null || n.isEmpty) return;
    try {
      await SupabaseService.saveNominaCatalogoItem({'tipo': tipo, 'nombre': n});
      _load();
    } catch (e) {
      _msg(e);
    }
  }

  Future<void> _edit(Map<String, dynamic> c) async {
    final n = await _pedirNombre(context, 'Cambiar nombre', inicial: '${c['nombre']}');
    if (n == null || n.isEmpty || n == '${c['nombre']}') return;
    try {
      await SupabaseService.saveNominaCatalogoItem({'id': c['id'], 'tipo': c['tipo'], 'nombre': n});
      _load();
    } catch (e) {
      _msg(e);
    }
  }

  Future<void> _delete(Map<String, dynamic> c) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (x) => AlertDialog(
        title: const Text('Quitar de la lista'),
        content: Text('Se quita «${c['nombre']}» de la lista. Los empleados que ya lo tienen lo conservan.'),
        actions: [TextButton(onPressed: () => Navigator.pop(x, false), child: const Text('Cancelar')), FilledButton(onPressed: () => Navigator.pop(x, true), child: const Text('Quitar'))],
      ),
    );
    if (ok != true) return;
    try {
      await SupabaseService.deleteNominaCatalogoItem((c['id'] as num).toInt());
      _load();
    } catch (e) {
      _msg(e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final rows = _rows;
    if (rows == null) return const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator()));
    Widget panel(String tipo, String titulo, String sub) => DeskPanel(
          title: titulo,
          subtitle: sub,
          child: Wrap(spacing: 8, runSpacing: 8, children: [
            for (final c in rows.where((x) => x['tipo'] == tipo))
              InputChip(label: Text('${c['nombre']}'), onPressed: () => _edit(c), onDeleted: () => _delete(c), deleteIcon: const Icon(Icons.close_rounded, size: 16)),
            ActionChip(avatar: const Icon(Icons.add, size: 16), label: const Text('Agregar'), onPressed: () => _add(tipo)),
          ]),
        );
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      panel('cargo', 'Cargos', 'Aparecen como lista desplegable en la ficha del empleado. Toca uno para cambiarle el nombre.'),
      panel('departamento', 'Departamentos', 'Igual que los cargos.'),
    ]);
  }
}
