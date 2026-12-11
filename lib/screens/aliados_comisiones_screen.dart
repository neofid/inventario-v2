import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../models/payment_setup.dart';
import '../models/seller.dart';
import '../services/supabase_service.dart';
import '../utils/comision_pdf.dart';
import '../utils/whatsapp_pdf.dart';
import '../widgets/autosave_marks.dart';
import 'cobranza_register_screen.dart' show fmtMoney;

final _fmt = NumberFormat('#,##0.00', 'es');
String _m(Object? v) => '\$${_fmt.format(((v as num?) ?? 0).toDouble())}';
double _n(Object? v) => ((v as num?) ?? 0).toDouble();
String _d(Object? v) {
  final d = DateTime.tryParse('$v');
  return d == null ? '' : DateFormat('dd/MM/yy').format(d);
}

String _origen(Object? o) => switch ('$o') { 'despachador' => 'despachador', 'oficina' => 'Oficina', _ => 'emisión' };
String _critLabel(Object? c) => '$c' == 'facturacion' ? 'fecha de facturación (emisión)' : 'fecha de entrega (despachador; si no hay, Oficina; si no, la emisión)';
String _err(Object e) => '$e'.replaceAll('PostgrestException(message: ', '').replaceAll(RegExp(r', code:.*'), '').replaceAll('Exception: ', '');

/// Aliados comerciales: comisión sobre lo cobrado, retención por mora, cargos al aliado y liquidación mensual.
/// El "modo de prueba" usa datos ficticios aparte: no suman en cuentas por cobrar, pedidos, inventario, cajas ni contabilidad.
class AliadosComisionesScreen extends StatefulWidget {
  const AliadosComisionesScreen({super.key});

  @override
  State<AliadosComisionesScreen> createState() => _AliadosComisionesScreenState();
}

class _AliadosComisionesScreenState extends State<AliadosComisionesScreen> {
  bool? _prueba; // null: todavía se está consultando
  bool _busy = false;
  int _gen = 0; // al cambiar de modo se vuelven a cargar las pestañas

  @override
  void initState() {
    super.initState();
    SupabaseService.getComisionModo().then((v) {
      if (mounted) setState(() => _prueba = v);
    }).catchError((_) {
      if (mounted) setState(() => _prueba = false);
    });
  }

  Future<void> _toggle() async {
    setState(() => _busy = true);
    try {
      final v = await SupabaseService.setComisionModo(!(_prueba ?? false));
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
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Aliados comerciales'),
          actions: [
            if (_prueba != null)
              Tooltip(
                message: 'Datos ficticios aparte: no suman en cuentas por cobrar, inventario, cajas ni contabilidad',
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  const Text('Modo prueba', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
                  Switch(value: test, onChanged: _busy ? null : (_) => _toggle()),
                  const SizedBox(width: 6),
                ]),
              ),
          ],
          bottom: const TabBar(tabs: [Tab(text: 'Comisiones'), Tab(text: 'Cargos'), Tab(text: 'Reglas')]),
        ),
        body: _prueba == null
            ? const Center(child: CircularProgressIndicator())
            : Column(children: [
                if (test)
                  Container(
                    width: double.infinity,
                    color: Colors.amber.shade200,
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    child: const Text(
                      'MODO DE PRUEBA · Datos ficticios aparte: no suman en Cuentas por cobrar, pedidos, inventario, cajas ni contabilidad, y los pagos no mueven dinero real. Las reglas de este modo son independientes de las reales.',
                      style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                    ),
                  ),
                Expanded(child: TabBarView(key: ValueKey(_gen), children: const [_ComisionesTab(), _CargosTab(), _ReglasTab()])),
              ]),
      ),
    );
  }
}

// ───────────────────────── Piezas visuales compartidas (pensadas para escritorio) ─────────────────────────

const _maxW = 1280.0;
bool _wideOf(BuildContext c) => MediaQuery.of(c).size.width >= 900;

class _Page extends StatelessWidget {
  final Widget child;
  const _Page({required this.child});
  @override
  Widget build(BuildContext context) => Align(alignment: Alignment.topCenter, child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: _maxW), child: child));
}

/// Tarjeta con encabezado: agrupa cada bloque de información.
class _Panel extends StatelessWidget {
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final Widget child;
  final EdgeInsetsGeometry padding;
  const _Panel({required this.title, required this.child, this.subtitle, this.trailing, this.padding = const EdgeInsets.all(16)});
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(color: cs.surface, borderRadius: BorderRadius.circular(14), border: Border.all(color: cs.outlineVariant.withValues(alpha: .7))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 12, 10),
          child: LayoutBuilder(builder: (ctx, bc) {
            final titleCol = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
              if (subtitle != null) Text(subtitle!, style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
            ]);
            if (trailing == null) return titleCol;
            // En pantallas angostas, los filtros/acciones (trailing) bajan debajo del título en vez de apretarlo.
            if (bc.maxWidth < 480) {
              return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [titleCol, const SizedBox(height: 8), trailing!]);
            }
            return Row(children: [Expanded(child: titleCol), trailing!]);
          }),
        ),
        Divider(height: 1, color: cs.outlineVariant.withValues(alpha: .7)),
        Padding(padding: padding, child: child),
      ]),
    );
  }
}

class _Pill extends StatelessWidget {
  final String text;
  final Color color;
  const _Pill(this.text, this.color);
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
        decoration: BoxDecoration(color: color.withValues(alpha: .14), borderRadius: BorderRadius.circular(20)),
        child: Text(text, style: TextStyle(fontSize: 11.5, color: color, fontWeight: FontWeight.w800)),
      );
}

Widget _t(String s, {bool bold = false, Color? color, double size = 13, TextDecoration? deco}) =>
    Text(s, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: bold ? FontWeight.w800 : FontWeight.w400, color: color, fontSize: size, decoration: deco));

class _TCol {
  final String label;
  final double? width; // ancho fijo; si es null ocupa lo que sobra según [flex]
  final int flex;
  final bool right;
  final String? sortKey; // si no es null, el encabezado se puede tocar para ordenar por esta clave
  const _TCol(this.label, {this.width, this.flex = 1, this.right = false, this.sortKey});
}

/// Tabla simple con encabezado, filas alternadas y desplazamiento horizontal si la pantalla es angosta.
/// Si [maxBodyHeight] se indica, el encabezado queda fijo y solo las filas se desplazan dentro de ese alto
/// (útil cuando hay muchas filas y si no se pierde de vista a qué columna pertenece cada dato).
class _DTable extends StatelessWidget {
  final List<_TCol> cols;
  final List<List<Widget>> rows;
  final List<Color?>? colors;
  final List<VoidCallback?>? onTap;
  final double? maxBodyHeight;
  final String? sortBy;
  final bool sortAsc;
  final ValueChanged<String>? onSort;
  const _DTable({required this.cols, required this.rows, this.colors, this.onTap, this.maxBodyHeight, this.sortBy, this.sortAsc = true, this.onSort});

  Widget _cell(_TCol c, Widget child) {
    final inner = Padding(padding: const EdgeInsets.only(right: 10), child: Align(alignment: c.right ? Alignment.centerRight : Alignment.centerLeft, child: child));
    return c.width != null ? SizedBox(width: c.width, child: inner) : Expanded(flex: c.flex, child: inner);
  }

  Widget _headerCell(_TCol c, ColorScheme cs) {
    final active = c.sortKey != null && c.sortKey == sortBy;
    final txt = Text(c.label, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: active ? cs.primary : cs.onSurfaceVariant, letterSpacing: .2));
    if (c.sortKey == null || onSort == null) return _cell(c, txt);
    // flechitas como texto, no Icon: en este build los iconos de Material a veces no se pintan (ya pasó con
    // el candado de "pagar igual"), un glifo de texto siempre se ve.
    final arrow = Text(active ? (sortAsc ? '▲' : '▼') : '⇅', style: TextStyle(fontSize: 10, color: active ? cs.primary : cs.onSurfaceVariant.withValues(alpha: .5)));
    final content = Row(mainAxisSize: MainAxisSize.min, mainAxisAlignment: c.right ? MainAxisAlignment.end : MainAxisAlignment.start, children: [
      if (c.right) ...[arrow, const SizedBox(width: 3)],
      Flexible(child: txt),
      if (!c.right) ...[const SizedBox(width: 3), arrow],
    ]);
    return _cell(c, InkWell(onTap: () => onSort!(c.sortKey!), child: content));
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final fixed = cols.fold<double>(0, (s, c) => s + (c.width ?? 0));
    final flexSum = cols.fold<int>(0, (s, c) => s + (c.width == null ? c.flex : 0));
    final minW = fixed + flexSum * 90 + 24;
    return LayoutBuilder(builder: (ctx, bc) {
      final w = bc.maxWidth.isFinite ? bc.maxWidth : minW;
      final scroll = w < minW;
      final header = Container(
        color: cs.surfaceContainerHighest.withValues(alpha: .55),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        child: Row(children: [for (final c in cols) _headerCell(c, cs)]),
      );
      Widget rowAt(int i) => InkWell(
            onTap: onTap?[i],
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: colors?[i] ?? (i.isOdd ? cs.surfaceContainerHighest.withValues(alpha: .22) : null),
                border: Border(bottom: BorderSide(color: cs.outlineVariant.withValues(alpha: .4))),
              ),
              child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [for (var j = 0; j < cols.length; j++) _cell(cols[j], rows[i][j])]),
            ),
          );
      final body = maxBodyHeight != null && rows.length > 6
          ? SizedBox(height: maxBodyHeight, child: Scrollbar(child: ListView.builder(itemCount: rows.length, itemBuilder: (ctx, i) => rowAt(i))))
          : Column(children: [for (var i = 0; i < rows.length; i++) rowAt(i)]);
      final table = SizedBox(width: scroll ? minW : w, child: Column(children: [header, body]));
      return scroll ? SingleChildScrollView(scrollDirection: Axis.horizontal, child: table) : table;
    });
  }
}

