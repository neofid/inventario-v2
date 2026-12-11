import 'dart:convert';
import 'dart:typed_data';
import 'package:excel/excel.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../utils/pdf_text_stub.dart' if (dart.library.js_interop) '../utils/pdf_text_web.dart';
import '../providers/currency_provider.dart';
import '../services/supabase_service.dart';

const _ajusteIngresoConcepts = ['Interés bancario', 'Comisión devuelta', 'Error bancario corregido', 'Reverso de cargo', 'Depósito no identificado', 'Otro'];
const _ajusteEgresoConcepts = ['Comisión o impuesto bancario', 'Comisión de transferencia', 'Transferencia a otra cuenta propia', 'Pago de nómina u otro servicio', 'Otro'];

final _bs = NumberFormat('#,##0.00', 'es');
String _fb(num v) => 'Bs ${_bs.format(v)}';
String _err(Object e) => '$e'.replaceAll('PostgrestException(message: ', '').replaceAll(RegExp(r', code:.*'), '').replaceAll('Exception: ', '');

/// Lee el estado de cuenta (PDF, CSV o Excel con Fecha, Referencia, Descripción, Importe, Saldo). Devuelve null si el formato no sirve.
/// [pdfLinesHint]: si el PDF ya se leyó antes en esta misma importación (p. ej. para contar líneas), se reusan esas
/// líneas de texto en vez de volver a extraerlas del archivo -- el lector de PDF del navegador transfiere la
/// memoria del archivo a su worker la primera vez que lo lee, y una segunda lectura del mismo archivo puede fallar
/// en silencio (sin ningún error visible) porque esa memoria ya quedó vacía.
Future<List<Map<String, dynamic>>?> parseEstadoCuenta(Uint8List bytes, String fileName, {List<String>? pdfLinesHint}) async {
  final name = fileName.toLowerCase();
  if (name.endsWith('.pdf')) {
    final pdfLines = pdfLinesHint ?? await pdfTextLines(bytes);
    if (pdfLines == null) return null;
    final rows = _pdfRows(pdfLines);
    return rows.isEmpty ? null : rows;
  }
  List<List<String>> rows;
  try {
    if (name.endsWith('.xlsx') || name.endsWith('.xlsm')) {
      rows = _excelRows(bytes);
    } else if (name.endsWith('.xls')) {
      return null;
    } else {
      String text;
      try {
        text = utf8.decode(bytes);
      } catch (_) {
        text = latin1.decode(bytes);
      }
      rows = _csv(text);
    }
  } catch (_) {
    return null;
  }
  final lines = <Map<String, dynamic>>[];
  for (final c in rows) {
    if (c.length < 4) continue;
    final d = _date(c[0]);
    final imp = _num(c[3]);
    if (d == null || imp == null || c[1].trim().isEmpty) continue;
    lines.add({'fecha': d, 'ref': c[1].trim(), 'desc': c[2].trim(), 'importe': imp.abs(), 'tipo': imp < 0 ? 'egreso' : 'ingreso', 'saldo': c.length > 4 ? _num(c[4]) : null});
  }
  return lines.isEmpty ? null : lines;
}

/// Cada línea de texto del PDF es una fila: fecha(s), referencia (operación), descripción y, al final, el saldo
/// que queda después del movimiento (Provincial trae además una segunda fecha y un solo monto antes del saldo;
/// Bancamiga trae débito y crédito, uno de los dos en "0,00" -- en ambos casos esos montos del medio quedan
/// absorbidos dentro de la descripción capturada, sin problema, porque lo único que hace falta es el saldo).
/// Como el banco no dice en el texto si el monto fue un cargo o un abono, el importe y el tipo (ingreso/egreso)
/// se calculan comparando el saldo de cada línea con el de la anterior: si sube es ingreso, si baja es egreso.
List<Map<String, dynamic>> _pdfRows(List<String> lines) {
  final seedRe = RegExp(r'saldo\s*(anterior|inicial)\D*([\d.,]+)\s*$', caseSensitive: false);
  final re = RegExp(r'^(\d{1,2}[-/]\d{1,2}[-/]\d{4})\s+(\d{4,})\s+(.+?)\s+([\d.,]+)$');
  final out = <Map<String, dynamic>>[];
  double? prevSaldo;
  for (final raw in lines) {
    final seed = seedRe.firstMatch(raw.trim());
    if (seed != null) {
      prevSaldo = _num(seed.group(2)!);
      continue;
    }
    final m = re.firstMatch(raw.trim());
    if (m == null) continue;
    final d = _date(m.group(1)!);
    final saldo = _num(m.group(4)!);
    if (d == null || saldo == null || prevSaldo == null) {
      if (d != null && saldo != null) prevSaldo = saldo;
      continue;
    }
    final imp = (saldo - prevSaldo).abs();
    if (imp < 0.005) {
      prevSaldo = saldo;
      continue;
    }
    final tipo = saldo >= prevSaldo ? 'ingreso' : 'egreso';
    prevSaldo = saldo;
    out.add({'fecha': d, 'ref': m.group(2)!, 'desc': m.group(3)!.trim(), 'importe': imp, 'tipo': tipo, 'saldo': saldo});
  }
  return out;
}

