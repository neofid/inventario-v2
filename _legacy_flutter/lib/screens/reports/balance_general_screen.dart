import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../../providers/currency_provider.dart';
import '../../services/supabase_service.dart';

class BalanceGeneralScreen extends StatefulWidget {
  const BalanceGeneralScreen({super.key});

  @override
  State<BalanceGeneralScreen> createState() => _BalanceGeneralScreenState();
}

class _BalanceGeneralScreenState extends State<BalanceGeneralScreen> {
  bool _loading = true;
  Map<String, dynamic> _r = {};
  double _clientesVigente = 0, _clientesVencida = 0;
  double _proveedores = 0, _nelson = 0, _atilio = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  double _n(dynamic v) => v == null ? 0 : (v as num).toDouble();
  static final _bsFmt = NumberFormat('#,##0.00', 'es');
  String _bs(double v) => _bsFmt.format(v);

  Future<void> _load() async {
    setState(() => _loading = true);
    final (r, cxc, cxp) = await (
      SupabaseService.getBalanceGeneral(),
      SupabaseService.getCuentasPorCobrar(),
      SupabaseService.getCuentasPorPagar(),
    ).wait;

    double vigente = 0, vencida = 0;
    for (final c in cxc) {
      if (c.isOverdue) {
        vencida += c.balance;
      } else {
        vigente += c.balance;
      }
    }

    double proveedores = 0, nelson = 0, atilio = 0;
    for (final c in cxp) {
      // Sin fecha de vencimiento = inversión de socios (Nelson/Atilio), no un proveedor comercial.
      if (c.dueDate == null) {
        final name = (c.supplierName ?? '').toLowerCase();
        if (name.contains('nelson')) {
          nelson += c.balance;
        } else if (name.contains('atilio')) {
          atilio += c.balance;
        }
      } else {
        proveedores += c.balance;
      }
    }

    if (!mounted) return;
    setState(() {
      _r = r;
      _clientesVigente = vigente;
      _clientesVencida = vencida;
      _proveedores = proveedores;
      _nelson = nelson;
      _atilio = atilio;
      _loading = false;
    });
  }