/// Control de dos segmentos para decidir si un cobro retenido por mora se paga igual.
class _ForzadoSegment extends StatelessWidget {
  final bool forzado;
  final ValueChanged<bool> onChanged;
  const _ForzadoSegment({required this.forzado, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    Widget seg(String label, bool active, Color activeBg, VoidCallback onTap) => InkWell(
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
            color: active ? activeBg : Colors.transparent,
            child: Text(label, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: active ? Colors.white : cs.onSurfaceVariant)),
          ),
        );
    return Container(
      decoration: BoxDecoration(border: Border.all(color: cs.outlineVariant), borderRadius: BorderRadius.circular(20)),
      clipBehavior: Clip.antiAlias,
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        seg('Retenida', !forzado, Colors.red.shade700, () => onChanged(false)),
        seg('Pagar', forzado, Colors.green.shade700, () => onChanged(true)),
      ]),
    );
  }
}

/// Barra de totales al pie de una tabla: una o más parejas etiqueta/valor, separadas por puntos.
class _TotalsBar extends StatelessWidget {
  final List<(String, String)> items;
  const _TotalsBar(this.items);
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      color: cs.surfaceContainerHighest.withValues(alpha: .4),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      child: Wrap(
        alignment: WrapAlignment.end,
        spacing: 16,
        children: [
          for (final it in items)
            Text.rich(TextSpan(children: [
              TextSpan(text: '${it.$1}: ', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
              TextSpan(text: it.$2, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800)),
            ])),
        ],
      ),
    );
  }
}

class _Kpi extends StatelessWidget {
  final String label, value;
  final Color color;
  const _Kpi(this.label, this.value, this.color);
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
        decoration: BoxDecoration(color: color.withValues(alpha: .07), borderRadius: BorderRadius.circular(12), border: Border(left: BorderSide(color: color, width: 4))),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: TextStyle(fontSize: 12, color: color, fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
          FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text(value, style: TextStyle(fontSize: 22, fontWeight: FontWeight.w900, color: color))),
        ]),
      );
}

class _KpiRow extends StatelessWidget {
  final List<_Kpi> items;
  const _KpiRow(this.items);
  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (ctx, bc) {
        if (bc.maxWidth >= 760) {
          return Row(children: [for (var i = 0; i < items.length; i++) ...[if (i > 0) const SizedBox(width: 12), Expanded(child: items[i])]]);
        }
        final w = (bc.maxWidth - 10) / 2;
        return Wrap(spacing: 10, runSpacing: 10, children: [for (final k in items) SizedBox(width: w, child: k)]);
      });
}

class _MonthBar extends StatelessWidget {
  final String label;
  final VoidCallback onPrev, onNext;
  const _MonthBar({required this.label, required this.onPrev, required this.onNext});
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      decoration: BoxDecoration(color: cs.surface, borderRadius: BorderRadius.circular(30), border: Border.all(color: cs.outlineVariant)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        IconButton(visualDensity: VisualDensity.compact, onPressed: onPrev, icon: const Icon(Icons.chevron_left)),
        SizedBox(width: 150, child: Center(child: Text(label, style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w900, letterSpacing: .4)))),
        IconButton(visualDensity: VisualDensity.compact, onPressed: onNext, icon: const Icon(Icons.chevron_right)),
      ]),
    );
  }
}

/// Monto editable que se confirma al salir del campo o con Enter.
class _AmountField extends StatefulWidget {
  final double value;
  final ValueChanged<double> onCommit;
  final String label;
  // marca de autoguardado (igual que en Clientes/Nómina): opcional, solo si el padre lleva el estado.
  final AutoMarks? marks;
  final String? marksKey;
  const _AmountField({super.key, required this.value, required this.onCommit, this.label = 'Por mes', this.marks, this.marksKey});
  @override
  State<_AmountField> createState() => _AmountFieldState();
}

class _AmountFieldState extends State<_AmountField> {
  late final TextEditingController _c = TextEditingController(text: _fmt.format(widget.value));
  final FocusNode _f = FocusNode();

  @override
  void initState() {
    super.initState();
    _f.addListener(() {
      if (!_f.hasFocus) _commit();
    });
  }

  @override
  void didUpdateWidget(covariant _AmountField old) {
    super.didUpdateWidget(old);
    if (old.value != widget.value && !_f.hasFocus) _c.text = _fmt.format(widget.value);
  }

  @override
  void dispose() {
    _c.dispose();
    _f.dispose();
    super.dispose();
  }

  void _commit() {
    var t = _c.text.trim().replaceAll(RegExp(r'[^\d,.]'), '');
    if (t.contains(',')) t = t.replaceAll('.', '').replaceAll(',', '.');
    // $0 es válido: significa "este mes no se descuenta nada" (acuerdo verbal con el vendedor).
    final v = double.tryParse(t);
    if (v == null || v < 0) {
      _c.text = _fmt.format(widget.value);
      return;
    }
    if ((v - widget.value).abs() > 0.004) {
      if (widget.marks != null && widget.marksKey != null) widget.marks!.set([widget.marksKey!], AutoState.saving);
      widget.onCommit(v);
    }
  }

  @override
  Widget build(BuildContext context) {
    var decoration = InputDecoration(labelText: widget.label, prefixText: '\$ ', isDense: true, border: const OutlineInputBorder(), floatingLabelBehavior: FloatingLabelBehavior.always);
    if (widget.marks != null && widget.marksKey != null) decoration = widget.marks!.decorate(widget.marksKey!, decoration);
    return SizedBox(
        width: 124,
        child: TextField(
          controller: _c,
          focusNode: _f,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          textAlign: TextAlign.right,
          style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14),
          decoration: decoration,
          onSubmitted: (_) => _commit(),
        ),
      );
  }
}

(String, Color) _estadoLiq(String e) => switch (e) { 'pagada' => ('Pagada', Colors.green.shade700), 'liquidada' => ('Liquidada', Colors.indigo), _ => ('En cálculo', Colors.blueGrey) };

// ───────────────────────── Comisiones del mes ─────────────────────────

class _ComisionesTab extends StatefulWidget {
  const _ComisionesTab();
  @override
  State<_ComisionesTab> createState() => _ComisionesTabState();
}

class _ComisionesTabState extends State<_ComisionesTab> with AutomaticKeepAliveClientMixin {
  late DateTime _mes;
  Map<String, dynamic>? _data;
  bool _loading = true;
  String? _error;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    final n = DateTime.now();
    _mes = DateTime(n.year, n.month, 1); // abre en el mes en curso (aunque lo que se liquida sea el anterior)
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final r = await SupabaseService.getComisiones(_mes);
      if (mounted) setState(() => _data = r);
    } catch (e) {
      if (mounted) setState(() => _error = _err(e));
    }
    if (mounted) setState(() => _loading = false);
  }

  void _move(int d) {
    _mes = DateTime(_mes.year, _mes.month + d, 1);
    _load();
  }

  Future<void> _open(Map<String, dynamic> a) async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => _DetalleScreen(sellerId: (a['seller_id'] as num).toInt(), nombre: '${a['seller_name']}', mes: _mes)));
    _load();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final cs = Theme.of(context).colorScheme;
    final wide = _wideOf(context);
    final aliados = [for (final a in (_data?['aliados'] as List? ?? const [])) Map<String, dynamic>.from(a as Map)];
    double sum(String k) => aliados.fold(0.0, (s, a) => s + _n((a['resumen'] as Map)[k]));
    final sinFecha = aliados.fold<int>(0, (s, a) => s + (((a['resumen'] as Map)['sin_fecha_real_n'] as num?)?.toInt() ?? 0));
    final sinFechaMonto = sum('sin_fecha_real_monto');
    final regla = _data?['regla'] == null ? null : Map<String, dynamic>.from(_data!['regla'] as Map);
    final mesLabel = comisionMesLabel(_mes.toIso8601String().substring(0, 10)).toUpperCase();

    final Widget body = _loading
        ? const Center(child: CircularProgressIndicator())
        : _error != null
            ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(_error!, textAlign: TextAlign.center)))
            : RefreshIndicator(
                onRefresh: _load,
                child: ListView(padding: EdgeInsets.fromLTRB(wide ? 24 : 12, 8, wide ? 24 : 12, 40), children: [
                  if (_data?['sin_reglas'] == true)
                    Container(
                      margin: const EdgeInsets.only(bottom: 16),
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(color: Colors.amber.shade100, borderRadius: BorderRadius.circular(12)),
                      child: const Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Icon(Icons.info_outline, size: 20),
                        SizedBox(width: 10),
                        Expanded(child: Text('No hay una regla general vigente para este mes. En la pestaña Reglas crea una con «Aplica a: Todos los aliados» y vigente desde antes de este mes (define el porcentaje y los días de mora). Las reglas por aliado solo cambian el porcentaje.')),
                      ]),
                    ),
                  _KpiRow([
                    _Kpi('Cobrado en el mes', _m(sum('cobrado')), cs.primary),
                    _Kpi('Comisión generada', _m(sum('comision_generada')), Colors.indigo),
                    _Kpi('Retenida por mora', _m(sum('retenida')), Colors.red.shade700),
                    _Kpi('Cargos a descontar', _m(sum('cruce')), Colors.deepOrange),
                    _Kpi('Neto a pagar', _m(sum('neto')), Colors.green.shade700),
                  ]),
                  if (regla != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: Text(
                          'Regla del mes: ${_fmt.format(_n(regla['porcentaje']))} % sobre lo cobrado · sin comisión con más de ${regla['dias_sin_comision']} días de mora (desde ${regla['criterio_sin_comision'] == 'facturacion' ? 'facturación' : 'entrega'}) · '
                          'cargo al vendedor con más de ${regla['dias_cargo']} días (desde ${regla['criterio_cargo'] == 'facturacion' ? 'facturación' : 'entrega'})',
                          style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
                    ),
                  if (sinFecha > 0)
                    Container(
                      margin: const EdgeInsets.only(top: 12),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(color: Colors.blueGrey.shade50, borderRadius: BorderRadius.circular(12)),
                      child: Row(children: [
                        const Icon(Icons.history_toggle_off, size: 20),
                        const SizedBox(width: 10),
                        Expanded(child: Text('$sinFecha cobros (${_m(sinFechaMonto)}) vienen del sistema anterior sin fecha real de cobro y no cuentan en este mes.', style: const TextStyle(fontSize: 12.5))),
                      ]),
                    ),
                  const SizedBox(height: 18),
                  _Panel(
                    title: 'Aliados comerciales',
                    subtitle: aliados.isEmpty ? null : '${aliados.length} con movimiento en $mesLabel · toca una fila para ver el detalle por factura',
                    padding: EdgeInsets.zero,
                    child: aliados.isEmpty
                        ? const Padding(padding: EdgeInsets.all(32), child: Center(child: Text('Sin movimientos en este mes')))
                        : wide
                            ? _DTable(
                                cols: const [
                                  _TCol('ALIADO', flex: 3),
                                  _TCol('ESTADO', width: 110),
                                  _TCol('COBROS', width: 70, right: true),
                                  _TCol('COBRADO', width: 110, right: true),
                                  _TCol('COMISIÓN', width: 110, right: true),
                                  _TCol('RETENIDA', width: 100, right: true),
                                  _TCol('CARGOS', width: 110, right: true),
                                  _TCol('NETO A PAGAR', width: 120, right: true),
                                  _TCol('', width: 34),
                                ],
                                rows: [
                                  for (final a in aliados)
                                    () {
                                      final r = Map<String, dynamic>.from(a['resumen'] as Map);
                                      final (txt, col) = _estadoLiq('${a['estado']}');
                                      final nuevos = (r['cargos_nuevos_n'] as num?)?.toInt() ?? 0;
                                      return <Widget>[
                                        Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                          _t('${a['seller_name']}', bold: true, size: 14),
                                          if (nuevos > 0) _t('$nuevos facturas nuevas para cargar (${_m(r['cargos_nuevos_monto'])})', size: 11.5, color: Colors.deepOrange),
                                        ]),
                                        _Pill(txt, col),
                                        _t('${r['cobros']}'),
                                        _t(_m(r['cobrado'])),
                                        _t(_m(r['comision_a_pagar'])),
                                        _t(_n(r['retenida']) > 0 ? _m(r['retenida']) : '—', color: _n(r['retenida']) > 0 ? Colors.red.shade700 : null),
                                        _t(_n(r['cruce']) > 0 ? '− ${_m(r['cruce'])}' : '—', color: _n(r['cruce']) > 0 ? Colors.deepOrange : null),
                                        _t(_m(r['neto']), bold: true, size: 14.5, color: Colors.green.shade800),
                                        const Icon(Icons.chevron_right, size: 20),
                                      ];
                                    }(),
                                ],
                                onTap: [for (final a in aliados) () => _open(a)],
                              )
                            : Column(children: [for (final a in aliados) _AliadoTile(a, onOpen: () => _open(a))]),
                  ),
                ]),
              );

    return _Page(
      child: Column(children: [
        Padding(
          padding: EdgeInsets.fromLTRB(wide ? 24 : 12, 16, wide ? 24 : 12, 8),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Comisiones del mes', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w900)),
            const SizedBox(height: 10),
            Align(
              alignment: Alignment.centerRight,
              child: Wrap(spacing: 10, crossAxisAlignment: WrapCrossAlignment.center, children: [
                _MonthBar(label: mesLabel, onPrev: () => _move(-1), onNext: () => _move(1)),
                if (aliados.isNotEmpty)
                  OutlinedButton.icon(
                    onPressed: () => showComisionesMesPrintSheet(context, aliados, _mes, companyName: 'Diservenca', companyRif: 'J-40295034-9'),
                    icon: const Icon(Icons.print, size: 16),
                    label: const Text('Imprimir / Exportar', style: TextStyle(fontSize: 12.5)),
                  ),
              ]),
            ),
          ]),
        ),
        Expanded(child: body),
      ]),
    );
  }
}

