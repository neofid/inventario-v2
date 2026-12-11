import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;
import '../models/cobranza.dart';
import '../screens/cobranza_register_screen.dart' show fmtMoney;
import '../services/cobranza_watcher.dart';
import 'package:provider/provider.dart';
import '../providers/currency_provider.dart';
import '../services/supabase_service.dart';
import '../services/role_session.dart';
import '../screens/entregas_recibos_screen.dart';
import 'role_sidebar_shell.dart' show pushRoleScreen;
import '../utils/entrega_receipt_pdf.dart';
import '../utils/thousands_formatter.dart';
import '../utils/cash_denominations.dart';
import 'bill_breakdown_field.dart';
import 'product_gallery.dart';

String _err(Object e) => (e is PostgrestException ? e.message : '$e').replaceFirst(RegExp(r'^Exception: '), '');

Map<String, int> _asJson(Map<int, int> m) => {for (final e in m.entries) e.key.toString(): e.value};

/// Conteo a medias de una entrega de efectivo: se guarda solo (en este equipo) para no perderlo si se cierra el cuadro.
String _draftKey(int sellerId) => 'cash_receive_draft_$sellerId';

Future<Map<String, dynamic>?> _loadDraft(int sellerId) async {
  try {
    final raw = (await SharedPreferences.getInstance()).getString(_draftKey(sellerId));
    return raw == null ? null : jsonDecode(raw) as Map<String, dynamic>;
  } catch (_) {
    return null;
  }
}

Future<void> _saveDraft(int sellerId, Set<int> selected, Map<int, int> usd, Map<int, int> cop, String note) async {
  try {
    final prefs = await SharedPreferences.getInstance();
    if (usd.isEmpty && cop.isEmpty && note.trim().isEmpty) {
      await prefs.remove(_draftKey(sellerId));
    } else {
      await prefs.setString(_draftKey(sellerId), jsonEncode({'sel': selected.toList(), 'usd': _asJson(usd), 'cop': _asJson(cop), 'note': note}));
    }
  } catch (_) {}
}

Future<void> _clearDraft(int sellerId) async {
  try {
    await (await SharedPreferences.getInstance()).remove(_draftKey(sellerId));
  } catch (_) {}
}

Map<int, int> _countsFrom(Object? j) => {for (final e in ((j as Map?) ?? const {}).entries) int.parse('${e.key}'): (e.value as num).toInt()};

String _fdt(DateTime d) {
  final l = d.toLocal();
  String t(int n) => n.toString().padLeft(2, '0');
  return '${t(l.day)}/${t(l.month)}/${l.year} ${t(l.hour)}:${t(l.minute)}';
}

/// Detalle de un cobro en efectivo en tránsito: de qué pedido es, cuánto, quién lo cobró y las fotos de los billetes.
Future<void> _showCobroDetail(BuildContext context, CobranzaPago p, [List<PagoEdit> edits = const []]) {
  Widget row(String k, String v) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(width: 120, child: Text(k, style: const TextStyle(fontSize: 12.5, color: Color(0xFF6B6B66)))),
          Expanded(child: Text(v, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600))),
        ]),
      );
  return showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text('Pedido #${p.saleNumber ?? p.cuentaId}'),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            row('Cliente', p.clientName),
            if ((p.sellerName ?? '').isNotEmpty) row('Vendedor', p.sellerName!),
            row('Registrado', _fdt(p.createdAt)),
            row('Monto cobrado', fmtMoney(p.amount, p.currency)),
            if (p.currency != 'USD') row('Equivale a', '${fmtMoney(p.amountUsd, 'USD')} (tasa ${p.rate})'),
            if (p.invoiceTotal > 0) row('Factura', 'Total ${fmtMoney(p.invoiceTotal, 'USD')} · pagado ${fmtMoney(p.invoicePaid, 'USD')}'),
            if (p.invoices.length > 1)
              row('Cubre', p.invoices.map((i) => '#${i.saleNumber ?? i.cuentaId} (${fmtMoney(i.usd, 'USD')})').join(', ')),
            if (p.excessAppliedText != null) row('Excedente aplicado', p.excessAppliedText!),
            if (p.creditShown > 0.004) row('Quedó a favor', fmtMoney(p.creditShown, 'USD')),
            if ((p.note ?? '').trim().isNotEmpty) row('Nota', p.note!),
            for (final e in edits) row('Corrección', e.text),
            const SizedBox(height: 10),
            if (p.photos.isEmpty)
              const Text('Sin fotos de los billetes.', style: TextStyle(fontSize: 12.5, color: Color(0xFF6B6B66)))
            else ...[
              const Text('Fotos de los billetes', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
              const SizedBox(height: 6),
              Wrap(spacing: 8, runSpacing: 8, children: [
                for (var i = 0; i < p.photos.length; i++)
                  InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: () => showProductGallery(ctx, name: 'Billetes cobrados', urls: p.photos, subtitle: p.clientName, initialIndex: i),
                    child: Container(
                      width: 120,
                      height: 120,
                      decoration: BoxDecoration(borderRadius: BorderRadius.circular(10), border: Border.all(color: const Color(0xFFFFD2A8), width: 1.5)),
                      clipBehavior: Clip.antiAlias,
                      child: Image.network(p.photos[i], fit: BoxFit.cover, errorBuilder: (_, __, ___) => const Center(child: Icon(Icons.image_not_supported_outlined))),
                    ),
                  ),
              ]),
            ],
          ]),
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cerrar'))],
    ),
  );
}