List<List<String>> _csv(String text) {
  final rows = <List<String>>[];
  var row = <String>[];
  final sb = StringBuffer();
  var q = false;
  for (var i = 0; i < text.length; i++) {
    final c = text[i];
    if (q) {
      if (c == '"') {
        if (i + 1 < text.length && text[i + 1] == '"') {
          sb.write('"');
          i++;
        } else {
          q = false;
        }
      } else {
        sb.write(c);
      }
    } else if (c == '"') {
      q = true;
    } else if (c == ',' || c == ';') {
      row.add(sb.toString());
      sb.clear();
    } else if (c == '\n' || c == '\r') {
      if (c == '\r' && i + 1 < text.length && text[i + 1] == '\n') i++;
      row.add(sb.toString());
      sb.clear();
      if (row.any((x) => x.trim().isNotEmpty)) rows.add(row);
      row = <String>[];
    } else {
      sb.write(c);
    }
  }
  row.add(sb.toString());
  if (row.any((x) => x.trim().isNotEmpty)) rows.add(row);
  return rows;
}

/// Bancamiga escribe los montos "a la europea" (1.040.000,00: punto de miles, coma decimal) y Provincial
/// "a la americana" (733,185.14: coma de miles, punto decimal). El símbolo que aparece más cerca del final
/// es el separador decimal; el otro, si aparece, son los miles.
double? _num(String s) {
  var t = s.trim();
  if (t.isEmpty) return null;
  t = t.replaceAll(RegExp(r'[^\d,.\-]'), '');
  if (t.isEmpty) return null;
  final lastComma = t.lastIndexOf(',');
  final lastDot = t.lastIndexOf('.');
  if (lastComma > lastDot) {
    t = t.replaceAll('.', '').replaceAll(',', '.');
  } else if (lastDot > lastComma) {
    t = t.replaceAll(',', '');
  }
  return double.tryParse(t);
}

String? _date(String s) {
  final m = RegExp(r'^(\d{1,2})[-/](\d{1,2})[-/](\d{4})').firstMatch(s.trim());
  if (m == null) return null;
  return '${m.group(3)}-${m.group(2)!.padLeft(2, '0')}-${m.group(1)!.padLeft(2, '0')}';
}

List<List<String>> _excelRows(List<int> bytes) {
  final book = Excel.decodeBytes(bytes);
  String cell(CellValue? v) => switch (v) {
        null => '',
        IntCellValue(:final value) => '$value',
        DoubleCellValue(:final value) => value.toString().replaceAll('.', ','),
        DateCellValue(:final year, :final month, :final day) => '$day-$month-$year',
        DateTimeCellValue(:final year, :final month, :final day) => '$day-$month-$year',
        _ => v.toString(),
      };
  return [for (final s in book.tables.values) for (final r in s.rows) [for (final c in r) cell(c?.value)]];
}

/// Comisiones que el banco cobra por recibir ("COMIS. CR.I OB REC", "COM. PAGO MOVIL"): cada una se asigna al cobro que la causó.
/// Se muestra dentro de la conciliación del estado de cuenta en bolívares, con las mismas líneas del archivo.
class BankComisionesPanel extends StatefulWidget {
  final List<Map<String, dynamic>> lines;
  /// Banco del estado de cuenta que se está importando (p. ej. el de la cuenta elegida arriba, en "Conciliar
  /// estado de cuenta"), para que el selector de este panel arranque en el banco correcto en vez de adivinar.
  final String? initialBanco;
  const BankComisionesPanel({super.key, required this.lines, this.initialBanco});
  @override
  State<BankComisionesPanel> createState() => _BankComisionesPanelState();
}