class _AliadoTile extends StatelessWidget {
  final Map<String, dynamic> a;
  final VoidCallback onOpen;
  const _AliadoTile(this.a, {required this.onOpen});
  @override
  Widget build(BuildContext context) {
    final r = Map<String, dynamic>.from(a['resumen'] as Map);
    final (txt, col) = _estadoLiq('${a['estado']}');
    return ListTile(
      onTap: onOpen,
      title: Row(children: [Expanded(child: Text('${a['seller_name']}', style: const TextStyle(fontWeight: FontWeight.w700))), _Pill(txt, col)]),
      subtitle: Text('${r['cobros']} cobros · cobrado ${_m(r['cobrado'])} · comisión ${_m(r['comision_a_pagar'])}'
          '${_n(r['retenida']) > 0 ? ' · retenida ${_m(r['retenida'])}' : ''}'
          '${_n(r['cruce']) > 0 ? ' · cargos −${_m(r['cruce'])}' : ''}'
          '${(r['cargos_nuevos_n'] as num? ?? 0) > 0 ? '\n${r['cargos_nuevos_n']} facturas nuevas para cargar al aliado (${_m(r['cargos_nuevos_monto'])})' : ''}'),
      trailing: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.end, children: [
        const Text('Neto', style: TextStyle(fontSize: 10.5)),
        Text(_m(r['neto']), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
      ]),
      isThreeLine: (r['cargos_nuevos_n'] as num? ?? 0) > 0,
    );
  }
}

// ───────────────────────── Detalle de un aliado ─────────────────────────

class _DetalleScreen extends StatefulWidget {
  final int sellerId;
  final String nombre;
  final DateTime mes;
  const _DetalleScreen({required this.sellerId, required this.nombre, required this.mes});
  @override
  State<_DetalleScreen> createState() => _DetalleScreenState();
}

class _DetalleScreenState extends State<_DetalleScreen> {
  Map<String, dynamic>? _det;
  bool _busy = false;
  String? _error;
  final Map<String, int> _cuotas = {};
  final Map<String, double> _montos = {}; // monto acordado a descontar por mes: cuenta_id (facturas nuevas) o c<cargo_id> (planes en curso)
  final Set<int> _forzados = {}; // abono_id de cobros retenidos por mora que igual se pagan (dinero en tránsito, etc.)
  String _filtro = 'todas';
  final _searchCtrl = TextEditingController();
  String _search = '';
  String? _sortBy;
  bool _sortAsc = true;
  bool _resumenCollapsed = false;

  void _onSort(String key) {
    setState(() {
      if (_sortBy == key) {
        _sortAsc = !_sortAsc;
      } else {
        _sortBy = key;
        _sortAsc = true;
      }
    });
  }

  void _setForzado(int abonoId, bool value) {
    setState(() {
      if (value) {
        _forzados.add(abonoId);
      } else {
        _forzados.remove(abonoId);
      }
    });
    _saveDraftSoon(['f$abonoId']);
    _load();
  }

  // Borrador compartido por servidor (igual que en Nómina): lo que se escribe aquí queda guardado, así
  // Cobranza puede ver y preparar el dinero por vendedor antes de liquidar el mes, y si dos personas abren
  // el mismo aliado en pantallas distintas, ambas ven lo último que se escribió (de cualquiera de las dos).
  late final AutoMarks _marks = AutoMarks(() {
    if (mounted) setState(() {});
  });
  Timer? _draftTimer;

  @override
  void initState() {
    super.initState();
    _initDraft();
  }

  Future<void> _initDraft() async {
    try {
      final b = await SupabaseService.getComisionBorrador(widget.sellerId, widget.mes);
      if (b != null) {
        final m = b['montos'] as Map?;
        final c = b['cuotas'] as Map?;
        final f = b['forzados'] as List?;
        if (m != null) for (final e in m.entries) _montos['${e.key}'] = (e.value as num).toDouble();
        if (c != null) for (final e in c.entries) _cuotas['${e.key}'] = (e.value as num).toInt();
        if (f != null) for (final v in f) _forzados.add((v as num).toInt());
      }
    } catch (_) {}
    await _load();
  }

  /// Guarda el borrador en el servidor un momento después del último cambio (no en cada tecla).
  void _saveDraftSoon(Iterable<String> keys) {
    _draftTimer?.cancel();
    _draftTimer = Timer(const Duration(milliseconds: 600), () async {
      try {
        await SupabaseService.saveComisionBorrador(widget.sellerId, widget.mes, {'montos': _montos, 'cuotas': _cuotas, 'forzados': _forzados.toList()});
        _marks.set(keys, AutoState.saved);
      } catch (_) {
        _marks.set(keys, AutoState.error, message: 'No se pudo guardar');
      }
    });
  }