/// Recibir el efectivo que entrega un vendedor: se marcan los cobros, se cuentan los billetes por denominación y se
/// compara con lo cobrado. Si falta dinero, la diferencia queda como deuda del vendedor hasta que la salde.
/// El conteo se guarda solo: si se cierra el cuadro, al volver a abrirlo sigue ahí (o se descarta con "Descartar conteo").
/// Devuelve true si se registró la entrega.
Future<bool?> showReceiveCashDialog(
  BuildContext context, {
  required int sellerId,
  required String sellerName,
  required List<CobranzaPago> transit,
  /// Se llama después de rechazar un cobro (para que la pantalla de atrás se refresque).
  VoidCallback? onChanged,
}) async {
  final allTransit = List<CobranzaPago>.of(transit);
  final rejectedIds = <int>{};
  final loaded = await (
    _loadDraft(sellerId),
    SupabaseService.getCobranzaRates().then<double?>((r) => r.cop).catchError((_) => null),
    SupabaseService.getPagoEdits([for (final p in transit) p.id]).catchError((_) => <int, List<PagoEdit>>{}),
  ).wait;
  final draft = loaded.$1;
  final edits = loaded.$3; // correcciones de cada cobro (motivo, quién y cuándo)
  final copRate = loaded.$2; // pesos por dólar de la empresa: con ella se calcula el vuelto
  if (!context.mounted) return null;
  var changeMode = 'cop'; // vuelto del sobrante en dólares: 'cop' pesos · 'usd' dólares · 'mix' combinado · 'none' sin vuelto
  var mixUsd = 0; // dólares enteros que se dan en el vuelto combinado (el resto va en pesos)
  final mixCtrl = TextEditingController();
  var mixCop = -1; // pesos del vuelto combinado escritos a mano (-1: se calculan solos con lo que falta)
  final mixCopCtrl = TextEditingController();
  var chgUsd = <int, int>{}; // billetes de dólares que se dan de vuelto
  var chgCop = <int, int>{}; // billetes y monedas de pesos que se dan de vuelto
  final ids = {for (final p in transit) p.id};
  var listOpen = true; // lista de cobros a marcar: se recoge sola al empezar a contar billetes y se puede abrir de nuevo
  final collapsedDays = <String>{}; // días contraídos en la lista
  var selected = <int>{}; // nada marcado de entrada: quien recibe va tildando cada cobro a medida que lo recibe
  final noteCtrl = TextEditingController();
  var usdCounts = <int, int>{};
  var copCounts = <int, int>{};
  var restored = false;
  if (draft != null) {
    final sel = {for (final x in (draft['sel'] as List? ?? const [])) (x as num).toInt()}.intersection(ids);
    if (sel.isNotEmpty) selected = sel;
    usdCounts = _countsFrom(draft['usd']);
    copCounts = _countsFrom(draft['cop']);
    noteCtrl.text = draft['note'] as String? ?? '';
    restored = usdCounts.isNotEmpty || copCounts.isNotEmpty || noteCtrl.text.isNotEmpty;
  }
  final startUsd = Map<int, int>.of(usdCounts), startCop = Map<int, int>.of(copCounts);
  noteCtrl.addListener(() => _saveDraft(sellerId, selected, usdCounts, copCounts, noteCtrl.text));
  // pantalla completa (no un cuadro): hay mucha información y así se ve y se maneja con más comodidad
  return Navigator.of(context).push<bool>(MaterialPageRoute<bool>(
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setD) {
        final cs = Theme.of(ctx).colorScheme;
        final transit = [for (final p in allTransit) if (!rejectedIds.contains(p.id)) p];
        final ids = {for (final p in transit) p.id};
        Future<void> rejectOne(CobranzaPago p) async {
          final ok = await _rejectCashDialog(ctx, p);
          if (ok != true) return;
          setD(() {
            rejectedIds.add(p.id);
            selected.remove(p.id);
          });
          onChanged?.call();
          if (ctx.mounted) {
            ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(content: Text('Cobro de ${p.clientName} rechazado: el vendedor lo verá como rechazado y deberá cargarlo de nuevo.')));
          }
        }

        final chosen = transit.where((p) => selected.contains(p.id)).toList();
        final expUsd = chosen.where((p) => p.currency == 'USD').fold<double>(0, (s, p) => s + p.amount);
        final expCop = chosen.where((p) => p.currency == 'COP').fold<double>(0, (s, p) => s + p.amount);
        // si ninguno de los cobros marcados es de esa moneda, su sección desaparece: se descarta lo que se había contado
        final hasRate = copRate != null && copRate > 0;
        final anyChosen = chosen.isNotEmpty;
        if (!anyChosen || (!hasRate && expUsd <= 0)) usdCounts = {};
        if (!anyChosen || (!hasRate && expCop <= 0)) copCounts = {};
        final cntUsd = breakdownTotal(usdCounts);
        final cntCop = breakdownTotal(copCounts);
        final dUsd = cntUsd - expUsd;
        final dCop = cntCop - expCop;
        // vuelto: lo que sobra en dólares se devuelve en pesos (la caja de dólares no tiene monedas pequeñas), redondeado a 50 pesos
        // se compara el VALOR TOTAL (dólares + pesos a la tasa del día): el vendedor pudo dar vuelto en otra moneda por el camino
        const tolUsd = 2.0; // sobrante que se acepta sin vuelto
        final diffVal = hasRate ? (((dUsd + dCop / copRate) * 100).round() / 100) : (dUsd * 100).round() / 100;
        final surplusUsd = diffVal;
        final canChange = anyChosen && surplusUsd > tolUsd + 0.009;
        final floorS = surplusUsd.floor();
        if (canChange && !hasRate && (changeMode == 'cop' || changeMode == 'mix')) changeMode = 'usd'; // sin tasa en pesos solo se puede dar en dólares
        if (canChange && floorS < 1 && changeMode == 'usd') changeMode = hasRate ? 'cop' : 'none';
        // el vuelto: dólares enteros y/o pesos (a la tasa, múltiplos de 50); los centavos que queden (menos de $1) quedan como sobrante de la caja
        final usdPart = !canChange ? 0 : switch (changeMode) { 'usd' => floorS, 'mix' => mixUsd.clamp(0, floorS), _ => 0 };
        final restUsd = !canChange ? 0.0 : (surplusUsd - usdPart);
        final autoCop = (hasRate && restUsd > 0.004) ? ((restUsd * copRate / 50).round() * 50).toDouble() : 0.0;
        final copPart = (!canChange || !hasRate || changeMode == 'usd' || changeMode == 'none')
            ? 0.0
            : (changeMode == 'mix' && mixCop >= 0 ? (mixCop ~/ 50 * 50).toDouble() : autoCop);
        final useChange = canChange && changeMode != 'none' && (usdPart > 0 || copPart > 0);
        // lo que falta devolver (negativo: se devuelve de más). Debe quedar por debajo de $1 (esos centavos quedan como sobrante de la caja)
        final leftover = !useChange ? 0.0 : surplusUsd - usdPart - (hasRate ? copPart / copRate : 0);
        final changeOk = !useChange || (leftover < 1 && leftover > -(50 / (hasRate ? copRate : 1)) - 0.009);
        if (usdPart <= 0) chgUsd = {};
        if (copPart <= 0) chgCop = {};
        final chgUsdOk = usdPart <= 0 || (breakdownTotal(chgUsd) - usdPart).abs() < 0.009;
        final chgCopOk = copPart <= 0 || (breakdownTotal(chgCop) - copPart).abs() < 0.009;
        final tolOk = diffVal >= -0.009 && diffVal <= tolUsd + 0.009 && (hasRate || dCop.abs() < 0.01);
        final match = useChange || tolOk;
        final short = !useChange && diffVal < -0.009;
        _saveDraft(sellerId, selected, usdCounts, copCounts, noteCtrl.text); // cada cambio queda guardado
        final hasDraft = usdCounts.isNotEmpty || copCounts.isNotEmpty || noteCtrl.text.trim().isNotEmpty;
        Widget section(String cur, double exp, double cnt, double d, ValueChanged<Map<int, int>> onChanged) {
          return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const SizedBox(height: 10),
            Text('${cur == 'USD' ? 'Dólares' : 'Pesos'}: esperado ${fmtMoney(exp, cur)}', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5)),
            BillBreakdownField(key: ValueKey('bill$cur'), currency: cur, onInputFocus: () {
              if (listOpen && selected.isNotEmpty) setD(() => listOpen = false);
            }, initialCounts: cur == 'USD' ? startUsd : startCop, onChanged: onChanged),
            Row(children: [
              Text('Contado ${fmtMoney(cnt, cur)}  ·  ', style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
              if (hasRate)
                const SizedBox.shrink()
              else if (d.abs() < 0.01)
                const Text('✓ coincide', style: TextStyle(color: Color(0xFF16A34A), fontWeight: FontWeight.w700, fontSize: 12.5))
              else
                Text('${d > 0 ? 'Sobra' : 'Falta'} ${fmtMoney(d.abs(), cur)}', style: TextStyle(color: cs.error, fontWeight: FontWeight.w700, fontSize: 12.5)),
            ]),
          ]);
        }

        final groups = _groupByDay(transit);
        return Scaffold(
          appBar: AppBar(title: Text('Recibir efectivo de $sellerName'), titleTextStyle: Theme.of(ctx).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
          body: SafeArea(
            child: Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1400),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Marca los cobros que entregó y cuenta los billetes: escribe cuántos hay de cada denominación.',
                    style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
                const SizedBox(height: 4),
                Text(restored ? 'Se recuperó el conteo que habías empezado. Puedes seguir o descartarlo.' : 'El conteo se guarda solo: si sales de esta pantalla, al volver sigue aquí.',
                    style: TextStyle(fontSize: 12, fontWeight: restored ? FontWeight.w700 : FontWeight.w500, color: restored ? const Color(0xFFB34A00) : cs.onSurfaceVariant)),
                const SizedBox(height: 6),
                // lo que hay por recibir y lo ya marcado, por moneda (los billetes de cada moneda se reciben aparte, no se suman)
                Builder(builder: (_) {
                  double sum(Iterable<CobranzaPago> l, String cur) => l.where((p) => p.currency == cur).fold(0.0, (a, p) => a + p.amount);
                  String line(Iterable<CobranzaPago> l) => [
                        if (sum(l, 'USD') > 0) fmtMoney(sum(l, 'USD'), 'USD'),
                        if (sum(l, 'COP') > 0) fmtMoney(sum(l, 'COP'), 'COP'),
                      ].join('   +   ');
                  if (MediaQuery.of(ctx).size.width < 640) {
                    List<String> lines(Iterable<CobranzaPago> l) => [
                          if (sum(l, 'USD') > 0) fmtMoney(sum(l, 'USD'), 'USD'),
                          if (sum(l, 'COP') > 0) fmtMoney(sum(l, 'COP'), 'COP'),
                        ];
                    Widget block(String title, List<String> ls, Color color, {bool strong = false}) => Expanded(
                          child: Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(color: color.withAlpha(strong ? 28 : 18), borderRadius: BorderRadius.circular(12), border: Border.all(color: color.withAlpha(90))),
                            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Text(title, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: cs.onSurfaceVariant)),
                              const SizedBox(height: 4),
                              if (ls.isEmpty) Text('Nada', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: cs.onSurfaceVariant)),
                              for (final t in ls) Text(t, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: strong ? color : null)),
                            ]),
                          ),
                        );
                    return IntrinsicHeight(
                      child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                        block('POR RECIBIR (TODO)', lines(transit), cs.onSurface),
                        const SizedBox(width: 10),
                        block('MARCADO AHORA', lines(chosen), cs.primary, strong: true),
                      ]),
                    );
                  }
                  return Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(color: cs.primaryContainer.withAlpha(70), borderRadius: BorderRadius.circular(10)),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('Por recibir (todo): ${line(transit)}', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                      Text('Marcado ahora: ${chosen.isEmpty ? 'nada' : line(chosen)}', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5, color: cs.primary)),
                    ]),
                  );
                }),
                const SizedBox(height: 10),
                InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () => setD(() => listOpen = !listOpen),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
                    child: Row(children: [
                      Expanded(child: Text('Cobros a recibir · ${selected.length} de ${transit.length} marcados', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5))),
                      Text(listOpen ? 'Recoger' : 'Ver cobros', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: cs.primary)),
                      Icon(listOpen ? Icons.expand_less_rounded : Icons.expand_more_rounded, color: cs.primary),
                    ]),
                  ),
                ),
                if (listOpen) ...[
                if (MediaQuery.of(ctx).size.width < 640) ...[
                  Row(children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact),
                        onPressed: () => setD(() {
                          final keys = [for (final g in groups) _dayLabel(g.day)];
                          collapsedDays.length == keys.length ? collapsedDays.clear() : collapsedDays.addAll(keys);
                        }),
                        icon: Icon(collapsedDays.length == groups.length ? Icons.unfold_more_rounded : Icons.unfold_less_rounded, size: 18),
                        label: Text(collapsedDays.length == groups.length ? 'Expandir días' : 'Contraer días', style: const TextStyle(fontSize: 12.5)),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: FilledButton.tonalIcon(
                        style: FilledButton.styleFrom(visualDensity: VisualDensity.compact),
                        onPressed: () => setD(() => selected.length == transit.length ? selected.clear() : selected.addAll(ids)),
                        icon: Icon(selected.length == transit.length ? Icons.remove_done_rounded : Icons.done_all_rounded, size: 18),
                        label: Text(selected.length == transit.length ? 'Quitar todos' : 'Marcar todos', style: const TextStyle(fontSize: 12.5)),
                      ),
                    ),
                  ]),
                  if (selected.isEmpty)
                    Container(
                      margin: const EdgeInsets.only(top: 8),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(color: cs.surfaceContainerHighest.withAlpha(120), borderRadius: BorderRadius.circular(10)),
                      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Icon(Icons.info_outline_rounded, size: 16, color: cs.primary),
                        const SizedBox(width: 8),
                        Expanded(child: Text('Marca cada cobro a medida que lo recibes: al marcarlo aparece el conteo de billetes de su moneda.', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant, height: 1.3))),
                      ]),
                    ),
                ] else ...[
                Align(
                  alignment: Alignment.centerRight,
                  child: Wrap(spacing: 4, children: [
                    TextButton.icon(
                      style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                      onPressed: () => setD(() {
                        final keys = [for (final g in groups) _dayLabel(g.day)];
                        collapsedDays.length == keys.length ? collapsedDays.clear() : collapsedDays.addAll(keys);
                      }),
                      icon: Icon(collapsedDays.length == groups.length ? Icons.unfold_more_rounded : Icons.unfold_less_rounded, size: 18),
                      label: Text(collapsedDays.length == groups.length ? 'Expandir días' : 'Contraer días'),
                    ),
                    TextButton(
                      style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                      onPressed: () => setD(() => selected.length == transit.length ? selected.clear() : selected.addAll(ids)),
                      child: Text(selected.length == transit.length ? 'Quitar todos' : 'Marcar todos'),
                    ),
                  ]),
                ),
                if (selected.isEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text('Marca cada cobro a medida que lo recibes: al marcarlo aparece el conteo de billetes de su moneda.',
                        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: cs.primary)),
                  ),
                ],
                // los cobros van separados por día en que se registraron, para no mezclar lotes de fechas distintas
                for (final g in groups) ...[
                  Container(
                    margin: const EdgeInsets.only(top: 10, bottom: 2),
                    decoration: BoxDecoration(color: cs.primaryContainer.withAlpha(110), borderRadius: BorderRadius.circular(10)),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(10),
                      onTap: () => setD(() {
                        final k = _dayLabel(g.day);
                        collapsedDays.contains(k) ? collapsedDays.remove(k) : collapsedDays.add(k);
                      }),
                      child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                      child: Row(children: [
                      Icon(collapsedDays.contains(_dayLabel(g.day)) ? Icons.chevron_right_rounded : Icons.expand_more_rounded, size: 20, color: cs.primary),
                      const SizedBox(width: 4),
                      Icon(Icons.event_rounded, size: 18, color: cs.primary),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '${_dayLabel(g.day)} · ${g.items.length} cobro${g.items.length == 1 ? '' : 's'} · ${[
                            if (g.items.any((p) => p.currency == 'USD')) fmtMoney(g.items.where((p) => p.currency == 'USD').fold(0.0, (a, p) => a + p.amount), 'USD'),
                            if (g.items.any((p) => p.currency == 'COP')) fmtMoney(g.items.where((p) => p.currency == 'COP').fold(0.0, (a, p) => a + p.amount), 'COP'),
                          ].join('  +  ')}',
                          style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13),
                        ),
                      ),
                      TextButton(
                        style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                        onPressed: () => setD(() {
                          final all = g.items.every((p) => selected.contains(p.id));
                          for (final p in g.items) {
                            all ? selected.remove(p.id) : selected.add(p.id);
                          }
                        }),
                        child: Text(g.items.every((p) => selected.contains(p.id)) ? 'Quitar el día' : 'Marcar el día'),
                      ),
                    ]),
                    ),
                    ),
                  ),
                if (!collapsedDays.contains(_dayLabel(g.day))) ...[
                const _CobroHeader(),
                for (final p in g.items)
                  _CobroRow(
                    pago: p,
                    selected: selected.contains(p.id),
                    edits: edits[p.id] ?? const <PagoEdit>[],
                    onChanged: (v) => setD(() => v ? selected.add(p.id) : selected.remove(p.id)),
                    onProof: () => _showCobroDetail(ctx, p, edits[p.id] ?? const []),
                    onReject: () => rejectOne(p),
                  ),
                ],
                ],
                ],
                const Divider(),
                if (anyChosen && (hasRate || expUsd > 0)) section('USD', expUsd, cntUsd, dUsd, (b) => setD(() => usdCounts = b)),
                if (anyChosen && (hasRate || expCop > 0)) section('COP', expCop, cntCop, dCop, (b) => setD(() => copCounts = b)),
                if (anyChosen && hasRate && (cntUsd + cntCop) > 0) ...[
                  const SizedBox(height: 10),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: (tolOk || useChange ? const Color(0xFF16A34A) : (diffVal < 0 ? cs.error : const Color(0xFFF59E0B))).withAlpha(24),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('Esperado ${fmtMoney(expUsd + expCop / copRate, 'USD')}  ·  Contado ${fmtMoney(cntUsd + cntCop / copRate, 'USD')}', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5)),
                      Text('Los pesos se valoran a ${fmtMoney(copRate, 'COP')} por dólar (tasa del día).', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                      const SizedBox(height: 4),
                      if (diffVal.abs() < 0.01)
                        const Text('✓ Cuadra', style: TextStyle(color: Color(0xFF16A34A), fontWeight: FontWeight.w800))
                      else if (tolOk)
                        Text('✓ Sobran ${fmtMoney(diffVal, 'USD')}: se acepta (hasta ${fmtMoney(tolUsd, 'USD')} sin vuelto)', style: const TextStyle(color: Color(0xFF16A34A), fontWeight: FontWeight.w800))
                      else if (diffVal > 0)
                        Text('Sobran ${fmtMoney(diffVal, 'USD')}: da el vuelto', style: const TextStyle(color: Color(0xFFB45309), fontWeight: FontWeight.w800))
                      else
                        Text('Faltan ${fmtMoney(-diffVal, 'USD')}', style: TextStyle(color: cs.error, fontWeight: FontWeight.w800)),
                      if (dUsd.abs() > 0.009 && dCop.abs() > 0.009 && dUsd * dCop < 0)
                        Text('Cambio entre monedas: dólares ${dUsd > 0 ? '+' : '-'}${fmtMoney(dUsd.abs(), 'USD')} · pesos ${dCop > 0 ? '+' : '-'}${fmtMoney(dCop.abs(), 'COP')}. La caja queda con lo que se recibió.', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                    ]),
                  ),
                ],
                if (canChange) ...[
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(color: const Color(0xFFFFF3E6), borderRadius: BorderRadius.circular(12), border: Border.all(color: const Color(0xFFFFD2A8))),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('Entregó ${fmtMoney(surplusUsd, 'USD')} de más', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
                      const SizedBox(height: 2),
                      if (hasRate)
                        Text('Tasa: ${fmtMoney(copRate, 'COP')} por dólar', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                      const SizedBox(height: 6),
                      Wrap(spacing: 8, runSpacing: 6, children: [
                        for (final o in <(String, String, bool)>[
                          ('cop', 'Todo en pesos', hasRate),
                          ('usd', 'Todo en dólares', floorS >= 1),
                          ('mix', 'Combinado', hasRate && floorS >= 1),
                          ('none', 'Sin vuelto', true),
                        ])
                          if (o.$3)
                            ChoiceChip(
                              label: Text(o.$2, style: const TextStyle(fontSize: 12.5)),
                              selected: changeMode == o.$1,
                              onSelected: (_) => setD(() => changeMode = o.$1),
                            ),
                      ]),
                      if (changeMode == 'mix') ...[
                        const SizedBox(height: 8),
                        Wrap(spacing: 12, runSpacing: 8, children: [
                          SizedBox(
                            width: 270,
                            child: TextField(
                              controller: mixCtrl,
                              keyboardType: TextInputType.number,
                              inputFormatters: [ThousandsInputFormatter(allowDecimal: false)], // miles con punto
                              decoration: InputDecoration(labelText: 'Dólares que das (máx. $floorS)', prefixText: '\$ ', isDense: true, border: const OutlineInputBorder()),
                              // al escribir los dólares, los pesos se completan solos con lo que falta (y se pueden cambiar a mano)
                              onChanged: (v) => setD(() {
                                mixUsd = (int.tryParse(v.replaceAll('.', '')) ?? 0).clamp(0, floorS);
                                final r = surplusUsd - mixUsd;
                                final a = (hasRate && r > 0.004) ? ((r * copRate / 50).round() * 50) : 0;
                                mixCop = -1;
                                mixCopCtrl.text = a > 0 ? NumberFormat('#,##0', 'es').format(a) : '';
                              }),
                            ),
                          ),
                          SizedBox(
                            width: 290,
                            child: TextField(
                              controller: mixCopCtrl,
                              keyboardType: TextInputType.number,
                              inputFormatters: [ThousandsInputFormatter(allowDecimal: false)], // miles con punto
                              decoration: const InputDecoration(labelText: 'Pesos que das (múltiplos de 50)', prefixText: 'COP ', isDense: true, border: OutlineInputBorder()),
                              onChanged: (v) => setD(() => mixCop = v.isEmpty ? 0 : (int.tryParse(v.replaceAll('.', '')) ?? 0)),
                            ),
                          ),
                        ]),
                      ],
                      const SizedBox(height: 8),
                      if (useChange)
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                          decoration: BoxDecoration(color: const Color(0xFF16A34A).withAlpha(30), borderRadius: BorderRadius.circular(10)),
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text(
                              'Debes entregar de vuelto: ${[if (usdPart > 0) fmtMoney(usdPart.toDouble(), 'USD'), if (copPart > 0) fmtMoney(copPart, 'COP')].join('  +  ')}',
                              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15, color: Color(0xFF166534)),
                            ),
                            if (copPart > 0)
                              Text('${fmtMoney(copPart, 'COP')} ÷ ${fmtMoney(copRate!, 'COP')} por dólar = ${fmtMoney(copPart / copRate, 'USD')}', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                            if (changeOk && leftover > 0.004)
                              Text('Los ${fmtMoney(leftover, 'USD')} restantes quedan como sobrante de la caja.', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                            if (leftover >= 1)
                              Text('Falta devolver ${fmtMoney(leftover, 'USD')}: da más dólares o más pesos.', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: cs.error)),
                            if (leftover < -(50 / copRate!) - 0.009)
                              Text('Estás devolviendo de más: ${fmtMoney(-leftover, 'USD')} sobre lo que sobró.', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: cs.error)),
                          ]),
                        )
                      else
                        Text('Sin vuelto: el sobrante queda como diferencia y se pide una nota.', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                    ]),
                  ),
                ],
                if (useChange && changeOk) ...[
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(color: const Color(0xFF16A34A).withAlpha(18), borderRadius: BorderRadius.circular(12), border: Border.all(color: const Color(0xFF16A34A).withAlpha(90))),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      const Text('Qué das de vuelto (billetes y monedas)', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5, color: Color(0xFF166534))),
                      if (usdPart > 0) ...[
                        const SizedBox(height: 8),
                        Text('Dólares: ${fmtMoney(usdPart.toDouble(), 'USD')}', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
                        BillBreakdownField(key: const ValueKey('chgUSD'), currency: 'USD', initialCounts: chgUsd, onChanged: (b) => setD(() => chgUsd = b)),
                        Text(chgUsdOk ? '✓ Vuelto en dólares completo' : 'Cuenta ${fmtMoney(breakdownTotal(chgUsd), 'USD')} de ${fmtMoney(usdPart.toDouble(), 'USD')}',
                            style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: chgUsdOk ? const Color(0xFF16A34A) : cs.error)),
                      ],
                      if (copPart > 0) ...[
                        const SizedBox(height: 8),
                        Text('Pesos: ${fmtMoney(copPart, 'COP')}', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
                        BillBreakdownField(key: const ValueKey('chgCOP'), currency: 'COP', initialCounts: chgCop, onChanged: (b) => setD(() => chgCop = b)),
                        Text(chgCopOk ? '✓ Vuelto en pesos completo' : 'Cuenta ${fmtMoney(breakdownTotal(chgCop), 'COP')} de ${fmtMoney(copPart, 'COP')}',
                            style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: chgCopOk ? const Color(0xFF16A34A) : cs.error)),
                      ],
                      const Divider(height: 18),
                      Text(
                        'Entra a Caja: dólares ${fmtMoney(cntUsd, 'USD')}${cntCop > 0 ? '  ·  pesos ${fmtMoney(cntCop, 'COP')}' : ''}\n'
                        'Sale de Caja (vuelto): ${[if (usdPart > 0) fmtMoney(usdPart.toDouble(), 'USD'), if (copPart > 0) fmtMoney(copPart, 'COP')].join('  +  ')}\n'
                        'Queda de esta entrega: dólares ${fmtMoney(cntUsd - usdPart, 'USD')}${(cntCop > 0 || copPart > 0) ? '  ·  pesos ${fmtMoney(cntCop - copPart, 'COP')}${cntCop - copPart < 0 ? ' (los pesos del vuelto salen de la caja de pesos)' : ''}' : ''}',
                        style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, height: 1.35),
                      ),
                    ]),
                  ),
                ],
                if (!match) ...[
                  const SizedBox(height: 10),
                  if (short)
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(color: cs.errorContainer.withAlpha(120), borderRadius: BorderRadius.circular(10)),
                      child: Text('Falta dinero (${fmtMoney(-diffVal, 'USD')}): queda como deuda de $sellerName en dólares; la puede saldar en pesos, en dólares o mezclado.',
                          style: TextStyle(fontSize: 12.5, color: cs.onErrorContainer, fontWeight: FontWeight.w600)),
                    ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: noteCtrl,
                    maxLines: 2,
                    decoration: const InputDecoration(labelText: 'Nota de la diferencia (obligatoria para aprobar así)', isDense: true, border: OutlineInputBorder()),
                  ),
                ],
                  ]),
                ),
              ),
            ),
          ),
          bottomNavigationBar: Material(
            elevation: 8,
            color: cs.surface,
            child: SafeArea(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                child: Align(
                  alignment: Alignment.centerRight,
                  heightFactor: 1,
                  child: Wrap(alignment: WrapAlignment.end, crossAxisAlignment: WrapCrossAlignment.center, spacing: 8, runSpacing: 6, children: [
            if (hasDraft)
              TextButton(
                style: TextButton.styleFrom(foregroundColor: cs.error),
                onPressed: () async {
                  await _clearDraft(sellerId);
                  if (ctx.mounted) Navigator.pop(ctx, false);
                },
                child: const Text('Descartar conteo'),
              ),
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(hasDraft ? 'Cerrar (se guarda)' : 'Cerrar')),
            FilledButton.icon(
              onPressed: selected.isEmpty || (cntUsd + cntCop) <= 0 || (useChange && (!changeOk || !chgUsdOk || !chgCopOk))
                  ? null
                  : () async {
                      if (!match && noteCtrl.text.trim().isEmpty) {
                        ScaffoldMessenger.of(ctx).showSnackBar(const SnackBar(content: Text('Escribe la nota que explica la diferencia.')));
                        return;
                      }
                      try {
                        final res = await SupabaseService.receiveCobranzaDelivery(
                          sellerId: sellerId,
                          pagoIds: selected.toList(),
                          countedUsd: cntUsd,
                          countedCop: cntCop,
                          breakdown: {
                            if (usdCounts.isNotEmpty) 'USD': _asJson(usdCounts),
                            if (copCounts.isNotEmpty) 'COP': _asJson(copCounts),
                            if (useChange) 'vuelto': {if (usdPart > 0) 'USD': _asJson(chgUsd), if (copPart > 0) 'COP': _asJson(chgCop)},
                          },
                          note: () {
                            final corr = [
                              for (final p in chosen)
                                for (final e in edits[p.id] ?? const <PagoEdit>[]) 'Pedido #${p.saleNumber ?? p.cuentaId}: ${e.text}',
                            ];
                            final n = [if (noteCtrl.text.trim().isNotEmpty) noteCtrl.text.trim(), if (corr.isNotEmpty) 'Cobros corregidos antes de recibirse: ${corr.join(' | ')}'].join('\n');
                            return n.isEmpty ? null : n;
                          }(),
                          acceptDifference: !match,
                          changeCop: useChange && copPart > 0 ? copPart : null,
                          changeUsd: useChange && usdPart > 0 ? usdPart.toDouble() : null,
                        );
                        await _clearDraft(sellerId);
                        // entrega registrada: se ofrece imprimir el recibo para dárselo al vendedor
                        final eid = (res['entrega_id'] as num?)?.toInt();
                        if (eid != null && ctx.mounted) await _afterReceiveDialog(ctx, eid, selected.length);
                        if (ctx.mounted) Navigator.pop(ctx, true);
                      } catch (e) {
                        if (ctx.mounted) ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(content: Text(_err(e))));
                      }
                    },
              style: FilledButton.styleFrom(backgroundColor: match ? const Color(0xFF16A34A) : Colors.orange.shade800),
              icon: Icon(match ? Icons.check_circle_outline_rounded : Icons.warning_amber_rounded, size: 18),
              label: Text(match ? (useChange ? 'Aprobar y dar vuelto' : 'Aprobar ingreso a caja') : 'Aprobar con diferencia'),
            ),
                  ]),
                ),
              ),
            ),
          ),
        );
      },
    ),
  ));
}

