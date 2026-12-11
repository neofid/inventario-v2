import '../utils/safe_pick.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:image_picker/image_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb, defaultTargetPlatform;
import 'package:flutter/material.dart';
import '../widgets/keyboard_inset.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart' show NumberFormat;
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;
import 'package:url_launcher/url_launcher.dart';
import '../models/payment_setup.dart';
import '../models/product.dart';
import '../models/supplier.dart';
import '../services/import_export_service.dart';
import '../services/invoice_import_service.dart';
import '../services/supabase_service.dart';
import '../utils/thousands_formatter.dart';
import '../utils/format_utils.dart';
import '../widgets/esc_dialog.dart';
import '../widgets/pager_bar.dart';
import 'import_doc_screen.dart';
import 'import_cost_analysis_screen.dart';
import '../services/import_cost_analysis.dart' show analyzeImport, AnalysisParams;
import '../widgets/rif_scan_card.dart' show openRifDocument;
import 'cobranza_register_screen.dart' show fmtMoney;

String _err(Object e) => (e is PostgrestException ? e.message : '$e').replaceFirst(RegExp(r'^Exception: '), '');

final _balFmt = NumberFormat('#,##0.00', 'es'); // saldos de cuentas: con separador de miles y decimales

// «Pagar desde»: el nombre del método (p. ej. "Transferencia en Bs") no hace falta repetirlo en cada cuenta de
// esa misma moneda -- solo el banco y el tipo de cuenta, ej. "Provincial · Cuenta" -> "Provincial Cta Corriente".
String _payAcctLabel(String accountLabel) {
  final parts = accountLabel.split(' · ');
  if (parts.length < 2) return accountLabel;
  final bank = parts[0].trim();
  final type = parts.sublist(1).join(' · ').trim() == 'Cuenta' ? 'Cta Corriente' : parts.sublist(1).join(' · ').trim();
  return '$bank $type';
}

double _n(dynamic v) => (v as num?)?.toDouble() ?? 0;

const _statusLabel = {
  'prefactura': 'Prefactura',
  'facturada': 'Facturada',
  'en_transito': 'En tránsito',
  'recibida': 'Recibida',
  'cancelada': 'Cancelada',
};

Color _statusColor(String s) => switch (s) {
      'prefactura' => const Color(0xFF8D6E63),
      'facturada' => const Color(0xFF1565C0),
      'en_transito' => const Color(0xFFEF6C00),
      'recibida' => const Color(0xFF2E7D32),
      _ => const Color(0xFF9E9E9E),
    };

const _carriers = ['Maersk', 'MSC', 'CMA CGM', 'Hapag-Lloyd', 'Otro'];

/// Enlace para ver el seguimiento del contenedor según la naviera.
String? trackingLink(String? carrier, String? number, String? custom) {
  final n = (number ?? '').trim();
  if ((custom ?? '').trim().isNotEmpty) return custom!.trim();
  if (n.isEmpty) return null;
  final q = Uri.encodeComponent(n);
  return switch (carrier) {
    'Maersk' => 'https://www.maersk.com/tracking/$q',
    'MSC' => 'https://www.msc.com/en/track-a-shipment?trackingNumber=$q',
    'CMA CGM' => 'https://www.cma-cgm.com/ebusiness/tracking/search?SearchBy=Container&Reference=$q',
    'Hapag-Lloyd' => 'https://www.hapag-lloyd.com/en/online-business/track/track-by-container-solution.html?container=$q',
    _ => 'https://www.track-trace.com/container',
  };
}

class _ItemRow {
  final int productId;
  final String name;
  final String sku;
  final TextEditingController qty;
  final TextEditingController cost;
  /// Costo actual del producto: sirve de «costo anterior» cuando no hay una factura anterior.
  double base;
  _ItemRow(this.productId, this.name, this.sku, {int q = 1, double c = 0, this.base = 0})
      : qty = TextEditingController(text: '$q'),
        cost = TextEditingController(text: c == 0 ? '' : formatNumberForInput(c));
  void dispose() {
    qty.dispose();
    cost.dispose();
  }
}

class _ExpRow {
  final int? id;
  int? typeId;
  String currency;
  final TextEditingController amount;
  final TextEditingController rate;
  final TextEditingController payee;
  bool locked = false; // gasto fijo: está en toda importación, no se cambia ni se quita
  int? payAcc; // cuenta de Bancos desde la que se va a pagar (-1 = Caja chica); solo se anota, no mueve saldos
  List<String> receipts; // comprobantes (fotos o PDF) de este gasto
  String note; // observación de este gasto
  _ExpRow({this.id, this.typeId, this.currency = 'USD', double a = 0, double? r, String p = '', this.payAcc, List<String>? receipts, this.note = ''})
      : receipts = receipts ?? [],
        amount = TextEditingController(text: a == 0 ? '' : formatNumberForInput(a)),
        rate = TextEditingController(text: r == null ? '' : formatNumberForInput(r)),
        payee = TextEditingController(text: p);
  void dispose() {
    amount.dispose();
    rate.dispose();
    payee.dispose();
  }
}

class ImportsTab extends StatefulWidget {
  const ImportsTab({super.key});

  @override
  State<ImportsTab> createState() => _ImportsTabState();
}

enum _View { list, detail, form }

class _ImportsTabState extends State<ImportsTab> {
  _View _view = _View.list;
  int? _id; // importación abierta (detalle o edición)
  bool _loading = true;
  String? _error;
  List<Map<String, dynamic>> _list = const [];
  String? _statusFilter;
  int _page = 0;
  int _pageSize = 5;

  @override
  void initState() {
    super.initState();
    _loadList();
  }

  Future<void> _loadList() async {
    try {
      final l = await SupabaseService.getImports();
      if (!mounted) return;
      setState(() {
        _list = l;
        _loading = false;
        _error = null;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = _err(e);
        });
      }
    }
  }

  void _go(_View v, [int? id]) {
    setState(() {
      _view = v;
      _id = id;
    });
    if (v == _View.list) _loadList();
  }

  @override
  Widget build(BuildContext context) {
    switch (_view) {
      case _View.form:
        return _ImportForm(key: ValueKey('form$_id'), importId: _id, onDone: (id) => _go(id == null ? _View.list : _View.detail, id), onCancel: () => _go(_id == null ? _View.list : _View.detail, _id));
      case _View.detail:
        return _ImportDetail(key: ValueKey('detail$_id'), importId: _id!, onBack: () => _go(_View.list), onEdit: () => _go(_View.form, _id));
      case _View.list:
        return _list_(context);
    }
  }

  Widget _list_(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) return Center(child: Text(_error!, style: TextStyle(color: cs.error)));
    final all = [for (final i in _list) if (_statusFilter == null || i['status'] == _statusFilter) i];
    final page = PagerBar.clampPage(_page, all.length, _pageSize);
    final items = all.skip(page * _pageSize).take(_pageSize).toList();
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1700),
        child: Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
        child: Wrap(alignment: WrapAlignment.center, spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          FilledButton.icon(onPressed: () => _go(_View.form), icon: const Icon(Icons.add_rounded, size: 18), label: const Text('Nueva importación')),
          OutlinedButton.icon(
            onPressed: () => showDialog(context: context, builder: (_) => const _ExpenseTypesDialog()),
            icon: const Icon(Icons.tune_rounded, size: 18),
            label: const Text('Tipos de gasto'),
          ),
          OutlinedButton.icon(
            onPressed: all.isEmpty
                ? null
                : () => ImportExportService.showSheet(
                      context,
                      title: 'Importaciones${_statusFilter == null ? '' : ' · ${_statusLabel[_statusFilter]}'}',
                      filename: 'importaciones',
                      pdf: () => ImportExportService.listPdf(all, _statusFilter == null ? 'Todas las importaciones' : 'Estatus: ${_statusLabel[_statusFilter]}'),
                      csv: () => ImportExportService.listCsv(all),
                    ),
            icon: const Icon(Icons.print_rounded, size: 18),
            label: const Text('Imprimir / Exportar'),
          ),
        ]),
      ),
      SizedBox(
        height: 44,
        child: Center(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              for (final e in [null, ...['prefactura', 'en_transito', 'facturada', 'recibida', 'cancelada']])
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 6),
                  child: ChoiceChip(
                    label: Text(e == null ? 'Todas' : _statusLabel[e]!),
                    selected: _statusFilter == e,
                    onSelected: (_) => setState(() {
                      _statusFilter = e;
                      _page = 0;
                    }),
                  ),
                ),
            ]),
          ),
        ),
      ),
      Expanded(
        child: all.isEmpty
            ? Center(child: Text(_list.isEmpty ? 'Todavía no hay importaciones.' : 'Sin importaciones con ese estatus.', style: TextStyle(color: cs.onSurfaceVariant)))
            : RefreshIndicator(
                onRefresh: _loadList,
                child: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 12), children: [_creditBanner(cs), for (final i in items) _card(i, cs)]),
              ),
      ),
      if (all.isNotEmpty)
        Container(
          width: double.infinity,
          decoration: BoxDecoration(color: cs.surface, border: Border(top: BorderSide(color: cs.outlineVariant))),
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
          child: PagerBar(
            total: all.length,
            pageSize: _pageSize,
            page: page,
            itemsLabel: 'Importaciones',
            sizes: const [5, 10, 20, 50],
            onPageSizeChanged: (v) => setState(() {
              _pageSize = v;
              _page = 0;
            }),
            onPageChanged: (pg) => setState(() => _page = pg),
          ),
        ),
    ]),
      ),
    );
  }

  /// Avance de un pago en un círculo, con lo que falta al lado. El detalle completo sale al dejar el cursor encima.
  /// Con [width] fijo, el círculo siempre queda en la misma posición entre filas, aunque el monto o el nombre
  /// del proveedor varíen de largo (el texto se recorta con "…" en vez de empujar lo que viene después).
  Widget _payRing(String label, double paid, double total, ColorScheme cs, {bool inline = false, double? width}) {
    final done = total > 0.004 && paid >= total - 0.004;
    final none = total <= 0.004;
    // mientras falte algo nunca se muestra 100 %: 99,6 % se ve como 99 %, no como 100 %
    final real = none ? 0.0 : (paid / total).clamp(0, 1).toDouble();
    final pct = done ? 1.0 : (real > 0.99 ? 0.99 : real);
    final pctText = done ? 100 : (real * 100).floor().clamp(0, 99);
    final color = done ? const Color(0xFF2E7D32) : cs.primary;
    final valueText = done ? 'Pagado' : (none ? 'Sin monto' : 'Falta ${fmtMoney(total - paid, 'USD')}');
    final ring = SizedBox(
      width: 40,
      height: 40,
      child: Stack(alignment: Alignment.center, children: [
        SizedBox.expand(child: CircularProgressIndicator(value: pct, strokeWidth: 4.5, color: color, backgroundColor: color.withAlpha(40))),
        done ? Icon(Icons.check_rounded, size: 18, color: color) : Text('$pctText%', style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800)),
      ]),
    );
    final fixed = width != null;
    final inlineText = Text.rich(
      TextSpan(children: [
        TextSpan(text: '$label  ', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: cs.onSurfaceVariant)),
        TextSpan(text: valueText, style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800, color: done ? color : null)),
      ]),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    final stackedText = Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: cs.onSurfaceVariant)),
      Text(valueText, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800, color: done ? color : null)),
    ]);
    final content = inline ? inlineText : stackedText;
    final row = Row(mainAxisSize: MainAxisSize.min, children: [
      ring,
      const SizedBox(width: 8),
      fixed ? Expanded(child: content) : content,
    ]);
    return Tooltip(
      message: none ? '$label: sin monto' : '$label: pagado ${fmtMoney(paid, 'USD')} de ${fmtMoney(total, 'USD')}',
      child: fixed ? SizedBox(width: width, child: row) : row,
    );
  }

  /// Saldos a favor con proveedores (pagos de más que quedaron al reducir una factura): lo disponible por proveedor.
  Widget _creditBanner(ColorScheme cs) {
    final by = <String, double>{};
    for (final i in _list) {
      final c = _n(i['credit_available']);
      if (c > 0.004) by['${i['supplier_name'] ?? ''}'] = (by['${i['supplier_name'] ?? ''}'] ?? 0) + c;
    }
    if (by.isEmpty) return const SizedBox.shrink();
    const green = Color(0xFF2E7D32);
    return Card(
      color: green.withAlpha(22),
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(children: [
          const Icon(Icons.account_balance_wallet_outlined, color: green),
          const SizedBox(width: 10),
          Expanded(
            child: Wrap(spacing: 18, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
              const Text('Saldo a favor con proveedores', style: TextStyle(fontWeight: FontWeight.w800)),
              for (final e in by.entries)
                Text.rich(TextSpan(children: [
                  TextSpan(text: '${e.key}  ', style: TextStyle(color: cs.onSurfaceVariant, fontWeight: FontWeight.w600)),
                  TextSpan(text: fmtMoney(e.value, 'USD'), style: const TextStyle(color: green, fontWeight: FontWeight.w800)),
                ])),
            ]),
          ),
        ]),
      ),
    );
  }

  Widget _card(Map<String, dynamic> i, ColorScheme cs) {
    final st = i['status'] as String;
    final total = _n(i['invoice_total']), paid = _n(i['invoice_paid']);
    final et = _n(i['expenses_total']), ep = _n(i['expenses_paid']);
    final track = (i['tracking_number'] as String?) ?? '';
    final title = Text('Importación N°${i['id']} · ${i['supplier_name'] ?? ''}', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14));
    final sub = Text(
      [if (((i['invoice_number'] as String?) ?? '').isNotEmpty) 'Factura ${i['invoice_number']}', '${_n(i['units']).toInt()} unidades', if (track.isNotEmpty) 'Seguimiento $track'].join(' · '),
      style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
    );
    final credit = _n(i['credit_available']);
    // ancho fijo (como en los círculos de pago): así el badge de estado, que cambia de largo según el texto
    // ("Prefactura" vs "Recibida") y a veces trae además el de saldo a favor, nunca desplaza los círculos
    // que van antes en la fila — se alinea a la derecha para que quede pegado al borde como antes.
    final pill = SizedBox(
      width: credit > 0.004 ? 290 : 120,
      child: Align(
        alignment: Alignment.centerRight,
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          if (credit > 0.004)
            Container(
              margin: const EdgeInsets.only(right: 8),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
              decoration: BoxDecoration(color: const Color(0xFF2E7D32).withAlpha(30), borderRadius: BorderRadius.circular(20)),
              child: Text('A favor ${fmtMoney(credit, 'USD')}', style: const TextStyle(color: Color(0xFF2E7D32), fontWeight: FontWeight.w800, fontSize: 12)),
            ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
            decoration: BoxDecoration(color: _statusColor(st).withAlpha(30), borderRadius: BorderRadius.circular(20)),
            child: Text(_statusLabel[st] ?? st, style: TextStyle(color: _statusColor(st), fontWeight: FontWeight.w800, fontSize: 12)),
          ),
        ]),
      ),
    );
    // ancho fijo generoso (como si el monto fuera $100.000.000) para que el círculo nunca se desplace entre filas.
    final rings = [_payRing('Al proveedor', paid, total, cs, inline: true, width: 300), _payRing('Gastos', ep, et, cs, inline: true, width: 260)];
    final ringsStacked = [_payRing('Al proveedor', paid, total, cs, width: 180), _payRing('Gastos', ep, et, cs, width: 160)];
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => _go(_View.detail, (i['id'] as num).toInt()),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          // pantalla ancha: todo en una línea; en celular los círculos pasan debajo
          child: LayoutBuilder(builder: (context, box) {
            if (box.maxWidth >= 1050) {
              // alineados arriba (no centrados): así el círculo queda en la misma posición en
              // todas las filas, aunque el nombre del proveedor sea largo y el título pase a 2 líneas.
              return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [title, const SizedBox(height: 2), sub])),
                const SizedBox(width: 12),
                rings[0],
                const SizedBox(width: 16),
                rings[1],
                const SizedBox(width: 20),
                pill,
              ]);
            }
            return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [Expanded(child: title), pill]),
              const SizedBox(height: 2),
              sub,
              const SizedBox(height: 8),
              Row(children: [ringsStacked[0], const SizedBox(width: 20), ringsStacked[1]]),
            ]);
          }),
        ),
      ),
    );
  }
}

// ───────────────────────── tipos de gasto ─────────────────────────

class _ExpenseTypesDialog extends StatefulWidget {
  const _ExpenseTypesDialog();

  @override
  State<_ExpenseTypesDialog> createState() => _ExpenseTypesDialogState();
}

class _ExpenseTypesDialogState extends State<_ExpenseTypesDialog> {
  List<Map<String, dynamic>> _types = const [];
  List<Supplier> _suppliers = const [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  String? _payeeName(Map<String, dynamic> t) {
    final id = (t['default_supplier_id'] as num?)?.toInt();
    return id == null ? null : _suppliers.where((s) => s.id == id).map((s) => s.name).firstOrNull;
  }

  /// A quién se paga por defecto este tipo de gasto (Tesoro Nacional, SENIAT…); «Se elige cada vez» para el flete.
  Future<void> _pickPayee(Map<String, dynamic> t) async {
    final cur = (t['default_supplier_id'] as num?)?.toInt();
    final res = await showDialog<int>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text('${t['name']}: se paga a'),
        children: [
          SizedBox(
            width: 380,
            height: 360,
            child: ListView(children: [
              ListTile(dense: true, leading: Icon(cur == null ? Icons.radio_button_checked : Icons.radio_button_unchecked), title: const Text('Se elige cada vez (como el flete)'), onTap: () => Navigator.pop(ctx, -1)),
              for (final s in _suppliers)
                ListTile(
                  dense: true,
                  leading: Icon(cur == s.id ? Icons.radio_button_checked : Icons.radio_button_unchecked),
                  title: Text(s.name, overflow: TextOverflow.ellipsis),
                  subtitle: s.kind == 'organismo' ? const Text('Organismo', style: TextStyle(fontSize: 11)) : null,
                  onTap: () => Navigator.pop(ctx, s.id),
                ),
            ]),
          ),
        ],
      ),
    );
    if (res == null) return;
    await _run(() => SupabaseService.setImportExpenseTypePayee((t['id'] as num).toInt(), res == -1 ? null : res));
  }

  Future<void> _load() async {
    try {
      final t = await SupabaseService.getImportExpenseTypes();
      final sup = await SupabaseService.getSuppliers();
      if (mounted) setState(() {
        _types = t;
        _suppliers = sup;
        _loading = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() => _loading = false);
        _msg(_err(e));
      }
    }
  }

  void _msg(String t) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t)));

  Future<void> _run(Future<void> Function() f) async {
    try {
      await f();
      await _load();
    } catch (e) {
      _msg(_err(e));
    }
  }

  bool get _isAdmin => _types.any((t) => t['admin'] == true);

  Future<void> _edit([Map<String, dynamic>? t]) async {
    final c = TextEditingController(text: t?['name'] as String? ?? '');
    var fixed = t?['required'] == true;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: Text(t == null ? 'Nuevo tipo de gasto' : 'Editar tipo de gasto'),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            TextField(controller: c, autofocus: true, textCapitalization: TextCapitalization.sentences, decoration: const InputDecoration(labelText: 'Nombre', hintText: 'Seguro, almacenaje…')),
            if (_isAdmin)
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Gasto fijo'),
                subtitle: const Text('Va en toda importación y hay que escribir su monto (0 si no aplica)', style: TextStyle(fontSize: 12)),
                value: fixed,
                onChanged: (v) => setD(() => fixed = v),
              ),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Guardar')),
          ],
        ),
      ),
    );
    if (ok != true) return;
    await _run(() => SupabaseService.saveImportExpenseType(id: (t?['id'] as num?)?.toInt(), name: c.text.trim(), required: _isAdmin ? fixed : null));
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return AlertDialog(
      title: const Text('Tipos de gasto'),
      content: SizedBox(
        width: 420,
        child: _loading
            ? const SizedBox(height: 80, child: Center(child: CircularProgressIndicator()))
            : SingleChildScrollView(
                child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Los gastos fijos (candado) van en toda importación; solo el administrador puede editarlos o desactivarlos. Un tipo con movimientos no se puede eliminar, solo desactivar.', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
                  const SizedBox(height: 8),
                  for (final t in _types)
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(t['name'] as String, style: TextStyle(fontWeight: FontWeight.w700, color: t['active'] == true ? null : cs.onSurfaceVariant)),
                      subtitle: Text(
                        [
                          if (t['required'] == true) (t['active'] == true ? 'Gasto fijo: va en toda importación' : 'Gasto fijo desactivado') else if (t['used'] == true) 'Con movimientos',
                          'Se paga a: ${_payeeName(t) ?? 'se elige cada vez'}',
                        ].join(' · '),
                        style: const TextStyle(fontSize: 11.5),
                      ),
                      trailing: (t['required'] == true && !_isAdmin)
                          ? Row(mainAxisSize: MainAxisSize.min, children: [
                              Icon(Icons.lock_outline_rounded, size: 17, color: cs.onSurfaceVariant),
                              const SizedBox(width: 4),
                              Text('Fijo', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: cs.onSurfaceVariant)),
                              const SizedBox(width: 8),
                            ])
                          : Row(mainAxisSize: MainAxisSize.min, children: [
                        // el administrador abre o cierra el candado: gasto fijo (obligatorio en toda importación) o gasto opcional
                        if (_isAdmin)
                          IconButton(
                            tooltip: t['required'] == true ? 'Gasto fijo: toca para que deje de ser obligatorio' : 'Gasto opcional: toca para hacerlo fijo y obligatorio',
                            icon: Icon(t['required'] == true ? Icons.lock_rounded : Icons.lock_open_rounded, size: 19, color: t['required'] == true ? cs.primary : cs.onSurfaceVariant),
                            onPressed: () => _run(() => SupabaseService.saveImportExpenseType(id: (t['id'] as num).toInt(), name: t['name'] as String, required: t['required'] != true)),
                          ),
                        IconButton(tooltip: 'A quién se paga por defecto', icon: const Icon(Icons.account_balance_outlined, size: 19), onPressed: () => _pickPayee(t)),
                        if (t['used'] != true || _isAdmin) IconButton(tooltip: 'Editar', icon: const Icon(Icons.edit_outlined, size: 19), onPressed: () => _edit(t)),
                        if (t['used'] != true)
                          IconButton(
                            tooltip: 'Eliminar',
                            icon: Icon(Icons.delete_outline_rounded, size: 19, color: cs.error),
                            onPressed: () => _run(() => SupabaseService.deleteImportExpenseType((t['id'] as num).toInt())),
                          ),
                        Switch(value: t['active'] == true, onChanged: (v) => _run(() => SupabaseService.setImportExpenseTypeActive((t['id'] as num).toInt(), v))),
                      ]),
                    ),
                  TextButton.icon(onPressed: () => _edit(), icon: const Icon(Icons.add_rounded), label: const Text('Agregar tipo')),
                ]),
              ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cerrar'))],
    );
  }
}