  @override
  void dispose() {
    _draftTimer?.cancel();
    _marks.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    // Con la lista ya a la vista no se muestra el spinner de pantalla completa: cada vez que se cambia una
    // cuota o un monto se recalcula en el servidor, y reemplazar toda la pantalla haría que se fuera al
    // principio y se sintiera como una recarga. Se mantiene lo que ya hay mientras llega el nuevo cálculo.
    try {
      final r = await SupabaseService.getComisionDetalle(widget.sellerId, widget.mes, cuotas: _cuotas, montos: _montos, forzados: _forzados.toList());
      if (mounted) setState(() {
        _det = r;
        _error = null;
      });
    } catch (e) {
      if (mounted) {
        if (_det == null) {
          setState(() => _error = _err(e));
        } else {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_err(e))));
        }
      }
    }
  }

  void _snack(String t) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t)));

  Future<void> _verAbonosFactura(Map<String, dynamic> c) async {
    showDialog(context: context, barrierDismissible: true, builder: (_) => _FacturaAbonosDialog(cuentaId: (c['cuenta_id'] as num).toInt(), factura: '${c['factura']}', cliente: '${c['cliente'] ?? ''}', total: _n(c['total_factura']), saldo: _n(c['saldo_factura'])));
  }

  Future<void> _liquidar() async {
    final neto = _n((_det!['resumen'] as Map)['neto']);
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Liquidar comisión'),
        content: Text('Se congela el cálculo de ${comisionMesLabel(_det!['periodo'])} para ${widget.nombre}: neto a pagar ${_m(neto)}. '
            'Las facturas nuevas quedan cargadas al aliado con el plan de cuotas elegido.'),
        actions: [TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancelar')), FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Liquidar'))],
      ),
    );
    if (ok != true) return;
    setState(() => _busy = true);
    try {
      await SupabaseService.liquidarComision(widget.mes, widget.sellerId, cuotas: _cuotas, montos: _montos, forzados: _forzados.toList());
      _snack('Liquidación guardada');
      await _load();
    } catch (e) {
      _snack(_err(e));
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _pagar() async {
    final done = await showDialog<bool>(context: context, builder: (_) => _PagarDialog(liquidacionId: (_det!['liquidacion_id'] as num).toInt(), neto: _n((_det!['resumen'] as Map)['neto'])));
    if (done == true) {
      _snack('Pago registrado');
      _load();
    }
  }

  Future<String?> _phone() async {
    try {
      final List<Seller> s = await SupabaseService.getSellers();
      return s.where((x) => x.id == widget.sellerId).firstOrNull?.phone;
    } catch (_) {
      return null;
    }
  }

  Future<void> _whatsapp() async {
    final phone = await _phone();
    final bytes = await buildComisionPdf(_det!, companyName: 'Diservenca', companyRif: 'J-40295034-9');
    if (!mounted) return;
    final r = Map<String, dynamic>.from(_det!['resumen'] as Map);
    await shareWhatsAppPdf(
      context,
      bytes: bytes,
      filename: 'Comisiones ${widget.nombre} ${comisionMesLabel(_det!['periodo'])}',
      phone: phone,
      message: 'Hola ${widget.nombre}, te enviamos la liquidación de comisiones de ${comisionMesLabel(_det!['periodo'])}. Neto a pagar: ${_m(r['neto'])}.',
    );
  }

  @override
  Widget build(BuildContext context) {
    final det = _det;
    return Scaffold(
      // Sin título: el nombre del aliado ya aparece como encabezado grande debajo, no hace falta repetirlo aquí.
      appBar: AppBar(),
      // Sin el límite de ancho de _Page: en escritorio este módulo necesita todo el ancho disponible
      // para que el resumen quede fijo a la izquierda y el detalle de facturas no tenga que desplazarse.
      body: det == null
          ? (_error != null ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(_error!))) : const Center(child: CircularProgressIndicator()))
          : _body(det),
    );
  }

  Widget _resumen(Map<String, dynamic> det) {
    final res = Map<String, dynamic>.from(det['resumen'] as Map);
    final regla = Map<String, dynamic>.from(det['regla'] as Map);
    final estado = '${det['estado'] ?? 'calculo'}';
    final (txt, col) = _estadoLiq(estado);
    Widget row(String a, String v, {bool bold = false, Color? color}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(child: Text(a, style: TextStyle(fontWeight: bold ? FontWeight.w800 : FontWeight.w400, fontSize: 13.5))),
            const SizedBox(width: 10),
            Text(v, style: TextStyle(fontWeight: FontWeight.w800, color: color, fontSize: bold ? 16 : 14)),
          ]),
        );
    return _Panel(
      title: 'Resumen · ${comisionMesLabel(det['periodo']).toUpperCase()}',
      trailing: _Pill(txt, col),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        row('Cobrado en el mes (${res['cobros']} cobros)', _m(res['cobrado'])),
        row('Comisión ${_fmt.format(_n(regla['porcentaje']))} %', _m(res['comision_generada'])),
        if (_n(res['retenida']) > 0) row('Retenida: más de ${regla['dias_sin_comision']} días de mora', '− ${_m(res['retenida'])}', color: Colors.red.shade700),
        row('Comisión a pagar', _m(res['comision_a_pagar']), bold: true),
        if (_n(res['cruce']) > 0) row('Cruce: cargos por facturas vencidas', '− ${_m(res['cruce'])}', color: Colors.red.shade700),
        if (_n(res['cruce_prestamos']) > 0) row('Cruce: préstamo a socios/personal', '− ${_m(res['cruce_prestamos'])}', color: Colors.red.shade700),
        const Divider(height: 22),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(color: Colors.green.withValues(alpha: .1), borderRadius: BorderRadius.circular(10)),
          child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
            const Text('NETO A PAGAR', style: TextStyle(fontWeight: FontWeight.w900)),
            Text(_m(res['neto']), style: TextStyle(fontWeight: FontWeight.w900, fontSize: 22, color: Colors.green.shade800)),
          ]),
        ),
        const SizedBox(height: 14),
        if (estado == 'pagada')
          Container(
            padding: const EdgeInsets.symmetric(vertical: 12),
            alignment: Alignment.center,
            decoration: BoxDecoration(color: Colors.green.withValues(alpha: .12), borderRadius: BorderRadius.circular(10)),
            child: const Text('✓ Liquidación pagada', style: TextStyle(fontWeight: FontWeight.w800, color: Colors.green)),
          )
        else if (estado == 'liquidada')
          FilledButton.icon(onPressed: _busy ? null : _pagar, icon: const Icon(Icons.payments), label: Text('Registrar pago · ${_m(res['neto'])}'))
        else
          FilledButton.icon(onPressed: _busy ? null : _liquidar, icon: const Icon(Icons.lock), label: const Text('Liquidar este mes')),
        const SizedBox(height: 8),
        Row(children: [
          Expanded(child: OutlinedButton.icon(onPressed: _whatsapp, icon: const Icon(Icons.send, size: 18), label: const Text('WhatsApp'))),
          const SizedBox(width: 8),
          Expanded(child: OutlinedButton.icon(onPressed: () => showComisionPrintSheet(context, det, companyName: 'Diservenca', companyRif: 'J-40295034-9'), icon: const Icon(Icons.print, size: 18), label: const Text('Imprimir / PDF'))),
        ]),
        const SizedBox(height: 10),
        Text(
            'Mora sin comisión: desde la ${_critLabel(regla['criterio_sin_comision'])} más los días de crédito, con más de ${regla['dias_sin_comision']} días. '
            'Cargo al vendedor: desde la ${_critLabel(regla['criterio_cargo'])}, con más de ${regla['dias_cargo']} días.',
            style: TextStyle(fontSize: 11.5, color: Theme.of(context).colorScheme.onSurfaceVariant)),
      ]),
    );
  }

  Widget _cargosNuevos(Map<String, dynamic> det, List<Map<String, dynamic>> nuevos) {
    final regla = Map<String, dynamic>.from(det['regla'] as Map);
    final editable = '${det['estado']}' == 'calculo';
    return _Panel(
      title: 'Cargos al vendedor (${nuevos.length})',
      subtitle: 'Facturas con más de ${regla['dias_cargo']} días de mora (desde ${regla['criterio_cargo'] == 'facturacion' ? 'facturación' : 'entrega'})${editable ? ' · escribe cuánto se descuenta cada mes, o \$0 si este mes no se descuenta (acuerdo con el vendedor)' : ''}',
      padding: EdgeInsets.zero,
      child: Column(children: [
        for (final c in nuevos)
          Container(
            padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
            decoration: BoxDecoration(border: Border(bottom: BorderSide(color: Theme.of(context).colorScheme.outlineVariant.withValues(alpha: .4)))),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Factura ${c['factura']} · ${c['cliente'] ?? ''}', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5)),
                  Text('Entrega ${_d(c['entrega'])} (${_origen(c['origen'])}) · mora ${c['mora']} d', style: const TextStyle(fontSize: 12)),
                  Text('Saldo a cargo ${_m(c['saldo'])}', style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800)),
                  Text('${c['cuotas']} ${(c['cuotas'] as num?) == 1 ? 'cuota' : 'cuotas'}', style: TextStyle(fontSize: 11.5, color: Theme.of(context).colorScheme.onSurfaceVariant)),
                ]),
              ),
              if (editable)
                Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                  const SizedBox(height: 8),
                  _AmountField(
                    key: ValueKey('n${c['cuenta_id']}_${c['cuota']}'),
                    value: _n(c['cuota']),
                    marks: _marks,
                    marksKey: 'n${c['cuenta_id']}',
                    onCommit: (v) {
                      _montos['${c['cuenta_id']}'] = v;
                      _saveDraftSoon(['n${c['cuenta_id']}']);
                      _load();
                    },
                  ),
                  PopupMenuButton<int>(
                    tooltip: 'Dividir en cuotas iguales',
                    onSelected: (n) {
                      _montos.remove('${c['cuenta_id']}');
                      _cuotas['${c['cuenta_id']}'] = n;
                      _saveDraftSoon(['n${c['cuenta_id']}']);
                      _load();
                    },
                    itemBuilder: (_) => [for (final n in const [1, 2, 3, 4, 6, 8, 10, 12]) PopupMenuItem(value: n, child: Text(n == 1 ? 'Todo en 1 cuota' : 'Dividir en $n cuotas iguales'))],
                    child: const Padding(padding: EdgeInsets.only(top: 4), child: Text('Dividir en cuotas iguales ▾', style: TextStyle(fontSize: 11.5, color: Colors.deepOrange, fontWeight: FontWeight.w700))),
                  ),
                ])
              else
                Text('${_m(c['cuota'])} por mes', style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
            ]),
          ),
      ]),
    );
  }

  Widget _body(Map<String, dynamic> det) {
    final cs = Theme.of(context).colorScheme;
    final cobros = [for (final c in (det['cobros'] as List? ?? const [])) Map<String, dynamic>.from(c as Map)];
    final editableCobros = '${det['estado']}' == 'calculo';
    final devs = [for (final c in (det['devoluciones'] as List? ?? const [])) Map<String, dynamic>.from(c as Map)];
    final nuevos = [for (final c in (det['cargos_nuevos'] as List? ?? const [])) Map<String, dynamic>.from(c as Map)];
    final exist = [for (final c in (det['cargos_existentes'] as List? ?? const [])) Map<String, dynamic>.from(c as Map)];
    final cruce = [for (final c in (det['cruce'] as List? ?? const [])) Map<String, dynamic>.from(c as Map)];
    final prestamos = [for (final c in (det['prestamos_cruce'] as List? ?? const [])) Map<String, dynamic>.from(c as Map)];
    final q = _search.trim().toLowerCase();
    final shown = cobros
        .where((c) => _filtro == 'todas' || c['estado'] == (_filtro == 'pagan' ? 'paga' : 'retenida'))
        .where((c) => q.isEmpty || '${c['cliente'] ?? ''}'.toLowerCase().contains(q) || '${c['factura'] ?? ''}'.contains(q))
        .toList();
    if (_sortBy != null) {
      final key = _sortBy!;
      int cmp(Map<String, dynamic> a, Map<String, dynamic> b) {
        switch (key) {
          case 'factura':
            return (_n(a['factura'])).compareTo(_n(b['factura']));
          case 'cliente':
            return '${a['cliente'] ?? ''}'.toLowerCase().compareTo('${b['cliente'] ?? ''}'.toLowerCase());
          case 'fecha_cobro':
          case 'entrega':
          case 'vence':
            final da = DateTime.tryParse('${a[key]}');
            final db = DateTime.tryParse('${b[key]}');
            if (da == null && db == null) return 0;
            if (da == null) return -1;
            if (db == null) return 1;
            return da.compareTo(db);
          case 'estado':
            return '${a['estado']}'.compareTo('${b['estado']}');
          default:
            return _n(a[key]).compareTo(_n(b[key]));
        }
      }

      shown.sort(_sortAsc ? cmp : (a, b) => cmp(b, a));
    }
    final wide = _wideOf(context);

    final left = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _resumen(det),
      if (nuevos.isNotEmpty) _cargosNuevos(det, nuevos),
      if (exist.isNotEmpty)
        _Panel(
          title: 'Planes de pago en curso',
          subtitle: '${det['estado']}' == 'calculo' ? 'Puedes cambiar lo que se descuenta este mes; queda como la cuota del plan' : null,
          padding: EdgeInsets.zero,
          child: _DTable(
            cols: const [_TCol('FACTURA', width: 64), _TCol('CLIENTE', flex: 1), _TCol('ESTE MES', width: 116, right: true), _TCol('SALDO', width: 76, right: true)],
            rows: [
              for (final c in exist)
                [
                  _t('${c['factura']}', bold: true),
                  _t('${c['cliente'] ?? ''}'),
                  '${det['estado']}' == 'calculo'
                      ? Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: _AmountField(
                            key: ValueKey('e${c['cargo_id']}_${c['cuota_mes']}'),
                            value: _n(c['cuota_mes']),
                            label: 'Descontar',
                            marks: _marks,
                            marksKey: 'c${c['cargo_id']}',
                            onCommit: (v) {
                              _montos['c${c['cargo_id']}'] = v;
                              _saveDraftSoon(['c${c['cargo_id']}']);
                              _load();
                            },
                          ),
                        )
                      : _t(_m(c['cuota_mes'])),
                  _t(_m(c['saldo']), bold: true),
                ],
            ],
          ),
        ),
      if (cruce.isNotEmpty)
        _Panel(
          title: 'Descontado este mes',
          padding: EdgeInsets.zero,
          child: _DTable(
            cols: const [_TCol('FACTURA', width: 84), _TCol('CUOTA', width: 80, right: true), _TCol('DESCONTADO', width: 104, right: true), _TCol('PENDIENTE', right: true)],
            rows: [for (final c in cruce) [_t('${c['factura']}', bold: true), _t(_m(c['cuota'])), _t('− ${_m(c['descontado'])}', bold: true, color: Colors.red.shade700), _t(_m(c['pendiente']))]],
          ),
        ),
      if (prestamos.isNotEmpty)
        _Panel(
          title: 'Préstamo a socios/personal',
          subtitle: '${det['estado']}' == 'calculo' ? 'Por defecto se descuenta el saldo completo (hasta donde alcance la comisión); puedes dejarlo parcial o en \$0 este mes' : null,
          padding: EdgeInsets.zero,
          child: _DTable(
            cols: const [_TCol('PERSONA', flex: 1), _TCol('SALDO', width: 90, right: true), _TCol('ESTE MES', width: 116, right: true), _TCol('PENDIENTE', width: 90, right: true)],
            rows: [
              for (final c in prestamos)
                [
                  _t('${c['persona'] ?? ''}', bold: true),
                  _t(_m(c['saldo'])),
                  '${det['estado']}' == 'calculo'
                      ? Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: _AmountField(
                            key: ValueKey('p${c['interna_id']}_${c['propuesto']}'),
                            value: _n(c['propuesto']),
                            label: 'Descontar',
                            marks: _marks,
                            marksKey: 'p${c['interna_id']}',
                            onCommit: (v) {
                              _montos['p${c['interna_id']}'] = v;
                              _saveDraftSoon(['p${c['interna_id']}']);
                              _load();
                            },
                          ),
                        )
                      : _t('− ${_m(c['descontado'])}', bold: true, color: Colors.red.shade700),
                  _t(_m(c['pendiente']), bold: true),
                ],
            ],
          ),
        ),
    ]);

    final right = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _Panel(
        title: 'Detalle por factura cobrada (${cobros.length})',
        subtitle: 'Cada cobro del mes con su mora y la comisión que genera',
        padding: EdgeInsets.zero,
        trailing: Wrap(spacing: 10, crossAxisAlignment: WrapCrossAlignment.center, children: [
          SizedBox(
            width: 280,
            height: 36,
            child: TextField(
              controller: _searchCtrl,
              style: const TextStyle(fontSize: 12.5),
              decoration: InputDecoration(
                isDense: true,
                hintText: 'Buscar cliente o factura',
                hintStyle: const TextStyle(fontSize: 12),
                prefixIcon: const Icon(Icons.search, size: 18),
                suffixIcon: _search.isEmpty
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.clear, size: 16),
                        onPressed: () {
                          _searchCtrl.clear();
                          setState(() => _search = '');
                        },
                      ),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                contentPadding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              onChanged: (v) => setState(() => _search = v),
            ),
          ),
          Wrap(spacing: 6, children: [
            for (final f in const [('todas', 'Todas'), ('pagan', 'Pagan'), ('retenidas', 'Retenidas')])
              ChoiceChip(visualDensity: VisualDensity.compact, label: Text(f.$2, style: const TextStyle(fontSize: 12)), selected: _filtro == f.$1, onSelected: (_) => setState(() => _filtro = f.$1)),
          ]),
          OutlinedButton.icon(onPressed: () => showComisionPrintSheet(context, det, companyName: 'Diservenca', companyRif: 'J-40295034-9'), icon: const Icon(Icons.print, size: 16), label: const Text('Imprimir / Exportar', style: TextStyle(fontSize: 12.5))),
        ]),
        child: shown.isEmpty
            ? Padding(padding: const EdgeInsets.all(28), child: Center(child: Text(q.isNotEmpty ? 'Sin resultados para "$q"' : 'Sin cobros en este filtro')))
            : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                _DTable(
                maxBodyHeight: 560,
                sortBy: _sortBy,
                sortAsc: _sortAsc,
                onSort: _onSort,
                // CLIENTE queda con flex más bajo a propósito: era el único campo flexible y, al ocultar el
                // resumen (más ancho disponible) o en pantallas angostas, se llevaba todo el espacio extra
                // mientras los demás campos (estado, total factura, entrega) quedaban apretados.
                cols: const [
                  _TCol('FACTURA', width: 80, sortKey: 'factura'),
                  _TCol('CLIENTE', flex: 1, sortKey: 'cliente'),
                  _TCol('COBRO', width: 78, sortKey: 'fecha_cobro'),
                  _TCol('COBRADO', width: 100, right: true, sortKey: 'cobrado'),
                  _TCol('TOTAL FACTURA', width: 136, right: true, sortKey: 'total_factura'),
                  _TCol('ENTREGA', width: 112, sortKey: 'entrega'),
                  _TCol('VENCE', width: 78, sortKey: 'vence'),
                  _TCol('MORA', width: 76, right: true, sortKey: 'mora'),
                  _TCol('ESTADO', width: 150, sortKey: 'estado'),
                  _TCol('COMISIÓN', width: 92, right: true, sortKey: 'comision'),
                  _TCol('', width: 28),
                ],
                colors: [for (final c in shown) c['estado'] == 'retenida' ? Colors.red.withValues(alpha: .06) : null],
                onTap: [for (final c in shown) () => _verAbonosFactura(c)],
                rows: [
                  for (final c in shown)
                    [
                      _t('${c['factura']}', bold: true),
                      _t('${c['cliente'] ?? ''}'),
                      _t(_d(c['fecha_cobro'])),
                      Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                        _t(_m(c['cobrado'])),
                        if (_n(c['devuelto']) > 0) _t('dev. ${_m(c['devuelto'])}', size: 11, color: Colors.deepOrange),
                      ]),
                      Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                        _t(_m(c['total_factura'])),
                        if (_n(c['saldo_factura']) > 0.004) _t('saldo ${_m(c['saldo_factura'])}', size: 11, color: Colors.deepOrange) else _t('saldada', size: 11, color: Colors.green.shade700),
                      ]),
                      Column(crossAxisAlignment: CrossAxisAlignment.start, children: [_t(_d(c['entrega'])), _t(_origen(c['origen']), size: 11, color: cs.onSurfaceVariant)]),
                      _t(_d(c['vence'])),
                      _t('${c['mora']} d', color: c['estado'] == 'retenida' ? Colors.red.shade700 : null, bold: c['estado'] == 'retenida'),
                      () {
                        final retenidaBase = c['mora_retenida'] == true;
                        final forzado = c['forzado'] == true;
                        final isRetenida = c['estado'] == 'retenida';
                        final pill = _Pill(isRetenida ? 'Retenida' : 'Paga', isRetenida ? Colors.red.shade700 : Colors.green.shade700);
                        if (!retenidaBase || !editableCobros) return pill;
                        return _ForzadoSegment(forzado: forzado, onChanged: (v) => _setForzado((c['abono_id'] as num).toInt(), v));
                      }(),
                      _t(_m(c['comision']), bold: true, color: c['estado'] == 'retenida' ? Colors.red.shade700 : Colors.green.shade800, deco: c['estado'] == 'retenida' ? TextDecoration.lineThrough : null),
                      Icon(Icons.chevron_right, size: 18, color: cs.onSurfaceVariant),
                    ],
                ],
                ),
                _TotalsBar([
                  ('Cobros', '${shown.length}'),
                  ('Cobrado', _m(shown.fold<double>(0, (s, c) => s + _n(c['cobrado'])))),
                  ('Comisión a pagar', _m(shown.fold<double>(0, (s, c) => c['estado'] == 'paga' ? s + _n(c['comision']) : s))),
                  if (shown.any((c) => c['estado'] == 'retenida'))
                    ('Retenida', _m(shown.fold<double>(0, (s, c) => c['estado'] == 'retenida' ? s + _n(c['comision']) : s))),
                ]),
              ]),
      ),
      if (devs.isNotEmpty)
        _Panel(
          title: 'Devoluciones del mes (${devs.length})',
          subtitle: 'La comisión se paga solo sobre lo despachado',
          padding: EdgeInsets.zero,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            _DTable(
              cols: const [_TCol('DEV.', width: 70), _TCol('FACTURA', width: 80), _TCol('CLIENTE', flex: 3), _TCol('FECHA', width: 90), _TCol('MONTO', width: 100, right: true)],
              rows: [for (final d in devs) [_t('${d['numero']}', bold: true), _t('${d['factura']}'), _t('${d['cliente'] ?? ''}'), _t(_d(d['fecha'])), _t(_m(d['monto']), bold: true)]],
            ),
            _TotalsBar([('Total devuelto', _m(devs.fold<double>(0, (s, d) => s + _n(d['monto']))))]),
          ]),
        ),
    ]);

    return ListView(padding: EdgeInsets.fromLTRB(wide ? 24 : 12, 16, wide ? 24 : 12, 40), children: [
      Padding(
        padding: const EdgeInsets.only(bottom: 14),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(widget.nombre, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 22)),
              Text('Comisiones · ${comisionMesLabel(det['periodo']).toUpperCase()}', style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant)),
            ]),
          ),
        ]),
      ),
      if (wide)
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (!_resumenCollapsed) ...[SizedBox(width: 400, child: left), const SizedBox(width: 12)],
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Tooltip(
              message: _resumenCollapsed ? 'Mostrar resumen' : 'Ocultar resumen (más espacio para el detalle)',
              child: InkWell(
                borderRadius: BorderRadius.circular(20),
                onTap: () => setState(() => _resumenCollapsed = !_resumenCollapsed),
                child: Container(
                  padding: const EdgeInsets.all(5),
                  decoration: BoxDecoration(color: cs.surfaceContainerHighest, shape: BoxShape.circle),
                  child: Icon(_resumenCollapsed ? Icons.chevron_right_rounded : Icons.chevron_left_rounded, size: 18, color: cs.onSurfaceVariant),
                ),
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(child: right),
        ])
      else ...[
        Align(
          alignment: Alignment.centerRight,
          child: TextButton.icon(
            onPressed: () => setState(() => _resumenCollapsed = !_resumenCollapsed),
            icon: Icon(_resumenCollapsed ? Icons.expand_more_rounded : Icons.expand_less_rounded, size: 18),
            label: Text(_resumenCollapsed ? 'Mostrar resumen' : 'Ocultar resumen'),
          ),
        ),
        if (!_resumenCollapsed) left,
        right,
      ],
    ]);
  }
}