/// Después de registrar una entrega: ofrece imprimir el recibo (detalle de lo recibido para el vendedor). Se puede imprimir varias veces.
Future<void> _afterReceiveDialog(BuildContext context, int entregaId, int cobros) {
  var busy = false;
  String? err;
  return showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setD) => AlertDialog(
        title: const Row(children: [Icon(Icons.check_circle_rounded, color: Color(0xFF16A34A)), SizedBox(width: 8), Expanded(child: Text('Entrega registrada'))]),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Se recibieron $cobros cobro${cobros == 1 ? '' : 's'} (entrega N° ${'$entregaId'.padLeft(4, '0')}).\n\n¿Quieres imprimir el recibo para entregárselo al vendedor? Trae cada cliente, las facturas que abona, los dólares y pesos entregados, su saldo y el número de ingreso de Caja.'),
          if (err != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(err!, style: TextStyle(color: Theme.of(ctx).colorScheme.error, fontWeight: FontWeight.w700))),
        ]),
        actions: [
          TextButton(onPressed: busy ? null : () => Navigator.pop(ctx), child: const Text('Listo, sin imprimir')),
          FilledButton.icon(
            onPressed: busy
                ? null
                : () async {
                    final cp = Provider.of<CurrencyProvider>(ctx, listen: false);
                    setD(() {
                      busy = true;
                      err = null;
                    });
                    try {
                      await printEntregaReceipt(entregaId, company: cp.companyName, rif: cp.companyRif, logoUrl: cp.companyLogoUrl);
                    } catch (e) {
                      err = 'No se pudo generar el recibo: ${_err(e)}';
                    }
                    if (ctx.mounted) setD(() => busy = false);
                  },
            icon: busy ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.print_rounded, size: 18),
            label: const Text('Imprimir recibo'),
          ),
        ],
      ),
    ),
  );
}