// ───────────────────────── formulario ─────────────────────────

class _ImportForm extends StatefulWidget {
  final int? importId;
  final void Function(int? id) onDone;
  final VoidCallback onCancel;
  const _ImportForm({super.key, this.importId, required this.onDone, required this.onCancel});

  @override
  State<_ImportForm> createState() => _ImportFormState();
}

class _ImportFormState extends State<_ImportForm> {
  bool _loading = true;
  bool _saving = false;
  String _status = 'prefactura';
  String _reparto = 'proporcional'; // cómo se reparten los gastos entre los productos: proporcional al valor (lo normal) o igual por unidad
  String _repartoInicial = 'igual';
  List<({int id, String currency, String label, double balance})> _payAccs = const [];
  List<Supplier> _suppliers = const [];
  List<Map<String, dynamic>> _types = const [];
  int? _supplierId;
  final _invoice = TextEditingController();
  String _invCur = 'USD'; // moneda de la factura: 'USD' o 'COP'
  final _invRate = TextEditingController(); // pesos por dólar (solo si la factura es en pesos)
  bool get _isCop => _invCur == 'COP';
  double get _rateV => parseFormattedNumber(_invRate.text) ?? 0;

  /// Lo escrito en el costo (pesos o dólares, según la factura) pasado a dólares.
  double _toUsd(double v) => _isCop ? (_rateV > 0 ? v / _rateV : 0) : v;

  /// Costo en dólares pasado a lo que se escribe (pesos si la factura es en pesos).
  double _fromUsd(double usd) => _isCop && _rateV > 0 ? (usd * _rateV * 100).round() / 100 : usd;

  void _setInvCur(String? v) {
    final to = v ?? 'USD';
    if (to == _invCur) return;
    // pasa los costos ya escritos a la otra moneda para no perderlos (si hay tasa)
    final usd = [for (final i in _items) _toUsd(parseFormattedNumber(i.cost.text) ?? 0)];
    setState(() {
      _invCur = to;
      for (var n = 0; n < _items.length; n++) {
        if (usd[n] > 0 && (!_isCop || _rateV > 0)) _items[n].cost.text = formatNumberForInput(_fromUsd(usd[n]));
      }
    });
  }
  final _track = TextEditingController();
  final _trackUrl = TextEditingController();
  final _notes = TextEditingController();
  String _carrier = 'Maersk';
  DateTime? _expected;
  DateTime? _invoiceDate; // fecha de la factura de origen (la del proveedor)
  Map<int, double> _prevCost = {}; // costo con que llegó cada producto en la factura anterior: no se deja escribir uno menor
  final List<_ItemRow> _items = [];
  final List<_ExpRow> _exps = [];

  // Borrador automático: lo que escribes se guarda solo y se recupera al volver (aunque salgas del módulo o recargues)
  Timer? _draftTimer;
  String _lastDraft = '';
  bool _restored = false;
  bool _dropDraft = false;
  String get _draftKey => 'import_draft_${widget.importId ?? 'new'}';

  bool get _itemsLocked => _status != 'prefactura';

  String _draftJson() {
    final empty = _supplierId == null && _invoice.text.trim().isEmpty && _track.text.trim().isEmpty && _notes.text.trim().isEmpty && _items.isEmpty && _exps.isEmpty;
    if (empty) return '';
    return jsonEncode({
      'supplier': _supplierId,
      'invoice': _invoice.text,
      'invCur': _invCur,
      'invRate': _invRate.text,
      'track': _track.text,
      'trackUrl': _trackUrl.text,
      'notes': _notes.text,
      'carrier': _carrier,
      'expected': _expected?.toIso8601String(),
      'items': [for (final i in _items) {'id': i.productId, 'name': i.name, 'sku': i.sku, 'qty': i.qty.text, 'cost': i.cost.text, 'base': i.base}],
      'exps': [for (final e in _exps) {'id': e.id, 'type': e.typeId, 'cur': e.currency, 'amount': e.amount.text, 'rate': e.rate.text, 'payee': e.payee.text, 'pay': e.payAcc, 'note': e.note}],
    });
  }