  Future<void> _editManual(String key, String label, double current) async {
    final ctrl = TextEditingController(text: current == 0 ? '' : current.toStringAsFixed(2));
    final value = await showDialog<double>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(label),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(prefixText: '\$ ', border: OutlineInputBorder()),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancelar')),
          FilledButton(
            onPressed: () => Navigator.pop(context, double.tryParse(ctrl.text.replaceAll(',', '.')) ?? 0),
            child: const Text('Guardar'),
          ),
        ],
      ),
    );
    if (value == null) return;
    await SupabaseService.setBalanceGeneralManual(key, value);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final cp = Provider.of<CurrencyProvider>(context, listen: true);
    final cs = Theme.of(context).colorScheme;
    String am(double v) => cp.formatFixed(v, decimals: 2);

    final cajaGeneral = _n(_r['caja_general']);
    final bancosNacDetalle = [
      for (final x in (_r['bancos_nacionales_detalle'] as List? ?? const []))
        (label: '${(x as Map)['label'] ?? ''}', amount: _n(x['amount']), bs: _n(x['bs'])),
    ];
    final bancosNac = bancosNacDetalle.isNotEmpty ? bancosNacDetalle.fold(0.0, (s, x) => s + x.amount) : _n(_r['bancos_nacionales']);
    final bancosInt = _n(_r['bancos_internacionales']);
    final mercFisica = _n(_r['mercancia_fisica']);
    final transitoPaters = _n(_r['transito_paters']);
    final transitoParkim = _n(_r['transito_parkim']);
    final resultadoDia = _n(_r['resultado_neto_dia']);
    final capitalSocial = _n(_r['capital_social']);
    final resultadosAcum = _n(_r['resultados_acumulados']);
    final retenciones = _n(_r['retenciones_iva_comisiones']);
    final sueldos = _n(_r['sueldos_salarios_por_pagar']);

    final totalActivos = cajaGeneral + bancosNac + bancosInt + _clientesVigente + _clientesVencida + mercFisica + transitoPaters + transitoParkim;
    final cuentasPorCobrar = _clientesVigente + _clientesVencida;
    final totalPasivos = _proveedores + _nelson + _atilio + retenciones + sueldos;
    final totalPatrimonio = capitalSocial + resultadosAcum + resultadoDia;
    final valorNeto = totalActivos - totalPasivos;
    final diferencia = totalActivos - (totalPasivos + totalPatrimonio);

    return Scaffold(
      appBar: AppBar(title: const Text('Balance General')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 820),
                child: RefreshIndicator(
                  onRefresh: _load,
                  child: ListView(
                    padding: const EdgeInsets.all(20),
                    children: [
                      Text('DISERVENCA, C.A.', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                      Text('Balance general contable diario · ${DateFormat('dd/MM/yyyy').format(DateTime.now())}',
                          style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
                      const SizedBox(height: 14),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(18),
                        decoration: BoxDecoration(color: cs.primaryContainer, borderRadius: BorderRadius.circular(16)),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text('Valor neto de la compañía', style: TextStyle(fontSize: 12, color: cs.onPrimaryContainer.withAlpha(200))),
                          const SizedBox(height: 4),
                          Text(am(valorNeto), style: TextStyle(fontSize: 26, fontWeight: FontWeight.w800, color: cs.onPrimaryContainer)),
                        ]),
                      ),
                      const SizedBox(height: 20),
                      _Section(title: 'ACTIVOS', color: const Color(0xFF185FA5), children: [
                        _Group('Efectivo y Disponibilidad', [
                          _Row('1.1.01', 'Caja General', cajaGeneral, am),
                          if (bancosNacDetalle.isEmpty)
                            _Row('1.1.02', 'Bancos Nacionales', bancosNac, am)
                          else
                            for (final b in bancosNacDetalle)
                              _Row('1.1.02', b.label, b.amount, am,
                                  subtitle: b.amount == 0 ? null : 'Bs. ${_bs(b.bs)} · tasa ${_bs((b.bs / b.amount).abs())}'),
                          _Row('1.1.02', 'Bancos Internacionales / USDT', bancosInt, am),
                        ]),
                        _Group('Cuentas por Cobrar', [
                          _Row('1.1.03.01', 'Cuentas por Cobrar', cuentasPorCobrar, am),
                        ]),
                        _Group('Inventario Valorizado', [
                          _Row('1.1.04.01', 'Mercancía Física Disponible', mercFisica, am),
                          _Row('1.1.04.02', 'Mercancía en Tránsito · Grupo Paters', transitoPaters, am),
                          _Row('1.1.04.02', 'Mercancía en Tránsito · Parkim', transitoParkim, am),
                        ]),
                      ], total: 'TOTAL ACTIVOS', totalValue: totalActivos, am: am),
                      const SizedBox(height: 16),
                      _Section(title: 'PASIVOS', color: const Color(0xFF993C1D), children: [
                        _Group('Cuentas por Pagar Comerciales', [
                          _Row('2.1.01', 'Proveedores', _proveedores, am),
                        ]),
                        _Group('Cuentas por Pagar Inversiones / Socios', [
                          _Row('1.1.03.02', 'Nelson Villamizar', _nelson, am),
                          _Row('1.1.03.02', 'Atilio Ustariz', _atilio, am),
                        ]),
                        _Group('Impuestos y Gastos por Pagar', [
                          _Row('2.1.04', 'Retenciones, IVA, Comisiones', retenciones, am, editable: true, onEdit: () => _editManual('retenciones_iva_comisiones', 'Retenciones, IVA, Comisiones', retenciones)),
                          _Row('2.1.06', 'Sueldos y Salarios por Pagar', sueldos, am, editable: true, onEdit: () => _editManual('sueldos_salarios_por_pagar', 'Sueldos y Salarios por Pagar', sueldos)),
                        ]),
                      ], total: 'TOTAL PASIVOS', totalValue: totalPasivos, am: am),
                      const SizedBox(height: 16),
                      _Section(title: 'PATRIMONIO / CAPITAL', color: const Color(0xFF3B6D11), children: [
                        _Group(null, [
                          _Row('3.1.01', 'Capital Social y Aportes', capitalSocial, am, editable: true, onEdit: () => _editManual('capital_social', 'Capital Social y Aportes', capitalSocial)),
                          _Row('3.2.01', 'Resultados Acumulados', resultadosAcum, am, editable: true, onEdit: () => _editManual('resultados_acumulados', 'Resultados Acumulados', resultadosAcum)),
                          _Row('', 'Resultado Neto del Día', resultadoDia, am),
                        ]),
                      ], total: 'TOTAL PATRIMONIO', totalValue: totalPatrimonio, am: am),
                      const SizedBox(height: 20),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: diferencia.abs() < 0.01 ? const Color(0xFFEAF3DE) : const Color(0xFFFCEBEB),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          const Text('Validación final contable', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
                          const SizedBox(height: 8),
                          _ValRow('Total Activo', am(totalActivos)),
                          _ValRow('Total Pasivo + Patrimonio', am(totalPasivos + totalPatrimonio)),
                          _ValRow('Diferencia (debe cuadrar en 0)', am(diferencia), bold: true),
                        ]),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        'Los códigos son los del plan de cuentas de Contabilidad. Nelson y Atilio usan la cuenta 1.1.03.02 (Préstamos a socios y personal) porque su inversión se cruza con esos préstamos al cierre de cada año. Capital Social y Aportes, Resultados Acumulados, Retenciones/IVA/Comisiones y Sueldos y Salarios por Pagar se actualizan a mano: toca el valor para editarlo. El resto se calcula en vivo con los datos del sistema.',
                        style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
              ),
            ),
    );
  }
}