/// Recibos de las entregas de efectivo: una pantalla completa (no un cuadro) con búsqueda, filtros y paginación, para imprimir o reimprimir cada uno.
Future<void> showEntregasRecibos(BuildContext context) async {
  const screen = EntregasRecibosScreen();
  if (RoleSession.active) {
    await pushRoleScreen<void>(context, screen);
  } else {
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => screen));
  }
}

/// El vendedor entrega (parte de) lo que debía: se cuentan los billetes y entra a Caja. Devuelve true si se registró.
Future<bool?> showSettleDebtDialog(BuildContext context, Map<String, dynamic> debt) async {
  final cur = debt['currency'] as String;
  final pending = (debt['pending'] as num).toDouble();
  // la deuda en dólares se puede pagar en dólares, en pesos (a la tasa del día) o mezclado
  final rate = cur == 'USD' ? await SupabaseService.getCobranzaRates().then<double?>((r) => r.cop).catchError((_) => null) : null;
  if (!context.mounted) return null;
  final hasRate = rate != null && rate > 0;
  var counts = <int, int>{};
  var countsCop = <int, int>{};
  final noteCtrl = TextEditingController();
  return showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setD) {
        final cs = Theme.of(ctx).colorScheme;
        final total = breakdownTotal(counts);
        final totalCop = hasRate ? breakdownTotal(countsCop) : 0.0;
        final value = total + (hasRate ? totalCop / rate : 0); // lo que vale todo lo que entrega, en la moneda de la deuda
        final slack = hasRate ? 50 / rate : 0.0; // los pesos pueden pasarse hasta una moneda de 50
        final over = value > pending + slack + 0.009;
        final left = (pending - value).clamp(0, double.infinity).toDouble();
        return AlertDialog(
          alignment: Alignment.topCenter,
          title: Text('Cobrar deuda de ${debt['seller'] ?? 'vendedor'}'),
          content: SizedBox(
            width: 520,
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Debe ${fmtMoney(pending, cur)}${hasRate ? ' (≈ ${fmtMoney(pending * rate, 'COP')} a ${fmtMoney(rate, 'COP')} por dólar)' : ''}. Cuenta lo que entrega ahora, en ${hasRate ? 'dólares, en pesos o mezclado' : 'la misma moneda'} (puede ser una parte).',
                    style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
                if (hasRate) const Padding(padding: EdgeInsets.only(top: 8), child: Text('Dólares', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13))),
                BillBreakdownField(key: ValueKey('debt$cur'), currency: cur, onChanged: (b) => setD(() => counts = b)),
                if (hasRate) ...[
                  const Padding(padding: EdgeInsets.only(top: 8), child: Text('Pesos', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13))),
                  BillBreakdownField(key: const ValueKey('debtCOP'), currency: 'COP', onChanged: (b) => setD(() => countsCop = b)),
                ],
                const SizedBox(height: 4),
                Text(
                  hasRate
                      ? 'Entrega: ${[if (total > 0) fmtMoney(total, 'USD'), if (totalCop > 0) fmtMoney(totalCop, 'COP')].join(' + ')}${value > 0 ? ' = ${fmtMoney(value, 'USD')}' : ''}${value > 0 && !over ? '  ·  quedará debiendo ${fmtMoney(left, 'USD')}' : ''}'
                      : 'Entrega: ${fmtMoney(total, cur)}${total > 0 && !over ? '  ·  quedará debiendo ${fmtMoney(left, cur)}' : ''}',
                  style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13, color: over ? cs.error : null),
                ),
                if (over) Text('Es más de lo que debe.', style: TextStyle(color: cs.error, fontSize: 12.5)),
                const SizedBox(height: 8),
                TextField(controller: noteCtrl, decoration: const InputDecoration(labelText: 'Nota (opcional)', isDense: true, border: OutlineInputBorder())),
              ]),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
            FilledButton(
              onPressed: value <= 0 || over
                  ? null
                  : () async {
                      try {
                        await SupabaseService.settleSellerCashDebt(
                          debtId: (debt['id'] as num).toInt(),
                          amount: total,
                          breakdown: _asJson(counts),
                          note: noteCtrl.text.trim().isEmpty ? null : noteCtrl.text.trim(),
                          amountCop: totalCop > 0 ? totalCop : null,
                          breakdownCop: totalCop > 0 ? _asJson(countsCop) : null,
                        );
                        if (ctx.mounted) Navigator.pop(ctx, true);
                      } catch (e) {
                        if (ctx.mounted) ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(content: Text(_err(e))));
                      }
                    },
              child: const Text('Registrar ingreso a caja'),
            ),
          ],
        );
      },
    ),
  );
}