  Future<void> _writeDraft(String json) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (json.isEmpty) {
        await prefs.remove(_draftKey);
      } else {
        await prefs.setString(_draftKey, json);
      }
    } catch (_) {}
  }

  void _autosave() {
    if (_dropDraft || _loading) return;
    final j = _draftJson();
    if (j == _lastDraft) return;
    _lastDraft = j;
    _writeDraft(j);
  }

  /// Nombre del proveedor/ente al que se paga por defecto un tipo de gasto ('' si se elige cada vez).
  String _defaultPayee(int? typeId) {
    final t = _types.where((x) => (x['id'] as num?)?.toInt() == typeId).firstOrNull;
    final sid = (t?['default_supplier_id'] as num?)?.toInt();
    return sid == null ? '' : (_suppliers.where((s) => s.id == sid).map((s) => s.name).firstOrNull ?? '');
  }

  /// Los gastos fijos van siempre: se agregan los que falten, se marcan como fijos y quedan arriba, en su orden.
  void _ensureRequired() {
    final req = [for (final t in _types) if (t['required'] == true && t['active'] == true) t];
    for (final t in req) {
      final id = (t['id'] as num).toInt();
      if (!_exps.any((e) => e.typeId == id)) _exps.add(_ExpRow(typeId: id, p: _defaultPayee(id)));
    }
    final order = {for (var k = 0; k < req.length; k++) (req[k]['id'] as num).toInt(): k};
    for (final e in _exps) {
      e.locked = e.typeId != null && order.containsKey(e.typeId);
    }
    _exps.sort((a, b) {
      final ia = a.locked ? order[a.typeId]! : 1000;
      final ib = b.locked ? order[b.typeId]! : 1000;
      return ia.compareTo(ib);
    });
  }

  /// Vuelve a poner en el formulario lo que había escrito antes de salir.
  Future<void> _restoreDraft() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_draftKey);
      if (raw == null || raw.isEmpty) return;
      final d = jsonDecode(raw) as Map<String, dynamic>;
      final sup = (d['supplier'] as num?)?.toInt();
      if (sup != null && _suppliers.any((x) => x.id == sup)) _supplierId = sup;
      _invoice.text = (d['invoice'] as String?) ?? '';
      _invCur = (d['invCur'] as String?) == 'COP' ? 'COP' : 'USD';
      _invRate.text = (d['invRate'] as String?) ?? '';
      _track.text = (d['track'] as String?) ?? '';
      _trackUrl.text = (d['trackUrl'] as String?) ?? '';
      _notes.text = (d['notes'] as String?) ?? '';
      _carrier = (d['carrier'] as String?) ?? _carrier;
      _expected = DateTime.tryParse('${d['expected']}') ?? _expected;
      if (!_itemsLocked) {
        for (final i in _items) {
          i.dispose();
        }
        _items.clear();
        for (final it in (d['items'] as List? ?? const [])) {
          final r = _ItemRow((it['id'] as num).toInt(), (it['name'] as String?) ?? '', (it['sku'] as String?) ?? '', base: (it['base'] as num?)?.toDouble() ?? 0);
          r.qty.text = (it['qty'] as String?) ?? '1';
          r.cost.text = (it['cost'] as String?) ?? '';
          _items.add(r);
        }
      }
      for (final e in _exps) {
        e.dispose();
      }
      _exps.clear();
      for (final e in (d['exps'] as List? ?? const [])) {
        final r = _ExpRow(id: (e['id'] as num?)?.toInt(), typeId: (e['type'] as num?)?.toInt(), currency: (e['cur'] as String?) ?? 'USD');
        r.amount.text = (e['amount'] as String?) ?? '';
        r.rate.text = (e['rate'] as String?) ?? '';
        r.payee.text = (e['payee'] as String?) ?? '';
        r.payAcc = (e['pay'] as num?)?.toInt();
        r.note = (e['note'] as String?) ?? '';
        _exps.add(r);
      }
      _lastDraft = raw;
      _restored = true;
    } catch (_) {}
  }

  Future<void> _discardDraft() async {
    _dropDraft = true;
    await _writeDraft('');
    if (widget.importId != null) {
      widget.onCancel(); // al volver a abrirla se carga lo guardado en el servidor
      return;
    }
    setState(() {
      _supplierId = null;
      _invoice.clear();
      _track.clear();
      _trackUrl.clear();
      _notes.clear();
      _carrier = 'Maersk';
      _expected = null;
      for (final i in _items) {
        i.dispose();
      }
      _items.clear();
      for (final e in _exps) {
        e.dispose();
      }
      _exps.clear();
      _restored = false;
      _dropDraft = false;
      _lastDraft = '';
      _ensureRequired();
    });
  }

  @override
  void initState() {
    super.initState();
    _load();
    _draftTimer = Timer.periodic(const Duration(seconds: 2), (_) => _autosave());
  }

  @override
  void dispose() {
    _draftTimer?.cancel();
    if (!_dropDraft && !_loading) {
      final j = _draftJson();
      if (j != _lastDraft) _writeDraft(j);
    }
    _invoice.dispose();
    _invRate.dispose();
    _track.dispose();
    _trackUrl.dispose();
    _notes.dispose();
    for (final i in _items) {
      i.dispose();
    }
    for (final e in _exps) {
      e.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    try {
      // las 4 consultas en paralelo (una tras otra se suman las latencias de cada viaje a Supabase).
      final r = await Future.wait<Object?>([
        SupabaseService.getSuppliers(),
        SupabaseService.getImportExpenseTypes(),
        if (widget.importId != null) SupabaseService.getImport(widget.importId!),
        SupabaseService.getPaymentSetup().then<PaymentSetup?>((v) => v).catchError((_) => null),
        SupabaseService.getCambioAvailable().catchError((_) => const <({String kind, int? accountId, String currency, double available})>[]),
      ]);
      final setup = r[widget.importId != null ? 3 : 2] as PaymentSetup?;
      final av = r[widget.importId != null ? 4 : 3] as List<({String kind, int? accountId, String currency, double available})>;
      double balOf(String kind, int? accountId, String cur) => av.where((x) => x.kind == kind && x.accountId == accountId && x.currency == cur).firstOrNull?.available ?? 0;
      if (setup != null) {
        _payAccs = [
          for (final m in setup.methods)
            if (m.base != 'efectivo')
              for (final a in m.accounts)
                for (final cur in m.currencies) (id: a.id, currency: cur, label: _payAcctLabel(a.label), balance: balOf('bank', a.id, cur)),
          for (final cur in const ['USD', 'COP']) (id: -1, currency: cur, label: 'Caja chica (efectivo)', balance: balOf('caja', null, cur)),
        ];
      }
      _suppliers = r[0] as List<Supplier>;
      _types = r[1] as List<Map<String, dynamic>>;
      if (widget.importId != null) {
        final d = r[2] as Map<String, dynamic>?;
        if (d != null) {
          final im = Map<String, dynamic>.from(d['import'] as Map);
          _status = im['status'] as String;
          _reparto = (im['reparto'] as String?) == 'proporcional' ? 'proporcional' : 'igual';
          _repartoInicial = _reparto;
          _supplierId = (im['supplier_id'] as num?)?.toInt();
          _invoice.text = (im['invoice_number'] as String?) ?? '';
          _invCur = (im['invoice_currency'] as String?) == 'COP' ? 'COP' : 'USD';
          final ir = (im['invoice_rate'] as num?)?.toDouble();
          _invRate.text = ir == null ? '' : formatNumberForInput(ir);
          _track.text = (im['tracking_number'] as String?) ?? '';
          _trackUrl.text = (im['tracking_url'] as String?) ?? '';
          _notes.text = (im['notes'] as String?) ?? '';
          _carrier = (im['tracking_carrier'] as String?) ?? 'Maersk';
          _expected = DateTime.tryParse('${im['expected_date']}');
          _invoiceDate = DateTime.tryParse('${im['invoice_date']}');
          for (final it in (d['items'] as List)) {
            _items.add(_ItemRow((it['product_id'] as num).toInt(), (it['product_name'] as String?) ?? '', (it['sku'] as String?) ?? '', q: (it['quantity'] as num).toInt(), c: _fromUsd(_n(it['unit_cost'])), base: _n(it['unit_cost'])));
          }
          for (final e in (d['expenses'] as List)) {
            _exps.add(_ExpRow(id: (e['id'] as num).toInt(), typeId: (e['type_id'] as num?)?.toInt(), currency: (e['currency'] as String?) ?? 'USD', a: _n(e['amount']), r: (e['rate'] as num?)?.toDouble(), p: (e['payee'] as String?) ?? '', payAcc: (e['pay_account_id'] as num?)?.toInt(), receipts: [for (final x in ((e['receipts'] as List?) ?? const [])) '$x'], note: (e['note'] as String?) ?? ''));
          }
        }
      }
      await _restoreDraft();
      _ensureRequired();
      if (mounted) setState(() => _loading = false);
      _loadPrev();
      _fillBases();
    } catch (e) {
      if (mounted) {
        setState(() => _loading = false);
        _msg(_err(e));
      }
    }
  }

  void _msg(String t) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t)));
  }

  /// Al recuperar un borrador los productos vuelven sin su costo actual: se les vuelve a poner para que «Costo anterior» no salga vacío.
  Future<void> _fillBases() async {
    if (_items.every((i) => i.base > 0)) return;
    try {
      final prods = await SupabaseService.getProducts();
      final cost = {for (final p in prods) if (p.id != null) p.id!: p.averageCost};
      if (!mounted) return;
      setState(() {
        for (final i in _items) {
          if (i.base <= 0) i.base = cost[i.productId] ?? 0;
        }
      });
    } catch (_) {}
  }

  /// Costos con que llegó cada producto en la factura anterior de este proveedor.
  Future<void> _loadPrev() async {
    try {
      final m = await SupabaseService.getImportPrevCosts(supplierId: _supplierId, before: widget.importId);
      if (mounted) setState(() => _prevCost = m);
    } catch (_) {}
  }

  /// Costo anterior del producto (el de la factura anterior; si no hay, el costo actual del producto).
  ({double? prev, bool low, bool fromInvoice}) _costCheck(_ItemRow i) {
    final inv = _prevCost[i.productId];
    final prev = inv ?? (i.base > 0 ? i.base : null);
    // el costo puede bajar: lo que no puede bajar es el PRECIO (se valida al aplicar precios)
    return (prev: prev, low: false, fromInvoice: inv != null);
  }

  double get _invoiceTotal => _items.fold<double>(0, (s, i) => s + (int.tryParse(i.qty.text) ?? 0) * _toUsd(parseFormattedNumber(i.cost.text) ?? 0));
  int get _units => _items.fold<int>(0, (s, i) => s + (int.tryParse(i.qty.text) ?? 0));
  double get _expensesUsd => _exps.fold<double>(0, (s, e) {
        final a = parseFormattedNumber(e.amount.text) ?? 0;
        if (e.currency == 'USD') return s + a;
        final r = parseFormattedNumber(e.rate.text) ?? 0;
        return s + (r > 0 ? a / r : 0);
      });

  bool _reading = false;

  static String _nk(String s) => s.toUpperCase().replaceAll(RegExp(r'[\s\-_./]'), '');
  static String _nn(String s) {
    const from = 'áàäâéèëêíìïîóòöôúùüûñ';
    const to = 'aaaaeeeeiiiioooouuuun';
    var t = s.toLowerCase();
    for (var i = 0; i < from.length; i++) {
      t = t.replaceAll(from[i], to[i]);
    }
    return t.replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim();
  }

  /// Carga la factura desde un Excel, CSV, TXT o PDF: cada renglón se busca en nuestros productos por código (o por nombre idéntico)
  /// y se carga con NUESTRO código y nombre; cantidad y costo vienen del archivo.
  Future<void> _importFile() async {
    setState(() => _reading = true);
    try {
      final read = await InvoiceImportService.pickAndRead();
      if (read == null) return;
      final prods = [for (final p in await SupabaseService.getProducts()) if (p.active && p.id != null) p];
      final bySku = {for (final p in prods) if (_nk(p.sku).isNotEmpty) _nk(p.sku): p};
      final byName = {for (final p in prods) _nn(p.name): p};
      final rows = <_ImpMatch>[];
      for (final l in read.lines) {
        Product? p = l.code.isEmpty ? null : bySku[_nk(l.code)];
        var how = 'código';
        if (p == null && l.name.isNotEmpty) {
          p = byName[_nn(l.name)];
          how = 'nombre';
        }
        rows.add(_ImpMatch(l, p, p != null && how == 'código' && l.name.isNotEmpty && _nn(l.name) != _nn(p.name)));
      }
      if (!mounted) return;
      final chosen = await showEscDialog<List<_ImpMatch>>(
          context: context, barrierDismissible: false, builder: (_) => _InvoiceImportDialog(rows: rows, read: read, bySku: bySku));
      if (chosen == null || chosen.isEmpty) return;
      var added = 0, updated = 0;
      setState(() {
        // la factura se carga tal cual viene, sin promediar ni tomar el costo más alto: así lo que se registra
        // como debido al proveedor coincide exactamente con la factura. Si el mismo producto viene repetido con
        // EL MISMO costo (p. ej. dos renglones del mismo lote), se suma la cantidad en una sola fila; si viene
        // con un costo distinto (dos lotes a precio distinto), cada uno queda en su propia fila, con su propio costo.
        final merged = <String, ({Product product, int qty, double cost})>{};
        for (final m in chosen) {
          final p = m.product!;
          final key = '${p.id}|${m.line.cost.toStringAsFixed(6)}';
          final prev = merged[key];
          merged[key] = prev == null ? (product: p, qty: m.line.qty, cost: m.line.cost) : (product: p, qty: prev.qty + m.line.qty, cost: m.line.cost);
        }
        for (final e in merged.values) {
          final p = e.product;
          final idx = _items.indexWhere((i) => i.productId == p.id && (parseFormattedNumber(i.cost.text) ?? 0).toStringAsFixed(6) == e.cost.toStringAsFixed(6));
          if (idx >= 0) {
            _items[idx].qty.text = '${e.qty}';
            updated++;
          } else {
            _items.add(_ItemRow(p.id!, p.name, p.sku, q: e.qty, c: e.cost, base: p.averageCost));
            added++;
          }
        }
        if (_invoice.text.trim().isEmpty && read.number.isNotEmpty) _invoice.text = read.number;
      });
      _msg('Factura cargada: $added producto${added == 1 ? '' : 's'} nuevo${added == 1 ? '' : 's'}${updated > 0 ? ', $updated actualizado${updated == 1 ? '' : 's'}' : ''}. Revisa cantidades y costos.');
    } on InvoiceImportException catch (e) {
      _msg(e.message);
    } catch (e) {
      _msg('No se pudo importar el archivo.');
    } finally {
      if (mounted) setState(() => _reading = false);
    }
  }

  Future<void> _pickProduct() async {
    final p = await showModalBottomSheet<Product>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (_) => KeyboardInset(child: const _ProductPicker()),
    );
    if (p == null || p.id == null) return;
    if (_items.any((i) => i.productId == p.id)) return _msg('Ese producto ya está en la lista');
    setState(() => _items.add(_ItemRow(p.id!, p.name, p.sku, c: p.averageCost, base: p.averageCost)));
  }

  Future<void> _save() async {
    if (_supplierId == null) return _msg('Elige el proveedor');
    if (_status == 'prefactura' && _items.isEmpty) return _msg('Agrega al menos un producto');
    if (_isCop && (_rateV < 100 || _rateV > 100000)) return _msg('Escribe la tasa de la factura (pesos por dólar)');
    for (final i in _items) {
      if ((int.tryParse(i.qty.text) ?? 0) <= 0) return _msg('Revisa la cantidad de ${i.name}');
      if ((parseFormattedNumber(i.cost.text) ?? -1) < 0) return _msg('Escribe el costo de ${i.name}');
      final chk = _costCheck(i);
      if (!_itemsLocked && chk.low) return _msg('El costo de ${i.name} (${fmtMoney(_toUsd(parseFormattedNumber(i.cost.text) ?? 0), 'USD')}) es menor al costo anterior (${fmtMoney(chk.prev!, 'USD')}): no puede ser menor.');
    }
    final exps = <Map<String, dynamic>>[];
    for (final e in _exps) {
      final a = parseFormattedNumber(e.amount.text);
      if (e.locked && e.amount.text.trim().isEmpty) {
        final nm = _types.where((t) => (t['id'] as num).toInt() == e.typeId).map((t) => t['name']).firstOrNull;
        return _msg('Escribe el monto de $nm (si no aplica, escribe 0)');
      }
      if (e.typeId == null || a == null || a < 0) return _msg('Completa los gastos (tipo y monto)');
      final r = parseFormattedNumber(e.rate.text);
      if (e.currency != 'USD' && (r == null || r <= 0)) return _msg('Escribe la tasa estimada de los gastos en ${e.currency == 'VES' ? 'bolívares' : 'pesos'}');
      exps.add({if (e.id != null) 'id': e.id, 'type_id': e.typeId, 'currency': e.currency, 'amount': a, if (e.currency != 'USD') 'rate': r, 'payee': e.payee.text.trim(), 'note': e.note.trim(), if (e.payAcc != null) 'pay_account_id': e.payAcc});
    }
    setState(() => _saving = true);
    try {
      final id = await SupabaseService.saveImport(
        id: widget.importId,
        supplierId: _supplierId!,
        invoiceNumber: _invoice.text.trim(),
        trackingNumber: _track.text.trim(),
        trackingCarrier: _carrier,
        trackingUrl: _carrier == 'Otro' ? _trackUrl.text.trim() : null,
        expectedDate: _expected,
        invoiceDate: _invoiceDate,
        notes: _notes.text.trim(),
        items: _itemsLocked
            ? null
            : [
                for (final i in _items) {'product_id': i.productId, 'quantity': int.parse(i.qty.text), 'unit_cost': double.parse(_toUsd(parseFormattedNumber(i.cost.text) ?? 0).toStringAsFixed(10))},
              ],
        expenses: exps,
      );
      try {
        await SupabaseService.setImportInvoiceCurrency(id, _invCur, _isCop ? _rateV : null);
      } catch (e) {
        _msg('La importación se guardó, pero no se pudo guardar la moneda de la factura: ${_err(e)}');
      }
      if (_reparto != _repartoInicial || widget.importId == null && _reparto != 'igual') {
        try {
          await SupabaseService.setImportReparto(id, _reparto);
        } catch (e) {
          _msg('La importación se guardó, pero no se pudo cambiar el reparto de gastos: ${_err(e)}');
        }
      }
      _dropDraft = true;
      await _writeDraft('');
      if (widget.importId == null) _msg('Importación cargada. Usa "Comprobante de carga" para verla, imprimirla o exportarla.');
      widget.onDone(id);
    } catch (e) {
      _msg(_err(e));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// Elige cómo se reparten los gastos (flete, impuestos…) entre los productos al recibir la importación.
  Widget _repartoPicker(ColorScheme cs) {
    final locked = _status == 'recibida' || _status == 'cancelada';
    final prop = _reparto == 'proporcional';
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: cs.surfaceContainerHighest.withAlpha(70), borderRadius: BorderRadius.circular(14)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('Reparto de los gastos entre los productos', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5)),
        const SizedBox(height: 8),
        SegmentedButton<String>(
          segments: const [
            ButtonSegment(value: 'proporcional', label: Text('Proporcional al valor')),
            ButtonSegment(value: 'igual', label: Text('Igual por unidad')),
          ],
          selected: {_reparto},
          showSelectedIcon: false,
          onSelectionChanged: locked ? null : (v) => setState(() => _reparto = v.first),
        ),
        const SizedBox(height: 8),
        Text(
          prop
              ? 'Cada producto suma el mismo porcentaje de su propio costo (gastos ÷ valor de la factura). Los productos más caros cargan más gasto en dólares, los baratos menos.'
              : 'Cada unidad suma lo mismo en dólares (gastos ÷ unidades), sin importar cuánto cueste. Es la forma de siempre.',
          style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
        ),
        if (locked) Padding(padding: const EdgeInsets.only(top: 4), child: Text('Ya no se puede cambiar: la importación está ${_status == 'recibida' ? 'recibida' : 'cancelada'}.', style: TextStyle(fontSize: 12, color: cs.error))),
      ]),
    );
  }

  Widget _sectionTitle(String t) => Padding(padding: const EdgeInsets.only(top: 18, bottom: 8), child: Text(t, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800)));

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    if (_loading) return const Center(child: CircularProgressIndicator());
    final activeTypes = [for (final t in _types) if (t['active'] == true || _exps.any((e) => e.typeId == (t['id'] as num).toInt())) t];
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1700),
        child: Column(children: [
          Expanded(
            child: ListView(padding: const EdgeInsets.all(16), children: [
          Row(children: [
            IconButton(onPressed: widget.onCancel, icon: const Icon(Icons.arrow_back_rounded), tooltip: 'Volver'),
            Expanded(child: Text(widget.importId == null ? 'Nueva importación' : 'Editar importación N°${widget.importId}', style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800))),
          ]),
          if (_restored)
            Container(
              margin: const EdgeInsets.only(bottom: 10),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(color: cs.secondaryContainer.withAlpha(140), borderRadius: BorderRadius.circular(10)),
              child: Row(children: [
                Icon(Icons.restore_rounded, size: 18, color: cs.onSecondaryContainer),
                const SizedBox(width: 8),
                Expanded(child: Text('Recuperé lo que estabas escribiendo. Se guarda solo.', style: TextStyle(fontSize: 12.5, color: cs.onSecondaryContainer, fontWeight: FontWeight.w600))),
                TextButton(onPressed: _discardDraft, child: const Text('Descartar borrador')),
              ]),
            ),
          const SizedBox(height: 6),
          Row(children: [
            Expanded(
              flex: 3,
              child: DropdownButtonFormField<int>(
                initialValue: _supplierId,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Proveedor', isDense: true, border: OutlineInputBorder()),
                items: [for (final sp in _suppliers) DropdownMenuItem(value: sp.id, child: Text(sp.name, overflow: TextOverflow.ellipsis))],
                onChanged: (v) {
                  setState(() => _supplierId = v);
                  _loadPrev();
                },
              ),
            ),
            const SizedBox(width: 10),
            Expanded(flex: 2, child: TextField(controller: _invoice, decoration: const InputDecoration(labelText: 'N° de prefactura / factura', isDense: true, border: OutlineInputBorder()))),
            const SizedBox(width: 10),
            OutlinedButton.icon(
              onPressed: () async {
                final d = await showDatePicker(context: context, initialDate: _invoiceDate ?? DateTime.now(), firstDate: DateTime(2020), lastDate: DateTime.now().add(const Duration(days: 30)));
                if (d != null) setState(() => _invoiceDate = d);
              },
              icon: const Icon(Icons.event_note_rounded, size: 16),
              label: Text(_invoiceDate == null ? 'Fecha factura' : '${_invoiceDate!.day.toString().padLeft(2, '0')}/${_invoiceDate!.month.toString().padLeft(2, '0')}/${_invoiceDate!.year}'),
            ),
            if (_invoiceDate != null) IconButton(onPressed: () => setState(() => _invoiceDate = null), icon: const Icon(Icons.close_rounded, size: 18), tooltip: 'Quitar fecha'),
          ]),
          const SizedBox(height: 10),
          // moneda de la factura: en pesos queda anclada a la tasa del día; los costos se guardan en dólares (pesos ÷ tasa)
          Wrap(spacing: 10, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
            SizedBox(
              width: 190,
              child: DropdownButtonFormField<String>(
                initialValue: _invCur,
                decoration: const InputDecoration(labelText: 'La factura viene en', isDense: true, border: OutlineInputBorder()),
                items: const [DropdownMenuItem(value: 'USD', child: Text('Dólares (USD)')), DropdownMenuItem(value: 'COP', child: Text('Pesos (COP)'))],
                onChanged: _itemsLocked ? null : _setInvCur,
              ),
            ),
            if (_isCop)
              SizedBox(
                width: 190,
                child: TextField(
                  controller: _invRate,
                  enabled: !_itemsLocked,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')), ThousandsInputFormatter()],
                  decoration: const InputDecoration(labelText: 'Tasa (pesos por \$1)', isDense: true, border: OutlineInputBorder()),
                  onChanged: (_) => setState(() {}),
                ),
              ),
            if (_isCop)
              Text(
                _rateV > 0
                    ? 'Los costos se escriben en pesos. Total ${fmtMoney(_invoiceTotal * _rateV, 'COP')} ÷ ${_invRate.text} = ${fmtMoney(_invoiceTotal, 'USD')}. Queda anclada a esta tasa.'
                    : 'Escribe la tasa del día para convertir los pesos a dólares.',
                style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant),
              ),
          ]),
          _sectionTitle('Seguimiento del envío'),
          Row(children: [
            SizedBox(
              width: 150,
              child: DropdownButtonFormField<String>(
                initialValue: _carrier,
                decoration: const InputDecoration(labelText: 'Naviera', isDense: true, border: OutlineInputBorder()),
                items: [for (final c in _carriers) DropdownMenuItem(value: c, child: Text(c))],
                onChanged: (v) => setState(() => _carrier = v ?? 'Maersk'),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(child: TextField(controller: _track, decoration: const InputDecoration(labelText: 'Número de seguimiento (contenedor / BL)', isDense: true, border: OutlineInputBorder()))),
            const SizedBox(width: 10),
            OutlinedButton.icon(
              onPressed: () async {
                final d = await showDatePicker(context: context, initialDate: _expected ?? DateTime.now(), firstDate: DateTime(2020), lastDate: DateTime(DateTime.now().year + 3));
                if (d != null) setState(() => _expected = d);
              },
              icon: const Icon(Icons.event_rounded, size: 16),
              label: Text(_expected == null ? 'Llegada estimada' : '${_expected!.day.toString().padLeft(2, '0')}/${_expected!.month.toString().padLeft(2, '0')}/${_expected!.year}'),
            ),
            if (_expected != null) IconButton(onPressed: () => setState(() => _expected = null), icon: const Icon(Icons.close_rounded, size: 18), tooltip: 'Quitar fecha'),
          ]),
          if (_carrier == 'Otro') ...[
            const SizedBox(height: 10),
            TextField(controller: _trackUrl, keyboardType: TextInputType.url, decoration: const InputDecoration(labelText: 'Enlace de seguimiento (opcional)', isDense: true, border: OutlineInputBorder())),
          ],
          _sectionHeader(
            'Productos${_itemsLocked ? '  (bloqueados: ya es factura)' : ''}',
            _itemsLocked ? null : 'Producto',
            _pickProduct,
            extra: _itemsLocked
                ? null
                : OutlinedButton.icon(
                    onPressed: _reading ? null : _importFile,
                    style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact),
                    icon: _reading ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.upload_file_rounded, size: 18),
                    label: Text(_reading ? 'Leyendo…' : 'Importar archivo'),
                  ),
          ),
          if (_items.isEmpty) Padding(padding: const EdgeInsets.only(bottom: 4), child: Text('Todavía no hay productos.', style: TextStyle(color: cs.onSurfaceVariant))),
          if (_items.isNotEmpty) _itemsHeader(cs),
          for (final i in _items) _itemRow(i, cs),
          if (_items.any((i) => _costCheck(i).prev != null && !_costCheck(i).fromInvoice))
            Padding(
              padding: const EdgeInsets.only(left: 12, bottom: 6),
              child: Text('* Sin factura anterior: se toma el costo actual del producto como costo anterior.', style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
            ),
          _sectionHeader('Gastos de la importación', 'Gasto', activeTypes.isEmpty ? null : () => setState(() => _exps.add(_ExpRow(typeId: (activeTypes.first['id'] as num).toInt())))),
          if (_exps.isEmpty) Padding(padding: const EdgeInsets.only(bottom: 4), child: Text('Sin gastos. Agrega flete, nacionalización, etc.', style: TextStyle(color: cs.onSurfaceVariant))),
          for (final e in _exps) _expRow(e, activeTypes, cs),
          const SizedBox(height: 14),
          _repartoPicker(cs),
          const SizedBox(height: 14),
          TextField(controller: _notes, maxLines: 2, decoration: const InputDecoration(labelText: 'Notas', isDense: true, border: OutlineInputBorder())),
        ]),
          ),
          Container(
            width: double.infinity,
            decoration: BoxDecoration(color: cs.surface, border: Border(top: BorderSide(color: cs.outlineVariant))),
            padding: EdgeInsets.fromLTRB(16, 10, 16, 10 + _bottomLift(context)),
            child: Row(children: [
              Text('$_units unidades', style: TextStyle(fontWeight: FontWeight.w600, color: cs.onSurfaceVariant)),
              const Spacer(),
              // tres líneas: total de la factura, gastos y total
              Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.end, children: [
                Text('Total factura  ${fmtMoney(_invoiceTotal, 'USD')}', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                Text('Gastos  ${fmtMoney(_expensesUsd, 'USD')}', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                Text('Total  ${fmtMoney(_invoiceTotal + _expensesUsd, 'USD')}', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
              ]),
              const SizedBox(width: 14),
              FilledButton.icon(
                onPressed: _saving ? null : _save,
                icon: _saving ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.save_outlined, size: 18),
                label: Text(widget.importId == null ? 'Crear prefactura' : 'Guardar cambios'),
              ),
            ]),
          ),
        ]),
      ),
    );
  }

  /// Espacio extra abajo para que la barra no quede tapada por la raya de inicio del iPhone (y de los teléfonos con gestos).
  double _bottomLift(BuildContext context) {
    final safe = MediaQuery.of(context).padding.bottom;
    final iosWeb = kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;
    // iPad y Mac se reconocen como Mac: en cualquier navegador web se sube un poco la barra
    return safe + (iosWeb ? 22 : (kIsWeb ? 16 : 0));
  }

  /// Título de sección con su botón de agregar a la derecha.
  Widget _sectionHeader(String title, String? addLabel, VoidCallback? onAdd, {Widget? extra}) {
    return Padding(
      padding: const EdgeInsets.only(top: 18, bottom: 8),
      child: Row(children: [
        Expanded(child: Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800))),
        if (extra != null) ...[extra, const SizedBox(width: 8)],
        if (addLabel != null)
          FilledButton.tonalIcon(
            onPressed: onAdd,
            style: FilledButton.styleFrom(visualDensity: VisualDensity.compact),
            icon: const Icon(Icons.add_rounded, size: 18),
            label: Text(addLabel),
          ),
      ]),
    );
  }

  /// Cantidad con − y +, como en Ventas y en las compras locales. Con 1 unidad, el − quita el producto; tocar el número permite escribirlo.
  Widget _qtyStepper(_ItemRow i, ColorScheme cs) {
    final q = int.tryParse(i.qty.text) ?? 1;
    void set(int v) => setState(() => i.qty.text = '$v');
    final box = Container(
      width: (q.toString().length * 12.0 + 30).clamp(68.0, 130.0), // crece con las cifras
      height: 34,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: cs.primaryContainer.withAlpha(_itemsLocked ? 25 : 100),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: cs.primary.withAlpha(80)),
      ),
      child: Text('$q', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15, color: cs.primary)),
    );
    if (_itemsLocked) return box;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: () {
          if (q <= 1) {
            setState(() {
              _items.remove(i);
              i.dispose();
            });
          } else {
            set(q - 1);
          }
        },
        child: Padding(
          padding: const EdgeInsets.all(6),
          child: Icon(q <= 1 ? Icons.delete_outline : Icons.remove, size: 18, color: q <= 1 ? cs.error : cs.primary),
        ),
      ),
      GestureDetector(
        onTap: () async {
          final c = TextEditingController(text: '$q');
          final v = await showDialog<int>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: Text(i.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 15)),
              content: TextField(
                controller: c,
                autofocus: true,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                decoration: const InputDecoration(labelText: 'Cantidad'),
                onSubmitted: (t) => Navigator.pop(ctx, int.tryParse(t)),
              ),
              actions: [
                TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
                FilledButton(onPressed: () => Navigator.pop(ctx, int.tryParse(c.text)), child: const Text('Aceptar')),
              ],
            ),
          );
          if (v != null && v > 0) set(v);
        },
        child: box,
      ),
      InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: () => set(q + 1),
        child: Padding(padding: const EdgeInsets.all(6), child: Icon(Icons.add, size: 18, color: cs.primary)),
      ),
    ]);
  }

  // anchos de las columnas de los productos de la importación: el encabezado y cada renglón usan los mismos
  static const _wQty = 190.0, _wCost = 130.0, _wPrev = 130.0, _wTot = 130.0, _wX = 40.0;

  Widget _itemsHeader(ColorScheme cs) {
    final hs = TextStyle(fontSize: 11, fontWeight: FontWeight.w800, letterSpacing: 0.3, color: cs.onSurfaceVariant);
    Widget h(double w, String t, {Alignment a = Alignment.center}) => SizedBox(width: w, child: Align(alignment: a, child: Text(t, style: hs)));
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 4, 4),
      child: Row(children: [
        Expanded(child: Text('PRODUCTO', style: hs)),
        h(_wQty, 'CANTIDAD'),
        h(_wPrev, 'COSTO ANTERIOR'),
        h(_wCost, 'COSTO'),
        h(_wTot, 'TOTAL', a: Alignment.centerRight),
        SizedBox(width: _itemsLocked ? 8 : _wX),
      ]),
    );
  }

  Widget _itemRow(_ItemRow i, ColorScheme cs) {
    // SKU y nombre juntos (toman el espacio libre); después, cada dato en su columna: cantidad, costo, costo anterior y total
    const dense = EdgeInsets.symmetric(horizontal: 10, vertical: 10);
    final chk = _costCheck(i);
    return Card(
      margin: const EdgeInsets.only(bottom: 6),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
        child: Row(children: [
          Expanded(
            child: Text.rich(
              TextSpan(children: [
                if (i.sku.isNotEmpty) TextSpan(text: '${i.sku}   ', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
                TextSpan(text: i.name, style: const TextStyle(fontWeight: FontWeight.w400, fontSize: 13)),
              ]),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          SizedBox(width: _wQty, child: Center(child: _qtyStepper(i, cs))),
          SizedBox(
            width: _wPrev,
            child: Tooltip(
              message: chk.prev == null
                  ? 'Sin costo anterior'
                  : (chk.fromInvoice ? 'Costo con que llegó la factura anterior' : 'No hay factura anterior: se toma el costo actual del producto'),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Text(
                  chk.prev == null ? '—' : '${fmtMoney(chk.prev!, 'USD')}${chk.fromInvoice ? '' : ' *'}',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: cs.onSurfaceVariant),
                ),
                if (chk.low) Text('El costo no puede ser menor', textAlign: TextAlign.center, style: TextStyle(fontSize: 10, fontWeight: FontWeight.w800, color: Colors.red.shade700)),
              ]),
            ),
          ),
          SizedBox(
            width: _wCost,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: TextField(
                controller: i.cost,
                enabled: !_itemsLocked,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')), ThousandsInputFormatter()],
                style: TextStyle(color: chk.low ? Colors.red.shade700 : null, fontWeight: chk.low ? FontWeight.w800 : null),
                decoration: InputDecoration(
                  labelText: _isCop ? 'Costo (COP)' : 'Costo \$',
                  isDense: true,
                  border: const OutlineInputBorder(),
                  enabledBorder: chk.low ? OutlineInputBorder(borderSide: BorderSide(color: Colors.red.shade700, width: 1.5)) : null,
                  contentPadding: dense,
                ),
                onChanged: (_) => setState(() {}),
              ),
            ),
          ),
          SizedBox(
            width: _wTot,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerRight,
              child: Text(fmtMoney((int.tryParse(i.qty.text) ?? 0) * _toUsd(parseFormattedNumber(i.cost.text) ?? 0), 'USD'), maxLines: 1, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
            ),
          ),
          if (!_itemsLocked)
            SizedBox(
              width: _wX,
              child: IconButton(
                tooltip: 'Quitar producto',
                visualDensity: VisualDensity.compact,
                onPressed: () => setState(() {
                  _items.remove(i);
                  i.dispose();
                }),
                icon: Icon(Icons.close_rounded, size: 18, color: cs.error),
              ),
            )
          else
            const SizedBox(width: 8),
        ]),
      ),
    );
  }

  // «Pagar desde»: la cuenta de Bancos (o la caja chica) de la moneda del gasto desde la que se va a pagar; solo se anota, no mueve saldos.
  // Menú desplegable normal: ahora que el contenedor es ancho, el nombre completo y el saldo caben sin cortarse.
  Widget _payFromField(_ExpRow e, EdgeInsets dense) {
    final opts = _payAccs.where((a) => a.currency == e.currency).toList();
    final cur = opts.where((a) => a.id == e.payAcc).firstOrNull;
    final cs = Theme.of(context).colorScheme;
    // el menú nativo no resalta mucho al pasar el mouse por encima; se le sube el color del hover para que se note.
    return Theme(
      data: Theme.of(context).copyWith(hoverColor: cs.primary.withValues(alpha: .12), focusColor: cs.primary.withValues(alpha: .16)),
      child: DropdownButtonFormField<int?>(
      key: ValueKey('payfrom-${e.hashCode}-${e.currency}-${e.payAcc}'),
      initialValue: cur?.id,
      isExpanded: true,
      decoration: InputDecoration(labelText: 'Pagar desde', isDense: true, border: const OutlineInputBorder(), contentPadding: dense),
      selectedItemBuilder: (_) => [
        const Text('Sin definir', overflow: TextOverflow.ellipsis),
        for (final a in opts) Text(a.label, overflow: TextOverflow.ellipsis),
      ],
      items: [
        const DropdownMenuItem<int?>(value: null, child: Text('Sin definir')),
        for (final a in opts)
          DropdownMenuItem<int?>(
            value: a.id,
            child: Row(children: [
              Flexible(child: Text(a.label)),
              const SizedBox(width: 14),
              Text(
                a.currency == 'VES' ? _balFmt.format(a.balance) : '${a.currency} ${_balFmt.format(a.balance)}',
                style: TextStyle(fontWeight: FontWeight.w700, color: a.balance > 0 ? Colors.green.shade700 : Theme.of(context).colorScheme.onSurfaceVariant),
              ),
            ]),
          ),
      ],
        onChanged: (v) => setState(() => e.payAcc = v),
      ),
    );
  }

  // «A quién se paga»: lista de proveedores (y «Otro…» para escribir un nombre nuevo, ej. Tesoro Nacional).
  Widget _payeeField(_ExpRow e, EdgeInsets dense) {
    const otro = '__otro__';
    final names = <String>{for (final sp in _suppliers) sp.name.trim()}..removeWhere((n) => n.isEmpty);
    final cur = e.payee.text.trim();
    final list = [...names.toList()..sort((x, y) => x.toLowerCase().compareTo(y.toLowerCase()))];
    if (cur.isNotEmpty && !names.contains(cur)) list.insert(0, cur); // un nombre viejo escrito a mano se conserva hasta que se cambie
    return DropdownButtonFormField<String>(
      key: ValueKey('payee-${e.hashCode}-$cur'),
      initialValue: cur.isEmpty ? null : cur,
      isExpanded: true,
      decoration: InputDecoration(labelText: 'A quién se paga', isDense: true, border: const OutlineInputBorder(), contentPadding: dense),
      items: [
        const DropdownMenuItem(value: '', child: Text('Sin definir')),
        for (final n in list) DropdownMenuItem(value: n, child: Text(n, overflow: TextOverflow.ellipsis)),
        const DropdownMenuItem(value: otro, child: Text('+ Agregar proveedor o ente…')),
      ],
      onChanged: (v) async {
        if (v == null) return;
        if (v == otro) {
          // se crea como proveedor (comercial) o como ente (SENIAT, Tesoro Nacional…) y queda disponible en la lista
          final ctrl = TextEditingController();
          var organismo = false;
          final name = await showDialog<String>(
            context: context,
            builder: (ctx) => StatefulBuilder(
              builder: (ctx, setD) => AlertDialog(
                title: const Text('Agregar a quién se paga'),
                content: Column(mainAxisSize: MainAxisSize.min, children: [
                  TextField(controller: ctrl, autofocus: true, textCapitalization: TextCapitalization.words, decoration: const InputDecoration(labelText: 'Nombre', border: OutlineInputBorder())),
                  const SizedBox(height: 10),
                  SegmentedButton<bool>(
                    showSelectedIcon: false,
                    segments: const [ButtonSegment(value: false, label: Text('Proveedor')), ButtonSegment(value: true, label: Text('Ente / organismo'))],
                    selected: {organismo},
                    onSelectionChanged: (s) => setD(() => organismo = s.first),
                  ),
                ]),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
                  FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text.trim()), child: const Text('Agregar')),
                ],
              ),
            ),
          );
          if (name == null || name.isEmpty) {
            setState(() {});
            return;
          }
          try {
            final created = await SupabaseService.insertSupplier(Supplier(name: name, rif: 'S/N', isForeign: false, docType: 'Otro documento', kind: organismo ? 'organismo' : 'comercial'));
            if (mounted) setState(() => _suppliers = [..._suppliers, created]);
          } catch (_) {}
          setState(() => e.payee.text = name);
        } else {
          setState(() => e.payee.text = v);
        }
      },
    );
  }

  Widget _expRow(_ExpRow e, List<Map<String, dynamic>> types, ColorScheme cs) {
    const dense = EdgeInsets.symmetric(horizontal: 10, vertical: 10);
    return Card(
      margin: const EdgeInsets.only(bottom: 6),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
        child: Row(children: [
          Expanded(
            flex: 3,
            child: DropdownButtonFormField<int>(
              initialValue: e.typeId,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Gasto', isDense: true, border: OutlineInputBorder(), contentPadding: dense),
              items: [for (final t in types) DropdownMenuItem(value: (t['id'] as num).toInt(), child: Text(t['name'] as String, overflow: TextOverflow.ellipsis))],
              onChanged: e.locked
                  ? null
                  : (v) => setState(() {
                        e.typeId = v;
                        // el destinatario por defecto de ese tipo de gasto (si hay y todavía no se eligió otro)
                        if (e.payee.text.trim().isEmpty) e.payee.text = _defaultPayee(v);
                      }),
            ),
          ),
          const SizedBox(width: 6),
          SizedBox(
            width: 84,
            child: DropdownButtonFormField<String>(
              initialValue: e.currency,
              decoration: const InputDecoration(labelText: 'Moneda', isDense: true, border: OutlineInputBorder(), contentPadding: dense),
              items: const [
                DropdownMenuItem(value: 'USD', child: Text('USD')),
                DropdownMenuItem(value: 'VES', child: Text('Bs')),
                DropdownMenuItem(value: 'COP', child: Text('COP')),
              ],
              onChanged: (v) => setState(() {
                e.currency = v ?? 'USD';
                if (!_payAccs.any((a) => a.id == e.payAcc && a.currency == e.currency)) e.payAcc = null;
              }),
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            flex: 2,
            child: TextField(
              controller: e.amount,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')), ThousandsInputFormatter()],
              decoration: InputDecoration(labelText: 'Monto', isDense: true, border: const OutlineInputBorder(), contentPadding: dense, suffixText: e.currency == 'VES' ? 'Bs' : e.currency),
              onChanged: (_) => setState(() {}),
            ),
          ),
          const SizedBox(width: 6),
          // Mismo ancho siempre (se ve u oculta, nunca se quita): así esta columna y las de la derecha
          // (A quién se paga, Pagar desde) quedan alineadas entre filas en USD y en Bs/COP.
          Expanded(
            flex: 2,
            child: e.currency == 'USD'
                ? const SizedBox.shrink()
                : TextField(
                    controller: e.rate,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')), ThousandsInputFormatter()],
                    decoration: InputDecoration(labelText: e.currency == 'VES' ? 'Tasa (Bs/\$)' : 'Tasa (COP/\$)', isDense: true, border: const OutlineInputBorder(), contentPadding: dense),
                    onChanged: (_) => setState(() {}),
                  ),
          ),
          const SizedBox(width: 6),
          Expanded(flex: 3, child: _payeeField(e, dense)),
          const SizedBox(width: 6),
          Expanded(flex: 5, child: _payFromField(e, dense)),
          if (e.locked)
            Tooltip(
              message: 'Gasto fijo: va en toda importación',
              child: Padding(padding: const EdgeInsets.symmetric(horizontal: 10), child: Icon(Icons.lock_outline_rounded, size: 18, color: cs.onSurfaceVariant)),
            )
          else
            IconButton(
              tooltip: 'Quitar gasto',
              visualDensity: VisualDensity.compact,
              onPressed: () => setState(() {
                _exps.remove(e);
                e.dispose();
              }),
              icon: Icon(Icons.close_rounded, size: 18, color: cs.error),
            ),
        ]),
      ),
    );
  }
}

