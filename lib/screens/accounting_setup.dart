import 'package:flutter/material.dart';
import '../services/accounting_service.dart';
import 'accounting_common.dart';

// ───────────────────────── Plan de cuentas ─────────────────────────

class PlanTab extends StatelessWidget {
  final AcctShared sh;
  const PlanTab({super.key, required this.sh});

  Future<void> _edit(BuildContext context, [Map<String, dynamic>? a]) async {
    final ok = await showDialog<bool>(context: context, builder: (_) => _AccountDialog(accounts: sh.accounts, existing: a));
    if (ok == true) await sh.reload();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
        child: Row(children: [
          const Expanded(child: Text('Las cuentas de "detalle" reciben asientos; las de "grupo" solo suman a sus cuentas hijas.', style: TextStyle(fontSize: 12.5))),
          FilledButton.icon(onPressed: () => _edit(context), icon: const Icon(Icons.add_rounded, size: 18), label: const Text('Nueva cuenta')),
        ]),
      ),
      Expanded(
        child: ListView(padding: const EdgeInsets.fromLTRB(12, 0, 12, 16), children: [
          for (final a in sh.accounts)
            InkWell(
              onTap: () => _edit(context, a),
              child: Container(
                padding: EdgeInsets.fromLTRB(8.0 + 16.0 * AcctShared.depth('${a['code']}'), 7, 8, 7),
                decoration: BoxDecoration(
                  color: a['postable'] == true ? null : cs.surfaceContainerHighest.withAlpha(110),
                  border: Border(bottom: BorderSide(color: cs.outlineVariant.withAlpha(90))),
                ),
                child: Row(children: [
                  SizedBox(width: 92, child: Text('${a['code']}', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: a['active'] == true ? null : cs.onSurfaceVariant))),
                  Expanded(
                    child: Text('${a['name']}', maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 13, fontWeight: a['postable'] == true ? FontWeight.w500 : FontWeight.w800, color: a['active'] == true ? null : cs.onSurfaceVariant)),
                  ),
                  Text(typeLabels['${a['type']}'] ?? '${a['type']}', style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
                  const SizedBox(width: 8),
                  Text(a['postable'] == true ? 'Detalle' : 'Grupo', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: a['postable'] == true ? cs.primary : cs.tertiary)),
                  if (a['active'] != true) Padding(padding: const EdgeInsets.only(left: 8), child: Text('Inactiva', style: TextStyle(fontSize: 11, color: cs.error))),
                  const SizedBox(width: 4),
                  const Icon(Icons.edit_outlined, size: 17),
                ]),
              ),
            ),
        ]),
      ),
    ]);
  }
}

class _AccountDialog extends StatefulWidget {
  final List<Map<String, dynamic>> accounts;
  final Map<String, dynamic>? existing;
  const _AccountDialog({required this.accounts, this.existing});

  @override
  State<_AccountDialog> createState() => _AccountDialogState();
}

class _AccountDialogState extends State<_AccountDialog> {
  final _code = TextEditingController();
  final _name = TextEditingController();
  String _type = 'activo';
  int? _parent;
  bool _postable = true;
  bool _active = true;
  bool _saving = false;
  String? _err;