/// Franja de Flujo de caja (efectivo): lo que está en tránsito con cada vendedor y las deudas por entregas incompletas.
/// Desde aquí se recibe la entrega (contando billetes) o se cobra una deuda.
class CashTransitStrip extends StatefulWidget {
  final VoidCallback onChanged; // se registró un ingreso: la pantalla recarga los movimientos
  const CashTransitStrip({super.key, required this.onChanged});

  @override
  State<CashTransitStrip> createState() => _CashTransitStripState();
}

class _CashTransitStripState extends State<CashTransitStrip> {
  Map<int, List<CobranzaPago>> _transit = {};
  List<Map<String, dynamic>> _debts = [];
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    _load();
    // el efectivo en tránsito se actualiza solo: cuando un vendedor registra un cobro en efectivo (o Oficina lo recibe) la franja cambia sin recargar
    CobranzaWatcher.start();
    CobranzaWatcher.tick.addListener(_onTick);
  }

  @override
  void dispose() {
    CobranzaWatcher.tick.removeListener(_onTick);
    CobranzaWatcher.stop();
    super.dispose();
  }

  void _onTick() {
    if (mounted) _load();
  }

  Future<void> _load() async {
    try {
      final r = await Future.wait<Object?>([SupabaseService.getRoleCobranzas(), SupabaseService.getSellerCashDebts()]);
      final pagos = (r[0] as List<CobranzaPago>).where((p) => p.status == 'en_transito' && p.method == 'efectivo' && p.sellerId != null);
      final by = <int, List<CobranzaPago>>{};
      for (final p in pagos) {
        by.putIfAbsent(p.sellerId!, () => []).add(p);
      }
      if (!mounted) return;
      setState(() {
        _transit = by;
        _debts = [for (final d in (r[1] as List<Map<String, dynamic>>)) if (d['status'] == 'pendiente') d];
        _loaded = true;
      });
    } catch (_) {
      if (mounted) setState(() => _loaded = true);
    }
  }

  Future<void> _receive(int sellerId, List<CobranzaPago> list) async {
    final ok = await showReceiveCashDialog(context, sellerId: sellerId, sellerName: list.first.sellerName ?? 'vendedor', transit: list, onChanged: () {
      widget.onChanged();
      _load();
    });
    if (ok == true) {
      widget.onChanged();
      await _load();
    }
  }

  Future<void> _settle(Map<String, dynamic> d) async {
    final ok = await showSettleDebtDialog(context, d);
    if (ok == true) {
      widget.onChanged();
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_loaded || (_transit.isEmpty && _debts.isEmpty)) return const SizedBox.shrink();
    final cs = Theme.of(context).colorScheme;
    String sums(List<CobranzaPago> l) {
      final usd = l.where((p) => p.currency == 'USD').fold<double>(0, (s, p) => s + p.amount);
      final cop = l.where((p) => p.currency == 'COP').fold<double>(0, (s, p) => s + p.amount);
      return [if (usd > 0) fmtMoney(usd, 'USD'), if (cop > 0) fmtMoney(cop, 'COP')].join('  ·  ');
    }

    return Container(
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.fromLTRB(14, 10, 8, 8),
      decoration: BoxDecoration(color: const Color(0xFFFFF4DC), borderRadius: BorderRadius.circular(12), border: Border.all(color: const Color(0xFFF59E0B))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (_transit.isNotEmpty) ...[
          const Text('En tránsito con vendedores', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5, color: Color(0xFF92400E))),
          for (final e in _transit.entries)
            MediaQuery.of(context).size.width < 640
                ? Padding(
                    padding: const EdgeInsets.only(top: 6, right: 6),
                    child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(e.value.first.sellerName ?? 'Vendedor', style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800)),
                          Text('${sums(e.value)} · ${e.value.length} cobro${e.value.length == 1 ? '' : 's'}', style: const TextStyle(fontSize: 12.5)),
                        ]),
                      ),
                      FilledButton(
                        style: FilledButton.styleFrom(visualDensity: VisualDensity.compact),
                        onPressed: () => _receive(e.key, e.value),
                        child: const Text('Recibir'),
                      ),
                    ]),
                  )
                : Row(children: [
                    Expanded(child: Text('${e.value.first.sellerName ?? 'Vendedor'} · ${sums(e.value)} (${e.value.length} cobro${e.value.length == 1 ? '' : 's'})', style: const TextStyle(fontSize: 13))),
                    TextButton(onPressed: () => _receive(e.key, e.value), child: const Text('Recibir')),
                  ]),
        ],
        if (_debts.isNotEmpty) ...[
          if (_transit.isNotEmpty) const Divider(height: 14),
          Text('Deudas de vendedores por entregas incompletas', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5, color: cs.error)),
          for (final d in _debts)
            Row(children: [
              Expanded(child: Text('${d['seller'] ?? 'Vendedor'} debe ${fmtMoney((d['pending'] as num).toDouble(), d['currency'] as String)}', style: const TextStyle(fontSize: 13))),
              TextButton(onPressed: () => _settle(d), child: const Text('Cobrar')),
            ]),
        ],
      ]),
    );
  }
}