class _ProductPicker extends StatefulWidget {
  final String initialQuery; // p. ej. el código que trae la factura
  const _ProductPicker({this.initialQuery = ''});

  @override
  State<_ProductPicker> createState() => _ProductPickerState();
}

class _ProductPickerState extends State<_ProductPicker> {
  List<Product> _all = const [];
  final _search = TextEditingController();
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _search.text = widget.initialQuery;
    SupabaseService.getProducts().then((l) {
      if (mounted) setState(() {
        _all = [for (final p in l) if (p.active) p];
        _loading = false;
      });
    });
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final q = _search.text.toLowerCase().trim();
    // la búsqueda es por CÓDIGO primero: código idéntico, luego los que empiezan igual, luego los que lo contienen; al final el nombre
    String nk(String x) => x.toUpperCase().replaceAll(RegExp(r'[\s\-_./]'), '');
    final qk = nk(q);
    int rank(Product p) {
      final k = nk(p.sku);
      if (qk.isEmpty) return 4;
      if (k == qk) return 0;
      if (k.startsWith(qk)) return 1;
      if (k.contains(qk)) return 2;
      if (p.name.toLowerCase().contains(q)) return 3;
      return -1;
    }
    final ranked = [for (final p in _all) (p, rank(p))].where((e) => e.$2 >= 0).toList()
      ..sort((a, b) => a.$2 != b.$2 ? a.$2.compareTo(b.$2) : a.$1.sku.toLowerCase().compareTo(b.$1.sku.toLowerCase()));
    final list = [for (final e in ranked) e.$1];
    return DraggableScrollableSheet(
      initialChildSize: 0.7,
      maxChildSize: 0.9,
      minChildSize: 0.4,
      expand: false,
      builder: (context, scrollController) => Padding(
        padding: const EdgeInsets.all(20),
        child: Column(children: [
          Container(width: 40, height: 4, decoration: BoxDecoration(color: cs.outlineVariant, borderRadius: BorderRadius.circular(2))),
          const SizedBox(height: 16),
          TextField(
            controller: _search,
            autofocus: true,
            decoration: const InputDecoration(hintText: 'Buscar por código o nombre...', prefixIcon: Icon(Icons.search_rounded)),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 12),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : ListView.builder(
                    controller: scrollController,
                    itemCount: list.length,
                    itemBuilder: (context, index) {
                      final product = list[index];
                      final low = product.quantity <= product.minStock;
                      final stockColor = low ? const Color(0xFFEF9F27) : const Color(0xFF639922);
                      final badgeBg = low ? const Color(0xFFFAEEDA) : const Color(0xFFEAF3DE);
                      final badgeFg = low ? const Color(0xFF854F0B) : const Color(0xFF27500A);
                      return Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(14), border: Border.all(color: cs.outlineVariant.withAlpha(100))),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(14),
                          onTap: () => Navigator.pop(context, product),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                            child: Row(children: [
                              Container(width: 8, height: 8, margin: const EdgeInsets.only(right: 10), decoration: BoxDecoration(color: stockColor, shape: BoxShape.circle)),
                              Expanded(
                                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                  Row(children: [
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                      margin: const EdgeInsets.only(right: 8),
                                      decoration: BoxDecoration(color: cs.surfaceContainerHighest, borderRadius: BorderRadius.circular(6)),
                                      child: Text(product.sku.isEmpty ? '—' : product.sku, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800)),
                                    ),
                                    Expanded(child: Text(product.name, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14), maxLines: 1, overflow: TextOverflow.ellipsis)),
                                  ]),
                                  const SizedBox(height: 4),
                                  Row(children: [
                                    Text(fmtStockBoxes(product.quantity, product.unitsPerBox), style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                                    const SizedBox(width: 6),
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                      decoration: BoxDecoration(color: badgeBg, borderRadius: BorderRadius.circular(8)),
                                      child: Text(low ? 'existencia baja' : 'en existencia', style: TextStyle(fontSize: 10, color: badgeFg, fontWeight: FontWeight.w600)),
                                    ),
                                  ]),
                                ]),
                              ),
                              const SizedBox(width: 10),
                              Text(fmtMoney(product.averageCost, 'USD'), style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: cs.primary)),
                              const SizedBox(width: 10),
                              Container(
                                width: 30,
                                height: 30,
                                decoration: BoxDecoration(color: cs.primary.withAlpha(25), shape: BoxShape.circle),
                                child: Icon(Icons.add_rounded, size: 18, color: cs.primary),
                              ),
                            ]),
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ]),
      ),
    );
  }
}

// ───────────────────────── detalle ─────────────────────────

class _Acc {
  final int id;
  final String currency;
  final String label;
  final double available;
  const _Acc(this.id, this.currency, this.label, this.available);
}

class _ImportDetail extends StatefulWidget {
  final int importId;
  final VoidCallback onBack;
  final VoidCallback onEdit;
  const _ImportDetail({super.key, required this.importId, required this.onBack, required this.onEdit});

  @override
  State<_ImportDetail> createState() => _ImportDetailState();
}

class _ImportDetailState extends State<_ImportDetail> {
  Map<String, dynamic>? _d;
  bool _loading = true;
  String? _error;
  bool _busy = false;

  bool _itemsOpen = false;
  Map<int, double> _prev = const {}; // costo con que llegó cada producto en la factura anterior

  @override
  void initState() {
    super.initState();
    _load();
  }