// ───────────────────────── Detalle de lo pagado a una factura ─────────────────────────

class _FacturaAbonosDialog extends StatefulWidget {
  final int cuentaId;
  final String factura, cliente;
  final double total, saldo;
  const _FacturaAbonosDialog({required this.cuentaId, required this.factura, required this.cliente, required this.total, required this.saldo});
  @override
  State<_FacturaAbonosDialog> createState() => _FacturaAbonosDialogState();
}

class _FacturaAbonosDialogState extends State<_FacturaAbonosDialog> {
  List<Map<String, dynamic>>? _abonos;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await SupabaseService.getComisionFacturaAbonos(widget.cuentaId);
      if (mounted) setState(() => _abonos = r);
    } catch (e) {
      if (mounted) setState(() => _error = _err(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final pagado = widget.total - widget.saldo;
    final screen = MediaQuery.of(context).size;
    return AlertDialog(
      title: Text('Factura ${widget.factura}'),
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      content: SizedBox(
        width: (screen.width - 32).clamp(280, 520),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(widget.cliente, style: const TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 10),
          Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [Text('Total factura', style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)), Text(_m(widget.total), style: const TextStyle(fontWeight: FontWeight.w800))]),
          const SizedBox(height: 4),
          Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [Text('Pagado', style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)), Text(_m(pagado), style: const TextStyle(fontWeight: FontWeight.w800, color: Colors.green))]),
          const SizedBox(height: 4),
          Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
            Text('Saldo', style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
            Text(widget.saldo > 0.004 ? _m(widget.saldo) : 'saldada', style: TextStyle(fontWeight: FontWeight.w800, color: widget.saldo > 0.004 ? Colors.deepOrange : Colors.green)),
          ]),
          const Divider(height: 22),
          Text('Abonos registrados', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5, color: Theme.of(context).colorScheme.onSurfaceVariant)),
          const SizedBox(height: 6),
          if (_error != null)
            Padding(padding: const EdgeInsets.symmetric(vertical: 16), child: Text(_error!))
          else if (_abonos == null)
            const Padding(padding: EdgeInsets.symmetric(vertical: 24), child: Center(child: CircularProgressIndicator()))
          else if (_abonos!.isEmpty)
            const Padding(padding: EdgeInsets.symmetric(vertical: 16), child: Text('Sin abonos registrados'))
          else
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: screen.height * 0.45),
              child: SingleChildScrollView(
                child: Column(children: [
                  for (final a in _abonos!)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 7),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                          Text(_d(a['fecha']), style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                          Text(_m(a['monto']), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
                        ]),
                        if ((a['notas'] as String?)?.isNotEmpty == true)
                          Padding(padding: const EdgeInsets.only(top: 2), child: Text(a['notas'] as String, style: const TextStyle(fontSize: 11.5, color: Colors.grey), softWrap: true)),
                      ]),
                    ),
                ]),
              ),
            ),
        ]),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cerrar'))],
    );
  }
}