class _Row {
  final String code;
  final String label;
  final double value;
  final String Function(double) am;
  final bool editable;
  final VoidCallback? onEdit;
  final String? subtitle;
  _Row(this.code, this.label, this.value, this.am, {this.editable = false, this.onEdit, this.subtitle});
}

class _Group {
  final String? label;
  final List<_Row> rows;
  _Group(this.label, this.rows);
}

class _Section extends StatelessWidget {
  final String title;
  final Color color;
  final List<_Group> children;
  final String total;
  final double totalValue;
  final String Function(double) am;
  const _Section({required this.title, required this.color, required this.children, required this.total, required this.totalValue, required this.am});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: cs.outlineVariant.withAlpha(120)),
      ),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title, style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13, color: color, letterSpacing: .4)),
        const SizedBox(height: 8),
        for (final g in children) ...[
          if (g.label != null) ...[
            Padding(padding: const EdgeInsets.only(top: 6, bottom: 2), child: Text(g.label!, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: cs.onSurfaceVariant))),
          ],
          for (final r in g.rows)
            InkWell(
              onTap: r.onEdit,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 5),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    SizedBox(width: 64, child: Text(r.code, style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant))),
                    Expanded(child: Text(r.label, style: const TextStyle(fontSize: 13))),
                    Text(r.am(r.value), style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                    if (r.editable) Padding(padding: const EdgeInsets.only(left: 6), child: Icon(Icons.edit_outlined, size: 14, color: cs.onSurfaceVariant)),
                  ]),
                  if (r.subtitle != null)
                    Padding(
                      padding: const EdgeInsets.only(left: 64, top: 1),
                      child: Text(r.subtitle!, style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
                    ),
                ]),
              ),
            ),
        ],
        const Divider(height: 14),
        Row(children: [
          Expanded(child: Text(total, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800))),
          Text(am(totalValue), style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800, color: color)),
        ]),
      ]),
    );
  }
}

class _ValRow extends StatelessWidget {
  final String label;
  final String value;
  final bool bold;
  const _ValRow(this.label, this.value, {this.bold = false});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(children: [
        Expanded(child: Text(label, style: TextStyle(fontSize: 12.5, fontWeight: bold ? FontWeight.w800 : FontWeight.w500))),
        Text(value, style: TextStyle(fontSize: 12.5, fontWeight: bold ? FontWeight.w800 : FontWeight.w600)),
      ]),
    );
  }
}