  /// Seguimiento: naviera y número, llegada estimada y enlace a la página de la naviera.
  Widget _trackCard(Map<String, dynamic> im, String? link, ColorScheme cs) {
    final number = (im['tracking_number'] as String?) ?? '';
    final has = number.isNotEmpty;
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
        child: Row(children: [
          const Icon(Icons.local_shipping_outlined),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(has ? '${im['tracking_carrier'] ?? ''} · $number' : 'Sin número de seguimiento', style: const TextStyle(fontWeight: FontWeight.w700)),
              Text(im['expected_date'] == null ? 'Sin fecha estimada' : 'Llegada estimada: ${_dateTxt(im['expected_date'])}', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
            ]),
          ),
          if (has) TextButton.icon(onPressed: () => _open(link), icon: const Icon(Icons.open_in_new_rounded, size: 16), label: const Text('Ver seguimiento')),
        ]),
      ),
    );
  }

  /// Detalle de productos como tabla: cada dato en su columna con su encabezado (código, producto, cantidad, costo, costo anterior, total).
  /// El costo se ve en rojo si es menor al costo con que llegó la factura anterior.
  Widget _itemsTable(List<Map<String, dynamic>> items, ColorScheme cs) {
    const wCode = 110.0, wQty = 110.0, wCost = 130.0, wNew = 140.0, wPrev = 170.0, wTotal = 140.0;
    // nuevo costo = costo + gastos repartidos (el mismo del cálculo de costos): con ese costo entra al inventario al recibir la importación
    final analysis = _d == null ? null : analyzeImport(_d!, AnalysisParams.fromImport(Map<String, dynamic>.from(_d!['import'] as Map)));
    const hs = TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, letterSpacing: 0.3);
    Widget cell(double w, Widget child, {Alignment align = Alignment.centerRight}) => SizedBox(width: w, child: Padding(padding: const EdgeInsets.only(left: 8, right: 16), child: Align(alignment: align, child: child)));
    return LayoutBuilder(builder: (context, box) {
      const minW = wCode + 330 + wQty + wCost + wNew + wPrev + wTotal + 16;
      final tableW = box.maxWidth < minW ? minW : box.maxWidth;
      return Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Container(
          decoration: BoxDecoration(border: Border.all(color: cs.outlineVariant), borderRadius: BorderRadius.circular(12)),
          clipBehavior: Clip.antiAlias,
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: SizedBox(
              width: tableW,
              child: Column(children: [
                Container(
                  color: cs.surfaceContainerHighest,
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                  child: Row(children: [
                    cell(wCode, const Text('CÓDIGO', style: hs), align: Alignment.centerLeft),
                    const Expanded(child: Padding(padding: EdgeInsets.only(left: 8), child: Text('PRODUCTO', style: hs))),
                    cell(wQty, const Text('CANTIDAD', style: hs), align: Alignment.center),
                    cell(wPrev, const Text('COSTO ANTERIOR', style: hs)),
                    cell(wCost, const Text('COSTO', style: hs)),
                    cell(wNew, const Text('NUEVO COSTO', style: hs)),
                    cell(wTotal, const Text('TOTAL', style: hs)),
                  ]),
                ),
                for (var n = 0; n < items.length; n++)
                  Builder(builder: (_) {
                    final i = items[n];
                    final pid = (i['product_id'] as num?)?.toInt();
                    final newCost = (analysis != null && n < analysis.rows.length) ? analysis.rows[n].newCost * analysis.rows[n].box : null;
                    // los costos se ven por caja (costo por unidad × unidades por caja), como en el cálculo de costos
                    final k = (analysis != null && n < analysis.rows.length) ? analysis.rows[n].box.toDouble() : 1.0;
                    final units = _n(i['quantity']);
                    final cost = _n(i['unit_cost']) * k;

                    final inv = pid == null ? null : (_prev[pid] == null ? null : _prev[pid]! * k);
                    final prev = inv ?? cost; // sin factura anterior: se muestra el costo que ya tiene
                    final low = prev != null && cost < prev - 0.00001;
                    return Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                      decoration: BoxDecoration(border: Border(top: BorderSide(color: cs.outlineVariant.withAlpha(120)))),
                      child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
                        cell(wCode, Text('${i['sku'] ?? ''}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800)), align: Alignment.centerLeft),
                        Expanded(child: Padding(padding: const EdgeInsets.only(left: 8), child: Text('${i['product_name']}', style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w400)))),
                        cell(
                            wQty,
                            k > 1
                                ? Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.center, children: [
                                    Text('${NumberFormat('#,##0.#', 'es').format(units / k)} cajas', textAlign: TextAlign.center, style: const TextStyle(fontSize: 12.5)),
                                    Text('${units.toInt()} unidades', textAlign: TextAlign.center, style: TextStyle(fontSize: 10.5, color: cs.onSurfaceVariant)),
                                  ])
                                : Text('${units.toInt()}', textAlign: TextAlign.center, style: const TextStyle(fontSize: 12.5)),
                            align: Alignment.center),
                        cell(wPrev, Text(prev == null ? '—' : '${fmtMoney(prev, 'USD')}${inv == null ? ' *' : ''}', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant))),
                        cell(wCost, Text(fmtMoney(cost, 'USD'), style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: low ? Colors.red.shade700 : null))),
                        cell(wNew, Text(newCost == null ? '—' : fmtMoney(newCost, 'USD'), style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: Color(0xFF2E7D32)))),
                        cell(wTotal, Text(fmtMoney(units * _n(i['unit_cost']), 'USD'), style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800))),
                      ]),
                    );
                  }),
              ]),
            ),
          ),
        ),
      );
    });
  }

  Future<void> _load() async {
    try {
      final d = await SupabaseService.getImport(widget.importId);
      Map<int, double> prev = const {};
      if (d != null) {
        try {
          prev = await SupabaseService.getImportPrevCosts(supplierId: ((d['import'] as Map)['supplier_id'] as num?)?.toInt(), before: widget.importId);
        } catch (_) {}
      }
      if (mounted) setState(() {
        _d = d;
        _prev = prev;
        _loading = false;
        _error = d == null ? 'No se encontró la importación' : null;
      });
    } catch (e) {
      if (mounted) setState(() {
        _loading = false;
        _error = _err(e);
      });
    }
  }

  void _msg(String t) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t)));
  }

  Future<void> _act(Future<void> Function() f, {String? done}) async {
    setState(() => _busy = true);
    try {
      await f();
      if (done != null) _msg(done);
      await _load();
    } catch (e) {
      _msg(_err(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool> _confirm(String title, String body, String ok) async {
    final r = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('No')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(ok)),
        ],
      ),
    );
    return r == true;
  }

  /// Pide el motivo (observación) de una anulación; devuelve null si se cancela, o el texto (vacío si no escribió nada).
  Future<String?> _askReason(String title, String body, String ok) async {
    final c = TextEditingController();
    final r = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: SizedBox(
          width: 400,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(body, style: const TextStyle(fontSize: 13)),
            const SizedBox(height: 10),
            TextField(controller: c, autofocus: true, maxLines: 2, decoration: const InputDecoration(labelText: 'Motivo / observación (opcional)', hintText: 'Ej: pago duplicado')),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('No')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text.trim()), child: Text(ok)),
        ],
      ),
    );
    return r;
  }

  Future<void> _open(String? url) async {
    if (url == null) return _msg('Agrega el número de seguimiento (Editar)');
    await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
  }

  /// Corrige un pago ya registrado: monto, tasa (si no es USD), fecha y nota. Revierte el anterior y deja constancia en el historial.
  Future<void> _editPayment(Map<String, dynamic> p) async {
    final cur = p['currency'] as String;
    final amountCtrl = TextEditingController(text: NumberFormat('#,##0.00', 'es').format(_n(p['amount'])));
    final rateCtrl = TextEditingController(text: p['rate'] == null ? '' : formatNumberForInput(_n(p['rate']).toDouble()));
    final noteCtrl = TextEditingController(text: (p['note'] as String?) ?? '');
    final reasonCtrl = TextEditingController(); // motivo del cambio: queda en el ingreso de «Modificación» que vuelve a la caja
    // equivalente en pesos (solo informativo, no cambia el pago): para cuando el proveedor lleva su cuenta en
    // pesos aunque el abono haya salido en dólares. No aplica si el pago YA está en pesos (ya tiene su tasa real).
    final copAmountCtrl = TextEditingController(text: p['cop_note_amount'] == null ? '' : formatNumberForInput(_n(p['cop_note_amount']).toDouble()));
    final copRateCtrl = TextEditingController(text: p['cop_note_rate'] == null ? '' : formatNumberForInput(_n(p['cop_note_rate']).toDouble()));
    var date = DateTime.tryParse('${p['paid_at']}') ?? DateTime.now();
    var wantSplit = false;
    var receiptsChanged = false;
    var receipts = [for (final r in ((p['receipts'] as List?) ?? const [])) '$r'];
    var receiptsBusy = false;
    double? parse(String s) => double.tryParse(s.trim().replaceAll('.', '').replaceAll(',', '.')) ?? double.tryParse(s.trim());
    Future<void> addReceipts(StateSetter setD, List<({Uint8List bytes, String ext})> files) async {
      setD(() => receiptsBusy = true);
      try {
        final urls = [...receipts];
        var failed = 0;
        for (final f in files) {
          final u = await SupabaseService.uploadReceiptFile(f.bytes, f.ext);
          if (u == null) {
            failed++;
          } else {
            urls.add(u);
          }
        }
        await SupabaseService.setImportPaymentReceipts((p['id'] as num).toInt(), urls);
        setD(() {
          receipts = urls;
          receiptsChanged = true;
        });
        if (failed > 0 && mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$failed archivo(s) no se pudieron subir.')));
      } catch (e) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_err(e))));
      } finally {
        setD(() => receiptsBusy = false);
      }
    }
    Future<void> removeReceipt(StateSetter setD, int i) async {
      final urls = [...receipts]..removeAt(i);
      setD(() => receiptsBusy = true);
      try {
        await SupabaseService.setImportPaymentReceipts((p['id'] as num).toInt(), urls);
        setD(() {
          receipts = urls;
          receiptsChanged = true;
        });
      } catch (e) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_err(e))));
      } finally {
        setD(() => receiptsBusy = false);
      }
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: Text(p['expense_id'] == null ? 'Editar abono a la factura' : 'Editar pago de ${p['expense_name']}'),
          content: SizedBox(
            width: 380,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text('${p['label'] ?? ''}. Se anula el pago anterior y se registra el corregido; si salió de caja chica, el dinero vuelve a la caja como un ingreso de «Modificación». Queda anotado en el historial.', style: const TextStyle(fontSize: 12.5)),
              const SizedBox(height: 12),
              TextField(controller: amountCtrl, keyboardType: const TextInputType.numberWithOptions(decimal: true), inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')), ThousandsInputFormatter()], decoration: InputDecoration(labelText: 'Monto ($cur)')),
              if (cur != 'USD') TextField(controller: rateCtrl, keyboardType: const TextInputType.numberWithOptions(decimal: true), inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')), ThousandsInputFormatter()], decoration: InputDecoration(labelText: 'Tasa ($cur por USD)')),
              if (cur == 'USD') ...[
                const SizedBox(height: 8),
                Align(alignment: Alignment.centerLeft, child: Text('Equivalente en pesos (opcional, solo para reconciliar con el proveedor)', style: TextStyle(fontSize: 11.5, color: Theme.of(ctx).colorScheme.onSurfaceVariant))),
                const SizedBox(height: 4),
                Row(children: [
                  Expanded(
                    child: TextField(
                      controller: copAmountCtrl,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')), ThousandsInputFormatter()],
                      decoration: const InputDecoration(labelText: 'Monto (COP)', isDense: true),
                      onChanged: (v) {
                        final amt = parse(amountCtrl.text), cop = parse(v);
                        if (amt != null && amt > 0 && cop != null && cop > 0) copRateCtrl.text = formatNumberForInput(cop / amt);
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: copRateCtrl,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')), ThousandsInputFormatter()],
                      decoration: const InputDecoration(labelText: 'Tasa (COP por USD)', isDense: true),
                      onChanged: (v) {
                        final amt = parse(amountCtrl.text), rate = parse(v);
                        if (amt != null && amt > 0 && rate != null && rate > 0) copAmountCtrl.text = formatNumberForInput(amt * rate);
                      },
                    ),
                  ),
                ]),
              ],
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: () async {
                  final d = await showDatePicker(context: ctx, initialDate: date, firstDate: DateTime(2020), lastDate: DateTime.now().add(const Duration(days: 30)));
                  if (d != null) setD(() => date = d);
                },
                icon: const Icon(Icons.calendar_today_rounded, size: 16),
                label: Text('${date.day.toString().padLeft(2, '0')}/${date.month.toString().padLeft(2, '0')}/${date.year}'),
              ),
              TextField(controller: reasonCtrl, decoration: const InputDecoration(labelText: 'Motivo del cambio (observación)', hintText: 'Ej: se registró con el monto equivocado')),
              const SizedBox(height: 12),
              Align(alignment: Alignment.centerLeft, child: Text('Comprobante del pago (${receipts.length})', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: Theme.of(ctx).colorScheme.onSurfaceVariant))),
              const SizedBox(height: 6),
              if (receipts.isNotEmpty)
                Wrap(spacing: 8, runSpacing: 8, children: [
                  for (var i = 0; i < receipts.length; i++)
                    Stack(clipBehavior: Clip.none, children: [
                      InkWell(
                        onTap: () => openRifDocument(ctx, receipts[i]),
                        child: Container(
                          width: 64,
                          height: 64,
                          decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(10), border: Border.all(color: Theme.of(ctx).colorScheme.outlineVariant)),
                          clipBehavior: Clip.antiAlias,
                          child: receipts[i].split('?').first.toLowerCase().endsWith('.pdf')
                              ? const Center(child: Icon(Icons.picture_as_pdf_rounded, size: 28, color: Color(0xFFD32F2F)))
                              : Image.network(receipts[i], fit: BoxFit.cover, errorBuilder: (_, __, ___) => const Icon(Icons.broken_image_outlined)),
                        ),
                      ),
                      Positioned(
                        top: -6,
                        right: -6,
                        child: InkWell(
                          onTap: receiptsBusy ? null : () => removeReceipt(setD, i),
                          child: CircleAvatar(radius: 9, backgroundColor: Theme.of(ctx).colorScheme.error, child: const Icon(Icons.close_rounded, size: 12, color: Colors.white)),
                        ),
                      ),
                    ]),
                ]),
              const SizedBox(height: 6),
              Wrap(spacing: 8, runSpacing: 6, children: [
                OutlinedButton.icon(
                  onPressed: receiptsBusy
                      ? null
                      : () async {
                          final r = await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: const ['pdf', 'jpg', 'jpeg', 'png', 'webp'], withData: true, allowMultiple: true);
                          if (r == null) return;
                          await addReceipts(setD, [for (final f in r.files) if (f.bytes != null) (bytes: f.bytes!, ext: (f.extension ?? '').toLowerCase())]);
                        },
                  icon: const Icon(Icons.attach_file_rounded, size: 17),
                  label: const Text('Adjuntar'),
                ),
                OutlinedButton.icon(
                  onPressed: receiptsBusy
                      ? null
                      : () async {
                          final x = await pickImageSafe(source: ImageSource.camera, imageQuality: 85, maxWidth: 2000);
                          if (x == null) return;
                          await addReceipts(setD, [(bytes: await x.readAsBytes(), ext: x.name.contains('.') ? x.name.split('.').last : 'jpg')]);
                        },
                  icon: const Icon(Icons.photo_camera_outlined, size: 17),
                  label: const Text('Tomar foto'),
                ),
              ]),
              if (receiptsBusy) const Padding(padding: EdgeInsets.only(top: 6), child: LinearProgressIndicator()),
              if (p['credit_from'] == null) ...[

                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: () {
                      wantSplit = true;
                      Navigator.pop(ctx, false);
                    },
                    icon: const Icon(Icons.call_split_rounded, size: 18),
                    label: const Text('Cambiar el origen o dividir en varias monedas…'),
                  ),
                ),
              ],
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Guardar cambio')),
          ],
        ),
      ),
    );
    if (wantSplit) {
      final done = await showDialog<bool>(context: context, builder: (_) => _SplitPaymentDialog(payment: p, initialReason: reasonCtrl.text));
      if (done == true) {
        _msg('Pago corregido: queda anotado en el historial');
        await _load();
      }
      return;
    }
    if (ok != true) {
      if (receiptsChanged) await _load();
      return;
    }
    final amount = parse(amountCtrl.text);
    final rate = cur == 'USD' ? null : parse(rateCtrl.text);
    if (amount == null || amount <= 0) return _msg('Escribe el monto');
    final copAmount = cur == 'USD' ? parse(copAmountCtrl.text) : null;
    final copRate = cur == 'USD' ? parse(copRateCtrl.text) : null;
    // si lo único que cambió fue la anotación en pesos, no hace falta anular y volver a registrar el pago
    // (eso no afecta el monto real en dólares): se guarda directo sobre el mismo pago.
    final soloAnotacion = (amount - _n(p['amount'])).abs() < 0.005 &&
        (rate == null ? p['rate'] == null : (p['rate'] != null && (rate - _n(p['rate'])).abs() < 0.0001)) &&
        _dateTxt(date) == _dateTxt(p['paid_at']) &&
        noteCtrl.text.trim() == ((p['note'] as String?) ?? '').trim();
    await _act(() async {
      final id = soloAnotacion
          ? (p['id'] as num).toInt()
          : await SupabaseService.editImportPayment(id: (p['id'] as num).toInt(), amount: amount, rate: rate, date: date, note: noteCtrl.text, reason: reasonCtrl.text.trim().isEmpty ? null : reasonCtrl.text.trim());
      if (cur == 'USD' && (copAmount != _n(p['cop_note_amount']) || copRate != _n(p['cop_note_rate']) || !soloAnotacion)) {
        await SupabaseService.setImportPaymentCopNote(id: id, copAmount: copAmount, copRate: copRate);
      }
    }, done: 'Pago corregido');
  }

  /// Detalle de un pago: monto, abonos del mismo concepto y comprobantes (se pueden adjuntar más).
  Future<void> _openPayment(Map<String, dynamic> p) async {
    final all = [for (final x in (_d!['payments'] as List)) Map<String, dynamic>.from(x as Map)];
    final expId = p['expense_id'];
    Map<String, dynamic>? exp;
    for (final e in (_d!['expenses'] as List)) {
      if (expId != null && e['id'] == expId) exp = Map<String, dynamic>.from(e as Map);
    }
    final related = all.where((x) => x['expense_id'] == expId).toList()..sort((a, b) => '${a['id']}'.compareTo('${b['id']}'));
    final changed = await showDialog<bool>(
      context: context,
      builder: (_) => _PaymentDetailDialog(
        payment: p,
        related: related,
        concept: expId == null ? 'Factura del proveedor' : '${p['expense_name']}',
        conceptTotal: exp == null ? _invoiceTotal : _n(exp['amount']),
        conceptCurrency: exp == null ? 'USD' : (exp['currency'] as String),
        paidNative: exp == null ? _invoicePaid : _n(exp['paid_native']),
      ),
    );
    if (changed == true) await _load();
  }

  Future<void> _pay({Map<String, dynamic>? expense}) async {
    final pending = expense == null ? _invoiceTotal - _invoicePaid : _n(expense['amount']) - _n(expense['paid_native']);
    final cur = expense == null ? 'USD' : (expense['currency'] as String);
    if (pending <= 0.004) return _msg('Ya está pagado');
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => _PayDialog(
        importId: widget.importId,
        expense: expense,
        pending: pending,
        pendingCurrency: cur,
        defaultSupplierId: ((_d?['import'] as Map?)?['supplier_id'] as num?)?.toInt(),
        defaultSupplierName: (_d?['import'] as Map?)?['supplier_name'] as String?,
        invoiceCurrency: expense == null ? ((_d?['import'] as Map?)?['invoice_currency'] as String?) : null,
        invoiceRate: expense == null ? (((_d?['import'] as Map?)?['invoice_rate'] as num?)?.toDouble()) : null,
      ),
    );
    if (ok == true) {
      _msg('Pago registrado en Bancos');
      await _load();
    }
  }

  Future<void> _useCredit() async {
    final sources = [for (final s in ((_d!['credit_sources'] as List?) ?? const [])) Map<String, dynamic>.from(s as Map)];
    final pending = _invoiceTotal - _invoicePaid;
    if (sources.isEmpty || pending <= 0.004) return;
    final res = await showEscDialog<({int from, double amount})>(
      context: context,
      builder: (_) => _UseCreditDialog(sources: sources, pending: pending),
    );
    if (res == null) return;
    await _act(() => SupabaseService.applyImportCredit(importId: widget.importId, fromImport: res.from, amount: res.amount), done: 'Saldo a favor aplicado a la factura');
  }

  double get _invoiceTotal => (_d!['items'] as List).fold<double>(0, (s, i) => s + _n(i['quantity']) * _n(i['unit_cost']));
  double get _invoicePaid => (_d!['payments'] as List).where((p) => p['expense_id'] == null && p['voided'] != true).fold<double>(0, (s, p) => s + _n(p['amount_usd']));

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) return Center(child: Text(_error!, style: TextStyle(color: cs.error)));
    final d = _d!;
    final im = Map<String, dynamic>.from(d['import'] as Map);
    final st = im['status'] as String;
    final items = [for (final i in (d['items'] as List)) Map<String, dynamic>.from(i as Map)];
    final exps = [for (final e in (d['expenses'] as List)) Map<String, dynamic>.from(e as Map)];
    final pays = [for (final p in (d['payments'] as List)) Map<String, dynamic>.from(p as Map)];
    final logs = [for (final l in (d['log'] as List)) Map<String, dynamic>.from(l as Map)];
    final units = items.fold<int>(0, (s, i) => s + _n(i['quantity']).toInt());
    final expUsd = exps.fold<double>(0, (s, e) => s + _n(e['usd_value']));
    final expPaid = exps.fold<double>(0, (s, e) => s + _n(e['paid']));
    final extra = units > 0 ? expUsd / units : 0.0;
    final closed = st == 'recibida' || st == 'cancelada';
    final link = trackingLink(im['tracking_carrier'] as String?, im['tracking_number'] as String?, im['tracking_url'] as String?);
    final invTotal = _invoiceTotal, invPaid = _invoicePaid;
    final wide = MediaQuery.of(context).size.width >= 1200;
    final printBtn = IconButton(
      tooltip: 'Imprimir / Exportar',
      icon: const Icon(Icons.print_rounded),
      onPressed: () => ImportExportService.showSheet(
        context,
        title: 'Importación N°${im['id']}',
        filename: 'importacion-${im['id']}',
        pdf: () => ImportExportService.detailPdf(d),
        csv: () => ImportExportService.detailCsv(d),
      ),
    );
    return Stack(children: [
      Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1500),
        child: ListView(padding: const EdgeInsets.all(16), children: [
          Row(children: [
            IconButton(onPressed: widget.onBack, icon: const Icon(Icons.arrow_back_rounded), tooltip: 'Volver'),
            Expanded(child: Text('Importación N°${im['id']} · ${im['supplier_name'] ?? ''}', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800))),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
              decoration: BoxDecoration(color: _statusColor(st).withAlpha(30), borderRadius: BorderRadius.circular(20)),
              child: Text(_statusLabel[st] ?? st, style: TextStyle(color: _statusColor(st), fontWeight: FontWeight.w800, fontSize: 12)),
            ),
            if (!wide) printBtn,
          ]),
          const SizedBox(height: 8),
          _timeline(st, logs, cs),
          const SizedBox(height: 10),
          Wrap(alignment: WrapAlignment.center, spacing: 8, runSpacing: 8, children: [
            if (st == 'prefactura' || st == 'en_transito') FilledButton.icon(onPressed: _busy ? null : () async {
              if (await _confirm('¿Confirmar como factura?', 'Los productos quedan bloqueados. Los gastos todavía se pueden ajustar hasta que llegue.', 'Confirmar')) {
                await _act(() => SupabaseService.setImportStatus(widget.importId, 'facturada'), done: 'Ahora es factura');
              }
            }, icon: const Icon(Icons.receipt_long_rounded, size: 18), label: const Text('Confirmar factura')),
            if (st == 'prefactura' || st == 'facturada') FilledButton.icon(onPressed: _busy ? null : () => _act(() => SupabaseService.setImportStatus(widget.importId, 'en_transito'), done: 'Marcada en tránsito'), icon: const Icon(Icons.directions_boat_rounded, size: 18), label: const Text('Marcar en tránsito')),
            if (st == 'facturada' || st == 'en_transito')
              FilledButton.icon(
                style: FilledButton.styleFrom(backgroundColor: const Color(0xFF2E7D32)),
                onPressed: _busy ? null : () async {
                  if (await _confirm('¿Marcar como recibida?', 'Los $units productos entran al inventario. ${im['reparto'] == 'proporcional' ? 'Los gastos (${fmtMoney(expUsd, 'USD')}) se reparten en proporción al valor de cada producto: todos suman ${(invTotal <= 0 ? 0 : expUsd / (items.fold<double>(0, (s, i) => s + _n(i['quantity']) * _n(i['unit_cost']))) * 100).toStringAsFixed(2)} % a su costo.' : 'Los gastos (${fmtMoney(expUsd, 'USD')}) se reparten entre todas las unidades: cada una suma ${fmtMoney(extra, 'USD')} al costo.'} Esto no se puede deshacer.', 'Recibir e ingresar')) {
                    await _act(() async {
                      await SupabaseService.receiveImport(widget.importId);
                    }, done: 'Recibida: ya está en el inventario');
                  }
                },
                icon: const Icon(Icons.inventory_2_rounded, size: 18),
                label: const Text('Recibida (entra al inventario)'),
              ),
            OutlinedButton.icon(
                onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => ImportCostAnalysisScreen(importId: widget.importId))),
                icon: const Icon(Icons.analytics_outlined, size: 18),
                label: const Text('Cálculo de costos'),
              ),
            if (!closed) OutlinedButton.icon(onPressed: widget.onEdit, icon: const Icon(Icons.edit_outlined, size: 18), label: const Text('Editar')),
            if (!closed)
              OutlinedButton.icon(
                onPressed: _busy ? null : () async {
                  if (await _confirm('¿Cancelar la importación?', 'Debe estar sin pagos. Su cuenta por pagar se elimina.', 'Cancelar importación')) {
                    await _act(() => SupabaseService.setImportStatus(widget.importId, 'cancelada'), done: 'Importación cancelada');
                  }
                },
                icon: Icon(Icons.block_rounded, size: 18, color: cs.error),
                label: Text('Cancelar', style: TextStyle(color: cs.error)),
              ),
          ]),
          _title('Seguimiento'),
          _trackCard(im, link, cs),
          st == 'cancelada'
              ? _title('Factura del proveedor${((im['invoice_number'] as String?) ?? '').isEmpty ? '' : ' · ${im['invoice_number']}'}')
              : _titleWith('Factura del proveedor${((im['invoice_number'] as String?) ?? '').isEmpty ? '' : ' · ${im['invoice_number']}'}', Wrap(spacing: 8, runSpacing: 4, alignment: WrapAlignment.end, children: [
OutlinedButton.icon(onPressed: _busy ? null : () => _pay(), icon: const Icon(Icons.payments_outlined, size: 18), label: const Text('Abonar a la factura')),
if (((d['credit_sources'] as List?) ?? const []).isNotEmpty && invTotal - invPaid > 0.004)
  OutlinedButton.icon(onPressed: _busy ? null : _useCredit, icon: const Icon(Icons.savings_outlined, size: 18), label: const Text('Usar saldo a favor')),
OutlinedButton.icon(
              onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => ImportDocScreen(
                  title: 'Comprobante de carga · Importación N°${im['id']}',
                  filename: 'comprobante-carga-importacion-${im['id']}',
                  pdf: () => ImportExportService.loadReceiptPdf(d),
                  csv: () => ImportExportService.loadReceiptCsv(d),
                ),
              )),
              icon: const Icon(Icons.receipt_long_rounded, size: 18),
              label: const Text('Comprobante de carga'),
            ),
])),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                _sumLine(invPaid, (invTotal - invPaid) < 0 ? 0 : invTotal - invPaid, invTotal),
                const SizedBox(height: 4),
                LinearProgressIndicator(value: invTotal <= 0 ? 0 : (invPaid / invTotal).clamp(0, 1).toDouble(), minHeight: 6, borderRadius: BorderRadius.circular(4)),
                if (invPaid > invTotal + 0.004)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      const Icon(Icons.account_balance_wallet_outlined, size: 18, color: Color(0xFF2E7D32)),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Pagaste ${fmtMoney(invPaid - invTotal, 'USD')} de más. Saldo a favor disponible con ${im['supplier_name'] ?? 'este proveedor'}: ${fmtMoney(_n(d['credit_available']), 'USD')}'
                          '${(invPaid - invTotal - _n(d['credit_available'])) > 0.004 ? ' (ya usaste ${fmtMoney(invPaid - invTotal - _n(d['credit_available']), 'USD')} en otra factura)' : ''}. Lo puedes usar en otra factura del mismo proveedor.',
                          style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: Color(0xFF2E7D32)),
                        ),
                      ),
                    ]),
                  ),
                const SizedBox(height: 8),
                InkWell(
                  onTap: () => setState(() => _itemsOpen = !_itemsOpen),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(children: [
                      Icon(_itemsOpen ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: 20, color: cs.primary),
                      const SizedBox(width: 4),
                      Text(_itemsOpen ? 'Ocultar detalle de productos' : 'Ver detalle de productos (${items.length})', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: cs.primary)),
                    ]),
                  ),
                ),
                if (_itemsOpen) ...[
                  _itemsTable(items, cs),
                  Padding(padding: const EdgeInsets.only(top: 4), child: Text('Costos por caja. * Sin factura anterior: se toma el costo actual de la línea como costo anterior. Nuevo costo = costo + gastos repartidos: es el costo con que entra al inventario al recibir la importación.', style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant))),
                ],
              ]),
            ),
          ),
          _titleWith('Gastos de la importación', OutlinedButton.icon(
            onPressed: exps.isEmpty
                ? () => _msg('Todavía no hay gastos cargados')
                : () => Navigator.of(context).push(MaterialPageRoute(
                      builder: (_) => ImportDocScreen(
                        title: 'Comprobante de gastos · Importación N°${im['id']}',
                        filename: 'comprobante-gastos-importacion-${im['id']}',
                        pdf: () => ImportExportService.expensesReceiptPdf(d),
                        csv: () => ImportExportService.expensesReceiptCsv(d),
                      ),
                    )),
            icon: const Icon(Icons.account_balance_wallet_outlined, size: 18),
            label: const Text('Comprobante de gastos'),
          )),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                if (exps.isEmpty)
                  Text('Sin gastos registrados.', style: TextStyle(color: cs.onSurfaceVariant))
                else ...[
                  _sumLine(expPaid, (expUsd - expPaid) < 0 ? 0 : expUsd - expPaid, expUsd),
                  const SizedBox(height: 4),
                  LinearProgressIndicator(value: expUsd <= 0 ? 0 : (expPaid / expUsd).clamp(0, 1).toDouble(), minHeight: 6, borderRadius: BorderRadius.circular(4)),
                  const SizedBox(height: 8),
                  for (final e in exps) _expenseLine(e, st, cs),
                ],
              ]),
            ),
          ),
          if (st == 'recibida')
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(im['reparto'] == 'proporcional' ? 'Recibida el ${_dateTxt(im['received_at'])}: los gastos se repartieron en proporción al valor de cada producto (en promedio ${fmtMoney(_n(im['extra_per_unit']), 'USD')} por unidad).' : 'Recibida el ${_dateTxt(im['received_at'])}: cada unidad sumó ${fmtMoney(_n(im['extra_per_unit']), 'USD')} al costo.', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant, fontWeight: FontWeight.w600)),
            )
          else if (units > 0)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(im['reparto'] == 'proporcional' ? 'Al recibir, los gastos se repartirán en proporción al valor de cada producto (en promedio ${fmtMoney(extra, 'USD')} por unidad).' : 'Al recibir, cada unidad sumará ${fmtMoney(extra, 'USD')} al costo (gastos ÷ $units unidades).', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
            ),
          _titleWith('Pagos', OutlinedButton.icon(
            onPressed: pays.isEmpty
                ? () => _msg('Todavía no hay pagos en esta importación')
                : () => Navigator.of(context).push(MaterialPageRoute(
                      builder: (_) => ImportDocScreen(
                        title: 'Comprobante de pagos · Importación N°${im['id']}',
                        filename: 'comprobante-pagos-importacion-${im['id']}',
                        pdf: () => ImportExportService.paymentsReceiptPdf(d),
                        csv: () => ImportExportService.paymentsReceiptCsv(d),
                      ),
                    )),
            icon: const Icon(Icons.price_check_rounded, size: 18),
            label: const Text('Comprobante de pagos'),
          )),
          if (pays.isEmpty) Text('Todavía no hay pagos.', style: TextStyle(color: cs.onSurfaceVariant)),
          for (final p in pays) _paymentTile(p, st, cs),
          if (logs.isNotEmpty) ...[
            _title('Historial'),
            for (final l in logs.reversed) _logTile(l, cs),
          ],
        ]),
      ),
      ),
      if (wide) Positioned(top: 8, right: 12, child: printBtn),
    ]);
  }

  /// Abonado, falta y total, alineados a la derecha.
  Widget _sumLine(double paid, double pending, double total) {
    const green = Color(0xFF16A34A), amber = Color(0xFFB45309);
    TextSpan seg(String l, double v, {Color? color}) => TextSpan(children: [
          TextSpan(text: '$l ', style: const TextStyle(fontWeight: FontWeight.w500)),
          TextSpan(text: fmtMoney(v, 'USD'), style: TextStyle(fontWeight: FontWeight.w800, color: color)),
        ]);
    return Align(
      alignment: Alignment.centerRight,
      child: Text.rich(
        TextSpan(style: const TextStyle(fontSize: 14), children: [
          seg('Abonado', paid, color: paid > 0.004 ? green : null),
          const TextSpan(text: '   ·   '),
          seg('Falta', pending, color: pending <= 0.004 ? green : amber),
          const TextSpan(text: '   ·   '),
          seg('Total', total),
        ]),
        textAlign: TextAlign.right,
      ),
    );
  }

  Widget _titleWith(String t, Widget action) => Padding(
        padding: const EdgeInsets.only(top: 12, bottom: 6),
        child: Row(children: [
          Expanded(child: Text(t, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800))),
          action,
        ]),
      );

  Widget _title(String t) => Padding(padding: const EdgeInsets.only(top: 18, bottom: 6), child: Text(t, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800)));

  static String _dateTxt(dynamic v) {
    final d = DateTime.tryParse('$v')?.toLocal();
    if (d == null) return '';
    return '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}';
  }

  Widget _timeline(String st, List<Map<String, dynamic>> logs, ColorScheme cs) {
    // "En tránsito" y "Facturada" son intercambiables (se puede marcar en tránsito antes o después
    // de confirmar la factura), así que ya no alcanza con "todo paso hasta la posición actual está
    // listo": cada paso se marca visto solo si de verdad aparece en su historial.
    const steps = ['prefactura', 'en_transito', 'facturada', 'recibida'];
    final at = <String, String>{};
    for (final l in logs) {
      if (l['kind'] == 'status') at[(l['detail'] as Map)['status'] as String] = _dateTxt(l['created_at']);
    }
    final visited = at.keys.toSet()..add(st);
    return Row(children: [
      for (var k = 0; k < steps.length; k++) ...[
        Expanded(
          child: Column(children: [
            Icon(visited.contains(steps[k]) ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded, size: 22, color: visited.contains(steps[k]) && st != 'cancelada' ? _statusColor(steps[k]) : cs.outline),
            const SizedBox(height: 2),
            Text(_statusLabel[steps[k]]!, textAlign: TextAlign.center, style: TextStyle(fontSize: 11.5, fontWeight: steps[k] == st ? FontWeight.w800 : FontWeight.w500)),
            Text(at[steps[k]] ?? '', style: TextStyle(fontSize: 10.5, color: cs.onSurfaceVariant)),
          ]),
        ),
      ],
    ]);
  }

  /// Un gasto: arriba su nombre y el estado en color (rojo por pagar, amarillo pago parcial, verde pagado);
  /// abajo, en tres columnas, Total, Pagado y Falta, para que las cifras no se monten.
  Widget _expenseLine(Map<String, dynamic> e, String st, ColorScheme cs) {
    final cur = e['currency'] as String;
    final amount = _n(e['amount']), paidNative = _n(e['paid_native']);
    final pending = (amount - paidNative) < 0 ? 0.0 : amount - paidNative;
    final isPaid = pending <= 0.004;
    final isPartial = !isPaid && paidNative > 0.004;
    const red = Color(0xFFD32F2F), amber = Color(0xFFB45309), green = Color(0xFF16A34A);
    final stateColor = isPaid ? green : (isPartial ? amber : red);
    final usdNote = cur == 'USD' ? null : '≈ ${fmtMoney(_n(e['usd_value']), 'USD')}';

    Widget cellBody(String label, String value, {String? sub, Color? color, CrossAxisAlignment align = CrossAxisAlignment.start}) => Column(crossAxisAlignment: align, mainAxisSize: MainAxisSize.min, children: [
          Text(label, style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant, fontWeight: FontWeight.w600)),
          FittedBox(fit: BoxFit.scaleDown, alignment: align == CrossAxisAlignment.end ? Alignment.centerRight : Alignment.centerLeft, child: Text(value, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: color))),
          if (sub != null) Text(sub, style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
        ]);
    Widget cell(String label, String value, {String? sub, Color? color}) => Expanded(child: cellBody(label, value, sub: sub, color: color));

    final Widget stateWidget = st == 'cancelada'
        ? const SizedBox.shrink()
        : isPaid
            ? Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(color: green.withAlpha(28), borderRadius: BorderRadius.circular(20)),
                child: const Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.check_circle_rounded, size: 15, color: green),
                  SizedBox(width: 4),
                  Text('Pagado', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: green)),
                ]),
              )
            : TextButton(
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  foregroundColor: stateColor,
                  backgroundColor: (isPartial ? const Color(0xFFF59E0B) : red).withAlpha(isPartial ? 40 : 24),
                ),
                onPressed: _busy ? null : () => _pay(expense: e),
                child: Text(isPartial ? 'Pagar resto' : 'Pagar', style: const TextStyle(fontWeight: FontWeight.w800)),
              );

    final name = '${e['type_name']}${((e['payee'] as String?) ?? '').isEmpty ? '' : ' · ${e['payee']}'}';
    final boxDeco = BoxDecoration(
      color: stateColor.withAlpha(isPaid ? 10 : 14),
      borderRadius: BorderRadius.circular(12),
      border: Border(left: BorderSide(color: isPartial ? const Color(0xFFF59E0B) : stateColor, width: 4)),
    );
    final paidColor = isPaid ? green : (isPartial ? amber : null);
    final restColor = isPaid ? green : stateColor;
    return LayoutBuilder(builder: (context, c) {
      // ancho: todo en una sola línea y las columnas alineadas entre gastos; celular: nombre arriba y cifras debajo
      if (c.maxWidth >= 640) {
        return Container(
          margin: const EdgeInsets.symmetric(vertical: 4),
          padding: const EdgeInsets.fromLTRB(12, 8, 10, 8),
          decoration: boxDeco,
          child: Row(children: [
            Expanded(child: Text(name, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700))),
            SizedBox(width: 130, child: cellBody('Abonado', fmtMoney(paidNative, cur), color: paidColor, align: CrossAxisAlignment.end)),
            SizedBox(width: 130, child: cellBody('Falta', fmtMoney(pending, cur), color: restColor, align: CrossAxisAlignment.end)),
            SizedBox(width: 160, child: cellBody('Total', fmtMoney(amount, cur), sub: usdNote, align: CrossAxisAlignment.end)),
            SizedBox(width: 128, child: Align(alignment: Alignment.centerRight, child: stateWidget)),
          ]),
        );
      }
      return Container(
        margin: const EdgeInsets.symmetric(vertical: 4),
        padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
        decoration: boxDeco,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700))),
            stateWidget,
          ]),
          const SizedBox(height: 4),
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            cell('Abonado', fmtMoney(paidNative, cur), color: paidColor),
            cell('Falta', fmtMoney(pending, cur), color: restColor),
            cell('Total', fmtMoney(amount, cur), sub: usdNote),
          ]),
        ]),
      );
    });
  }

  Widget _paymentTile(Map<String, dynamic> p, String st, ColorScheme cs) {
    final voided = p['voided'] == true;
    final cur = p['currency'] as String;
    final style = TextStyle(decoration: voided ? TextDecoration.lineThrough : null, color: voided ? cs.onSurfaceVariant : null);
    final nRec = ((p['receipts'] as List?) ?? const []).length;
    return Card(
      margin: const EdgeInsets.only(bottom: 6),
      child: ListTile(
        dense: true,
        onTap: () => _openPayment(p),
        title: Text(p['expense_id'] == null ? 'Abono a la factura' : 'Pago de ${p['expense_name']}', style: style.copyWith(fontWeight: FontWeight.w700)),
        subtitle: Text(
          '${_dateTxt(p['paid_at'])} · ${p['label'] ?? ''}${((p['note'] as String?) ?? '').isEmpty ? '' : ' · ${p['note']}'}${voided ? ' · ANULADO' : ''}${nRec > 0 ? '  ·  📎 $nRec' : ''}',
          style: style.copyWith(fontSize: 12),
        ),
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.end, children: [
            Text('-${fmtMoney(_n(p['amount']), cur)}', style: style.copyWith(fontWeight: FontWeight.w800, fontSize: 13)),
            if (cur != 'USD') Text('≈ ${fmtMoney(_n(p['amount_usd']), 'USD')}', style: style.copyWith(fontSize: 11.5)),
            if (cur == 'USD' && p['cop_note_amount'] != null)
              Text('≈ ${fmtMoney(_n(p['cop_note_amount']), 'COP')}${p['cop_note_rate'] != null ? ' a ${formatNumberForInput(_n(p['cop_note_rate']).toDouble())}' : ''}', style: style.copyWith(fontSize: 11.5)),
          ]),
          if (!voided && p['credit_from'] == null)
            IconButton(
              tooltip: 'Editar pago',
              icon: Icon(Icons.edit_outlined, size: 19, color: cs.primary),
              onPressed: _busy ? null : () => _editPayment(p),
            ),
          if (!voided)
            IconButton(
              tooltip: 'Anular pago',
              icon: Icon(Icons.undo_rounded, size: 19, color: cs.error),
              onPressed: _busy ? null : () async {
                final fromCaja = p['petty_cash_id'] != null;
                final reason = await _askReason(
                  '¿Anular este pago?',
                  fromCaja
                      ? 'El dinero vuelve a la caja como un ingreso «Reverso de pago» (el retiro original queda en el historial).'
                      : 'Se quita el retiro de Bancos y el saldo de la cuenta vuelve a como estaba.',
                  'Anular pago',
                );
                if (reason != null) {
                  await _act(() => SupabaseService.voidImportPayment((p['id'] as num).toInt(), reason: reason.isEmpty ? null : reason), done: 'Pago anulado');
                }
              },
            ),
        ]),
      ),
    );
  }

  Widget _logTile(Map<String, dynamic> l, ColorScheme cs) {
    final detail = Map<String, dynamic>.from(l['detail'] as Map? ?? const {});
    String text;
    if (l['kind'] == 'status') {
      text = 'Estatus: ${_statusLabel[detail['status']] ?? detail['status']}${((detail['note'] as String?) ?? '').isEmpty ? '' : ' · ${detail['note']}'}';
    } else if (l['kind'] == 'payment_edit') {
      final cur = '${detail['currency'] ?? 'USD'}';
      final parts = <String>[];
      if ((_n(detail['old_amount']) - _n(detail['new_amount'])).abs() > 0.004) parts.add('monto ${fmtMoney(_n(detail['old_amount']), cur)} → ${fmtMoney(_n(detail['new_amount']), cur)}');
      if ((_n(detail['old_rate']) - _n(detail['new_rate'])).abs() > 0.0001) parts.add('tasa ${_n(detail['old_rate'])} → ${_n(detail['new_rate'])}');
      if (_dateTxt(detail['old_date']) != _dateTxt(detail['new_date'])) parts.add('fecha ${_dateTxt(detail['old_date'])} → ${_dateTxt(detail['new_date'])}');
      if ('${detail['old_note'] ?? ''}' != '${detail['new_note'] ?? ''}') parts.add('nota');
      text = 'Pago corregido: ${detail['what']}${parts.isEmpty ? '' : ' (${parts.join(' · ')})'}${((detail['reason'] as String?) ?? '').isEmpty ? '' : ' · Motivo: ${detail['reason']}'}';
    } else if (l['kind'] == 'payment_void') {
      text = 'Pago anulado: ${detail['what']} ${fmtMoney(_n(detail['amount']), '${detail['currency'] ?? 'USD'}')}${((detail['reason'] as String?) ?? '').isEmpty ? '' : ' · Motivo: ${detail['reason']}'}';
    } else if (l['kind'] == 'analysis') {
      text = detail['restored_from'] != null ? 'Cálculo de costos: se restauró una versión anterior' : 'Cálculo de costos guardado';
    } else if (l['kind'] == 'cop_rate') {
      text = 'Tasa COP: ${detail['old'] ?? '—'} → ${detail['new']}';
    } else if (l['kind'] == 'reparto') {
      text = 'Reparto de gastos: ${detail['reparto'] == 'proporcional' ? 'proporcional al valor' : 'igual por unidad'}';
    } else {
      final parts = <String>[];
      if ((_n(detail['old_total']) - _n(detail['new_total'])).abs() > 0.004) parts.add('Factura ${fmtMoney(_n(detail['old_total']), 'USD')} → ${fmtMoney(_n(detail['new_total']), 'USD')}');
      if ((_n(detail['old_expenses']) - _n(detail['new_expenses'])).abs() > 0.004) parts.add('Gastos ${fmtMoney(_n(detail['old_expenses']), 'USD')} → ${fmtMoney(_n(detail['new_expenses']), 'USD')}');
      text = 'Cambio: ${parts.join(' · ')}';
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Text('${_dateTxt(l['created_at'])}  ·  $text  ·  ${l['by_name'] ?? ''}', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
    );
  }
}