// ───────────────────────── Pagar desde cualquier cuenta ─────────────────────────

class _Origen {
  final String kind;
  final int? accountId;
  final String currency, label;
  final double available;
  _Origen(this.kind, this.accountId, this.currency, this.label, this.available);
}

class _PagarDialog extends StatefulWidget {
  final int liquidacionId;
  final double neto;
  const _PagarDialog({required this.liquidacionId, required this.neto});
  @override
  State<_PagarDialog> createState() => _PagarDialogState();
}

class _PagarDialogState extends State<_PagarDialog> {
  List<_Origen> _list = [];
  _Origen? _sel;
  final _rate = TextEditingController();
  final _note = TextEditingController();
  bool _loading = true, _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _rate.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final r = await Future.wait([SupabaseService.getPaymentSetup(), SupabaseService.getCambioAvailable(), SupabaseService.getCobranzaRates()]);
      final setup = r[0] as PaymentSetup;
      final av = r[1] as List<({String kind, int? accountId, String currency, double available})>;
      double a(String kind, int? id, String cur) => av.where((x) => x.kind == kind && x.accountId == id && x.currency == cur).firstOrNull?.available ?? 0;
      final l = <_Origen>[
        for (final cur in const ['USD', 'COP']) _Origen('caja', null, cur, 'Caja chica (efectivo)', a('caja', null, cur)),
        for (final cur in const ['USD', 'COP']) _Origen('caja_mayor', null, cur, 'Caja mayor', a('caja_mayor', null, cur)),
        for (final m in setup.methods)
          if (m.base != 'efectivo')
            for (final ac in m.accounts)
              for (final cur in m.currencies)
                if ((m.active && ac.active) || ac.keepRegistrable || a('bank', ac.id, cur) > 0.004)
                  _Origen('bank', ac.id, cur, '${m.label} · ${ac.label}', a('bank', ac.id, cur)),
      ];
      if (mounted) setState(() => _list = l);
    } catch (e) {
      if (mounted) _error = _err(e);
    }
    if (mounted) setState(() => _loading = false);
  }

  double? get _rateValue => double.tryParse(_rate.text.trim().replaceAll('.', '').replaceAll(',', '.')) ?? double.tryParse(_rate.text.trim());

  double? get _monto {
    final s = _sel;
    if (s == null) return null;
    if (s.currency == 'USD') return widget.neto;
    final r = _rateValue;
    return r == null || r <= 0 ? null : widget.neto * r;
  }

  Future<void> _save() async {
    final s = _sel;
    if (s == null) return;
    final monto = _monto;
    if (monto == null) {
      setState(() => _error = 'Escribe la tasa de cambio');
      return;
    }
    if (monto > s.available + 0.005) {
      setState(() => _error = 'Solo hay ${fmtMoney(s.available, s.currency)} disponibles en esa cuenta');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await SupabaseService.pagarComision(liquidacionId: widget.liquidacionId, kind: s.kind, accountId: s.accountId, currency: s.currency, rate: s.currency == 'USD' ? null : _rateValue, note: _note.text.trim().isEmpty ? null : _note.text.trim());
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) setState(() {
        _error = _err(e);
        _saving = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final monto = _monto;
    return AlertDialog(
      title: Text('Pagar ${_m(widget.neto)}'),
      content: SizedBox(
        width: 440,
        child: _loading
            ? const SizedBox(height: 80, child: Center(child: CircularProgressIndicator()))
            : SingleChildScrollView(
                child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Text('¿De dónde sale el pago?'),
                  const SizedBox(height: 6),
                  DropdownButtonFormField<_Origen>(
                    isExpanded: true,
                    value: _sel,
                    items: [
                      for (final o in _list)
                        DropdownMenuItem(
                          value: o,
                          enabled: o.available > 0.004,
                          child: Text('${o.label} · ${o.currency} · ${fmtMoney(o.available, o.currency)}', overflow: TextOverflow.ellipsis, style: TextStyle(color: o.available > 0.004 ? null : Colors.grey)),
                        ),
                    ],
                    onChanged: (v) => setState(() {
                      _sel = v;
                      _error = null;
                    }),
                  ),
                  if (_sel != null && _sel!.currency != 'USD') ...[
                    const SizedBox(height: 8),
                    TextField(controller: _rate, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: InputDecoration(labelText: 'Tasa (${_sel!.currency} por dólar)'), onChanged: (_) => setState(() {})),
                  ],
                  if (_sel != null && monto != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text('Saldrá ${fmtMoney(monto, _sel!.currency)}', style: const TextStyle(fontWeight: FontWeight.w800))),
                  const SizedBox(height: 8),
                  TextField(controller: _note, decoration: const InputDecoration(labelText: 'Nota (opcional)')),
                  if (_error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_error!, style: const TextStyle(color: Colors.red))),
                ]),
              ),
      ),
      actions: [
        TextButton(onPressed: _saving ? null : () => Navigator.pop(context), child: const Text('Cancelar')),
        FilledButton(onPressed: _saving || _sel == null ? null : _save, child: const Text('Registrar pago')),
      ],
    );
  }
}