/// Aviso en la cuenta del vendedor: lo que debe a la oficina por entregas incompletas de efectivo.
class SellerDebtBanner extends StatefulWidget {
  const SellerDebtBanner({super.key});

  @override
  State<SellerDebtBanner> createState() => _SellerDebtBannerState();
}

class _SellerDebtBannerState extends State<SellerDebtBanner> {
  List<Map<String, dynamic>> _debts = [];

  @override
  void initState() {
    super.initState();
    SupabaseService.getSellerCashDebts().then((l) {
      if (mounted) setState(() => _debts = [for (final d in l) if (d['status'] == 'pendiente') d]);
    }).catchError((_) {});
  }

  @override
  Widget build(BuildContext context) {
    if (_debts.isEmpty) return const SizedBox.shrink();
    final cs = Theme.of(context).colorScheme;
    final usd = _debts.where((d) => d['currency'] == 'USD').fold<double>(0, (s, d) => s + (d['pending'] as num).toDouble());
    final cop = _debts.where((d) => d['currency'] == 'COP').fold<double>(0, (s, d) => s + (d['pending'] as num).toDouble());
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: cs.errorContainer.withAlpha(140), borderRadius: BorderRadius.circular(12)),
      child: Row(children: [
        Icon(Icons.account_balance_wallet_outlined, color: cs.error),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            'Debes a la oficina ${[if (usd > 0) fmtMoney(usd, 'USD'), if (cop > 0) fmtMoney(cop, 'COP')].join(' y ')} por entregas de efectivo incompletas. Entrégalo en la oficina para saldarlo.',
            style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: cs.onErrorContainer),
          ),
        ),
      ]),
    );
  }
}