// ───────────────────────── pago desde Bancos ─────────────────────────

class _PayDialog extends StatefulWidget {
  final int importId;
  final Map<String, dynamic>? expense;
  final double pending;
  final String pendingCurrency;
  /// Proveedor de la factura: si el gasto no tiene a quién se paga, se ofrece su saldo a favor (p. ej. el flete que cobra el mismo proveedor).
  final int? defaultSupplierId;
  final String? defaultSupplierName;
  /// Si la factura del proveedor (no un gasto) realmente está en pesos aunque se esté abonando en dólares,
  /// para poder anotar a qué tasa se pagó y que el saldo en pesos de Cuentas por pagar quede correcto.
  final String? invoiceCurrency;
  final double? invoiceRate;
  const _PayDialog({required this.importId, required this.expense, required this.pending, required this.pendingCurrency, this.defaultSupplierId, this.defaultSupplierName, this.invoiceCurrency, this.invoiceRate});

  @override
  State<_PayDialog> createState() => _PayDialogState();
}

class _PayDialogState extends State<_PayDialog> {
  List<_Acc> _accs = const [];
  _Acc? _acc;
  bool _loading = true;
  bool _saving = false;
  final _amount = TextEditingController();
  final _rate = TextEditingController();
  final _note = TextEditingController();
  DateTime _date = DateTime.now();
  final List<({Uint8List bytes, String ext, String name})> _files = [];