// ───────────────────────── Cargos ─────────────────────────

class _CargosTab extends StatefulWidget {
  const _CargosTab();
  @override
  State<_CargosTab> createState() => _CargosTabState();
}

class _CargosTabState extends State<_CargosTab> with AutomaticKeepAliveClientMixin {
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
      final r = await SupabaseService.getComisionCargos();
      if (mounted) setState(() => _rows = r);
    } catch (e) {
      if (mounted) setState(() => _error = _err(e));
    }
  }

  Future<void> _editCuota(Map<String, dynamic> c) async {
    final ctrl = TextEditingController(text: _fmt.format(_n(c['cuota_mensual'])));
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Plan de pago · factura ${c['factura']}'),
        content: SizedBox(
          width: 380,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${c['seller_name']} debe ${_m(c['saldo'])} de ${_m(c['monto'])}. Escribe cuánto se descuenta de su comisión cada mes (según lo acordado).', style: const TextStyle(fontSize: 13)),
            const SizedBox(height: 14),
            TextField(
              controller: ctrl,
              autofocus: true,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(labelText: 'Descuento mensual', prefixText: '\$ ', border: OutlineInputBorder(), floatingLabelBehavior: FloatingLabelBehavior.always),
            ),
          ]),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')), FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Guardar'))],
      ),
    );
    if (ok != true) return;
    var t = ctrl.text.trim().replaceAll(RegExp(r'[^\d,.]'), '');
    if (t.contains(',')) t = t.replaceAll('.', '').replaceAll(',', '.');
    final v = double.tryParse(t);
    if (v == null || v <= 0) return;
    try {
      await SupabaseService.updateComisionCargo((c['id'] as num).toInt(), v);
      _load();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_err(e))));
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    if (_error != null) return Center(child: Text(_error!));
    final rows = _rows;
    if (rows == null) return const Center(child: CircularProgressIndicator());
    final cs = Theme.of(context).colorScheme;
    final wide = _wideOf(context);
    final activos = rows.where((c) => c['estado'] == 'activo').toList();
    final saldo = activos.fold<double>(0, (s, c) => s + _n(c['saldo']));
    final cuotaMes = activos.fold<double>(0, (s, c) => s + math.min(_n(c['cuota_mensual']), _n(c['saldo'])));
    (String, Color) est(String e) => switch (e) { 'saldado' => ('Saldado', Colors.green.shade700), 'cancelado' => ('Cancelado', Colors.grey), _ => ('Activo', Colors.deepOrange) };
    return _Page(
      child: RefreshIndicator(
        onRefresh: _load,
        child: ListView(padding: EdgeInsets.fromLTRB(wide ? 24 : 12, 16, wide ? 24 : 12, 40), children: [
          const Text('Cargos a aliados', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w900)),
          const SizedBox(height: 4),
          Text('Facturas vencidas que pasaron a cargo del aliado. Cada mes se descuenta una cuota de su comisión hasta saldarlas.', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
          const SizedBox(height: 14),
          _KpiRow([
            _Kpi('Cargos activos', '${activos.length}', cs.primary),
            _Kpi('Saldo por descontar', _m(saldo), Colors.deepOrange),
            _Kpi('Se descuenta el próximo mes', _m(cuotaMes), Colors.indigo),
          ]),
          const SizedBox(height: 18),
          _Panel(
            title: 'Todos los cargos (${rows.length})',
            padding: EdgeInsets.zero,
            child: rows.isEmpty
                ? const Padding(padding: EdgeInsets.all(32), child: Center(child: Text('No hay cargos a aliados todavía')))
                : wide
                    ? _DTable(
                        cols: const [
                          _TCol('ALIADO', flex: 2),
                          _TCol('FACTURA', width: 78),
                          _TCol('CLIENTE', flex: 3),
                          _TCol('DESDE', width: 90),
                          _TCol('MONTO', width: 95, right: true),
                          _TCol('CUOTAS', width: 80, right: true),
                          _TCol('CUOTA MENSUAL', width: 110, right: true),
                          _TCol('DESCONTADO', width: 100, right: true),
                          _TCol('SALDO', width: 95, right: true),
                          _TCol('ESTADO', width: 90),
                          _TCol('', width: 44),
                        ],
                        rows: [
                          for (final c in rows)
                            [
                              _t('${c['seller_name'] ?? ''}', bold: true),
                              _t('${c['factura'] ?? ''}', bold: true),
                              _t('${c['cliente'] ?? ''}'),
                              _t(_d(c['periodo_origen'])),
                              _t(_m(c['monto'])),
                              _t('${c['cuotas']}'),
                              _t(_m(c['cuota_mensual'])),
                              _t(_m(_n(c['monto']) - _n(c['saldo'])), color: Colors.green.shade800),
                              _t(_m(c['saldo']), bold: true),
                              _Pill(est('${c['estado']}').$1, est('${c['estado']}').$2),
                              c['estado'] == 'activo' ? IconButton(tooltip: 'Cambiar el descuento mensual', visualDensity: VisualDensity.compact, onPressed: () => _editCuota(c), icon: const Icon(Icons.edit_outlined, size: 20)) : const SizedBox.shrink(),
                            ],
                        ],
                      )
                    : Column(children: [
                        for (final c in rows)
                          ListTile(
                            title: Text('${c['seller_name'] ?? ''} · factura ${c['factura'] ?? ''}'),
                            subtitle: Text('${c['cliente'] ?? ''}\nTotal ${_m(c['monto'])} · ${c['cuotas']} cuotas de ${_m(c['cuota_mensual'])} · ${c['estado']}'),
                            isThreeLine: true,
                            onTap: c['estado'] == 'activo' ? () => _editCuota(c) : null,
                            trailing: Text('Saldo\n${_m(c['saldo'])}', textAlign: TextAlign.right, style: const TextStyle(fontWeight: FontWeight.w800)),
                          ),
                      ]),
          ),
        ]),
      ),
    );
  }
}

// ───────────────────────── Reglas ─────────────────────────

class _ReglasTab extends StatefulWidget {
  const _ReglasTab();
  @override
  State<_ReglasTab> createState() => _ReglasTabState();
}

class _ReglasTabState extends State<_ReglasTab> with AutomaticKeepAliveClientMixin {
  List<Map<String, dynamic>>? _rows;
  List<Seller> _sellers = [];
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
      final r = await Future.wait([SupabaseService.getComisionReglas(), SupabaseService.getSellers()]);
      if (mounted) {
        setState(() {
          _rows = r[0] as List<Map<String, dynamic>>;
          _sellers = r[1] as List<Seller>;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = _err(e));
    }
  }

  Future<void> _nueva({int? sellerId}) async {
    final ok = await showDialog<bool>(context: context, builder: (_) => _ReglaDialog(sellers: _sellers, sellerId: sellerId));
    if (ok == true) _load();
  }

  Future<void> _editar(Map<String, dynamic> r) async {
    final ok = await showDialog<bool>(context: context, builder: (_) => _ReglaDialog(sellers: _sellers, rule: r));
    if (ok == true) _load();
  }

  Future<void> _eliminar(Map<String, dynamic> r) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Eliminar regla'),
        content: const Text('Se elimina esta regla. Lo ya liquidado no cambia (cada liquidación guarda su propio cálculo); los meses que aún no se liquidan se calcularán con las reglas que queden.'),
        actions: [TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancelar')), FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Eliminar'))],
      ),
    );
    if (ok != true) return;
    try {
      await SupabaseService.deleteComisionRegla((r['id'] as num).toInt());
      _load();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_err(e))));
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    if (_error != null) return Center(child: Text(_error!));
    final rows = _rows;
    if (rows == null) return const Center(child: CircularProgressIndicator());
    final cs = Theme.of(context).colorScheme;
    final wide = _wideOf(context);
    String who(Object? id) => id == null ? 'Todos los aliados' : (_sellers.where((s) => s.id == (id as num).toInt()).firstOrNull?.name ?? 'Aliado $id');
    return _Page(
      child: ListView(padding: EdgeInsets.fromLTRB(wide ? 24 : 12, 16, wide ? 24 : 12, 40), children: [
        Row(children: [
          const Expanded(child: Text('Reglas de comisión', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w900))),
          FilledButton.icon(onPressed: () => _nueva(), icon: const Icon(Icons.add), label: const Text('Nueva regla')),
        ]),
        const SizedBox(height: 6),
        Text('La regla general define el porcentaje y los días de mora; las reglas por aliado solo cambian el porcentaje. Cada mes usa la regla vigente más reciente de ese mes.', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
        const SizedBox(height: 16),
        _Panel(
          title: 'Reglas (${rows.length})',
          padding: EdgeInsets.zero,
          child: rows.isEmpty
              ? const Padding(padding: EdgeInsets.all(32), child: Center(child: Text('Sin reglas. Crea la primera: porcentaje de comisión, días sin comisión y días para cargar al aliado.', textAlign: TextAlign.center)))
              : wide
                  ? _DTable(
                      cols: const [
                        _TCol('APLICA A', flex: 3),
                        _TCol('VIGENTE DESDE', width: 120),
                        _TCol('COMISIÓN', width: 90, right: true),
                        _TCol('SIN COMISIÓN TRAS', width: 140, right: true),
                        _TCol('CARGO TRAS', width: 110, right: true),
                        _TCol('CARGOS DESDE', width: 120),
                        _TCol('NOTA', flex: 3),
                        _TCol('', width: 92),
                      ],
                      rows: [
                        for (final r in rows)
                          [
                            Row(mainAxisSize: MainAxisSize.min, children: [
                              Flexible(child: _t(who(r['seller_id']), bold: true, size: 13.5)),
                              if (r['seller_id'] == null) ...[const SizedBox(width: 8), _Pill('General', Colors.indigo)],
                            ]),
                            _t(_d(r['vigente_desde'])),
                            _t('${_fmt.format(_n(r['porcentaje']))} %', bold: true),
                            _t(r['dias_sin_comision'] == null ? '—' : '${r['dias_sin_comision']} d · ${r['criterio_sin_comision'] == 'facturacion' ? 'factura' : 'entrega'}'),
                            _t(r['dias_cargo'] == null ? '—' : '${r['dias_cargo']} d · ${r['criterio_cargo'] == 'facturacion' ? 'factura' : 'entrega'}'),
                            _t(r['cargos_facturas_desde'] == null ? (r['seller_id'] == null ? 'Sin límite' : '—') : _d(r['cargos_facturas_desde'])),
                            _t('${r['nota'] ?? ''}', color: cs.onSurfaceVariant),
                            Row(mainAxisSize: MainAxisSize.min, children: [
                              IconButton(tooltip: 'Editar', visualDensity: VisualDensity.compact, onPressed: () => _editar(r), icon: const Icon(Icons.edit_outlined, size: 20)),
                              IconButton(tooltip: 'Eliminar', visualDensity: VisualDensity.compact, onPressed: () => _eliminar(r), icon: const Icon(Icons.delete_outline, size: 20)),
                            ]),
                          ],
                      ],
                      onTap: [for (final r in rows) () => _editar(r)],
                    )
                  : Column(children: [
                      for (final r in rows)
                        ListTile(
                          title: Text('${who(r['seller_id'])} · ${_fmt.format(_n(r['porcentaje']))} %', style: const TextStyle(fontWeight: FontWeight.w700)),
                          subtitle: Text(r['seller_id'] != null
                              ? 'Desde ${_d(r['vigente_desde'])} · solo cambia el porcentaje de este aliado'
                              : 'Desde ${_d(r['vigente_desde'])} · sin comisión tras ${r['dias_sin_comision']} d de mora (${r['criterio_sin_comision'] == 'facturacion' ? 'factura' : 'entrega'}) · cargo tras ${r['dias_cargo']} d (${r['criterio_cargo'] == 'facturacion' ? 'factura' : 'entrega'})'
                                  '${r['cargos_facturas_desde'] != null ? '\nCargos solo para facturas desde ${_d(r['cargos_facturas_desde'])}' : ''}'),
                          isThreeLine: r['seller_id'] == null,
                          onTap: () => _editar(r),
                          trailing: PopupMenuButton<String>(
                            onSelected: (v) => v == 'e' ? _editar(r) : _eliminar(r),
                            itemBuilder: (_) => const [PopupMenuItem(value: 'e', child: Text('Editar')), PopupMenuItem(value: 'x', child: Text('Eliminar'))],
                          ),
                        ),
                    ]),
        ),
      ]),
    );
  }
}