/// Cobros agrupados por el día en que se registraron (del más antiguo al más reciente), para recibirlos por lotes de fecha.
List<({DateTime day, List<CobranzaPago> items})> _groupByDay(List<CobranzaPago> l) {
  final sorted = [...l]..sort((a, b) => a.createdAt.compareTo(b.createdAt));
  final out = <({DateTime day, List<CobranzaPago> items})>[];
  for (final p in sorted) {
    final c = p.createdAt.toLocal();
    final day = DateTime(c.year, c.month, c.day);
    if (out.isNotEmpty && out.last.day == day) {
      out.last.items.add(p);
    } else {
      out.add((day: day, items: [p]));
    }
  }
  return out;
}

String _dayLabel(DateTime d) {
  const names = ['lunes', 'martes', 'miércoles', 'jueves', 'viernes', 'sábado', 'domingo'];
  final t = DateTime.now();
  final today = DateTime(t.year, t.month, t.day);
  final diff = today.difference(d).inDays;
  final base = '${names[d.weekday - 1]} ${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}';
  return diff == 0 ? 'Hoy · $base' : (diff == 1 ? 'Ayer · $base' : base);
}


/// Anchos de la tabla de cobros por recibir (encabezado y filas comparten estos valores para que queden alineados).
const double _kColPedido = 74;
const double _kColTipo = 84;
const double _kColMonto = 150;
const double _kColAccion = 128;
const double _kColFlecha = 40;
const double _kColRechazar = 40;
const double _kColCheck = 64;
const double _kGap = 14;
const double _kGapWide = 36;

/// Encabezado de la tabla de cobros por recibir.
class _CobroHeader extends StatelessWidget {
  const _CobroHeader();

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.of(context).size.width < 640) return const SizedBox(height: 4); // en celular cada cobro es una tarjeta, sin columnas
    final st = TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: Theme.of(context).colorScheme.onSurfaceVariant);
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 6, 0, 4),
      child: Row(children: [
        SizedBox(width: _kColPedido, child: Text('PEDIDO', style: st)),
        Expanded(child: Text('CLIENTE', style: st)),
        const SizedBox(width: _kGap),
        SizedBox(width: _kColTipo, child: Text('TIPO', style: st)),
        const SizedBox(width: _kGapWide),
        SizedBox(width: _kColMonto, child: Text('MONTO', textAlign: TextAlign.right, style: st)),
        const SizedBox(width: _kGapWide),
        const SizedBox(width: _kColAccion),
        const SizedBox(width: _kColFlecha),
        const SizedBox(width: _kColRechazar),
        SizedBox(width: _kColCheck, child: Text('MARCAR', maxLines: 1, softWrap: false, textAlign: TextAlign.center, style: st.copyWith(fontSize: 10.5))),
      ]),
    );
  }
}

/// Un cobro en efectivo por recibir, en una fila compacta: marcar, pedido, cliente, tipo (contado o crédito), monto,
/// ver comprobante y desplegar lo que se despachó.
class _CobroRow extends StatefulWidget {
  final CobranzaPago pago;
  final bool selected;
  final List<PagoEdit> edits;
  final ValueChanged<bool> onChanged;
  final VoidCallback onProof;
  final VoidCallback onReject;
  const _CobroRow({required this.pago, required this.selected, required this.edits, required this.onChanged, required this.onProof, required this.onReject});

  @override
  State<_CobroRow> createState() => _CobroRowState();
}

typedef _Item = ({String name, String sku, int quantity, double unitPrice, int unitsPerBox, String? notes});

class _CobroRowState extends State<_CobroRow> {
  bool _open = false;
  bool _loading = false;
  String? _error;
  final Map<int, List<_Item>> _items = {};

  List<int> get _ids {
    final p = widget.pago;
    final ids = [for (final i in p.invoices) if (i.cuentaId != null) i.cuentaId!];
    return ids.isNotEmpty ? ids : [p.cuentaId];
  }

