import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;
import '../services/supabase_service.dart';
import '../utils/zelle_pdf.dart';
import 'cobranza_register_screen.dart' show fmtMoney;

/// Historial completo de las verificaciones de pagos Zelle hechas por el enlace con PIN:
/// quién creó cada enlace, cuándo se envió/procesó, y el detalle (cuenta, monto, remitente,
/// fecha, verificado/no encontrado) de cada pago que se marcó.
class ZelleHistoryScreen extends StatefulWidget {
  const ZelleHistoryScreen({super.key});

  @override
  State<ZelleHistoryScreen> createState() => _ZelleHistoryScreenState();
}

class _ZelleHistoryScreenState extends State<ZelleHistoryScreen> {
  static final _dt = DateFormat('dd/MM/yyyy h:mm a', 'es');
  List<Map<String, dynamic>> _sessions = [];
  bool _loading = true;
  String? _error;
  int _days = 90;
  final Set<int> _open = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final r = await SupabaseService.zelleVerificationHistory(days: _days);
      if (!mounted) return;
      setState(() {
        _sessions = r;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e is PostgrestException ? e.message : '$e';
        _loading = false;
      });
    }
  }

  Color _statusColor(String s) => switch (s) {
        'procesada' => const Color(0xFF16A34A),
        'revocada' => const Color(0xFFC62828),
        'vencida' => const Color(0xFF9E9E9E),
        'enviada' => const Color(0xFFF2600C),
        _ => const Color(0xFF1565C0),
      };

  String _statusLabel(String s) => switch (s) {
        'procesada' => 'Procesada (acreditada)',
        'revocada' => 'Revocada',
        'vencida' => 'Vencida sin enviar',
        'enviada' => 'Enviada, por procesar',
        _ => 'Activa (esperando)',
      };

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Historial de verificaciones Zelle'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: Center(
              child: DropdownButton<int>(
                value: _days,
                dropdownColor: Theme.of(context).colorScheme.surface,
                underline: const SizedBox.shrink(),
                items: const [
                  DropdownMenuItem(value: 30, child: Text('Últimos 30 días')),
                  DropdownMenuItem(value: 90, child: Text('Últimos 90 días')),
                  DropdownMenuItem(value: 180, child: Text('Últimos 180 días')),
                  DropdownMenuItem(value: 365, child: Text('Último año')),
                ],
                onChanged: (v) {
                  if (v == null) return;
                  setState(() => _days = v);
                  _load();
                },
              ),
            ),
          ),
        ],
      ),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 900),
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : _error != null
                  ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text('Error: $_error', textAlign: TextAlign.center)))
                  : _sessions.isEmpty
                      ? const Center(child: Text('No hay verificaciones de Zelle en este rango de fechas.'))
                      : RefreshIndicator(
                          onRefresh: _load,
                          child: ListView.builder(
                            padding: const EdgeInsets.all(12),
                            itemCount: _sessions.length,
                            itemBuilder: (_, i) => _sessionCard(_sessions[i]),
                          ),
                        ),
        ),
      ),
    );
  }

  TableRow _breakdownRow(String label, int count, String amount, Color? color, {bool top = false, bool bold = false}) {
    final weight = bold ? FontWeight.w800 : FontWeight.w600;
    final border = top ? const Border(top: BorderSide(color: Color(0xFFE4E3DC))) : null;
    return TableRow(
      decoration: border == null ? null : BoxDecoration(border: border),
      children: [
        Padding(padding: const EdgeInsets.symmetric(vertical: 6), child: Text(label, style: TextStyle(fontSize: 13, fontWeight: weight, color: color))),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 8),
          child: Text('$count ${count == 1 ? 'pago' : 'pagos'}', textAlign: TextAlign.right, style: TextStyle(fontSize: 13, fontWeight: weight, color: color)),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Text(amount, textAlign: TextAlign.right, style: TextStyle(fontSize: bold ? 14 : 13, fontWeight: weight, color: color)),
        ),
      ],
    );
  }

  Widget _sessionCard(Map<String, dynamic> s) {
    final id = (s['id'] as num).toInt();
    final status = s['status'] as String? ?? 'activa';
    final total = (s['total'] as num?)?.toInt() ?? 0;
    final verificados = (s['verificados'] as num?)?.toInt() ?? 0;
    final noEncontrados = (s['no_encontrados'] as num?)?.toInt() ?? 0;
    final createdAt = DateTime.parse(s['created_at'] as String).toLocal();
    final createdBy = s['created_by_name'] as String?;
    final processedAt = s['processed_at'] == null ? null : DateTime.parse(s['processed_at'] as String).toLocal();
    final processedBy = s['processed_by_name'] as String?;
    final submittedAt = s['submitted_at'] == null ? null : DateTime.parse(s['submitted_at'] as String).toLocal();
    final items = (s['items'] as List? ?? const []).cast<dynamic>();
    final open = _open.contains(id);
    final color = _statusColor(status);
    final verifSums = <String, double>{};
    final noEncSums = <String, double>{};
    final pendSums = <String, double>{};
    var pendientes = 0;
    for (final raw in items) {
      final it = Map<String, dynamic>.from(raw as Map);
      final cur = it['currency'] as String? ?? 'USD';
      final amt = ((it['amount'] as num?) ?? 0).toDouble();
      if (it['decision'] == 'verificado') {
        verifSums[cur] = (verifSums[cur] ?? 0) + amt;
      } else if (it['decision'] == 'no_encontrado') {
        noEncSums[cur] = (noEncSums[cur] ?? 0) + amt;
      } else {
        pendientes++;
        pendSums[cur] = (pendSums[cur] ?? 0) + amt;
      }
    }
    final totalSums = <String, double>{};
    for (final m in [verifSums, noEncSums, pendSums]) {
      for (final e in m.entries) totalSums[e.key] = (totalSums[e.key] ?? 0) + e.value;
    }
    String sumsLine(Map<String, double> sums) => sums.isEmpty ? fmtMoney(0, 'USD') : sums.entries.map((e) => fmtMoney(e.value, e.key)).join(' + ');
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        InkWell(
          onTap: () => setState(() => open ? _open.remove(id) : _open.add(id)),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(color: color.withValues(alpha: .12), borderRadius: BorderRadius.circular(20)),
                  child: Text(_statusLabel(status), style: TextStyle(color: color, fontWeight: FontWeight.w700, fontSize: 12)),
                ),
                const SizedBox(width: 10),
                Expanded(child: Text('Enlace #$id · $total ${total == 1 ? 'pago' : 'pagos'}', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5))),
                if (total > 0)
                  IconButton(
                    tooltip: 'Imprimir / exportar',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.print_outlined, size: 20),
                    onPressed: () => showZellePrintSheet(context, s, companyName: 'Diservenca', companyRif: 'J-40295034-9'),
                  ),
                Icon(open ? Icons.expand_less_rounded : Icons.expand_more_rounded),
              ]),
              const SizedBox(height: 6),
              Text(
                'Creado ${_dt.format(createdAt)}${createdBy != null ? ' por $createdBy' : ''}'
                '${submittedAt != null ? ' · Enviado ${_dt.format(submittedAt)}' : ''}'
                '${processedAt != null ? ' · Procesado ${_dt.format(processedAt)}${processedBy != null ? ' por $processedBy' : ''}' : ''}',
                style: const TextStyle(fontSize: 11.5, color: Color(0xFF6B6B66)),
              ),
              if (total > 0) ...[
                const SizedBox(height: 10),
                Table(
                  columnWidths: const {0: FlexColumnWidth(), 1: IntrinsicColumnWidth(), 2: IntrinsicColumnWidth()},
                  children: [
                    _breakdownRow('Pendiente', pendientes, sumsLine(pendSums), const Color(0xFF6B6B66), top: true),
                    _breakdownRow('Confirmado', verificados, sumsLine(verifSums), const Color(0xFF16A34A), top: true),
                    _breakdownRow('Rechazado', noEncontrados, sumsLine(noEncSums), const Color(0xFFC62828), top: true),
                    _breakdownRow('Total', total, sumsLine(totalSums), null, top: true, bold: true),
                  ],
                ),
              ],
            ]),
          ),
        ),
        if (open && items.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            child: Column(children: [
              const Divider(height: 1),
              const SizedBox(height: 8),
              for (final it in items) _itemRow(Map<String, dynamic>.from(it as Map)),
            ]),
          ),
        if (open && items.isEmpty) const Padding(padding: EdgeInsets.fromLTRB(12, 0, 12, 12), child: Text('Sin pagos en este enlace.', style: TextStyle(fontSize: 12))),
      ]),
    );
  }

  Widget _itemRow(Map<String, dynamic> it) {
    final decision = it['decision'] as String?;
    final verified = decision == 'verificado';
    final color = decision == null ? const Color(0xFF9E9E9E) : (verified ? const Color(0xFF16A34A) : const Color(0xFFC62828));
    final label = decision == null ? 'Sin marcar' : (verified ? 'Verificado' : 'No encontrado');
    final amount = ((it['amount'] as num?) ?? 0).toDouble();
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(color: Theme.of(context).colorScheme.surfaceContainerHighest.withValues(alpha: .35), borderRadius: BorderRadius.circular(10)),
      child: Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${it['account'] ?? 'Zelle'} · ${fmtMoney(amount, it['currency'] as String? ?? 'USD')}', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
            Text(
              [
                if (it['date'] != null) '${it['date']}',
                if ((it['sender'] as String?)?.isNotEmpty == true) 'de ${it['sender']}',
                if ((it['reference'] as String?)?.isNotEmpty == true) 'ref. ${it['reference']}',
              ].join(' · '),
              style: const TextStyle(fontSize: 11.5, color: Color(0xFF6B6B66)),
            ),
          ]),
        ),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(color: color.withValues(alpha: .12), borderRadius: BorderRadius.circular(8)),
          child: Text(label, style: TextStyle(color: color, fontWeight: FontWeight.w700, fontSize: 11.5)),
        ),
      ]),
    );
  }
}