  Future<void> _pickFiles() async {
    final r = await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: const ['pdf', 'jpg', 'jpeg', 'png', 'webp'], withData: true, allowMultiple: true);
    if (r == null) return;
    setState(() {
      for (final f in r.files) {
        if (f.bytes != null) _files.add((bytes: f.bytes!, ext: (f.extension ?? '').toLowerCase(), name: f.name));
      }
    });
  }

  Future<void> _takePhoto() async {
    final x = await pickImageSafe(source: ImageSource.camera, imageQuality: 85, maxWidth: 2000);
    if (x == null) return;
    final ext = x.name.contains('.') ? x.name.split('.').last : 'jpg';
    final bytes = await x.readAsBytes();
    setState(() => _files.add((bytes: bytes, ext: ext, name: 'Foto del comprobante')));
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _amount.dispose();
    _rate.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final r = await Future.wait([SupabaseService.getPaymentSetup(), SupabaseService.getCambioAvailable()]);
      final setup = r[0] as PaymentSetup;
      final av = r[1] as List<({String kind, int? accountId, String currency, double available})>;
      final accs = <_Acc>[
        for (final m in setup.methods)
          // desactivar un método o cuenta solo lo oculta a vendedores y clientes: aquí se ve toda cuenta que tenga saldo
          if (m.base != 'efectivo')
            for (final a in m.accounts)
              for (final cur in m.currencies)
                if ((m.active && a.active) || a.keepRegistrable || (av.where((x) => x.kind == 'bank' && x.accountId == a.id && x.currency == cur).firstOrNull?.available ?? 0) > 0.004)
                  _Acc(a.id, cur, '${m.label} · ${a.label}', av.where((x) => x.kind == 'bank' && x.accountId == a.id && x.currency == cur).firstOrNull?.available ?? 0),
        // el efectivo sale de caja chica (id -1)
        for (final cur in const ['USD', 'COP']) _Acc(-1, cur, 'Caja chica (efectivo)', av.where((x) => x.kind == 'caja' && x.currency == cur).firstOrNull?.available ?? 0),
      ];
      // saldo a favor del proveedor al que se le paga este gasto (id -2): no sale dinero de Bancos ni de caja chica
      final supId = (widget.expense?['payee_supplier_id'] as num?)?.toInt() ?? (widget.expense == null ? null : widget.defaultSupplierId);
      if (supId != null && widget.pendingCurrency == 'USD') {
        try {
          final credit = await SupabaseService.getSupplierCreditAvailable(supId);
          if (credit > 0.005) accs.insert(0, _Acc(-2, 'USD', 'Saldo a favor de ${(widget.expense?['payee'] as String?) ?? widget.defaultSupplierName ?? 'proveedor'}', credit));
        } catch (_) {}
      }
      if (mounted) setState(() {
        _accs = accs;
        // si el gasto trae anotada la cuenta desde la que se iba a pagar, se propone esa
        final want = (widget.expense?['pay_account_id'] as num?)?.toInt();
        if (want != null && _acc == null) _acc = accs.where((a) => a.id == want && a.currency == widget.pendingCurrency).firstOrNull;
        _loading = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() => _loading = false);
        _msg(_err(e));
      }
    }
  }

  void _msg(String t) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t)));
  }

  /// Cuánto de lo que se debe cubre este pago (en la moneda de lo pendiente); null si falta algún dato (cuenta, monto o tasa).
  double? get _credit {
    final a = parseFormattedNumber(_amount.text);
    if (a == null || _acc == null) return null;
    final cur = _acc!.currency;
    final r = parseFormattedNumber(_rate.text) ?? 0;
    final usd = cur == 'USD' ? a : (r > 0 ? a / r : null);
    if (usd == null) return null;
    final ec = widget.pendingCurrency;
    if (widget.expense == null || ec == 'USD') return cur == ec ? a : usd;
    if (cur == ec) return a;
    // desde una cuenta en dólares (Zelle) se puede indicar la tasa de este pago; si no, la del gasto
    final er = (cur == 'USD' && r > 0) ? r : ((widget.expense!['rate'] as num?)?.toDouble() ?? 0);
    if (er <= 0) return null;
    final eq = usd * er;
    // redondeo: el dólar tiene centavos, así que una diferencia menor a un centavo se toma como pagado exacto
    return (eq - widget.pending).abs() <= er * 0.01 ? widget.pending : eq;
  }

  /// Lo que cubre el pago para mostrar cuánto quedará por pagar; mientras no se elija la cuenta se toma el monto tal cual.
  double? get _preview {
    final c = _credit;
    if (c != null) return c;
    if (_acc == null) return parseFormattedNumber(_amount.text);
    return null;
  }

  /// Abonar a la factura (no a un gasto) sí puede pasar de lo que se debe: el excedente queda como saldo a
  /// favor con el proveedor (se puede usar luego en otra importación suya). Un gasto no tiene ese concepto.
  String? get _overError {
    if (widget.expense == null) return null;
    final c = _credit;
    if (c == null || c <= widget.pending + 0.01) return null;
    final r = parseFormattedNumber(_rate.text) ?? 0;
    if (_usdToExpense && _acc?.currency == 'USD' && r > 0) {
      return 'Con la tasa ${formatNumberForInput(r)} solo faltan \$${NumberFormat('#,##0.00', 'es').format(widget.pending / r)} (${fmtMoney(widget.pending, widget.pendingCurrency)}): el pago pasa de lo que se debe';
    }
    return 'Solo faltan ${fmtMoney(widget.pending, widget.pendingCurrency)}: el pago pasa de lo que se debe';
  }

  /// Si el abono a la factura pasa de lo que se debe, el excedente queda como saldo a favor con el proveedor.
  String? get _overInfo {
    if (widget.expense != null) return null;
    final c = _credit;
    if (c == null || c <= widget.pending + 0.01) return null;
    final excedente = c - widget.pending;
    return 'El excedente (\$${NumberFormat('#,##0.00', 'es').format(excedente)}) queda como saldo a favor con este proveedor.';
  }

  /// El monto no puede pasar de lo que hay disponible en la cuenta elegida.
  String? get _fundsError {
    final a = parseFormattedNumber(_amount.text);
    if (_acc == null || a == null || a <= 0 || a <= _acc!.available + 0.005) return null;
    return _acc!.available <= 0.004
        ? 'Esa cuenta no tiene saldo disponible'
        : 'Solo hay ${fmtMoney(_acc!.available, _acc!.currency)} disponibles en esa cuenta';
  }

  /// Gasto en pesos/bolívares que se paga desde una cuenta en dólares: ahí se indica la tasa del pago.
  bool get _usdToExpense => widget.expense != null && widget.pendingCurrency != 'USD';

  /// Factura del proveedor (no un gasto) que en realidad está en pesos, pagada en dólares: se puede anotar a
  /// qué tasa, para que el saldo en pesos de Cuentas por pagar quede correcto (si no se escribe, no pasa nada).
  bool get _copInvoiceUsd => widget.expense == null && widget.invoiceCurrency == 'COP' && _acc != null && _acc!.currency == 'USD';

  Future<void> _save() async {
    final a = parseFormattedNumber(_amount.text);
    if (_acc == null) return _msg('Elige de dónde sale el pago: Bancos o caja chica');
    if (_overError != null) return _msg(_overError!);
    if (a == null || a <= 0) return _msg('Escribe el monto');
    final r = parseFormattedNumber(_rate.text);
    final needRate = _acc!.currency != 'USD' || (_usdToExpense && _acc!.id != -2);
    if (needRate && (r == null || r <= 0)) return _msg('Escribe la tasa de cambio');
    if (a > _acc!.available + 0.005) return _msg('Solo hay ${fmtMoney(_acc!.available, _acc!.currency)} disponibles en esa cuenta');
    setState(() => _saving = true);
    try {
      if (_acc!.id == -2) {
        await SupabaseService.payImportExpenseWithCredit(importId: widget.importId, expenseId: (widget.expense!['id'] as num).toInt(), amount: a, date: _date, note: _note.text.trim().isEmpty ? null : _note.text.trim());
        if (mounted) Navigator.pop(context, true);
        return;
      }
      final pid = await SupabaseService.payImport(
        importId: widget.importId,
        expenseId: (widget.expense?['id'] as num?)?.toInt(),
        accountId: _acc!.id < 0 ? null : _acc!.id,
        currency: _acc!.currency,
        amount: a,
        rate: (_acc!.currency == 'USD' && !_usdToExpense && !(_copInvoiceUsd && r != null && r > 0)) ? null : r,
        date: _date,
        note: _note.text.trim().isEmpty ? null : _note.text.trim(),
      );
      // comprobantes: el pago ya quedó registrado; si alguno no sube, se puede adjuntar después desde el detalle del pago
      if (pid != null && _files.isNotEmpty) {
        final urls = <String>[];
        for (final f in _files) {
          final u = await SupabaseService.uploadReceiptFile(f.bytes, f.ext);
          if (u != null) urls.add(u);
        }
        if (urls.isNotEmpty) await SupabaseService.setImportPaymentReceipts(pid, urls);
        if (urls.length < _files.length) _msg('Pago registrado, pero ${_files.length - urls.length} comprobante(s) no se pudieron subir: adjúntalos desde el detalle del pago.');
      }
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      _msg(_err(e));
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final title = widget.expense == null ? 'Abonar a la factura' : 'Pagar ${widget.expense!['type_name']}';
    return AlertDialog(
      title: Text(title),
      content: SizedBox(
        width: 440,
        child: _loading
            ? const SizedBox(height: 80, child: Center(child: CircularProgressIndicator()))
            : SingleChildScrollView(
                child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Falta por pagar: ${fmtMoney(widget.pending, widget.pendingCurrency)}', style: const TextStyle(fontWeight: FontWeight.w800)),
                  Builder(builder: (_) {
                    final pv = _preview;
                    if (pv == null || pv <= 0 || _overError != null) return const SizedBox.shrink();
                    final rest = (widget.pending - pv) < 0 ? 0.0 : widget.pending - pv;
                    final done = rest <= 0.004;
                    final color = done ? const Color(0xFF16A34A) : const Color(0xFFB45309);
                    return Container(
                      margin: const EdgeInsets.only(top: 6),
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                      decoration: BoxDecoration(color: color.withAlpha(26), borderRadius: BorderRadius.circular(10)),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        Icon(done ? Icons.check_circle_rounded : Icons.timelapse_rounded, size: 17, color: color),
                        const SizedBox(width: 6),
                        Text(done ? 'Con este pago queda pagado' : 'Con este pago quedará por pagar: ${fmtMoney(rest, widget.pendingCurrency)}', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13, color: color)),
                      ]),
                    );
                  }),
                  const SizedBox(height: 4),
                  Text(_acc?.id == -2 ? 'Se paga con el saldo a favor del proveedor: no sale dinero de Bancos ni de caja chica. El saldo a favor baja por este monto.' : 'El pago sale de una cuenta de Bancos y queda como retiro enlazado a esta importación.', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<_Acc>(
                    initialValue: _acc,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Sale de', isDense: true, border: OutlineInputBorder()),
                    items: [
                      for (final a in _accs)
                        DropdownMenuItem(
                          value: a,
                          // cada cuenta con su saldo disponible, en rojo si está en cero
                          child: Row(children: [
                            Expanded(child: Text('${a.label}  (${a.currency == 'VES' ? 'Bs' : a.currency})', overflow: TextOverflow.ellipsis)),
                            const SizedBox(width: 10),
                            Text(fmtMoney(a.available, a.currency), style: TextStyle(fontWeight: FontWeight.w800, color: a.available <= 0.004 ? cs.error : cs.primary)),
                          ]),
                        ),
                    ],
                    onChanged: (v) => setState(() {
                      _acc = v;
                      final er = (widget.expense?['rate'] as num?)?.toDouble() ?? 0;
                      if (v != null && v.currency == 'USD' && _usdToExpense && er > 0 && _rate.text.trim().isEmpty) _rate.text = formatNumberForInput(er);
                      if (v != null && v.currency == 'USD' && widget.expense == null && widget.invoiceCurrency == 'COP' && (widget.invoiceRate ?? 0) > 0 && _rate.text.trim().isEmpty) {
                        _rate.text = formatNumberForInput(widget.invoiceRate!);
                      }
                    }),
                  ),
                  if (_acc != null) Padding(padding: const EdgeInsets.only(top: 6, left: 2), child: Text('Disponible: ${fmtMoney(_acc!.available, _acc!.currency)}', style: TextStyle(fontSize: 12.5, color: _acc!.available <= 0.004 ? cs.error : cs.onSurfaceVariant, fontWeight: FontWeight.w600))),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _amount,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')), ThousandsInputFormatter()],
                    decoration: InputDecoration(labelText: 'Monto', isDense: true, border: const OutlineInputBorder(), suffixText: _acc == null ? null : (_acc!.currency == 'VES' ? 'Bs' : _acc!.currency)),
                    onChanged: (_) => setState(() {}),
                  ),
                  if (_fundsError != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 6, left: 2),
                      child: Text(_fundsError!, style: TextStyle(fontSize: 12.5, color: cs.error, fontWeight: FontWeight.w700)),
                    ),
                  if (_overError != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 6, left: 2),
                      child: Text(_overError!, style: TextStyle(fontSize: 12.5, color: cs.error, fontWeight: FontWeight.w700)),
                    ),
                  if (_overInfo != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 6, left: 2),
                      child: Text(_overInfo!, style: const TextStyle(fontSize: 12.5, color: Color(0xFF16A34A), fontWeight: FontWeight.w700)),
                    ),
                  if (_acc != null && _acc!.currency == widget.pendingCurrency)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton(
                        style: TextButton.styleFrom(visualDensity: VisualDensity.compact, padding: const EdgeInsets.symmetric(horizontal: 4)),
                        onPressed: () => setState(() => _amount.text = formatNumberForInput(widget.pending < _acc!.available ? widget.pending : _acc!.available)),
                        child: Text('Pagar lo que falta (${fmtMoney(widget.pending, widget.pendingCurrency)})'),
                      ),
                    ),
                  if (_acc != null && (_acc!.currency != 'USD' || (_usdToExpense && _acc!.id != -2) || _copInvoiceUsd)) ...[
                    const SizedBox(height: 10),
                    TextField(
                      controller: _rate,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')), ThousandsInputFormatter()],
                      decoration: InputDecoration(
                        labelText: (_acc!.currency == 'VES' || (_acc!.currency == 'USD' && widget.pendingCurrency == 'VES')) ? 'Tasa (Bs por \$1)' : 'Tasa (pesos por \$1)',
                        helperText: _copInvoiceUsd ? 'Opcional: a qué tasa pagaste, para que el saldo en pesos de la factura quede correcto' : null,
                        helperMaxLines: 2,
                        isDense: true,
                        border: const OutlineInputBorder(),
                      ),
                      onChanged: (_) => setState(() {}),
                    ),
                    if (_acc!.currency == 'USD' && _usdToExpense && _acc!.id != -2)
                      Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton(
                          style: TextButton.styleFrom(visualDensity: VisualDensity.compact, padding: const EdgeInsets.symmetric(horizontal: 4)),
                          onPressed: () {
                            final r = parseFormattedNumber(_rate.text) ?? 0;
                            if (r <= 0) return _msg('Escribe primero la tasa');
                            final usd = widget.pending / r;
                            setState(() => _amount.text = NumberFormat('#,##0.00', 'es').format(((usd < _acc!.available ? usd : _acc!.available) * 100).round() / 100));
                          },
                          child: Text((parseFormattedNumber(_rate.text) ?? 0) > 0 ? 'Pagar lo que falta: \$${NumberFormat('#,##0.00', 'es').format(widget.pending / parseFormattedNumber(_rate.text)!)} (${fmtMoney(widget.pending, widget.pendingCurrency)})' : 'Pagar lo que falta (escribe la tasa)'),
                        ),
                      ),
                  ],
                  const SizedBox(height: 10),
                  Row(children: [
                    OutlinedButton.icon(
                      onPressed: () async {
                        final d = await showDatePicker(context: context, initialDate: _date, firstDate: DateTime(2020), lastDate: DateTime.now());
                        if (d != null) setState(() => _date = d);
                      },
                      icon: const Icon(Icons.calendar_today_rounded, size: 15),
                      label: Text('${_date.day.toString().padLeft(2, '0')}/${_date.month.toString().padLeft(2, '0')}/${_date.year}'),
                    ),
                    const SizedBox(width: 10),
                    Expanded(child: TextField(controller: _note, decoration: const InputDecoration(labelText: 'Nota (opcional)', isDense: true, border: OutlineInputBorder()))),
                  ]),
                  const SizedBox(height: 12),
                  Text('Comprobante del pago (opcional)', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: cs.onSurfaceVariant)),
                  const SizedBox(height: 6),
                  Wrap(spacing: 8, runSpacing: 6, children: [
                    OutlinedButton.icon(onPressed: _saving ? null : _pickFiles, icon: const Icon(Icons.attach_file_rounded, size: 17), label: const Text('Adjuntar')),
                    OutlinedButton.icon(onPressed: _saving ? null : _takePhoto, icon: const Icon(Icons.photo_camera_outlined, size: 17), label: const Text('Tomar foto')),
                  ]),
                  for (var i = 0; i < _files.length; i++)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Row(children: [
                        const Icon(Icons.check_circle_outline_rounded, size: 16, color: Color(0xFF16A34A)),
                        const SizedBox(width: 6),
                        Expanded(child: Text(_files[i].name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12.5))),
                        InkWell(onTap: _saving ? null : () => setState(() => _files.removeAt(i)), child: const Padding(padding: EdgeInsets.all(4), child: Icon(Icons.close_rounded, size: 16))),
                      ]),
                    ),
                ]),
              ),
      ),
      actions: [
        TextButton(onPressed: _saving ? null : () => Navigator.pop(context, false), child: const Text('Cancelar')),
        FilledButton(onPressed: _saving || _loading || _overError != null || _fundsError != null ? null : _save, child: const Text('Registrar pago')),
      ],
    );
  }
}


/// Todo el detalle de un pago de importación: monto, lo que se debe del concepto, los abonos y los comprobantes.
class _PaymentDetailDialog extends StatefulWidget {
  final Map<String, dynamic> payment;
  final List<Map<String, dynamic>> related; // pagos del mismo concepto (factura o gasto), del más viejo al más nuevo
  final String concept;
  final double conceptTotal;
  final String conceptCurrency;
  final double paidNative;
  const _PaymentDetailDialog({required this.payment, required this.related, required this.concept, required this.conceptTotal, required this.conceptCurrency, required this.paidNative});

  @override
  State<_PaymentDetailDialog> createState() => _PaymentDetailDialogState();
}

class _PaymentDetailDialogState extends State<_PaymentDetailDialog> {
  late List<String> _receipts = [for (final r in ((widget.payment['receipts'] as List?) ?? const [])) '$r'];
  bool _busy = false;
  bool _changed = false;

  Future<void> _add(List<({Uint8List bytes, String ext})> files) async {
    setState(() => _busy = true);
    try {
      final urls = [..._receipts];
      var failed = 0;
      for (final f in files) {
        final u = await SupabaseService.uploadReceiptFile(f.bytes, f.ext);
        if (u == null) {
          failed++;
        } else {
          urls.add(u);
        }
      }
      await SupabaseService.setImportPaymentReceipts((widget.payment['id'] as num).toInt(), urls);
      if (mounted) {
        setState(() {
          _receipts = urls;
          _changed = true;
        });
        if (failed > 0) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$failed archivo(s) no se pudieron subir.')));
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_err(e))));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pickFiles() async {
    final r = await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: const ['pdf', 'jpg', 'jpeg', 'png', 'webp'], withData: true, allowMultiple: true);
    if (r == null) return;
    await _add([for (final f in r.files) if (f.bytes != null) (bytes: f.bytes!, ext: (f.extension ?? '').toLowerCase())]);
  }

  Future<void> _photo() async {
    final x = await pickImageSafe(source: ImageSource.camera, imageQuality: 85, maxWidth: 2000);
    if (x == null) return;
    await _add([(bytes: await x.readAsBytes(), ext: x.name.contains('.') ? x.name.split('.').last : 'jpg')]);
  }

  Future<void> _remove(int i) async {
    final urls = [..._receipts]..removeAt(i);
    setState(() => _busy = true);
    try {
      await SupabaseService.setImportPaymentReceipts((widget.payment['id'] as num).toInt(), urls);
      if (mounted) {
        setState(() {
          _receipts = urls;
          _changed = true;
        });
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_err(e))));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final p = widget.payment;
    final cur = p['currency'] as String;
    final voided = p['voided'] == true;
    final cc = widget.conceptCurrency;
    final pending = (widget.conceptTotal - widget.paidNative) < 0 ? 0.0 : widget.conceptTotal - widget.paidNative;
    Widget row(String l, String v, {Color? color, bool bold = false}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(width: 130, child: Text(l, style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant))),
            Expanded(child: Text(v, style: TextStyle(fontSize: 13, fontWeight: bold ? FontWeight.w800 : FontWeight.w600, color: color))),
          ]),
        );
    Widget title(String t) => Padding(padding: const EdgeInsets.only(top: 14, bottom: 4), child: Text(t, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14)));
    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 24),
      title: Row(children: [
        Expanded(child: Text(p['expense_id'] == null ? 'Abono a la factura' : 'Pago de ${p['expense_name']}', style: const TextStyle(fontSize: 17))),
        if (voided) Container(padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3), decoration: BoxDecoration(color: cs.error.withAlpha(30), borderRadius: BorderRadius.circular(10)), child: Text('ANULADO', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: cs.error))),
      ]),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            title('Este pago'),
            row('Monto pagado', '-${fmtMoney(_n(p['amount']), cur)}${cur == 'USD' ? '' : '  ≈ ${fmtMoney(_n(p['amount_usd']), 'USD')}'}', bold: true),
            if (cur != 'USD' && _n(p['rate']) > 0) row('Tasa', '${_n(p['rate'])}'),
            row('Fecha', _ImportDetailState._dateTxt(p['paid_at'])),
            row('Sale de', '${p['label'] ?? ''}'),
            if (((p['note'] as String?) ?? '').isNotEmpty) row('Nota', '${p['note']}'),
            if (((p['created_by_name'] as String?) ?? '').isNotEmpty) row('Registrado por', '${p['created_by_name']}'),
            title('${widget.concept}: lo que se debe'),
            row('Total', fmtMoney(widget.conceptTotal, cc)),
            row('Pagado en total', fmtMoney(widget.paidNative, cc), color: const Color(0xFF16A34A)),
            row('Falta', fmtMoney(pending, cc), color: pending <= 0.004 ? const Color(0xFF16A34A) : const Color(0xFFB45309), bold: true),
            title('Abonos de este concepto'),
            for (final x in widget.related)
              Container(
                margin: const EdgeInsets.only(bottom: 3),
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(color: x['id'] == p['id'] ? cs.primaryContainer.withAlpha(120) : cs.surfaceContainerHighest.withAlpha(90), borderRadius: BorderRadius.circular(8)),
                child: Row(children: [
                  Expanded(child: Text('${_ImportDetailState._dateTxt(x['paid_at'])} · ${x['label'] ?? ''}', style: TextStyle(fontSize: 12, decoration: x['voided'] == true ? TextDecoration.lineThrough : null))),
                  Text(fmtMoney(_n(x['amount']), '${x['currency']}'), style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, decoration: x['voided'] == true ? TextDecoration.lineThrough : null)),
                ]),
              ),
            title('Comprobantes (${_receipts.length})'),
            if (_receipts.isEmpty) Text('Todavía no hay comprobantes de este pago.', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (var i = 0; i < _receipts.length; i++)
                Stack(clipBehavior: Clip.none, children: [
                  InkWell(
                    onTap: () => openRifDocument(context, _receipts[i]),
                    child: Container(
                      width: 84,
                      height: 84,
                      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(10), border: Border.all(color: cs.outlineVariant)),
                      clipBehavior: Clip.antiAlias,
                      child: _receipts[i].split('?').first.toLowerCase().endsWith('.pdf')
                          ? const Center(child: Icon(Icons.picture_as_pdf_rounded, size: 34, color: Color(0xFFD32F2F)))
                          : Image.network(_receipts[i], fit: BoxFit.cover, errorBuilder: (_, __, ___) => const Icon(Icons.broken_image_outlined)),
                    ),
                  ),
                  if (!voided)
                    Positioned(
                      top: -6,
                      right: -6,
                      child: InkWell(
                        onTap: _busy ? null : () => _remove(i),
                        child: CircleAvatar(radius: 10, backgroundColor: cs.error, child: const Icon(Icons.close_rounded, size: 13, color: Colors.white)),
                      ),
                    ),
                ]),
            ]),
            if (!voided) ...[
              const SizedBox(height: 10),
              Wrap(spacing: 8, runSpacing: 6, children: [
                OutlinedButton.icon(onPressed: _busy ? null : _pickFiles, icon: const Icon(Icons.attach_file_rounded, size: 17), label: const Text('Adjuntar comprobante')),
                OutlinedButton.icon(onPressed: _busy ? null : _photo, icon: const Icon(Icons.photo_camera_outlined, size: 17), label: const Text('Tomar foto')),
              ]),
              if (_busy) const Padding(padding: EdgeInsets.only(top: 8), child: LinearProgressIndicator()),
            ],
          ]),
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context, _changed), child: const Text('Cerrar'))],
    );
  }
}

/// Elegir de qué importación (mismo proveedor) se toma el saldo a favor y cuánto usar.
class _UseCreditDialog extends StatefulWidget {
  final List<Map<String, dynamic>> sources;
  final double pending;
  const _UseCreditDialog({required this.sources, required this.pending});

  @override
  State<_UseCreditDialog> createState() => _UseCreditDialogState();
}

class _UseCreditDialogState extends State<_UseCreditDialog> {
  late int _from = (widget.sources.first['id'] as num).toInt();
  late final _amount = TextEditingController();
  String? _error;

  double get _avail => _n(widget.sources.firstWhere((s) => (s['id'] as num).toInt() == _from)['available']);
  double get _max => _avail < widget.pending ? _avail : widget.pending;

  @override
  void initState() {
    super.initState();
    _amount.text = _max.toStringAsFixed(2).replaceAll('.', ',');
  }

  @override
  void dispose() {
    _amount.dispose();
    super.dispose();
  }

