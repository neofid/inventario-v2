import '../utils/document_email.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../providers/currency_provider.dart';
import '../services/flujo_export_service.dart';
import '../services/supabase_service.dart';
import '../screens/bank_adjustment_screen.dart' show kBankIngresoConcepts, kBankEgresoConcepts;

/// Hoja "Imprimir / Exportar" del Flujo de caja (efectivo o bancos): se eligen los filtros
/// y se imprime o se descarga en PDF, Excel, CSV o TXT, o se envía el PDF por WhatsApp.
Future<void> showFlujoExport(BuildContext context, {required bool bank, bool mayor = false}) {
  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    constraints: BoxConstraints(maxWidth: 620, maxHeight: MediaQuery.of(context).size.height * 0.92),
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
    builder: (_) => _FlujoExportSheet(bank: bank, mayor: mayor),
  );
}

class _FlujoExportSheet extends StatefulWidget {
  final bool bank;
  final bool mayor; // Caja mayor
  const _FlujoExportSheet({required this.bank, this.mayor = false});

  @override
  State<_FlujoExportSheet> createState() => _FlujoExportSheetState();
}

class _FlujoExportSheetState extends State<_FlujoExportSheet> {
  static final _day = DateFormat('dd/MM/yyyy');

  List<FlujoRow> _all = [];
  bool _loading = true;
  String? _error;
  bool _busy = false;

  DateTime? _from;
  DateTime? _to;
  String? _cuenta;
  String? _banco; // sub-cuenta concreta dentro de _cuenta (ej. Provincial o Bancamiga, dentro de Bolívares (Bs))
  String? _tipo;
  String? _vendedor;
  String? _estado; // conf | pend | rech | asig | noasig
  bool _newestFirst = true;
  bool _showSaldo = true; // incluir el saldo actual de cada cuenta en el resumen
  bool _showNota = true; // incluir la nota/observación de cada movimiento
  bool _showVendedor = true; // incluir el vendedor (o persona) de cada movimiento
  bool _showConcepto = true; // incluir el concepto de cada movimiento
  bool _groupByCuenta = false; // separar el listado de movimientos por cuenta (banco o moneda), con subtotal de cada una
  final _search = TextEditingController();
  Set<String> _conceptosSel = {}; // vacío = todos los conceptos
  List<String> _pettyConcepts = []; // conceptos configurados de Caja principal (Configuración > Caja), ingreso + retiro

  String get _title => widget.mayor ? 'Caja mayor' : widget.bank ? 'Bancos (Bs, Zelle, Binance Pay)' : 'Caja principal (efectivo)';
  String get _baseName => widget.mayor ? 'caja_mayor' : widget.bank ? 'flujo_bancos' : 'flujo_caja_efectivo';

