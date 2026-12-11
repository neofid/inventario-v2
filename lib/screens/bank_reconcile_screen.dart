import '../widgets/method_icon.dart';
import 'dart:convert';
import 'package:excel/excel.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../utils/pdf_text_stub.dart' if (dart.library.js_interop) '../utils/pdf_text_web.dart';
import '../widgets/zelle_verify_panel.dart';
import '../models/payment_setup.dart';
import '../services/supabase_service.dart';
import 'bank_comisiones_screen.dart';
import 'zelle_history_screen.dart';

/// Conciliación bancaria: se sube el estado de cuenta (PDF) de Zelle o de Bolívares y el sistema busca cada pago
/// "por confirmar" en sus líneas (misma referencia y mismo monto). Los que aparecen pasan a confirmado (y recién ahí
/// se acreditan a la cobranza); los que no, quedan por confirmar esperando el próximo estado de cuenta.
class BankReconcileScreen extends StatefulWidget {
  /// Si viene, la conciliación se muestra dentro de otra pantalla (Bancos) y esto la cierra; si no, es una página propia.
  final VoidCallback? onClose;
  const BankReconcileScreen({super.key, this.onClose});

  @override
  State<BankReconcileScreen> createState() => _BankReconcileScreenState();
}

/// Base del método de pago (payment_methods) que corresponde a cada tipo de estado de cuenta.
const _kindBase = {'zelle': 'zelle', 'bs': 'transferencia_ves', 'bancolombia': 'bancolombia'};

class _BankReconcileScreenState extends State<BankReconcileScreen> {
  String _kind = 'zelle';
  bool _busy = false;
  String? _error;
  String? _fileName;
  Map<String, dynamic>? _result;
  List<Map<String, dynamic>>? _comLines; // líneas del archivo para asignar las comisiones del banco (solo Bolívares)
  List<PaymentAccountCfg> _accounts = []; // cuentas del método elegido, para poder conciliar una sola
  int? _accountId; // null = todas las cuentas del método

  @override
  void initState() {
    super.initState();
    _loadAccounts();
  }

  Future<void> _loadAccounts() async {
    try {
      final setup = await SupabaseService.getPaymentSetup();
      final base = _kindBase[_kind];
      final accounts = [for (final m in setup.methods) if (m.base == base) ...m.registrableAccounts];
      if (mounted) setState(() => _accounts = accounts);
    } catch (_) {
      if (mounted) setState(() => _accounts = []);
    }
  }

  List<Map<String, dynamic>> _list(String key) => [
        for (final e in (_result?[key] as List? ?? [])) Map<String, dynamic>.from(e as Map),
      ];

