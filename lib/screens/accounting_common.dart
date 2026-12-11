import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

final _fmt = NumberFormat('#,##0.00', 'es');
final _dfmt = DateFormat('dd/MM/yyyy');
final _iso = DateFormat('yyyy-MM-dd');

String am(num v) => _fmt.format(v);
double an(dynamic v) => (v as num?)?.toDouble() ?? 0;
DateTime? apd(dynamic v) => v == null ? null : DateTime.tryParse('$v');
String adate(dynamic v) {
  final d = apd(v);
  return d == null ? '' : _dfmt.format(d);
}

String aiso(DateTime d) => _iso.format(d);
String adm(DateTime d) => _dfmt.format(d);

/// Datos que comparten las pestañas de Contabilidad.
class AcctShared {
  final List<Map<String, dynamic>> accounts;
  final Map<String, dynamic> settings;
  final Future<void> Function() reload;
  final ValueNotifier<int> tick;
  const AcctShared({required this.accounts, required this.settings, required this.reload, required this.tick});

  DateTime? get start => apd(settings['start_date']);
  Map<String, dynamic>? account(int? id) {
    for (final a in accounts) {
      if (a['id'] == id) return a;
    }
    return null;
  }

  /// Nivel de la cuenta según su código (1 = grupo principal).
  static int depth(String code) => '.'.allMatches(code).length;
}

const kindLabels = {'auto': 'Automático', 'manual': 'Manual', 'apertura': 'Apertura', 'reversal': 'Anulación'};
const typeLabels = {'activo': 'Activo', 'pasivo': 'Pasivo', 'patrimonio': 'Patrimonio', 'ingreso': 'Ingreso', 'costo': 'Costo', 'gasto': 'Gasto'};

/// Selector de cuenta contable con búsqueda por código o nombre.
class AccountPicker extends StatelessWidget {
  final List<Map<String, dynamic>> accounts;
  final int? value;
  final ValueChanged<int?> onChanged;
  final bool onlyPostable;
  final String label;
  final double? width;
  const AccountPicker({super.key, required this.accounts, required this.value, required this.onChanged, this.onlyPostable = true, this.label = 'Cuenta', this.width});

  @override
  Widget build(BuildContext context) {
    final items = [for (final a in accounts) if (!onlyPostable || (a['postable'] == true && a['active'] == true)) a];
    return DropdownMenu<int>(
      key: ValueKey('acc-$value-$onlyPostable'),
      initialSelection: value,
      enableFilter: true,
      requestFocusOnTap: true,
      label: Text(label),
      width: width,
      expandedInsets: width == null ? EdgeInsets.zero : null,
      menuHeight: 320,
      inputDecorationTheme: const InputDecorationTheme(isDense: true, border: OutlineInputBorder(), contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 10)),
      dropdownMenuEntries: [for (final a in items) DropdownMenuEntry(value: (a['id'] as num).toInt(), label: '${a['code']} · ${a['name']}')],
      onSelected: onChanged,
    );
  }
}

/// Botón de fecha compacto con opción de borrarla.
class DateBtn extends StatelessWidget {
  final String label;
  final DateTime? date;
  final ValueChanged<DateTime?> onChanged;
  final bool clearable;
  const DateBtn({super.key, required this.label, required this.date, required this.onChanged, this.clearable = true});

  @override
  Widget build(BuildContext context) {
    return OutlinedButton.icon(
      style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact, padding: const EdgeInsets.symmetric(horizontal: 10)),
      icon: const Icon(Icons.event_rounded, size: 17),
      label: Row(mainAxisSize: MainAxisSize.min, children: [
        Text(date == null ? label : '$label ${adm(date!)}', style: const TextStyle(fontSize: 12.5)),
        if (clearable && date != null) ...[
          const SizedBox(width: 6),
          InkWell(onTap: () => onChanged(null), child: const Icon(Icons.close_rounded, size: 15)),
        ],
      ]),
      onPressed: () async {
        final now = DateTime.now();
        final d = await showDatePicker(context: context, initialDate: date ?? now, firstDate: DateTime(2020), lastDate: DateTime(now.year + 2));
        if (d != null) onChanged(d);
      },
    );
  }
}

void acctSnack(BuildContext context, String msg) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
