import 'package:flutter/material.dart';

/// Piezas visuales compartidas para pantallas de escritorio (tarjetas con título, tablas, cifras).
const kDeskMaxW = 1280.0;
bool deskWide(BuildContext c) => MediaQuery.of(c).size.width >= 900;

class DeskPage extends StatelessWidget {
  final Widget child;
  const DeskPage({required this.child});
  @override
  Widget build(BuildContext context) => Align(alignment: Alignment.topCenter, child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: kDeskMaxW), child: child));
}

/// Tarjeta con encabezado: agrupa cada bloque de información.
class DeskPanel extends StatelessWidget {
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final Widget child;
  final EdgeInsetsGeometry padding;
  const DeskPanel({required this.title, required this.child, this.subtitle, this.trailing, this.padding = const EdgeInsets.all(16)});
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
          child: Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                if (subtitle != null) Text(subtitle!, style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
              ]),
            ),
            if (trailing != null) trailing!,
          ]),
        ),
        Divider(height: 1, color: cs.outlineVariant.withValues(alpha: .7)),
        Padding(padding: padding, child: child),
      ]),
    );
  }
}

class DeskPill extends StatelessWidget {
  final String text;
  final Color color;
  const DeskPill(this.text, this.color);
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
        decoration: BoxDecoration(color: color.withValues(alpha: .14), borderRadius: BorderRadius.circular(20)),
        child: Text(text, style: TextStyle(fontSize: 11.5, color: color, fontWeight: FontWeight.w800)),
      );
}

Widget deskText(String s, {bool bold = false, Color? color, double size = 13, TextDecoration? deco}) =>
    Text(s, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: bold ? FontWeight.w800 : FontWeight.w400, color: color, fontSize: size, decoration: deco));

class DeskCol {
  final String label;
  final double? width; // ancho fijo; si es null ocupa lo que sobra según [flex]
  final int flex;
  final bool right;
  const DeskCol(this.label, {this.width, this.flex = 1, this.right = false});
}

/// Tabla simple con encabezado, filas alternadas y desplazamiento horizontal si la pantalla es angosta.
class DeskTable extends StatelessWidget {
  final List<DeskCol> cols;
  final List<List<Widget>> rows;
  final List<Color?>? colors;
  final List<VoidCallback?>? onTap;
  const DeskTable({required this.cols, required this.rows, this.colors, this.onTap});

  Widget _cell(DeskCol c, Widget child, {bool last = false}) {
    // la última columna (acciones) deja más aire a la derecha para que sus íconos no queden pegados a la línea del contenedor
    final inner = Padding(padding: EdgeInsets.only(right: last ? 18 : 10), child: Align(alignment: c.right ? Alignment.centerRight : Alignment.centerLeft, child: child));
    return c.width != null ? SizedBox(width: c.width, child: inner) : Expanded(flex: c.flex, child: inner);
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
      final table = SizedBox(
        width: scroll ? minW : w,
        child: Column(children: [
          Container(
            color: cs.surfaceContainerHighest.withValues(alpha: .55),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            child: Row(children: [for (var j = 0; j < cols.length; j++) _cell(cols[j], last: j == cols.length - 1, Text(cols[j].label, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: cs.onSurfaceVariant, letterSpacing: .2)))]),
          ),
          for (var i = 0; i < rows.length; i++)
            InkWell(
              onTap: onTap?[i],
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: colors?[i] ?? (i.isOdd ? cs.surfaceContainerHighest.withValues(alpha: .22) : null),
                  border: Border(bottom: BorderSide(color: cs.outlineVariant.withValues(alpha: .4))),
                ),
                child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [for (var j = 0; j < cols.length; j++) _cell(cols[j], rows[i][j], last: j == cols.length - 1)]),
              ),
            ),
        ]),
      );
      return scroll ? SingleChildScrollView(scrollDirection: Axis.horizontal, child: table) : table;
    });
  }
}

class DeskKpi extends StatelessWidget {
  final String label, value;
  final Color color;
  const DeskKpi(this.label, this.value, this.color);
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

class DeskKpiRow extends StatelessWidget {
  final List<DeskKpi> items;
  const DeskKpiRow(this.items);
  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (ctx, bc) {
        if (bc.maxWidth >= 760) {
          return Row(children: [for (var i = 0; i < items.length; i++) ...[if (i > 0) const SizedBox(width: 12), Expanded(child: items[i])]]);
        }
        final w = (bc.maxWidth - 10) / 2;
        return Wrap(spacing: 10, runSpacing: 10, children: [for (final k in items) SizedBox(width: w, child: k)]);
      });
}