  Future<void> _pick() async {
    setState(() => _error = null);
    final r = await FilePicker.pickFiles(type: FileType.any, withData: true);
    final f = r?.files.single;
    if (f == null || f.bytes == null) return;
    setState(() {
      _busy = true;
      _result = null;
      _comLines = null;
      _fileName = f.name;
    });
    try {
      List<String>? lines;
      final name = f.name.toLowerCase();
      if (name.endsWith('.xlsx') || name.endsWith('.xlsm')) {
        lines = _excelLines(f.bytes!);
      } else if (name.endsWith('.xls')) {
        throw 'Los Excel antiguos (.xls) no se pueden leer. Ábrelo en Excel y guárdalo como .xlsx o como CSV, y vuelve a subirlo.';
      } else if (name.endsWith('.pdf')) {
        lines = await pdfTextLines(f.bytes!);
        if (lines == null) {
          throw 'No se pudo leer el PDF. Debe ser el PDF descargado del banco (con texto, no una foto). Si estás en el celular, usa la versión web o un archivo CSV.';
        }
      } else {
        // CSV, TXT o cualquier otro archivo de texto
        final bytes = f.bytes!;
        String text;
        try {
          text = utf8.decode(bytes);
        } catch (_) {
          text = latin1.decode(bytes); // muchos bancos exportan en Windows-1252
        }
        lines = const LineSplitter().convert(text);
      }
      if (lines.where((l) => l.trim().length > 5).isEmpty) throw 'El archivo no tiene líneas de texto que se puedan leer.';
      final res = await Supabase.instance.client.rpc('reconcile_bank_statement', params: {'p_kind': _kind, 'p_file_name': f.name, 'p_lines': lines, 'p_account_id': _accountId});
      // Para el panel de comisiones se reusan estas mismas líneas en vez de leer el PDF otra vez: una segunda
      // lectura del mismo archivo puede fallar en silencio (ver nota en parseEstadoCuenta).
      final comLines = _kind == 'bs' ? await parseEstadoCuenta(f.bytes!, f.name, pdfLinesHint: name.endsWith('.pdf') ? lines : null) : null;
      if (!mounted) return;
      setState(() {
        _result = Map<String, dynamic>.from(res as Map);
        _comLines = comLines;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e is PostgrestException ? e.message : '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Cada fila de cada hoja del Excel pasa a ser una línea de texto (las celdas separadas por espacio).
  /// Los números se escriben con dos decimales para que se reconozcan como montos.
  List<String> _excelLines(List<int> bytes) {
    final book = Excel.decodeBytes(bytes);
    String two(int n) => n.toString().padLeft(2, '0');
    String cell(CellValue? v) => switch (v) {
          null => '',
          IntCellValue(:final value) => value.toStringAsFixed(2),
          DoubleCellValue(:final value) => value.toStringAsFixed(2),
          DateCellValue(:final year, :final month, :final day) => '${two(day)}/${two(month)}/$year',
          DateTimeCellValue(:final year, :final month, :final day) => '${two(day)}/${two(month)}/$year',
          _ => v.toString(),
        };
    final out = <String>[];
    for (final sheet in book.tables.values) {
      for (final row in sheet.rows) {
        final line = row.map((c) => cell(c?.value).trim()).where((t) => t.isNotEmpty).join(' ');
        if (line.isNotEmpty) out.add(line);
      }
    }
    return out;
  }

  Future<void> _confirmWith(Map<String, dynamic> pago, Map<String, dynamic> cand) async {
    final needsNote = pago['mismatch'] == true || cand['reason'] == 'misma referencia, distinto monto';
    String? note;
    if (needsNote) {
      final ctrl = TextEditingController();
      note = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Confirmar con diferencia'),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Pago: ${_money(pago['amount'], pago['currency'])}\nEstado de cuenta: ${cand['line']}', style: const TextStyle(fontSize: 12.5)),
            const SizedBox(height: 10),
            TextField(controller: ctrl, decoration: const InputDecoration(labelText: 'Nota con la que autorizas', border: OutlineInputBorder()), maxLines: 2),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
            FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text.trim()), child: const Text('Confirmar')),
          ],
        ),
      );
      if (note == null || note.isEmpty) return;
    }
    try {
      await Supabase.instance.client.rpc('confirm_pago_with_line', params: {
        'p_pago_id': pago['pago_id'],
        'p_line_id': cand['line_id'],
        if (note != null) 'p_note': note,
      });
      if (!mounted) return;
      setState(() {
        final pending = _list('pending')..removeWhere((p) => p['pago_id'] == pago['pago_id']);
        final conf = _list('confirmed')..add({...pago, 'line': cand['line']});
        _result = {..._result!, 'pending': pending, 'confirmed': conf};
      });
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Pago confirmado y acreditado a la cobranza')));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e is PostgrestException ? e.message : '$e')));
    }
  }

  Future<void> _editCommission(Map<String, dynamic> p) async {
    final ctrl = TextEditingController(text: (p['commission'] as num?) != null && (p['commission'] as num) > 0 ? (p['commission'] as num).toStringAsFixed(2) : '');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Comisión del banco'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Pago de ${_money(p['amount'], p['currency'])}. Si este estado de cuenta ya trae la comisión, usa el panel de abajo; si no, escríbela aquí.', style: const TextStyle(fontSize: 12.5)),
          const SizedBox(height: 10),
          TextField(
            controller: ctrl,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'Comisión (Bs)', border: OutlineInputBorder()),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Guardar')),
        ],
      ),
    );
    if (ok != true) return;
    final commission = double.tryParse(ctrl.text.trim().replaceAll(',', '.')) ?? 0;
    try {
      await SupabaseService.setCobranzaCommission((p['pago_id'] as num).toInt(), commission);
      if (!mounted) return;
      setState(() {
        p['commission'] = commission;
      });
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Comisión registrada.')));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e is PostgrestException ? e.message : '$e')));
    }
  }

  String _money(dynamic amount, dynamic cur) {
    final n = (amount as num?)?.toDouble() ?? 0;
    final s = n.toStringAsFixed(2).replaceAllMapped(RegExp(r'(\d)(?=(\d{3})+\.)'), (m) => '${m[1]},');
    return cur == 'VES' ? 'Bs $s' : '\$$s';
  }

  Widget _pagoTile(Map<String, dynamic> p, {required Color color, required IconData icon, String? line, List<Map<String, dynamic>> cands = const [], bool suggestCommission = false}) {
    final cs = Theme.of(context).colorScheme;
    final commission = (p['commission'] as num?)?.toDouble() ?? 0;
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(icon, color: color, size: 20),
            const SizedBox(width: 8),
            Expanded(child: Text('${p['client'] ?? 'Cliente'} · Factura #${p['sale'] ?? '-'}', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5))),
            Text(_money(p['amount'], p['currency']), style: TextStyle(fontWeight: FontWeight.w800, color: color)),
          ]),
          const SizedBox(height: 4),
          Text('Ref. ${p['reference'] ?? 'sin referencia'}${p['sender'] != null ? ' · ${p['sender']}' : ''}', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
          if (line != null) ...[
            const SizedBox(height: 6),
            Text('Estado de cuenta: $line', style: const TextStyle(fontSize: 12)),
          ],
          if (suggestCommission) ...[
            const SizedBox(height: 6),
            InkWell(
              onTap: () => _editCommission(p),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(commission > 0 ? Icons.percent_rounded : Icons.error_outline_rounded, size: 15, color: commission > 0 ? Colors.green.shade700 : Colors.deepOrange),
                const SizedBox(width: 4),
                Text(
                  commission > 0 ? 'Comisión del banco: ${_money(commission, 'VES')}' : 'Sin comisión del banco · toca para añadirla',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: commission > 0 ? Colors.green.shade700 : Colors.deepOrange, decoration: TextDecoration.underline),
                ),
              ]),
            ),
          ],
          for (final c in cands) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(color: cs.surfaceContainerHighest, borderRadius: BorderRadius.circular(8)),
              child: Row(children: [
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('${c['line']}', style: const TextStyle(fontSize: 12)),
                    Text('${c['reason']}', style: TextStyle(fontSize: 11, color: cs.primary, fontWeight: FontWeight.w700)),
                  ]),
                ),
                const SizedBox(width: 8),
                FilledButton.tonal(onPressed: () => _confirmWith(p, c), child: const Text('Es esta')),
              ]),
            ),
          ],
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final conf = _list('confirmed');
    final already = _list('already');
    final pending = _list('pending');
    final withCands = pending.where((p) => (p['candidates'] as List).isNotEmpty).toList();
    final noCands = pending.where((p) => (p['candidates'] as List).isEmpty).toList();
    final body = Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: ListView(padding: const EdgeInsets.all(16), children: [
            Text('Sube el estado de cuenta del banco (PDF, Excel .xlsx, CSV o TXT). Los pagos que aparezcan en él (misma referencia y mismo monto) pasan a confirmado y se acreditan a la cobranza. Los que no aparezcan quedan por confirmar hasta el próximo estado de cuenta.',
                style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant)),
            const SizedBox(height: 14),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'zelle', label: Text('Zelle'), icon: MethodIcon('zelle', Icons.swap_horiz_rounded, size: 18)),
                ButtonSegment(value: 'bs', label: Text('Bolívares'), icon: Icon(Icons.account_balance_rounded)),
                ButtonSegment(value: 'bancolombia', label: Text('Bancolombia'), icon: Icon(Icons.currency_exchange_rounded)),
              ],
              selected: {_kind},
              onSelectionChanged: _busy
                  ? null
                  : (s) {
                      setState(() {
                        _kind = s.first;
                        _accountId = null;
                        _accounts = [];
                        _result = null;
                        _comLines = null;
                        _error = null;
                      });
                      _loadAccounts();
                    },
            ),
            if (_accounts.length > 1) ...[
              const SizedBox(height: 10),
              DropdownButtonFormField<int?>(
                isExpanded: true,
                initialValue: _accountId,
                decoration: const InputDecoration(labelText: 'Cuenta a conciliar', border: OutlineInputBorder(), isDense: true),
                items: [
                  const DropdownMenuItem(value: null, child: Text('Todas las cuentas')),
                  for (final a in _accounts) DropdownMenuItem(value: a.id, child: Text(a.fullLabel, overflow: TextOverflow.ellipsis)),
                ],
                onChanged: _busy ? null : (v) => setState(() => _accountId = v),
              ),
            ],
            const SizedBox(height: 12),
            Row(children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: _busy ? null : _pick,
                  icon: _busy ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.upload_file_rounded),
                  label: Text(_busy ? 'Leyendo ${_fileName ?? ''}…' : 'Importar estado de cuenta'),
                ),
              ),
              // El historial solo tiene sentido para Zelle: es lo único que se verifica con un enlace a otra persona.
              if (_kind == 'zelle') ...[
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const ZelleHistoryScreen())),
                    icon: const Icon(Icons.history_rounded),
                    label: const Text('Historial de confirmaciones'),
                  ),
                ),
              ],
            ]),
            // Zelle también se puede verificar con un enlace para otra persona (en vez de importar el estado de cuenta)
            if (_kind == 'zelle') ...[
              const SizedBox(height: 18),
              Row(children: [
                const Expanded(child: Divider()),
                Padding(padding: const EdgeInsets.symmetric(horizontal: 10), child: Text('o verifica con otra persona', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant, fontWeight: FontWeight.w600))),
                const Expanded(child: Divider()),
              ]),
              const SizedBox(height: 12),
              const ZelleVerifySection(),
            ],
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, style: TextStyle(color: cs.error, fontSize: 13)),
            ],
            if (_result != null) ...[
              const SizedBox(height: 16),
              Wrap(spacing: 8, runSpacing: 8, children: [
                Chip(label: Text('${_result!['lines']} líneas leídas')),
                Chip(avatar: const Icon(Icons.check_circle_rounded, size: 18, color: Color(0xFF10B981)), label: Text('${conf.length} confirmados')),
                Chip(avatar: const Icon(Icons.help_outline_rounded, size: 18, color: Color(0xFFF59E0B)), label: Text('${pending.length} siguen por confirmar')),
              ]),
              if (already.isNotEmpty) ...[
                const SizedBox(height: 16),
                Text('Ya estaban confirmados (${already.length}): estas líneas corresponden a pagos que se confirmaron antes, no se vuelven a acreditar', style: const TextStyle(fontWeight: FontWeight.w800)),
                const SizedBox(height: 6),
                for (final p in already) _pagoTile(p, color: cs.primary, icon: Icons.verified_rounded, line: p['line'] as String?, suggestCommission: _kind == 'bs'),
              ],
              if (conf.isNotEmpty) ...[
                const SizedBox(height: 16),
                const Text('Confirmados', style: TextStyle(fontWeight: FontWeight.w800)),
                const SizedBox(height: 6),
                for (final p in conf) _pagoTile(p, color: const Color(0xFF10B981), icon: Icons.check_circle_rounded, line: p['line'] as String?, suggestCommission: _kind == 'bs'),
              ],
              if (withCands.isNotEmpty) ...[
                const SizedBox(height: 16),
                const Text('Por revisar (posibles coincidencias)', style: TextStyle(fontWeight: FontWeight.w800)),
                const SizedBox(height: 6),
                for (final p in withCands) _pagoTile(p, color: const Color(0xFFF59E0B), icon: Icons.help_outline_rounded, cands: [for (final c in p['candidates'] as List) Map<String, dynamic>.from(c as Map)]),
              ],
              if (noCands.isNotEmpty) ...[
                const SizedBox(height: 16),
                const Text('Siguen por confirmar (no aparecen en este estado de cuenta)', style: TextStyle(fontWeight: FontWeight.w800)),
                const SizedBox(height: 6),
                for (final p in noCands) _pagoTile(p, color: cs.outline, icon: Icons.schedule_rounded),
              ],
              if (pending.isEmpty && conf.isEmpty && already.isEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 20),
                  child: Text('No hay pagos por confirmar de este método.', style: TextStyle(color: cs.onSurfaceVariant)),
                ),
            ],
            if (_result != null && _kind == 'bs' && _comLines != null)
              BankComisionesPanel(
                key: ValueKey(_fileName),
                lines: _comLines!,
                initialBanco: _accountId == null ? null : _accounts.where((a) => a.id == _accountId).firstOrNull?.bank,
              ),
          ]),
        ),
      );
    if (widget.onClose == null) return Scaffold(appBar: AppBar(title: const Text('Conciliar estado de cuenta')), body: body);
    // el camino (Flujo de caja › Bancos › Conciliar) y la flecha de volver están en la barra superior
    return body;
  }
}