  Future<void> _toggle() async {
    setState(() => _open = !_open);
    if (!_open || _items.isNotEmpty || _loading) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final r = await Future.wait([for (final id in _ids) SupabaseService.getRoleCxcItems(id)]);
      for (var i = 0; i < _ids.length; i++) {
        _items[_ids[i]] = r[i];
      }
    } catch (_) {
      _error = 'No se pudo cargar lo despachado.';
    }
    if (mounted) setState(() => _loading = false);
  }

  String _qty(_Item it) {
    final box = it.unitsPerBox;
    if (box > 1 && it.quantity % box == 0) {
      final c = it.quantity ~/ box;
      return '$c caja${c == 1 ? '' : 's'}';
    }
    return '${it.quantity} u';
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final p = widget.pago;
    final tone = p.isContado ? const Color(0xFF185FA5) : const Color(0xFF854F0B);
    final narrow = MediaQuery.of(context).size.width < 640;
    final despachado = _open
        ? Container(
            width: double.infinity,
            margin: const EdgeInsets.fromLTRB(0, 0, 0, 6),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(color: cs.surfaceContainerHighest.withAlpha(110), borderRadius: BorderRadius.circular(10)),
            child: _loading
                ? const Center(child: Padding(padding: EdgeInsets.all(8), child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))))
                : _error != null
                    ? Text(_error!, style: TextStyle(color: cs.error, fontSize: 12.5))
                    : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        const Text('Despachado', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12)),
                        for (final id in _ids) ...[
                          if (_ids.length > 1) Padding(padding: const EdgeInsets.only(top: 4, bottom: 2), child: Text('Factura #$id', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12))),
                          if ((_items[id] ?? const <_Item>[]).isEmpty)
                            Text('Esta factura no tiene el detalle de lo despachado.', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant))
                          else
                            for (final it in _items[id]!)
                              Padding(
                                padding: const EdgeInsets.symmetric(vertical: 2.5),
                                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                  Expanded(child: Text('${it.sku.isEmpty ? '' : '${it.sku}  '}${it.name}', maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12.5))),
                                  const SizedBox(width: 8),
                                  Text(_qty(it), style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                                ]),
                              ),
                        ],
                      ]),
          )
        : const SizedBox.shrink();
    if (narrow) {
      // celular: una tarjeta por cobro. Arriba marcar + pedido + tipo + monto; luego el cliente; abajo las acciones.
      return Container(
        margin: const EdgeInsets.only(top: 8),
        decoration: BoxDecoration(
          color: widget.selected ? cs.primaryContainer.withAlpha(70) : cs.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: widget.selected ? cs.primary : cs.outlineVariant.withAlpha(150)),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          InkWell(
            borderRadius: const BorderRadius.vertical(top: Radius.circular(12)),
            onTap: () => widget.onChanged(!widget.selected),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(4, 6, 12, 4),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Checkbox(value: widget.selected, onChanged: (v) => widget.onChanged(v == true), visualDensity: VisualDensity.compact),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Row(children: [
                        Text('#${p.saleNumber ?? p.cuentaId}', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1.5),
                          decoration: BoxDecoration(color: tone.withAlpha(30), borderRadius: BorderRadius.circular(7)),
                          child: Text(p.isContado ? 'Contado' : 'Crédito', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: tone)),
                        ),
                      ]),
                      const SizedBox(height: 2),
                      Text(p.clientName, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
                      for (final e in widget.edits) Text('\u270e ${e.text}', style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: Color(0xFFB34A00))),
                    ]),
                  ),
                ),
                const SizedBox(width: 8),
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                    Text(fmtMoney(p.amount, p.currency), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14.5)),
                    if (p.currency != 'USD') Text('= ${fmtMoney(p.amountUsd, 'USD')}', style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
                  ]),
                ),
              ]),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 4, 4),
            child: Row(children: [
              TextButton.icon(
                onPressed: widget.onProof,
                icon: const Icon(Icons.receipt_long_outlined, size: 16),
                label: const Text('Comprobante', style: TextStyle(fontSize: 12.5)),
                style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
              ),
              TextButton.icon(
                onPressed: _toggle,
                icon: Icon(_open ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: 18),
                label: const Text('Despachado', style: TextStyle(fontSize: 12.5)),
                style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
              ),
              const Spacer(),
              IconButton(
                tooltip: 'Rechazar este cobro (billetes defectuosos u otro motivo)',
                visualDensity: VisualDensity.compact,
                onPressed: widget.onReject,
                icon: Icon(Icons.block_rounded, size: 20, color: cs.error),
              ),
            ]),
          ),
          if (_open) Padding(padding: const EdgeInsets.fromLTRB(10, 0, 10, 0), child: despachado),
        ]),
      );
    }
    return Column(children: [
      InkWell(
        onTap: () => widget.onChanged(!widget.selected),
        child: Container(
          padding: const EdgeInsets.fromLTRB(8, 6, 0, 6),
          decoration: BoxDecoration(
            color: widget.selected ? cs.primaryContainer.withAlpha(70) : null,
            border: Border(bottom: BorderSide(color: cs.outlineVariant.withAlpha(120))),
          ),
          child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
            SizedBox(width: _kColPedido, child: Text('#${p.saleNumber ?? p.cuentaId}', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13))),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(p.clientName, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13)),
                for (final e in widget.edits) Text('\u270e ${e.text}', style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: Color(0xFFB34A00))),
              ]),
            ),
            const SizedBox(width: _kGap),
            SizedBox(
              width: _kColTipo,
              child: Align(
                alignment: Alignment.centerLeft,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1.5),
                  decoration: BoxDecoration(color: tone.withAlpha(30), borderRadius: BorderRadius.circular(7)),
                  child: Text(p.isContado ? 'Contado' : 'Crédito', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: tone)),
                ),
              ),
            ),
            const SizedBox(width: _kGapWide),
            SizedBox(
              width: _kColMonto,
              child: Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                Text(fmtMoney(p.amount, p.currency), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5)),
                if (p.currency != 'USD') Text('= ${fmtMoney(p.amountUsd, 'USD')}', style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
              ]),
            ),
            const SizedBox(width: _kGapWide),
            SizedBox(
              width: _kColAccion,
              child: Row(mainAxisAlignment: MainAxisAlignment.start, children: [
                TextButton(
                  onPressed: widget.onProof,
                  style: TextButton.styleFrom(visualDensity: VisualDensity.compact, padding: const EdgeInsets.symmetric(horizontal: 6)),
                  child: const Text('Ver comprobante', style: TextStyle(fontSize: 12)),
                ),
              ]),
            ),
            SizedBox(width: _kColFlecha, child: IconButton(
              tooltip: _open ? 'Ocultar lo despachado' : 'Ver lo despachado',
              visualDensity: VisualDensity.compact,
              onPressed: _toggle,
              icon: Icon(_open ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: 20),
            )),
            SizedBox(
              width: _kColRechazar,
              child: IconButton(
                tooltip: 'Rechazar este cobro (billetes defectuosos u otro motivo)',
                visualDensity: VisualDensity.compact,
                onPressed: widget.onReject,
                icon: Icon(Icons.block_rounded, size: 19, color: cs.error),
              ),
            ),
            SizedBox(width: _kColCheck, child: Checkbox(value: widget.selected, onChanged: (v) => widget.onChanged(v == true))),
          ]),
        ),
      ),
      if (_open)
        Container(
          width: double.infinity,
          margin: const EdgeInsets.fromLTRB(0, 0, 0, 6),
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(color: cs.surfaceContainerHighest.withAlpha(110), borderRadius: BorderRadius.circular(10)),
          child: _loading
              ? const Center(child: Padding(padding: EdgeInsets.all(8), child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))))
              : _error != null
                  ? Text(_error!, style: TextStyle(color: cs.error, fontSize: 12.5))
                  : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      const Text('Despachado', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12)),
                      for (final id in _ids) ...[
                        if (_ids.length > 1) Padding(padding: const EdgeInsets.only(top: 4, bottom: 2), child: Text('Factura #$id', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12))),
                        if ((_items[id] ?? const <_Item>[]).isEmpty)
                          Text('Esta factura no tiene el detalle de lo despachado.', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant))
                        else
                          for (final it in _items[id]!)
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 2.5),
                              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                Expanded(child: Text('${it.sku.isEmpty ? '' : '${it.sku}  '}${it.name}', maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12.5))),
                                const SizedBox(width: 8),
                                Text(_qty(it), style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                              ]),
                            ),
                      ],
                    ]),
        ),
    ]);
  }
}


/// Rechaza un cobro en efectivo en tránsito: pide el motivo (obligatorio), devuelve la deuda a la factura y el vendedor lo ve como rechazado.
Future<bool?> _rejectCashDialog(BuildContext context, CobranzaPago p) {
  final ctrl = TextEditingController(text: 'Billetes defectuosos');
  String? err;
  var busy = false;
  return showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setD) => AlertDialog(
        title: const Text('Rechazar cobro en efectivo'),
        content: SizedBox(
          width: 440,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Pedido #${p.saleNumber ?? p.cuentaId} · ${p.clientName}', style: const TextStyle(fontWeight: FontWeight.w800)),
            Text(fmtMoney(p.amount, p.currency) + (p.currency == 'USD' ? '' : '  = ${fmtMoney(p.amountUsd, 'USD')}')),
            const SizedBox(height: 10),
            const Text('El vendedor verá este cobro como rechazado, con el motivo, y la deuda vuelve a la factura del pedido. Tendrá que cargar de nuevo la cobranza con los billetes buenos.', style: TextStyle(fontSize: 12.5)),
            const SizedBox(height: 10),
            TextField(
              controller: ctrl,
              autofocus: true,
              maxLines: 2,
              onChanged: (_) => setD(() => err = null),
              decoration: InputDecoration(labelText: 'Motivo (obligatorio)', border: const OutlineInputBorder(), errorText: err),
            ),
          ]),
        ),
        actions: [
          TextButton(onPressed: busy ? null : () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Theme.of(ctx).colorScheme.error),
            onPressed: busy
                ? null
                : () async {
                    if (ctrl.text.trim().isEmpty) {
                      setD(() => err = 'Escribe el motivo');
                      return;
                    }
                    setD(() => busy = true);
                    try {
                      await SupabaseService.rejectCobranzaPago(p.id, ctrl.text.trim());
                      if (ctx.mounted) Navigator.pop(ctx, true);
                    } catch (e) {
                      final t = '$e';
                      setD(() {
                        busy = false;
                        err = t.contains('message:') ? t.split('message:').last.split(',').first.trim() : 'No se pudo rechazar el cobro';
                      });
                    }
                  },
            child: busy ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Text('Rechazar'),
          ),
        ],
      ),
    ),
  );
}