  bool get _isEdit => widget.existing != null;
  bool get _locked => _isEdit && widget.existing!['used'] == true;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    if (e != null) {
      _code.text = '${e['code']}';
      _name.text = '${e['name']}';
      _type = '${e['type']}';
      _parent = (e['parent_id'] as num?)?.toInt();
      _postable = e['postable'] == true;
      _active = e['active'] == true;
    }
  }

  void _suggestCode(int? parentId) {
    final p = widget.accounts.where((a) => a['id'] == parentId).toList();
    if (p.isEmpty) return;
    final pc = '${p.first['code']}';
    var max = 0;
    for (final a in widget.accounts) {
      final c = '${a['code']}';
      if (c.startsWith('$pc.') && !c.substring(pc.length + 1).contains('.')) {
        final n = int.tryParse(c.substring(pc.length + 1)) ?? 0;
        if (n > max) max = n;
      }
    }
    _code.text = '$pc.${(max + 1).toString().padLeft(2, '0')}';
    _type = '${p.first['type']}';
  }

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _err = null;
    });
    try {
      await AccountingService.saveAccount(id: (widget.existing?['id'] as num?)?.toInt(), code: _code.text.trim(), name: _name.text.trim(), type: _type, parentId: _parent, postable: _postable, active: _active);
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
    return AlertDialog(
      title: Text(_isEdit ? 'Editar cuenta' : 'Nueva cuenta'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (!_isEdit) ...[
              AccountPicker(
                accounts: widget.accounts,
                value: _parent,
                onlyPostable: false,
                label: 'Dentro de (cuenta padre)',
                onChanged: (v) => setState(() {
                  _parent = v;
                  _suggestCode(v);
                }),
              ),
              const SizedBox(height: 10),
            ],
            Row(children: [
              SizedBox(width: 130, child: TextField(controller: _code, enabled: !_locked, decoration: const InputDecoration(labelText: 'Código *', isDense: true))),
              const SizedBox(width: 10),
              Expanded(child: TextField(controller: _name, decoration: const InputDecoration(labelText: 'Nombre *', isDense: true))),
            ]),
            const SizedBox(height: 10),
            DropdownButtonFormField<String>(
              initialValue: _type,
              decoration: const InputDecoration(labelText: 'Tipo', isDense: true),
              items: [for (final e in typeLabels.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
              onChanged: _locked ? null : (v) => setState(() => _type = v ?? _type),
            ),
            SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Cuenta de detalle (recibe asientos)'), value: _postable, onChanged: (v) => setState(() => _postable = v)),
            SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Activa'), value: _active, onChanged: (v) => setState(() => _active = v)),
            if (_locked) Text('Esta cuenta ya tiene movimientos: solo se puede cambiar el nombre.', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
            if (_err != null) Padding(padding: const EdgeInsets.only(top: 6), child: Text(_err!, style: TextStyle(color: cs.error, fontWeight: FontWeight.w600, fontSize: 12.5))),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: _saving ? null : () => Navigator.pop(context, false), child: const Text('Cancelar')),
        FilledButton(onPressed: _saving ? null : _save, child: const Text('Guardar')),
      ],
    );
  }
}

// ───────────────────────── Períodos y cierre ─────────────────────────

const _months = ['enero', 'febrero', 'marzo', 'abril', 'mayo', 'junio', 'julio', 'agosto', 'septiembre', 'octubre', 'noviembre', 'diciembre'];

class PeriodosTab extends StatefulWidget {
  final AcctShared sh;
  const PeriodosTab({super.key, required this.sh});

  @override
  State<PeriodosTab> createState() => _PeriodosTabState();
}

class _PeriodosTabState extends State<PeriodosTab> {
  List<Map<String, dynamic>> _rows = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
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
      final r = await AccountingService.periods();
      if (mounted) setState(() => _rows = r);
    } catch (e) {
      if (mounted) acctSnack(context, AccountingService.errorText(e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _toggle(Map<String, dynamic> p) async {
    final closed = p['closed'] == true;
    final label = '${_months[(p['month'] as num).toInt() - 1]} ${p['year']}';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(closed ? 'Reabrir $label' : 'Cerrar $label'),
        content: Text(closed
            ? 'Se podrán registrar asientos manuales en ese mes otra vez.'
            : 'Ya no se podrán registrar asientos manuales con fecha de ese mes. Si después aparece un documento viejo, su asiento automático se fechará en el mes en curso.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(closed ? 'Reabrir' : 'Cerrar mes')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await AccountingService.setPeriod((p['year'] as num).toInt(), (p['month'] as num).toInt(), !closed);
      await _load();
    } catch (e) {
      if (mounted) acctSnack(context, AccountingService.errorText(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    if (_loading) return const Center(child: CircularProgressIndicator());
    return ListView(padding: const EdgeInsets.all(12), children: [
      Text('Cierra un mes cuando ya revisaste sus asientos y los estados financieros. Un mes cerrado no admite asientos nuevos con esa fecha.', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
      const SizedBox(height: 8),
      for (final p in _rows)
        Card(
          margin: const EdgeInsets.only(bottom: 6),
          child: ListTile(
            dense: true,
            leading: Icon(p['closed'] == true ? Icons.lock_rounded : Icons.lock_open_rounded, color: p['closed'] == true ? cs.error : const Color(0xFF16A34A)),
            title: Text('${_months[(p['month'] as num).toInt() - 1][0].toUpperCase()}${_months[(p['month'] as num).toInt() - 1].substring(1)} ${p['year']}', style: const TextStyle(fontWeight: FontWeight.w700)),
            subtitle: Text('${p['entries']} asientos · ${p['closed'] == true ? 'Cerrado' : 'Abierto'}'),
            trailing: OutlinedButton(onPressed: () => _toggle(p), child: Text(p['closed'] == true ? 'Reabrir' : 'Cerrar mes')),
          ),
        ),
    ]);
  }
}

// ───────────────────────── Conciliación con los módulos ─────────────────────────

class ConciliacionTab extends StatefulWidget {
  final AcctShared sh;
  const ConciliacionTab({super.key, required this.sh});

  @override
  State<ConciliacionTab> createState() => _ConciliacionTabState();
}

class _ConciliacionTabState extends State<ConciliacionTab> {
  List<Map<String, dynamic>> _rows = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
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
      final r = await AccountingService.reconcile();
      if (mounted) setState(() => _rows = r);
    } catch (e) {
      if (mounted) acctSnack(context, AccountingService.errorText(e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    if (_loading) return const Center(child: CircularProgressIndicator());
    return ListView(padding: const EdgeInsets.all(12), children: [
      Row(children: [
        const Expanded(child: Text('Compara lo que dice la contabilidad con lo que dicen los módulos. Si algo no cuadra, aquí se ve primero.', style: TextStyle(fontSize: 12.5))),
        IconButton(tooltip: 'Actualizar', onPressed: _load, icon: const Icon(Icons.refresh_rounded)),
      ]),
      const SizedBox(height: 6),
      for (final r in _rows)
        Builder(builder: (_) {
          final diff = an(r['contable']) - an(r['sistema']);
          final ok = diff.abs() < 0.01;
          return Card(
            margin: const EdgeInsets.only(bottom: 8),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Icon(ok ? Icons.check_circle_rounded : Icons.error_outline_rounded, color: ok ? const Color(0xFF16A34A) : const Color(0xFFE65100), size: 20),
                  const SizedBox(width: 8),
                  Expanded(child: Text('${r['label']}', style: const TextStyle(fontWeight: FontWeight.w800))),
                  Text(ok ? 'Cuadra' : 'Diferencia \$${am(diff.abs())}', style: TextStyle(fontWeight: FontWeight.w800, color: ok ? const Color(0xFF16A34A) : const Color(0xFFE65100))),
                ]),
                const SizedBox(height: 6),
                Wrap(spacing: 20, children: [
                  Text('Contabilidad: \$${am(an(r['contable']))}', style: const TextStyle(fontSize: 13)),
                  Text('Sistema: \$${am(an(r['sistema']))}', style: const TextStyle(fontSize: 13)),
                ]),
                const SizedBox(height: 4),
                Text('${r['note']}', style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
              ]),
            ),
          );
        }),
    ]);
  }
}

// ───────────────────────── Configuración ─────────────────────────

const _mapLabels = <String, String>{
  'caja_USD': 'Caja en dólares (efectivo)',
  'caja_COP': 'Caja en pesos (efectivo)',
  'bank_default_zelle': 'Zelle sin cuenta asignada',
  'bank_default_binance': 'Binance sin cuenta asignada',
  'bank_default_bs': 'Bancos en Bs sin cuenta asignada',
  'bank_default_otro': 'Otras cuentas sin asignar',
  'clientes': 'Clientes (lo que deben)',
  'contado': 'Ventas de contado por depositar',
  'prestamos': 'Préstamos a socios y personal',
  'ventas': 'Ventas',
  'devoluciones': 'Devoluciones sobre ventas',
  'costo_ventas': 'Costo de lo vendido',
  'inventario': 'Inventario (mercancía para la venta)',
  'transito': 'Mercancía en tránsito (importaciones)',
  'imp_gastos': 'Gastos de importación pagados',
  'imp_gastos_por_pagar': 'Gastos de importación por pagar',
  'cxp_nacional': 'Proveedores nacionales',
  'cxp_exterior': 'Proveedores del exterior',
  'compras_contado': 'Compras de contado por conciliar',
  'saldo_favor': 'Saldos a favor de clientes',
  'comision_cambio': 'Comisiones y diferencias en cambios',
  'por_clasificar_ingreso': 'Ingresos por clasificar',
  'por_clasificar_gasto': 'Gastos por clasificar',
  'apertura': 'Saldos iniciales por conciliar',
  'flete': 'Ingresos por flete',
  'gasto_operativo': 'Gastos operativos',
  'gasto_flota': 'Gastos flota de carga pesada',
  'viaticos': 'Viáticos',
  'diferencial': 'Diferencial cambiario',
};

class ConfigTab extends StatefulWidget {
  final AcctShared sh;
  final VoidCallback pickStart;
  const ConfigTab({super.key, required this.sh, required this.pickStart});

  @override
  State<ConfigTab> createState() => _ConfigTabState();
}

class _ConfigTabState extends State<ConfigTab> {
  Map<String, int> _map = {};
  List<Map<String, dynamic>> _concepts = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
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
    try {
      final m = await AccountingService.mappings();
      final c = await AccountingService.concepts();
      if (mounted) {
        setState(() {
          _map = m;
          _concepts = c;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _loading = false);
        acctSnack(context, AccountingService.errorText(e));
      }
    }
  }

  Future<void> _setMap(String key, int? acc) async {
    if (acc == null) return;
    try {
      await AccountingService.setMapping(key, acc);
      if (mounted) {
        setState(() => _map[key] = acc);
        acctSnack(context, 'Guardado. Los asientos ya hechos no cambian; los nuevos usarán esta cuenta.');
      }
    } catch (e) {
      if (mounted) acctSnack(context, AccountingService.errorText(e));
    }
  }

  Future<void> _setConcept(Map<String, dynamic> c, int? acc) async {
    try {
      await AccountingService.setConceptAccount((c['id'] as num).toInt(), acc);
      if (mounted) setState(() => c['account_id'] = acc);
    } catch (e) {
      if (mounted) acctSnack(context, AccountingService.errorText(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    if (_loading) return const Center(child: CircularProgressIndicator());
    final accounts = widget.sh.accounts;
    Widget title(String t, [String? sub]) => Padding(
          padding: const EdgeInsets.only(top: 14, bottom: 6),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(t, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
            if (sub != null) Text(sub, style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
          ]),
        );
    final start = widget.sh.start;
    return ListView(padding: const EdgeInsets.fromLTRB(12, 0, 12, 24), children: [
      title('Inicio de la contabilidad', 'Solo se generan asientos de documentos desde esta fecha. Lo anterior debe entrar con un asiento de apertura (saldos iniciales).'),
      Row(children: [
        Text(start == null ? 'Sin definir' : adm(start), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
        const SizedBox(width: 12),
        OutlinedButton.icon(onPressed: widget.pickStart, icon: const Icon(Icons.event_rounded, size: 18), label: const Text('Cambiar')),
      ]),
      title('Cuenta contable de cada operación', 'A qué cuenta va cada cosa cuando el sistema genera los asientos.'),
      for (final e in _mapLabels.entries)
        if (_map.containsKey(e.key))
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: LayoutBuilder(builder: (_, c) {
              final wide = c.maxWidth > 640;
              final picker = AccountPicker(accounts: accounts, value: _map[e.key], label: wide ? 'Cuenta' : e.value, width: wide ? 340 : null, onChanged: (v) => _setMap(e.key, v));
              return wide ? Row(children: [Expanded(child: Text(e.value, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13))), picker]) : picker;
            }),
          ),
      title('Conceptos de caja', 'Cada concepto de retiro o de ingreso usa esta cuenta. Los conceptos se crean en Flujo de Caja (botón de ajustes).'),
      for (final c in _concepts)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: LayoutBuilder(builder: (_, w) {
            final wide = w.maxWidth > 640;
            final label = '${c['kind'] == 'ingreso' ? 'Ingreso' : 'Retiro'} · ${c['name']}';
            final picker = AccountPicker(accounts: accounts, value: (c['account_id'] as num?)?.toInt(), label: wide ? 'Cuenta' : label, width: wide ? 340 : null, onChanged: (v) => _setConcept(c, v));
            return wide ? Row(children: [Expanded(child: Text(label, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13))), picker]) : picker;
          }),
        ),
      if (_concepts.isEmpty) const Text('Todavía no hay conceptos de caja.'),
    ]);
  }
}