class _BankComisionesPanelState extends State<BankComisionesPanel> {
  final Map<String, List<int>> _bancos = {}; // banco -> cuentas de pagos en Bs
  List<Map<String, dynamic>> _bankAccounts = []; // de getBankBalancesByAccount, para "Registrar como ajuste"
  String? _banco;
  bool _loading = true, _busy = false;
  String? _error;
  List<Map<String, dynamic>>? _items;
  List<Map<String, dynamic>>? _otros;
  final Set<String> _checked = {}; // ref de los ingresos marcados
  final Map<String, int> _pick = {}; // ref -> pago elegido (dudosos)

  List<Map<String, dynamic>> get _accountsForBanco =>
      _bankAccounts.where((a) => (_bancos[_banco] ?? const []).contains((a['payment_account_id'] as num).toInt())).toList();

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    try {
      final setup = await SupabaseService.getPaymentSetup();
      for (final m in setup.methods) {
        if (m.base != 'transferencia_ves') continue;
        for (final a in m.accounts) {
          final b = (a.bank ?? '').trim();
          if (b.isEmpty) continue;
          (_bancos[b] ??= []).add(a.id);
        }
      }
      final hint = widget.initialBanco?.toLowerCase();
      _banco = (hint == null ? null : _bancos.keys.where((k) => k.toLowerCase().contains(hint) || hint.contains(k.toLowerCase())).firstOrNull) ??
          _bancos.keys.where((k) => k.toLowerCase().contains('provincial')).firstOrNull ??
          _bancos.keys.firstOrNull;
      _bankAccounts = await SupabaseService.getBankBalancesByAccount();
    } catch (e) {
      _error = _err(e);
    }
    if (mounted) setState(() => _loading = false);
    if (_banco != null) await _preview();
  }

  Future<void> _preview() async {
    final banco = _banco;
    if (banco == null) return;
    setState(() {
      _busy = true;
      _error = null;
      _items = null;
      _otros = null;
    });
    try {
      final r = await SupabaseService.previewComisionesExtracto(banco: banco, accounts: _bancos[banco]!, lines: widget.lines);
      if (!mounted) return;
      setState(() {
        _items = r.items;
        _otros = r.otros;
        _checked
          ..clear()
          ..addAll(r.items.where((x) => x['estado'] == 'listo').map((x) => '${x['ref']}'));
        _pick.clear();
      });
    } catch (e) {
      if (mounted) setState(() => _error = _err(e));
    }
    if (mounted) setState(() => _busy = false);
  }

  int? _pagoOf(Map<String, dynamic> it) {
    final cands = [for (final c in (it['candidatos'] as List? ?? const [])) Map<String, dynamic>.from(c as Map)];
    if (it['estado'] == 'listo') return (cands.first['pago_id'] as num).toInt();
    return _pick['${it['ref']}'];
  }

  List<Map<String, dynamic>> get _toApply => [
        for (final it in _items ?? const <Map<String, dynamic>>[])
          if (_checked.contains('${it['ref']}') && _pagoOf(it) != null && (it['estado'] == 'listo' || it['estado'] == 'dudoso')) it,
      ];

  Future<void> _apply() async {
    final sel = _toApply;
    if (sel.isEmpty) return;
    final total = sel.fold<double>(0, (s, x) => s + (x['comision'] as num).toDouble());
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Aplicar comisiones'),
        content: Text('Se asignan ${sel.length} comisiones (${_fb(total)}) a sus cobros. El saldo de Bancos baja por ese monto; la deuda del cliente no cambia.'),
        actions: [TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancelar')), FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Aplicar'))],
      ),
    );
    if (ok != true) return;
    setState(() => _busy = true);
    try {
      final r = await SupabaseService.aplicarComisionesExtracto(banco: _banco!, items: [
        for (final it in sel) {'pago_id': _pagoOf(it), 'ref': it['ref'], 'fecha': it['fecha'], 'descripcion': it['descripcion'], 'importe': it['importe'], 'comision_ref': it['comision_ref'], 'comision_desc': it['comision_desc'], 'comision': it['comision']},
      ]);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('${r['aplicadas']} comisiones aplicadas${(r['omitidas'] as num? ?? 0) > 0 ? ' · ${r['omitidas']} omitidas' : ''}')));
      await _preview();
      return;
    } catch (e) {
      if (mounted) setState(() => _error = _err(e));
    }
    if (mounted) setState(() => _busy = false);
  }

  /// Un ingreso con comisión que no es un cobro de cliente (p. ej. un interés que pagó el banco): en vez de ir
  /// aparte a "Registrar ajuste" dos veces, se registra el ingreso y la comisión de una sola vez, con la fecha
  /// real del extracto.
  Future<void> _registerAjuste(Map<String, dynamic> it) async {
    final accounts = _accountsForBanco;
    if (accounts.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No se encontró la cuenta de banco para registrar el ajuste.')));
      return;
    }
    var chosen = accounts.first;
    var concept = _ajusteIngresoConcepts.first;
    final conceptCtrl = TextEditingController(text: concept);
    final rateCtrl = TextEditingController(text: context.read<CurrencyProvider>().vesRate.toStringAsFixed(2));
    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: const Text('Registrar como ajuste'),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Ingreso ${_fb(it['importe'] as num)} · comisión ${_fb(it['comision'] as num)} · ${(it['fecha'] as String).split('-').reversed.join('/')}',
                  style: const TextStyle(fontSize: 12.5)),
              const SizedBox(height: 12),
              if (accounts.length > 1)
                DropdownButtonFormField<Map<String, dynamic>>(
                  initialValue: chosen,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Cuenta destino', border: OutlineInputBorder()),
                  items: [for (final a in accounts) DropdownMenuItem(value: a, child: Text('${a['label']}', overflow: TextOverflow.ellipsis))],
                  onChanged: (v) => setD(() => chosen = v ?? chosen),
                ),
              if (accounts.length > 1) const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: concept,
                decoration: const InputDecoration(labelText: 'Concepto del ingreso', border: OutlineInputBorder(), helperText: 'Así se verá agrupado en Resumen Financiero'),
                items: [for (final c in _ajusteIngresoConcepts) DropdownMenuItem(value: c, child: Text(c))],
                onChanged: (v) => setD(() {
                  concept = v ?? concept;
                  conceptCtrl.text = concept == 'Otro' ? '' : concept;
                }),
              ),
              if (concept == 'Otro') ...[
                const SizedBox(height: 12),
                TextField(controller: conceptCtrl, decoration: const InputDecoration(labelText: 'Concepto (escríbelo)', border: OutlineInputBorder())),
              ],
              const SizedBox(height: 12),
              TextField(controller: rateCtrl, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'Tasa (Bs por USD)', border: OutlineInputBorder())),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Registrar')),
          ],
        ),
      ),
    );
    if (result != true || !mounted) return;
    final rate = double.tryParse(rateCtrl.text.trim().replaceAll(',', '.'));
    if (rate == null || rate <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Pon la tasa para convertir a dólares.')));
      return;
    }
    if (conceptCtrl.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Escribe un concepto para el ingreso.')));
      return;
    }
    setState(() => _busy = true);
    try {
      await SupabaseService.aplicarAjusteExtracto(
        banco: _banco!,
        account: chosen['account'] as String,
        paymentAccountId: (chosen['payment_account_id'] as num).toInt(),
        currency: 'VES',
        rate: rate,
        ref: '${it['ref']}',
        fecha: it['fecha'] as String,
        descripcion: '${it['descripcion']}',
        importe: (it['importe'] as num).toDouble(),
        conceptoIngreso: conceptCtrl.text.trim(),
        comisionRef: '${it['comision_ref']}',
        comisionDesc: '${it['comision_desc']}',
        comision: (it['comision'] as num).toDouble(),
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Ajuste registrado: ingreso y comisión guardados en Bancos.')));
      await _preview();
      return;
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_err(e))));
    }
    if (mounted) setState(() => _busy = false);
  }

  /// Un movimiento del extracto que no se emparejó con ninguna comisión (p. ej. un depósito, un traspaso, un
  /// impuesto o una comisión de transferencia): se registra solo, de un lado (ingreso o egreso), con la fecha real.
  Future<void> _registerOtro(Map<String, dynamic> it) async {
    final accounts = _accountsForBanco;
    if (accounts.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No se encontró la cuenta de banco para registrar el movimiento.')));
      return;
    }
    final tipo = '${it['tipo']}';
    final opciones = tipo == 'egreso' ? _ajusteEgresoConcepts : _ajusteIngresoConcepts;
    var chosen = accounts.first;
    var concept = opciones.first;
    final conceptCtrl = TextEditingController(text: concept);
    final rateCtrl = TextEditingController(text: context.read<CurrencyProvider>().vesRate.toStringAsFixed(2));
    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: Text(tipo == 'egreso' ? 'Registrar como egreso' : 'Registrar como ingreso'),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${_fb(it['importe'] as num)} · ${it['descripcion']} · ${(it['fecha'] as String).split('-').reversed.join('/')}', style: const TextStyle(fontSize: 12.5)),
              const SizedBox(height: 12),
              if (accounts.length > 1)
                DropdownButtonFormField<Map<String, dynamic>>(
                  initialValue: chosen,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Cuenta destino', border: OutlineInputBorder()),
                  items: [for (final a in accounts) DropdownMenuItem(value: a, child: Text('${a['label']}', overflow: TextOverflow.ellipsis))],
                  onChanged: (v) => setD(() => chosen = v ?? chosen),
                ),
              if (accounts.length > 1) const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: concept,
                decoration: const InputDecoration(labelText: 'Concepto', border: OutlineInputBorder(), helperText: 'Así se verá agrupado en Resumen Financiero'),
                items: [for (final c in opciones) DropdownMenuItem(value: c, child: Text(c))],
                onChanged: (v) => setD(() {
                  concept = v ?? concept;
                  conceptCtrl.text = concept == 'Otro' ? '' : concept;
                }),
              ),
              if (concept == 'Otro') ...[
                const SizedBox(height: 12),
                TextField(controller: conceptCtrl, decoration: const InputDecoration(labelText: 'Concepto (escríbelo)', border: OutlineInputBorder())),
              ],
              const SizedBox(height: 12),
              TextField(controller: rateCtrl, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'Tasa (Bs por USD)', border: OutlineInputBorder())),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Registrar')),
          ],
        ),
      ),
    );
    if (result != true || !mounted) return;
    final rate = double.tryParse(rateCtrl.text.trim().replaceAll(',', '.'));
    if (rate == null || rate <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Pon la tasa para convertir a dólares.')));
      return;
    }
    if (conceptCtrl.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Escribe un concepto.')));
      return;
    }
    setState(() => _busy = true);
    try {
      await SupabaseService.registrarMovimientoExtracto(
        banco: _banco!,
        account: chosen['account'] as String,
        paymentAccountId: (chosen['payment_account_id'] as num).toInt(),
        currency: 'VES',
        rate: rate,
        ref: '${it['ref']}',
        fecha: it['fecha'] as String,
        descripcion: '${it['descripcion']}',
        importe: (it['importe'] as num).toDouble(),
        tipo: tipo,
        concepto: conceptCtrl.text.trim(),
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Movimiento registrado en Bancos.')));
      await _preview();
      return;
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_err(e))));
    }
    if (mounted) setState(() => _busy = false);
  }

  /// Marca la línea como revisada sin crear ningún movimiento (p. ej. un traspaso entre cuentas propias que ya
  /// se registró por otro lado), para que no se vuelva a ofrecer la próxima vez que se suba el mismo estado de cuenta.
  Future<void> _markReviewed(Map<String, dynamic> it) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Marcar como revisado'),
        content: const Text('No se crea ningún movimiento en Bancos: solo se deja de mostrar esta línea la próxima vez que se importe este estado de cuenta.'),
        actions: [TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancelar')), FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Marcar'))],
      ),
    );
    if (ok != true) return;
    setState(() => _busy = true);
    try {
      await SupabaseService.marcarExtractoRevisado(banco: _banco!, ref: '${it['ref']}', fecha: it['fecha'] as String, descripcion: '${it['descripcion']}', importe: (it['importe'] as num).toDouble(), tipo: '${it['tipo']}');
      if (!mounted) return;
      await _preview();
      return;
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_err(e))));
    }
    if (mounted) setState(() => _busy = false);
  }

  /// El PDF no marca dónde termina el concepto y empiezan las columnas de CARGOS/ABONOS/fecha de al lado: todo
  /// eso queda pegado dentro de la descripción capturada (ver comentario de `_pdfRows`). Aquí se separa de nuevo,
  /// quitando del final cualquier token que sea una fecha o un monto, para no mostrarlo todo corrido.
  ({String concepto, List<String> extra}) _splitDesc(String desc) {
    final tokenRe = RegExp(r'(\d{1,2}[-/]\d{1,2}[-/]\d{4}|\d[\d.,]*\d|\d)$');
    var rest = desc.trim();
    final extra = <String>[];
    while (rest.isNotEmpty) {
      final m = tokenRe.firstMatch(rest);
      if (m == null) break;
      extra.insert(0, m.group(0)!);
      rest = rest.substring(0, m.start).trim();
    }
    return (concepto: rest.isEmpty ? desc.trim() : rest, extra: rest.isEmpty ? const [] : extra);
  }

  Widget _otroTile(Map<String, dynamic> it) {
    final tipo = '${it['tipo']}';
    final color = tipo == 'egreso' ? Colors.red.shade700 : Colors.green.shade700;
    final desc = _splitDesc('${it['descripcion']}');
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${tipo == 'egreso' ? '-' : '+'}${_fb(it['importe'] as num)}  ·  ${desc.concepto}${desc.extra.isNotEmpty ? '  |  ${desc.extra.join('  |  ')}' : ''}', style: TextStyle(fontWeight: FontWeight.w700, color: color)),
          Text('${(it['fecha'] as String).split('-').reversed.join('/')} · operación ${it['ref']}', style: const TextStyle(fontSize: 12)),
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Wrap(spacing: 8, children: [
              OutlinedButton.icon(
                onPressed: _busy ? null : () => _registerOtro(it),
                icon: const Icon(Icons.add_card_rounded, size: 16),
                label: Text(tipo == 'egreso' ? 'Registrar como egreso' : 'Registrar como ingreso'),
              ),
              TextButton.icon(
                onPressed: _busy ? null : () => _markReviewed(it),
                icon: const Icon(Icons.visibility_outlined, size: 16),
                label: const Text('Marcar como revisado'),
              ),
            ]),
          ),
        ]),
      ),
    );
  }

  Widget _tile(Map<String, dynamic> it) {
    final ref = '${it['ref']}';
    final est = '${it['estado']}';
    final cands = [for (final c in (it['candidatos'] as List? ?? const [])) Map<String, dynamic>.from(c as Map)];
    final selectable = est == 'listo' || est == 'dudoso';
    final cand = est == 'listo' ? cands.first : cands.where((c) => (c['pago_id'] as num).toInt() == _pick[ref]).firstOrNull;
    final desc = _splitDesc('${it['descripcion']}');
    final rifExtracto = (it['rif_extracto'] as String?)?.trim();
    String who(Map<String, dynamic> c) {
      final rif = (c['rif'] as String?)?.trim();
      return 'factura ${c['factura'] ?? ''} · ${c['cliente']}${rif != null && rif.isNotEmpty ? ' · $rif' : ''}';
    }
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (selectable)
            Checkbox(value: _checked.contains(ref), onChanged: (v) => setState(() => v == true ? _checked.add(ref) : _checked.remove(ref)))
          else
            const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${_fb(it['importe'] as num)}  ·  ${desc.concepto}${desc.extra.isNotEmpty ? '  |  ${desc.extra.join('  |  ')}' : ''}', style: const TextStyle(fontWeight: FontWeight.w700)),
              Text('${(it['fecha'] as String).split('-').reversed.join('/')} · operación $ref · comisión ${_fb(it['comision'] as num)} (${(it['pct'] as num).toStringAsFixed(2)} %)', style: const TextStyle(fontSize: 12)),
              if (cand != null) Text('Cobro: ${who(cand)}', style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
              if (rifExtracto != null && rifExtracto.isNotEmpty && cand == null)
                Text('Cédula/RIF en el extracto: $rifExtracto', style: TextStyle(fontSize: 12, color: Colors.blueGrey.shade700)),
              if (est == 'dudoso' && cands.length > 1)
                DropdownButton<int>(
                  isExpanded: true,
                  hint: const Text('Elige el cobro'),
                  value: _pick[ref],
                  items: [for (final c in cands) DropdownMenuItem(value: (c['pago_id'] as num).toInt(), child: Text('${who(c)} · ${(c['fecha'] as String).split('-').reversed.join('/')}', overflow: TextOverflow.ellipsis))],
                  onChanged: (v) => setState(() {
                    if (v != null) {
                      _pick[ref] = v;
                      _checked.add(ref);
                    }
                  }),
                ),
              if (est == 'dudoso' && cands.length == 1) Padding(padding: const EdgeInsets.only(top: 2), child: Row(children: [
                TextButton(onPressed: () => setState(() {
                  _pick[ref] = (cands.first['pago_id'] as num).toInt();
                  _checked.add(ref);
                }), child: const Text('Usar este cobro')),
              ])),
              if ((it['nota'] ?? '').toString().isNotEmpty) Text('${it['nota']}', style: TextStyle(fontSize: 12, color: Colors.orange.shade800)),
              if (est == 'sin_cobro')
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: OutlinedButton.icon(
                    onPressed: _busy ? null : () => _registerAjuste(it),
                    icon: const Icon(Icons.add_card_rounded, size: 16),
                    label: const Text('Registrar como ajuste (ingreso + comisión)'),
                  ),
                ),
            ]),
          ),
        ]),
      ),
    );
  }

  Widget _section(String title, String estado, {String? hint}) {
    final list = (_items ?? const <Map<String, dynamic>>[]).where((x) => x['estado'] == estado).toList();
    if (list.isEmpty) return const SizedBox.shrink();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(padding: const EdgeInsets.only(top: 14, bottom: 4), child: Text('$title (${list.length})', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14))),
      if (hint != null) Padding(padding: const EdgeInsets.only(bottom: 4), child: Text(hint, style: const TextStyle(fontSize: 12))),
      for (final it in list) _tile(it),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const Padding(padding: EdgeInsets.all(20), child: Center(child: CircularProgressIndicator()));
    final sel = _toApply;
    final total = sel.fold<double>(0, (s, x) => s + (x['comision'] as num).toDouble());
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Divider(height: 32),
      const Text('Comisiones del banco por recibir', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 16)),
      const SizedBox(height: 4),
      const Text('Cada comisión (COMIS. CR.I OB REC, COM. PAGO MOVIL) se asigna al cobro que la causó. El saldo de Bancos baja por ese monto; la deuda del cliente no cambia.', style: TextStyle(fontSize: 12.5)),
      const SizedBox(height: 8),
      if (_bancos.isEmpty)
        const Text('No hay cuentas en bolívares con banco configurado.')
      else
        DropdownButtonFormField<String>(
          isExpanded: true,
          initialValue: _banco,
          decoration: const InputDecoration(labelText: 'Banco del estado de cuenta'),
          items: [for (final b in _bancos.keys) DropdownMenuItem(value: b, child: Text(b))],
          onChanged: _busy
              ? null
              : (v) {
                  _banco = v;
                  _preview();
                },
        ),
      if (_busy) const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator())),
      if (_error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_error!, style: const TextStyle(color: Colors.red))),
      if (_items != null && _items!.isEmpty && (_otros == null || _otros!.isEmpty)) const Padding(padding: EdgeInsets.all(12), child: Text('No encontré movimientos sin registrar en ese archivo.')),
      if (_items != null) ...[
        _section('Listos para aplicar', 'listo', hint: 'Cobro único con el mismo monto y fecha cercana.'),
        _section('Para revisar', 'dudoso'),
        _section('Sin cobro registrado', 'sin_cobro', hint: 'Entró dinero al banco y no hay un cobro con ese monto: regístralo en Cobranza o revisa si es de otra cuenta.'),
        _section('Ya tenían la comisión', 'ya_aplicada'),
        _section('Ya importadas antes', 'ya_importada'),
      ],
      if (_otros != null && _otros!.isNotEmpty) ...[
        Padding(padding: const EdgeInsets.only(top: 14, bottom: 4), child: Text('Otros movimientos del extracto (${_otros!.length})', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14))),
        const Padding(
          padding: EdgeInsets.only(bottom: 4),
          child: Text('Todo lo demás del estado de cuenta que todavía no se había registrado (depósitos, traspasos, impuestos, comisiones de transferencia, etc.). Decide línea por línea.', style: TextStyle(fontSize: 12)),
        ),
        for (final it in _otros!) _otroTile(it),
      ],
      if (_items != null && sel.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: SizedBox(width: double.infinity, child: FilledButton.icon(onPressed: _busy ? null : _apply, icon: const Icon(Icons.check), label: Text('Aplicar ${sel.length} comisiones · ${_fb(total)}'))),
        ),
    ]);
  }
}