class _ReglaDialog extends StatefulWidget {
  final List<Seller> sellers;
  final int? sellerId;
  final Map<String, dynamic>? rule; // si viene, se edita esa regla
  const _ReglaDialog({required this.sellers, this.sellerId, this.rule});
  @override
  State<_ReglaDialog> createState() => _ReglaDialogState();
}

class _ReglaDialogState extends State<_ReglaDialog> {
  final _pct = TextEditingController(text: '5');
  final _sin = TextEditingController(text: '30');
  final _cargo = TextEditingController(text: '60');
  final _nota = TextEditingController();
  DateTime _desde = DateTime(DateTime.now().year, DateTime.now().month, 1);
  DateTime? _cargosDesde;
  int? _seller;
  String _critSin = 'entrega';
  String _critCargo = 'entrega';
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _seller = widget.sellerId;
    final r = widget.rule;
    if (r != null) {
      _seller = (r['seller_id'] as num?)?.toInt();
      final pc = _n(r['porcentaje']);
      _pct.text = pc == pc.roundToDouble() ? '${pc.toInt()}' : '$pc';
      _sin.text = '${r['dias_sin_comision'] ?? 30}';
      _cargo.text = '${r['dias_cargo'] ?? 60}';
      _critSin = '${r['criterio_sin_comision'] ?? 'entrega'}' == 'facturacion' ? 'facturacion' : 'entrega';
      _critCargo = '${r['criterio_cargo'] ?? 'entrega'}' == 'facturacion' ? 'facturacion' : 'entrega';
      _desde = DateTime.tryParse('${r['vigente_desde']}') ?? _desde;
      _cargosDesde = r['cargos_facturas_desde'] == null ? null : DateTime.tryParse('${r['cargos_facturas_desde']}');
      _nota.text = '${r['nota'] ?? ''}';
    }
  }

  @override
  void dispose() {
    _pct.dispose();
    _sin.dispose();
    _cargo.dispose();
    _nota.dispose();
    super.dispose();
  }

  Future<DateTime?> _pick(DateTime init) => showDatePicker(context: context, initialDate: init, firstDate: DateTime(2024), lastDate: DateTime(2035));

  Future<void> _save() async {
    final p = double.tryParse(_pct.text.trim().replaceAll(',', '.'));
    final s = int.tryParse(_sin.text.trim());
    final c = int.tryParse(_cargo.text.trim());
    if (p == null || p < 0 || p > 100) return setState(() => _error = 'Porcentaje inválido');
    if (_seller == null && (s == null || c == null)) return setState(() => _error = 'Escribe los días');
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final nota = _nota.text.trim().isEmpty ? null : _nota.text.trim();
      final global = _seller == null; // la regla de un aliado solo cambia el porcentaje: los días salen de la regla general
      if (widget.rule != null) {
        await SupabaseService.updateComisionRegla(
            id: (widget.rule!['id'] as num).toInt(),
            vigenteDesde: _desde,
            porcentaje: p,
            diasSinComision: global ? s : null,
            diasCargo: global ? c : null,
            cargosFacturasDesde: global ? _cargosDesde : null,
            nota: nota,
            criterioSinComision: _critSin,
            criterioCargo: _critCargo);
      } else {
        await SupabaseService.saveComisionRegla(
            vigenteDesde: _desde,
            porcentaje: p,
            diasSinComision: global ? s : null,
            diasCargo: global ? c : null,
            cargosFacturasDesde: global ? _cargosDesde : null,
            nota: nota,
            sellerId: _seller,
            criterioSinComision: _critSin,
            criterioCargo: _critCargo);
      }
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) setState(() {
        _error = _err(e);
        _saving = false;
      });
    }
  }

  InputDecoration _dec(String label, {String? suffix, String? helper}) => InputDecoration(
        labelText: label,
        suffixText: suffix,
        helperText: helper,
        helperMaxLines: 2,
        floatingLabelBehavior: FloatingLabelBehavior.always,
        border: const OutlineInputBorder(),
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      );

  Widget _dateBox({required String label, required String value, required VoidCallback onTap, String? helper, VoidCallback? onClear}) {
    return InkWell(
      borderRadius: BorderRadius.circular(4),
      onTap: onTap,
      child: InputDecorator(
        decoration: _dec(label, helper: helper).copyWith(suffixIcon: onClear != null ? IconButton(icon: const Icon(Icons.clear), onPressed: onClear) : const Icon(Icons.event)),
        child: Text(value),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.rule == null ? 'Nueva regla de comisión' : 'Editar regla de comisión'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const SizedBox(height: 6),
            DropdownButtonFormField<int?>(
              isExpanded: true,
              initialValue: _seller,
              decoration: _dec('Aplica a'),
              items: [const DropdownMenuItem(value: null, child: Text('Todos los aliados')), for (final s in widget.sellers) if (s.id != null) DropdownMenuItem(value: s.id, child: Text(s.name))],
              onChanged: widget.rule != null ? null : (v) => setState(() => _seller = v),
            ),
            const SizedBox(height: 18),
            TextField(
              controller: _pct,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: _dec('Comisión', suffix: '%', helper: 'Porcentaje sobre lo cobrado en el mes'),
            ),
            if (_seller == null) ...[
            const SizedBox(height: 18),
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(
                flex: 3,
                child: TextField(
                  controller: _sin,
                  keyboardType: TextInputType.number,
                  decoration: _dec('Mora sin comisión', suffix: 'días', helper: 'Un cobro con más mora que esto no paga comisión'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                flex: 2,
                child: DropdownButtonFormField<String>(
                  isExpanded: true,
                  initialValue: _critSin,
                  decoration: _dec('Desde'),
                  items: const [DropdownMenuItem(value: 'entrega', child: Text('Entrega', style: TextStyle(fontSize: 13))), DropdownMenuItem(value: 'facturacion', child: Text('Facturación', style: TextStyle(fontSize: 13)))],
                  onChanged: (v) => setState(() => _critSin = v ?? 'entrega'),
                ),
              ),
            ]),
            const SizedBox(height: 18),
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(
                flex: 3,
                child: TextField(
                  controller: _cargo,
                  keyboardType: TextInputType.number,
                  decoration: _dec('Mora para cargar al vendedor', suffix: 'días', helper: 'Con más mora que esto, la factura se carga al vendedor'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                flex: 2,
                child: DropdownButtonFormField<String>(
                  isExpanded: true,
                  initialValue: _critCargo,
                  decoration: _dec('Desde'),
                  items: const [DropdownMenuItem(value: 'entrega', child: Text('Entrega', style: TextStyle(fontSize: 13))), DropdownMenuItem(value: 'facturacion', child: Text('Facturación', style: TextStyle(fontSize: 13)))],
                  onChanged: (v) => setState(() => _critCargo = v ?? 'entrega'),
                ),
              ),
            ]),
            ],
            const SizedBox(height: 18),
            _dateBox(
              label: 'Vigente desde',
              value: DateFormat('dd/MM/yyyy').format(_desde),
              onTap: () async {
                final d = await _pick(_desde);
                if (d != null) setState(() => _desde = d);
              },
            ),
            if (_seller == null) ...[
            const SizedBox(height: 14),
            _dateBox(
              label: 'Cargos a facturas desde',
              value: _cargosDesde == null ? 'Sin límite' : DateFormat('dd/MM/yyyy').format(_cargosDesde!),
              helper: 'Evita cargar facturas antiguas con efecto retroactivo',
              onClear: _cargosDesde == null ? null : () => setState(() => _cargosDesde = null),
              onTap: () async {
                final d = await _pick(_cargosDesde ?? _desde);
                if (d != null) setState(() => _cargosDesde = d);
              },
            ),
            ],
            const SizedBox(height: 18),
            TextField(controller: _nota, decoration: _dec('Nota (opcional)')),
            if (_error != null) Padding(padding: const EdgeInsets.only(top: 10), child: Text(_error!, style: const TextStyle(color: Colors.red))),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: _saving ? null : () => Navigator.pop(context), child: const Text('Cancelar')),
        FilledButton(onPressed: _saving ? null : _save, child: const Text('Guardar regla')),
      ],
    );
  }
}