  @override
  void initState() {
    super.initState();
    if (widget.bank && !widget.mayor) {
      // arranca con lo que ya se filtró en la pantalla de Bancos
      _from = BankExportHint.from;
      _to = BankExportHint.to;
      _cuenta = BankExportHint.account == null ? null : FlujoRow.bankAccountLabel(BankExportHint.account!);
      _vendedor = BankExportHint.seller;
      _estado = BankExportHint.status;
      // si en pantalla no se eligió ningún rango de fecha, no se trae el historial completo en silencio:
      // arranca en el mes en curso (igual que Caja principal); quien quiera más lo elige a mano.
      if (_from == null && _to == null) {
        final now = DateTime.now();
        _from = DateTime(now.year, now.month, 1);
        _to = now;
      }
    } else if (!widget.mayor) {
      // Caja principal: por defecto solo el mes en curso (si no, se trae todo el historial); quien
      // quiera más rango lo elige a mano con "Desde"/"Hasta".
      final now = DateTime.now();
      _from = DateTime(now.year, now.month, 1);
      _to = now;
    }
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      if (!widget.mayor) {
        final concepts = await Future.wait([
          SupabaseService.getRetiroConcepts(onlyActive: true),
          SupabaseService.getRetiroConcepts(onlyActive: true, kind: 'ingreso'),
        ]);
        _pettyConcepts = ({for (final c in [...concepts[0], ...concepts[1]]) c['name'] as String}.toList()..sort());
      }
      final rows = widget.mayor
          ? [for (final m in ((await SupabaseService.getCajaMayor())['movements'] as List? ?? const [])) FlujoRow.fromMayor(Map<String, dynamic>.from(m as Map))]
          : widget.bank
              ? (await SupabaseService.getAllBankMovements()).map(FlujoRow.fromBank).toList()
              : [
                  ...(await SupabaseService.getPettyCashMovements()).map(FlujoRow.fromCash),
                  // gastos en Bs registrados desde el botón "Retiro" de la Caja principal: salen
                  // del banco (bank_movements), no de petty_cash_movements, pero se imprimen aquí
                  // junto a los demás porque se registraron desde esta misma pantalla.
                  ...(await SupabaseService.getBsGastoMovements()).map(FlujoRow.fromBank),
                ];
      if (!mounted) return;
      // balanceBase sigue con todos los movimientos (el saldo actual de la cuenta sí debe incluir la
      // sincerización); _all es lo que se lista y se exporta, y ahí no se muestran: son un ajuste
      // interno (corrigen un bug, no son actividad real de la cuenta), no algo que imprimir o exportar.
      FlujoExport.balanceBase = rows;
      setState(() {
        _all = rows.where((r) => !isSincerizacionConcept(r.concepto)).toList();
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'No se pudieron cargar los movimientos.';
        _loading = false;
      });
    }
  }

  List<String> get _cuentas => ({for (final r in _all) r.cuenta}.toList()..sort());
  List<String> get _bancos => _cuenta == null ? [] : ({for (final r in _all) if (r.cuenta == _cuenta && r.sub.isNotEmpty) r.sub}.toList()..sort());
  List<String> get _vendedores => ({for (final r in _all) if (r.vendedor.isNotEmpty) r.vendedor}.toList()..sort());
  bool get _binance => _cuenta == 'Binance Pay';
  static const _estadoLabels = {'conf': 'Confirmados', 'pend': 'Sin confirmar', 'rech': 'Rechazados', 'asig': 'Asignados', 'noasig': 'Sin asignar'};
  List<String> get _estados => _binance ? ['asig', 'noasig'] : ['conf', 'pend', 'rech'];
  List<String> get _tipos => ({for (final r in _all) r.tipo}.toList()..sort());

  /// Caja principal y Bancos: los conceptos configurados en Configuración > Caja (los mismos que ofrece
  /// "Retiro"/"Ingreso") -- en Bancos también aparecen movimientos con estos conceptos cuando el retiro/ingreso
  /// se pagó desde una cuenta de banco, además de los predeterminados de "Ajuste de banco" (ingreso/egreso),
  /// sin repetir "Error bancario corregido" (está en las dos) ni "Otro" (no sirve para filtrar).
  /// Caja mayor: no tiene una lista configurable (el concepto se escribe libre), así que se derivan de los datos.
  List<String> get _conceptos {
    if (widget.mayor) return ({for (final r in _all) if (r.concepto.isNotEmpty) r.concepto}.toList()..sort());
    final s = {..._pettyConcepts};
    if (widget.bank) s.addAll({...kBankIngresoConcepts, ...kBankEgresoConcepts}..remove('Otro'));
    return s.toList()..sort();
  }

  List<FlujoRow> get _rows {
    final q = _search.text.trim().toLowerCase();
    final out = _all.where((r) {
      if (_from != null && r.date.isBefore(DateTime(_from!.year, _from!.month, _from!.day))) return false;
      if (_to != null && r.date.isAfter(DateTime(_to!.year, _to!.month, _to!.day, 23, 59, 59))) return false;
      if (_cuenta != null && r.cuenta != _cuenta) return false;
      if (_banco != null && r.sub != _banco) return false;
      if (_tipo != null && r.tipo != _tipo) return false;
      if (_vendedor != null && r.vendedor != _vendedor) return false;
      if (widget.bank && !widget.mayor && _estado != null) {
        final st = r.status;
        final ok = switch (_estado) {
          'conf' => st == 'confirmado',
          'pend' => st != 'confirmado' && st != 'rechazado',
          'rech' => st == 'rechazado',
          'asig' => !r.unassigned,
          'noasig' => r.unassigned,
          _ => true,
        };
        if (!ok) return false;
      }
      // un concepto elegido (ej. "Gastos flota de carga pesada") también debe emparejar las filas que le
      // añadieron el camión/tipo de gasto al final (ej. "Gastos flota de carga pesada · Tritón · Peajes")
      if (_conceptosSel.isNotEmpty && !_conceptosSel.any((c) => r.concepto == c || r.concepto.startsWith('$c ·'))) return false;
      if (q.isNotEmpty) {
        final hay = '${r.concepto} ${r.persona} ${r.referencia} ${r.envia} ${r.comprobante} ${r.amount}'.toLowerCase();
        if (!hay.contains(q)) return false;
      }
      return true;
    }).toList();
    out.sort((a, b) => _newestFirst ? b.date.compareTo(a.date) : a.date.compareTo(b.date));
    return out;
  }

  String get _filtersText {
    final parts = [
      if (_from != null) 'Desde ${_day.format(_from!)}',
      if (_to != null) 'Hasta ${_day.format(_to!)}',
      if (_cuenta != null) 'Cuenta: $_cuenta',
      if (_banco != null) 'Banco: $_banco',
      if (_tipo != null) 'Tipo: $_tipo',
      if (_vendedor != null) 'Vendedor: $_vendedor',
      if (widget.bank && _estado != null) 'Estado: ${_estadoLabels[_estado]}',
      if (_conceptosSel.isNotEmpty) 'Concepto: ${_conceptosSel.join(', ')}',
      if (_groupByCuenta) widget.bank ? 'Agrupado por banco' : 'Agrupado por moneda',
      if (_search.text.trim().isNotEmpty) 'Búsqueda: "${_search.text.trim()}"',
      _newestFirst ? 'Más recientes primero' : 'Más antiguos primero',
    ];
    final hasFilter = _from != null ||
        _to != null ||
        _cuenta != null ||
        _banco != null ||
        _tipo != null ||
        _vendedor != null ||
        (widget.bank && _estado != null) ||
        _conceptosSel.isNotEmpty ||
        _search.text.trim().isNotEmpty ||
        _groupByCuenta;
    return hasFilter ? parts.join(' · ') : 'Sin filtros (todos los movimientos) · ${parts.last}';
  }

  /// Elegir uno o varios conceptos de la lista desplegable, en vez de escribirlos en el buscador.
  Future<void> _pickConceptos() async {
    final opts = _conceptos;
    if (opts.isEmpty) return;
    final sel = {..._conceptosSel};
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Concepto'),
          content: SizedBox(
            width: 380,
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                for (final c in opts)
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    value: sel.contains(c),
                    title: Text(c, style: const TextStyle(fontSize: 13.5)),
                    onChanged: (v) => setDialogState(() => v == true ? sel.add(c) : sel.remove(c)),
                  ),
              ]),
            ),
          ),
          actions: [
            TextButton(onPressed: () => setDialogState(sel.clear), child: const Text('Limpiar')),
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Aplicar')),
          ],
        ),
      ),
    );
    if (ok == true) setState(() => _conceptosSel = sel);
  }

  Future<void> _pickDate(bool from) async {
    final d = await showDatePicker(
      context: context,
      initialDate: (from ? _from : _to) ?? DateTime.now(),
      firstDate: DateTime(2020),
      lastDate: DateTime.now().add(const Duration(days: 1)),
    );
    if (d != null) setState(() => from ? _from = d : _to = d);
  }

  Future<void> _run(Future<void> Function(List<FlujoRow> rows, String company) action) async {
    if (_busy) return;
    final rows = _rows;
    if (rows.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No hay movimientos con estos filtros.')));
      return;
    }
    final company = Provider.of<CurrencyProvider>(context, listen: false).companyName;
    FlujoExport.showSaldo = _showSaldo;
    FlujoExport.showConcepto = _showConcepto;
    FlujoExport.showVendedor = _showVendedor;
    FlujoExport.showNota = _showNota;
    setState(() => _busy = true);
    try {
      await action(rows, company);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('No se pudo completar: $e')));
    } finally {
      // estas opciones valen solo para este reporte
      FlujoExport.showSaldo = true;
      FlujoExport.showConcepto = true;
      FlujoExport.showVendedor = true;
      FlujoExport.showNota = true;
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Resumen de saldos de todas las cuentas: solo el monto de cada una.
  Future<void> _runBalances({required bool print}) async {
    if (_busy) return;
    final company = Provider.of<CurrencyProvider>(context, listen: false).companyName;
    setState(() => _busy = true);
    try {
      final res = await Future.wait([
        SupabaseService.getPettyCashBalances(),
        SupabaseService.getCajaMayorBalances(),
        SupabaseService.getBankBalancesByAccount(),
        SupabaseService.getActivePaymentAccounts().catchError((_) => <Map<String, dynamic>>[]),
      ]);
      final principal = res[0] as Map<String, double>;
      final mayor = res[1] as Map<String, double>;
      final banks = res[2] as List<Map<String, dynamic>>;
      final accounts = res[3] as List<Map<String, dynamic>>;
      // cada cuenta de Bancos con su saldo, incluso las que están en cero y no tienen movimientos
      final seen = {for (final b in banks) if (b['payment_account_id'] != null) (b['payment_account_id'] as num).toInt()};
      final extra = <BalanceLine>[
        for (final a in accounts)
          if (!seen.contains((a['id'] as num).toInt()) && a['payment_methods'] is Map && (a['payment_methods'] as Map)['cash'] != true)
            BalanceLine(
              'Bancos',
              '${(a['payment_methods'] as Map)['label']} · ${a['label']}',
              (a['payment_methods'] as Map)['base'] == 'binance_pay' ? 'USDT' : (((a['payment_methods'] as Map)['currencies'] as List?)?.first as String? ?? 'USD'),
              0,
            ),
      ];
      final lines = <BalanceLine>[
        BalanceLine('Caja principal', 'Caja principal · dólares', 'USD', principal['USD'] ?? 0),
        BalanceLine('Caja principal', 'Caja principal · pesos', 'COP', principal['COP'] ?? 0),
        BalanceLine('Caja mayor', 'Caja mayor · dólares', 'USD', mayor['USD'] ?? 0),
        BalanceLine('Caja mayor', 'Caja mayor · pesos', 'COP', mayor['COP'] ?? 0),
        for (final b in banks)
          if (((b['balance'] as num?)?.toDouble() ?? 0).abs() > 0.004 || b['payment_account_id'] != null)
            BalanceLine(
              'Bancos',
              '${FlujoRow.bankAccountLabel(b['account'] as String? ?? 'otro')} · ${b['label']}',
              b['account'] == 'binance_pay' ? 'USDT' : (b['currency'] as String? ?? 'USD'),
              (b['balance'] as num?)?.toDouble() ?? 0,
            ),
        ...extra,
      ];
      if (print) {
        await FlujoExport.printBalances(company: company, lines: lines);
      } else {
        await FlujoExport.downloadBalances(company: company, lines: lines);
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('No se pudo completar: $e')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _dateButton(String label, DateTime? value, bool from) {
    return Expanded(
      child: OutlinedButton.icon(
        onPressed: () => _pickDate(from),
        icon: const Icon(Icons.calendar_today_outlined, size: 15),
        label: Text(value == null ? label : _day.format(value), style: const TextStyle(fontSize: 12.5)),
      ),
    );
  }

  Widget _action(IconData icon, String label, VoidCallback onTap) => FilledButton.tonalIcon(
        onPressed: _busy || _loading ? null : onTap,
        icon: Icon(icon, size: 18),
        label: Text(label),
      );

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final rows = _rows;
    final sums = FlujoExport.summary(rows);
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Imprimir / Exportar', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 17)),
            const SizedBox(height: 2),
            Text(_title, style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
            const SizedBox(height: 14),
            if (_loading)
              const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()))
            else if (_error != null)
              Text(_error!, style: TextStyle(color: cs.error))
            else ...[
              const Text('Filtros', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
              const SizedBox(height: 8),
              Row(children: [
                _dateButton('Desde', _from, true),
                const SizedBox(width: 8),
                _dateButton('Hasta', _to, false),
                if (_from != null || _to != null)
                  IconButton(
                    tooltip: 'Quitar fechas',
                    icon: const Icon(Icons.close_rounded, size: 18),
                    onPressed: () => setState(() {
                      _from = null;
                      _to = null;
                    }),
                  ),
              ]),
              const SizedBox(height: 10),
              Row(children: [
                Expanded(
                  child: DropdownButtonFormField<String?>(
                    initialValue: _cuentas.contains(_cuenta) ? _cuenta : null,
                    isExpanded: true,
                    isDense: true,
                    decoration: const InputDecoration(labelText: 'Cuenta', isDense: true, border: OutlineInputBorder()),
                    items: [
                      const DropdownMenuItem<String?>(value: null, child: Text('Todas')),
                      for (final c in _cuentas) DropdownMenuItem<String?>(value: c, child: Text(c)),
                    ],
                    onChanged: (v) => setState(() {
                      _cuenta = v;
                      _banco = null;
                      if (_estado != null && !_estados.contains(_estado)) _estado = null;
                    }),
                  ),
                ),
                if (_bancos.length > 1) ...[
                  const SizedBox(width: 8),
                  Expanded(
                    child: DropdownButtonFormField<String?>(
                      key: ValueKey('banco$_cuenta'),
                      initialValue: _bancos.contains(_banco) ? _banco : null,
                      isExpanded: true,
                      isDense: true,
                      decoration: const InputDecoration(labelText: 'Banco', isDense: true, border: OutlineInputBorder()),
                      items: [
                        const DropdownMenuItem<String?>(value: null, child: Text('Todos')),
                        for (final b in _bancos) DropdownMenuItem<String?>(value: b, child: Text(b, overflow: TextOverflow.ellipsis)),
                      ],
                      onChanged: (v) => setState(() => _banco = v),
                    ),
                  ),
                ],
                if (_tipos.length > 1) ...[
                  const SizedBox(width: 8),
                  Expanded(
                    child: DropdownButtonFormField<String?>(
                      initialValue: _tipos.contains(_tipo) ? _tipo : null,
                      isExpanded: true,
                      isDense: true,
                      decoration: const InputDecoration(labelText: 'Tipo', isDense: true, border: OutlineInputBorder()),
                      items: [
                        const DropdownMenuItem<String?>(value: null, child: Text('Todos')),
                        for (final t in _tipos) DropdownMenuItem<String?>(value: t, child: Text(t, overflow: TextOverflow.ellipsis)),
                      ],
                      onChanged: (v) => setState(() => _tipo = v),
                    ),
                  ),
                ],
              ]),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                value: _showSaldo,
                title: const Text('Mostrar el saldo actual de cada cuenta', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                subtitle: const Text('Si lo quitas, el resumen sale sin la columna «Saldo actual de la cuenta» (por ejemplo, para el reporte de un vendedor).', style: TextStyle(fontSize: 11.5)),
                onChanged: (v) => setState(() => _showSaldo = v),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                value: _showConcepto,
                title: const Text('Mostrar el concepto', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                onChanged: (v) => setState(() => _showConcepto = v),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                value: _showVendedor,
                title: const Text('Mostrar el vendedor', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                onChanged: (v) => setState(() => _showVendedor = v),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                value: _showNota,
                title: const Text('Mostrar la nota u observación', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                subtitle: const Text('La que se añade al registrar un retiro o ingreso.', style: TextStyle(fontSize: 11.5)),
                onChanged: (v) => setState(() => _showNota = v),
              ),
              if (!widget.mayor)
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  value: _groupByCuenta,
                  title: Text(widget.bank ? 'Agrupar por banco' : 'Agrupar por moneda', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                  subtitle: Text(
                    widget.bank
                        ? 'Separa el listado de movimientos por cada banco/cuenta, con el total de cada uno.'
                        : 'Separa el listado de movimientos por moneda (USD/COP), con el total de cada una.',
                    style: const TextStyle(fontSize: 11.5),
                  ),
                  onChanged: (v) => setState(() => _groupByCuenta = v),
                ),
              if (widget.bank && !widget.mayor) ...[
                const SizedBox(height: 10),
                Row(children: [
                  Expanded(
                    child: DropdownButtonFormField<String?>(
                      key: ValueKey('est$_binance'),
                      initialValue: _estados.contains(_estado) ? _estado : null,
                      isExpanded: true,
                      isDense: true,
                      decoration: const InputDecoration(labelText: 'Estado', isDense: true, border: OutlineInputBorder()),
                      items: [
                        const DropdownMenuItem<String?>(value: null, child: Text('Todos')),
                        for (final e in _estados) DropdownMenuItem<String?>(value: e, child: Text(_estadoLabels[e]!)),
                      ],
                      onChanged: (v) => setState(() => _estado = v),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: DropdownButtonFormField<String?>(
                      initialValue: _vendedores.contains(_vendedor) ? _vendedor : null,
                      isExpanded: true,
                      isDense: true,
                      decoration: const InputDecoration(labelText: 'Vendedor', isDense: true, border: OutlineInputBorder()),
                      items: [
                        const DropdownMenuItem<String?>(value: null, child: Text('Todos')),
                        for (final v in _vendedores) DropdownMenuItem<String?>(value: v, child: Text(v, overflow: TextOverflow.ellipsis)),
                      ],
                      onChanged: (v) => setState(() => _vendedor = v),
                    ),
                  ),
                ]),
              ],
              const SizedBox(height: 10),
              TextField(
                controller: _search,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(
                  isDense: true,
                  border: OutlineInputBorder(),
                  prefixIcon: Icon(Icons.search_rounded, size: 20),
                  labelText: 'Buscar (concepto, vendedor, cliente, referencia…)',
                ),
              ),
              if (_conceptos.isNotEmpty) ...[
                const SizedBox(height: 8),
                Row(children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _pickConceptos,
                      icon: const Icon(Icons.list_alt_rounded, size: 18),
                      label: Text(
                        _conceptosSel.isEmpty
                            ? 'Elegir concepto(s) de la lista'
                            : _conceptosSel.length == 1
                                ? _conceptosSel.first
                                : '${_conceptosSel.length} conceptos elegidos',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                  if (_conceptosSel.isNotEmpty)
                    IconButton(
                      tooltip: 'Quitar filtro de concepto',
                      icon: const Icon(Icons.close_rounded, size: 18),
                      onPressed: () => setState(() => _conceptosSel = {}),
                    ),
                ]),
              ],
              const SizedBox(height: 8),
              SegmentedButton<bool>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(value: true, label: Text('Más recientes primero')),
                  ButtonSegment(value: false, label: Text('Más antiguos primero')),
                ],
                selected: {_newestFirst},
                onSelectionChanged: (s) => setState(() => _newestFirst = s.first),
              ),
              const SizedBox(height: 14),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(color: cs.primaryContainer.withAlpha(90), borderRadius: BorderRadius.circular(12)),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('${rows.length} movimiento${rows.length == 1 ? '' : 's'} a imprimir / exportar', style: const TextStyle(fontWeight: FontWeight.w800)),
                    for (final s in sums)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          '${s.cuenta}: ingresos ${FlujoExport.money(s.currency, s.ingresos)}'
                          '${s.egresos > 0 ? ' · egresos ${FlujoExport.money(s.currency, s.egresos)}' : ''}'
                          ' · neto confirmado ${FlujoExport.money(s.currency, s.ingresos - s.egresos)}'
                          ' · saldo actual de la cuenta ${FlujoExport.money(s.currency, s.saldo)}'
                          '${s.pend > 0 ? ' · por confirmar ${FlujoExport.money(s.currency, s.pend)}' : ''}',
                          style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              const Text('Acción', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  _action(Icons.print_outlined, 'Imprimir', () => _run((r, c) => FlujoExport.printPdf(title: _title, company: c, filters: _filtersText, rows: r, groupByCuenta: _groupByCuenta))),
                  _action(Icons.picture_as_pdf_outlined, 'Descargar PDF',
                      () => _run((r, c) => FlujoExport.downloadPdf(title: _title, company: c, filters: _filtersText, rows: r, baseName: _baseName, groupByCuenta: _groupByCuenta))),
                  _action(Icons.grid_on_outlined, 'Excel (.xlsx)',
                      () => _run((r, c) => FlujoExport.exportXlsx(title: _title, filters: _filtersText, rows: r, baseName: _baseName, groupByCuenta: _groupByCuenta))),
                  _action(Icons.table_chart_outlined, 'CSV', () => _run((r, c) => FlujoExport.exportCsv(rows: r, baseName: _baseName, groupByCuenta: _groupByCuenta))),
                  _action(Icons.description_outlined, 'TXT',
                      () => _run((r, c) => FlujoExport.exportTxt(title: _title, filters: _filtersText, rows: r, baseName: _baseName, groupByCuenta: _groupByCuenta))),
                  _action(Icons.chat_outlined, 'WhatsApp (PDF)',
                      () => _run((r, c) => FlujoExport.shareWhatsApp(context, title: _title, company: c, filters: _filtersText, rows: r, baseName: _baseName, groupByCuenta: _groupByCuenta))),
                  _action(Icons.mail_outline_rounded, 'Enviar por correo', () => _run((r, c) async {
                        final pdf = FlujoExport.pdfBytes(title: _title, company: c, filters: _filtersText, rows: r, groupByCuenta: _groupByCuenta)..ignore();
                        if (!mounted) return;
                        await showEmailPdf(context, docTitle: _title, pdf: pdf, filename: '$_baseName.pdf', summary: [
                          ['Movimientos', '${r.length}'],
                          if (_filtersText.isNotEmpty) ['Filtros', _filtersText],
                        ]);
                      })),
                ],
              ),
              const SizedBox(height: 16),
              const Divider(),
              const Text('Resumen de saldos', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
              const SizedBox(height: 2),
              Text('Todas las cuentas (Caja principal, Caja mayor y Bancos) con solo el monto de cada una, sin movimientos.', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  _action(Icons.print_outlined, 'Imprimir resumen', () => _runBalances(print: true)),
                  _action(Icons.picture_as_pdf_outlined, 'Descargar resumen PDF', () => _runBalances(print: false)),
                ],
              ),
              if (_busy)
                const Padding(padding: EdgeInsets.only(top: 12), child: LinearProgressIndicator()),
            ],
          ],
        ),
      ),
    );
  }
}