  void _ok() {
    final v = double.tryParse(_amount.text.trim().replaceAll('.', '').replaceAll(',', '.')) ?? 0;
    if (v <= 0) return setState(() => _error = 'Escribe el monto');
    if (v > _max + 0.005) return setState(() => _error = 'Máximo ${fmtMoney(_max, 'USD')}');
    Navigator.pop(context, (from: _from, amount: v));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Usar saldo a favor'),
      content: SizedBox(
        width: 380,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Falta por pagar en esta factura: ${fmtMoney(widget.pending, 'USD')}', style: const TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 12),
          DropdownButtonFormField<int>(
            value: _from,
            decoration: const InputDecoration(labelText: 'Tomar de', isDense: true),
            items: [
              for (final s in widget.sources)
                DropdownMenuItem(
                  value: (s['id'] as num).toInt(),
                  child: Text('Importación N°${s['id']}${((s['invoice_number'] as String?) ?? '').isEmpty ? '' : ' · Factura ${s['invoice_number']}'} · ${fmtMoney(_n(s['available']), 'USD')}'),
                ),
            ],
            onChanged: (v) => setState(() {
              _from = v ?? _from;
              _amount.text = _max.toStringAsFixed(2).replaceAll('.', ',');
              _error = null;
            }),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _amount,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(labelText: 'Monto a usar (USD)', prefixText: '\$ ', isDense: true, errorText: _error),
            onSubmitted: (_) => _ok(),
          ),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancelar')),
        FilledButton(onPressed: _ok, child: const Text('Aplicar')),
      ],
    );
  }
}

// ───────────────────────── importar factura desde archivo ─────────────────────────

class _ImpMatch {
  final InvoiceLine line;
  Product? product;
  bool nameDiffers;
  bool include;
  _ImpMatch(this.line, this.product, this.nameDiffers) : include = product != null;
}

/// Revisión de lo leído en el archivo antes de cargarlo: lo que coincide con nuestros productos, y lo que no (se puede elegir a mano).
class _InvoiceImportDialog extends StatefulWidget {
  final List<_ImpMatch> rows;
  final InvoiceRead read;
  final Map<String, Product> bySku; // productos por código normalizado, para «Cruzar por código»
  const _InvoiceImportDialog({required this.rows, required this.read, this.bySku = const {}});

  @override
  State<_InvoiceImportDialog> createState() => _InvoiceImportDialogState();
}

class _InvoiceImportDialogState extends State<_InvoiceImportDialog> {
  Future<void> _choose(_ImpMatch m) async {
    final p = await showModalBottomSheet<Product>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (_) => _ProductPicker(initialQuery: m.line.code),
    );
    if (p == null || p.id == null) return;
    setState(() {
      m.product = p;
      m.nameDiffers = false;
      m.include = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final rows = widget.rows;
    final ok = rows.where((r) => r.product != null).length;
    final chosen = rows.where((r) => r.include && r.product != null).toList();
    const green = Color(0xFF2E7D32), amber = Color(0xFFB45309), red = Color(0xFFC62828);
    String nk(String s) => s.toUpperCase().replaceAll(RegExp(r'[\s\-_./]'), '');
    final dupCount = <int, int>{};
    for (final x in rows) {
      final id = x.product?.id;
      if (x.include && id != null) dupCount[id] = (dupCount[id] ?? 0) + 1;
    }
    // código distinto: el producto elegido no tiene el código que trae el archivo (casi siempre una elección a mano equivocada)
    bool codeDiff(_ImpMatch m) => m.product != null && m.line.code.isNotEmpty && nk(m.product!.sku) != nk(m.line.code);
    bool isDup(_ImpMatch m) => m.include && m.product?.id != null && (dupCount[m.product!.id] ?? 0) > 1;
    // el código distinto sí bloquea (casi siempre es una elección a mano equivocada); el producto repetido ya
    // no bloquea: puede ser el mismo producto en dos lotes a precio distinto. Al cargar, si el costo coincide
    // se suma la cantidad en una sola fila; si es distinto, cada lote queda en su propia fila con su propio costo.
    final codeDiffCount = rows.where((m) => m.include && codeDiff(m)).length;
    final dupRowsCount = rows.where((m) => isDup(m)).length;
    final screenW = MediaQuery.of(context).size.width;
    final wide = screenW >= 900;
    final width = (screenW - 24).clamp(300.0, 1240.0);
    Widget changeBtn(_ImpMatch m, bool has) => TextButton.icon(
          onPressed: () => _choose(m),
          icon: Icon(has ? Icons.swap_horiz_rounded : Icons.search_rounded, size: 16),
          label: Text(has ? 'Cambiar' : 'Elegir producto'),
          style: TextButton.styleFrom(visualDensity: VisualDensity.compact, padding: const EdgeInsets.symmetric(horizontal: 8)),
        );
    Widget rowOf(_ImpMatch m) {
      final p = m.product;
      final sku = p?.sku ?? m.line.code;
      final nameStyle = TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: p == null ? cs.onSurfaceVariant : null);
      final info = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(p?.name ?? m.line.name, style: nameStyle),
        if (p != null && (m.nameDiffers || p.sku != m.line.code))
          Text(codeDiff(m) ? '⚠ Código distinto. En el archivo: ${m.line.code} · ${m.line.name}' : 'En el archivo: ${m.line.code} · ${m.line.name}',
              style: TextStyle(fontSize: 11.5, color: codeDiff(m) ? red : amber, fontWeight: codeDiff(m) ? FontWeight.w800 : FontWeight.w400)),
        if (isDup(m)) const Text('⚠ Este producto está repetido en otra fila: si tiene el mismo costo se suma la cantidad; si el costo es distinto, queda en su propia fila', style: TextStyle(fontSize: 11.5, color: amber, fontWeight: FontWeight.w800)),
        if (p == null) const Text('Sin coincidencia en tus productos', style: TextStyle(fontSize: 11.5, color: amber, fontWeight: FontWeight.w700)),
      ]);
      final amount = Text('${m.line.qty} × ${fmtMoney(m.line.cost, 'USD')}', textAlign: TextAlign.right, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600));
      final total = Text(fmtMoney(m.line.qty * m.line.cost, 'USD'), textAlign: TextAlign.right, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800));
      final codeBox = Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
        decoration: BoxDecoration(
          color: codeDiff(m) ? red.withAlpha(30) : (isDup(m) ? amber.withAlpha(30) : cs.surfaceContainerHighest),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Text(sku.isEmpty ? '—' : sku, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: codeDiff(m) ? red : (isDup(m) ? amber : null))),
      );
      final check = Checkbox(value: m.include && p != null, onChanged: p == null ? null : (v) => setState(() => m.include = v ?? false), visualDensity: VisualDensity.compact);
      if (wide) {
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(children: [
            check,
            SizedBox(width: 130, child: Align(alignment: Alignment.centerLeft, child: codeBox)),
            Expanded(child: info),
            const SizedBox(width: 8),
            changeBtn(m, p != null),
            SizedBox(width: 130, child: amount),
            SizedBox(width: 100, child: total),
          ]),
        );
      }
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          check,
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [codeBox, const SizedBox(width: 8), Expanded(child: Align(alignment: Alignment.centerRight, child: Text('${m.line.qty} × ${fmtMoney(m.line.cost, 'USD')} = ${fmtMoney(m.line.qty * m.line.cost, 'USD')}', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700))))]),
              const SizedBox(height: 3),
              info,
              Align(alignment: Alignment.centerLeft, child: changeBtn(m, p != null)),
            ]),
          ),
        ]),
      );
    }

    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
      constraints: BoxConstraints(minWidth: 280, maxWidth: width + 48), // el tema limita los diálogos a 480: aquí se pide todo el ancho
      title: Text('Factura leída · ${widget.read.fileName}', style: const TextStyle(fontSize: 16), maxLines: 1, overflow: TextOverflow.ellipsis),
      content: SizedBox(
        width: width,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('$ok de ${rows.length} renglones coinciden con tus productos${rows.length - ok > 0 ? '. Elige a mano los que no, o déjalos fuera.' : '.'} Si ves una diferencia, pulsa «Cambiar» para elegir otro producto.', style: TextStyle(fontWeight: FontWeight.w600, color: ok == rows.length ? green : amber)),
          if (codeDiffCount > 0)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text('⚠ $codeDiffCount fila${codeDiffCount == 1 ? '' : 's'} con código distinto del archivo. Revísalas antes de cargar.', style: const TextStyle(color: red, fontWeight: FontWeight.w800, fontSize: 12.5)),
            ),
          if (dupRowsCount > 0)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                  '⚠ $dupRowsCount fila${dupRowsCount == 1 ? '' : 's'} con producto repetido: si el costo coincide se suma la cantidad; si es distinto (p. ej. dos lotes a precio distinto), cada uno se carga en su propia fila, tal como viene en la factura.',
                  style: const TextStyle(color: amber, fontWeight: FontWeight.w800, fontSize: 12.5)),
            ),
          if (widget.read.truncated)
            const Padding(padding: EdgeInsets.only(top: 4), child: Text('El archivo es muy largo y puede faltar el final. Revisa el total.', style: TextStyle(color: Color(0xFFB45309), fontSize: 12.5))),
          const SizedBox(height: 8),
          if (wide)
            Container(
              color: cs.surfaceContainerHighest,
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: const Row(children: [
                SizedBox(width: 40),
                SizedBox(width: 130, child: Text('Código', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800))),
                Expanded(child: Text('Producto', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800))),
                SizedBox(width: 118),
                SizedBox(width: 130, child: Text('Cantidad × costo', textAlign: TextAlign.right, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800))),
                SizedBox(width: 100, child: Text('Total', textAlign: TextAlign.right, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800))),
              ]),
            ),
          Flexible(
            child: ListView.separated(
              shrinkWrap: true,
              itemCount: rows.length,
              separatorBuilder: (_, __) => const Divider(height: 1),
              itemBuilder: (_, i) => rowOf(rows[i]),
            ),
          ),
        ]),
      ),
      actions: [
        TextButton(
          onPressed: widget.bySku.isEmpty
              ? null
              : () => setState(() {
                    // pone en cada fila el producto cuyo código es idéntico al del archivo (deshace elecciones a mano equivocadas)
                    for (final m in rows) {
                      final prod = m.line.code.isEmpty ? null : widget.bySku[nk(m.line.code)];
                      if (prod != null) {
                        m.product = prod;
                        m.nameDiffers = false;
                        m.include = true;
                      }
                    }
                  }),
          child: const Text('Cruzar por código'),
        ),
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancelar')),
        FilledButton(
          onPressed: chosen.isEmpty || codeDiffCount > 0 ? null : () => Navigator.pop(context, chosen),
          child: Text(codeDiffCount > 0 ? 'Hay códigos distintos' : 'Cargar ${chosen.length} producto${chosen.length == 1 ? '' : 's'}'),
        ),
      ],
    );
  }
}

class _SplitRow {
  _Acc? acc;
  final amount = TextEditingController();
  final rate = TextEditingController();
}

/// Corrige de dónde salió un pago y/o lo divide en varias partes (p. ej. una parte en pesos y otra en dólares).
/// Anula el pago original y registra las partes nuevas en una sola operación: si algo falla, no cambia nada.
class _SplitPaymentDialog extends StatefulWidget {
  final Map<String, dynamic> payment;
  final String initialReason;
  const _SplitPaymentDialog({required this.payment, this.initialReason = ''});

  @override
  State<_SplitPaymentDialog> createState() => _SplitPaymentDialogState();
}

class _SplitPaymentDialogState extends State<_SplitPaymentDialog> {
  List<_Acc> _accs = const [];
  final List<_SplitRow> _rows = [];
  bool _loading = true;
  bool _saving = false;
  final _note = TextEditingController();
  final _reason = TextEditingController();
  late DateTime _date;

  double get _origUsd => ((widget.payment['amount_usd'] as num?) ?? 0).toDouble();
  bool get _origFromCaja => widget.payment['petty_cash_id'] != null;
  int? get _origAccount => (widget.payment['account_id'] as num?)?.toInt();

  @override
  void initState() {
    super.initState();
    _date = DateTime.tryParse('${widget.payment['paid_at']}') ?? DateTime.now();
    _note.text = (widget.payment['note'] as String?) ?? '';
    _reason.text = widget.initialReason;
    _load();
  }

  @override
  void dispose() {
    _note.dispose();
    _reason.dispose();
    for (final r in _rows) {
      r.amount.dispose();
      r.rate.dispose();
    }
    super.dispose();
  }

  void _msg(String t) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t)));
  }

  Future<void> _load() async {
    try {
      final r = await Future.wait([SupabaseService.getPaymentSetup(), SupabaseService.getCambioAvailable()]);
      final setup = r[0] as PaymentSetup;
      final av = r[1] as List<({String kind, int? accountId, String currency, double available})>;
      final accs = <_Acc>[
        for (final cur in const ['USD', 'COP']) _Acc(-1, cur, 'Caja chica (efectivo)', av.where((x) => x.kind == 'caja' && x.currency == cur).firstOrNull?.available ?? 0),
        for (final m in setup.methods)
          if (m.base != 'efectivo')
            for (final a in m.accounts)
              for (final cur in m.currencies)
                if ((m.active && a.active) || a.keepRegistrable || (av.where((x) => x.kind == 'bank' && x.accountId == a.id && x.currency == cur).firstOrNull?.available ?? 0) > 0.004)
                  _Acc(a.id, cur, '${m.label} · ${a.label}', av.where((x) => x.kind == 'bank' && x.accountId == a.id && x.currency == cur).firstOrNull?.available ?? 0),
      ];
      final cur = widget.payment['currency'] as String;
      final first = _SplitRow()
        ..acc = accs.where((a) => _origFromCaja ? (a.id == -1 && a.currency == cur) : (a.id == _origAccount && a.currency == cur)).firstOrNull
        ..amount.text = _fmtIn(((widget.payment['amount'] as num?) ?? 0).toDouble())
        ..rate.text = widget.payment['rate'] == null ? '' : _fmtIn(((widget.payment['rate'] as num).toDouble()));
      if (mounted) {
        setState(() {
          _accs = accs;
          _rows.add(first);
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _loading = false);
      _msg(_err(e));
    }
  }

  String _fmtIn(double v) => v.toStringAsFixed(2).replaceAll('.', ',').replaceAll(RegExp(r',00$'), '');

  /// Lo que hay disponible en el origen de la fila: el dinero del pago original vuelve a su origen al anularlo.
  double _avail(_SplitRow r) {
    final a = r.acc;
    if (a == null) return 0;
    final back = (_origFromCaja ? (a.id == -1) : (a.id == _origAccount)) && a.currency == widget.payment['currency'] ? ((widget.payment['amount'] as num?) ?? 0).toDouble() : 0.0;
    return a.available + back;
  }

  double? _usd(_SplitRow r) {
    final a = parseFormattedNumber(r.amount.text);
    if (a == null || r.acc == null) return null;
    if (r.acc!.currency == 'USD') return a;
    final t = parseFormattedNumber(r.rate.text) ?? 0;
    return t > 0 ? a / t : null;
  }

  double get _totalUsd => _rows.fold<double>(0, (s, r) => s + (_usd(r) ?? 0));

  Future<void> _save() async {
    final parts = <Map<String, dynamic>>[];
    for (final r in _rows) {
      final a = parseFormattedNumber(r.amount.text);
      if (r.acc == null) return _msg('Elige de dónde sale cada parte');
      if (a == null || a <= 0) return _msg('Escribe el monto de cada parte');
      final t = parseFormattedNumber(r.rate.text);
      if (r.acc!.currency != 'USD' && (t == null || t <= 0)) return _msg('Escribe la tasa de cada parte que no es en dólares');
      if (a > _avail(r) + 0.005) return _msg('En ${r.acc!.label} (${r.acc!.currency}) solo hay ${fmtMoney(_avail(r), r.acc!.currency)} disponibles');
      parts.add({'account_id': r.acc!.id < 0 ? null : r.acc!.id, 'currency': r.acc!.currency, 'amount': a, 'rate': r.acc!.currency == 'USD' ? null : t});
    }
    setState(() => _saving = true);
    try {
      await SupabaseService.redoImportPayment(id: (widget.payment['id'] as num).toInt(), parts: parts, date: _date, note: _note.text.trim().isEmpty ? null : _note.text.trim(), reason: _reason.text.trim().isEmpty ? null : _reason.text.trim());
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      _msg(_err(e));
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final total = _totalUsd;
    final diff = total - _origUsd;
    final same = diff.abs() <= 0.02;
    return AlertDialog(
      title: const Text('Cambiar el origen o dividir el pago'),
      content: SizedBox(
        width: 480,
        child: _loading
            ? const SizedBox(height: 80, child: Center(child: CircularProgressIndicator()))
            : SingleChildScrollView(
                child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('${widget.payment['label'] ?? ''} · ${fmtMoney(_origUsd, 'USD')}', style: const TextStyle(fontWeight: FontWeight.w800)),
                  const SizedBox(height: 4),
                  Text('Se anula el pago anterior (si salió de caja chica, el dinero vuelve a la caja como un ingreso de «Modificación» con tu observación) y se registran las partes de abajo, que deben sumar lo mismo en dólares. Queda anotado en el historial.',
                      style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
                  const SizedBox(height: 12),
                  for (var i = 0; i < _rows.length; i++) _rowCard(i, cs),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: () => setState(() => _rows.add(_SplitRow())),
                      icon: const Icon(Icons.add_rounded, size: 18),
                      label: const Text('Agregar otra parte (otra moneda u origen)'),
                    ),
                  ),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                    decoration: BoxDecoration(color: (same ? const Color(0xFF16A34A) : const Color(0xFFB45309)).withAlpha(26), borderRadius: BorderRadius.circular(10)),
                    child: Text(
                      same
                          ? 'Suma ${fmtMoney(total, 'USD')}: coincide con el pago original.'
                          : 'Suman ${fmtMoney(total, 'USD')} y el pago original era ${fmtMoney(_origUsd, 'USD')} (${diff > 0 ? 'sobran' : 'faltan'} ${fmtMoney(diff.abs(), 'USD')}).',
                      style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5, color: same ? const Color(0xFF166534) : const Color(0xFF92400E)),
                    ),
                  ),
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    onPressed: () async {
                      final d = await showDatePicker(context: context, initialDate: _date, firstDate: DateTime(2020), lastDate: DateTime.now().add(const Duration(days: 30)));
                      if (d != null) setState(() => _date = d);
                    },
                    icon: const Icon(Icons.calendar_today_rounded, size: 16),
                    label: Text('${_date.day.toString().padLeft(2, '0')}/${_date.month.toString().padLeft(2, '0')}/${_date.year}'),
                  ),
                  TextField(controller: _reason, maxLines: 2, decoration: const InputDecoration(labelText: 'Motivo del cambio (observación)', hintText: 'Ej: una parte se pagó en pesos')),
                ]),
              ),
      ),
      actions: [
        TextButton(onPressed: _saving ? null : () => Navigator.pop(context, false), child: const Text('Cancelar')),
        FilledButton(onPressed: _saving || _loading ? null : _save, child: _saving ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Text('Guardar')),
      ],
    );
  }

  Widget _rowCard(int i, ColorScheme cs) {
    final r = _rows[i];
    final cur = r.acc?.currency;
    final usd = _usd(r);
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(borderRadius: BorderRadius.circular(12), border: Border.all(color: cs.outlineVariant)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Text('Parte ${i + 1}', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
          const Spacer(),
          if (_rows.length > 1) IconButton(visualDensity: VisualDensity.compact, tooltip: 'Quitar esta parte', icon: const Icon(Icons.close_rounded, size: 18), onPressed: () => setState(() => _rows.removeAt(i))),
        ]),
        DropdownButtonFormField<_Acc>(
          key: ValueKey('acc-$i-${r.acc?.id}-${r.acc?.currency}'),
          initialValue: r.acc,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'De dónde sale', isDense: true),
          items: [for (final a in _accs) DropdownMenuItem(value: a, child: Text('${a.label} · ${a.currency} · hay ${fmtMoney(a.available, a.currency)}', overflow: TextOverflow.ellipsis))],
          onChanged: (v) => setState(() => r.acc = v),
        ),
        const SizedBox(height: 6),
        Row(children: [
          Expanded(child: TextField(controller: r.amount, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: InputDecoration(labelText: 'Monto${cur == null ? '' : ' ($cur)'}', isDense: true), onChanged: (_) => setState(() {}))),
          if (cur != null && cur != 'USD') ...[
            const SizedBox(width: 10),
            Expanded(child: TextField(controller: r.rate, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: InputDecoration(labelText: 'Tasa ($cur por USD)', isDense: true), onChanged: (_) => setState(() {}))),
          ],
        ]),
        if (usd != null && cur != null && cur != 'USD')
          Padding(padding: const EdgeInsets.only(top: 4), child: Text('≈ ${fmtMoney(usd, 'USD')}', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: cs.onSurfaceVariant))),
        if (cur != null && cur != 'USD' && (parseFormattedNumber(r.amount.text) ?? 0) > 0 && (parseFormattedNumber(r.rate.text) ?? 0) > (parseFormattedNumber(r.amount.text) ?? 0))
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Row(children: [
              const Icon(Icons.warning_amber_rounded, size: 16, color: Color(0xFFB45309)),
              const SizedBox(width: 6),
              const Expanded(child: Text('La tasa es mayor que el monto: ¿están intercambiados? El monto va en pesos/bolívares y la tasa es cuántos por cada dólar.', style: TextStyle(fontSize: 12, color: Color(0xFF92400E)))),
              TextButton(
                style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 6), minimumSize: const Size(0, 28)),
                onPressed: () => setState(() {
                  final t = r.amount.text;
                  r.amount.text = r.rate.text;
                  r.rate.text = t;
                }),
                child: const Text('Intercambiar'),
              ),
            ]),
          ),
      ]),
    );
  }
}
