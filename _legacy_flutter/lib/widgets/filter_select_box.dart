import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

/// Resalta con un fondo tenue la fila de una lista desplegable (DropdownMenuItem
/// o PopupMenuItem) cuando el mouse pasa por encima -- en escritorio/web, donde
/// de otro modo la lista se ve "plana" sin ninguna señal de qué fila se va a elegir.
class HoverMenuItem extends StatefulWidget {
  const HoverMenuItem({super.key, required this.child, this.padding});
  final Widget child;
  final EdgeInsetsGeometry? padding;

  @override
  State<HoverMenuItem> createState() => _HoverMenuItemState();

  static DropdownMenuItem<T?> dropdownItem<T>(T? value, Widget child) => DropdownMenuItem<T?>(value: value, child: HoverMenuItem(child: child));
  static PopupMenuItem<T> popupItem<T>(T value, Widget child) => PopupMenuItem<T>(value: value, child: HoverMenuItem(padding: const EdgeInsets.symmetric(horizontal: 4), child: child));
  static PopupMenuItem<String> popup(String value, String label) => PopupMenuItem<String>(value: value, child: HoverMenuItem(padding: const EdgeInsets.symmetric(horizontal: 4), child: Text(label)));
}

class _HoverMenuItemState extends State<HoverMenuItem> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 100),
        width: double.infinity,
        padding: widget.padding ?? const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        margin: const EdgeInsets.symmetric(vertical: 1),
        decoration: BoxDecoration(
          color: _hover ? cs.primary.withValues(alpha: .1) : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
        ),
        child: widget.child,
      ),
    );
  }
}

/// Selector desplegable "Etiqueta: valor" con el mismo fondo/borde/sombra que
/// [SearchFieldBox] y los selectores de Inventario (_CategorySelect /
/// _SimpleFilterSelect), para que toda barra de filtros se vea igual.
class FilterSelectBox<T> extends StatelessWidget {
  const FilterSelectBox({
    super.key,
    required this.hint,
    required this.selected,
    required this.items,
    required this.onChanged,
  });

  final String hint;
  final T? selected;
  final List<DropdownMenuItem<T?>> items;
  final ValueChanged<T?> onChanged;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      height: 48,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: isDark ? colorScheme.surfaceContainerHighest : Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colorScheme.outlineVariant.withValues(alpha: .6)),
        boxShadow: const [
          BoxShadow(color: Color(0x0F000000), blurRadius: 3, offset: Offset(0, 1)),
        ],
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<T?>(
          value: selected,
          hint: Text(hint, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
          icon: Icon(Icons.keyboard_arrow_down_rounded, color: colorScheme.onSurfaceVariant),
          borderRadius: BorderRadius.circular(12),
          items: [for (final it in items) DropdownMenuItem<T?>(value: it.value, child: HoverMenuItem(child: it.child))],
          // el valor ya elegido, cerrado, se muestra con el widget original (sin HoverMenuItem,
          // que ocupa todo el ancho disponible -- eso es lo que hacía crecer la caja y empujar
          // a las demás a su propia fila en vez de quedar todas juntas en una sola línea).
          selectedItemBuilder: (_) => [for (final it in items) Align(alignment: Alignment.centerLeft, child: it.child)],
          onChanged: onChanged,
        ),
      ),
    );
  }
}

/// Selector desplegable como [FilterSelectBox], pero mostrado como un solo botón
/// cuadrado con ícono (sin el texto del valor elegido): para cuando el buscador ya
/// cubre ese mismo filtro por texto y la lista solo hace falta para elegir rápido,
/// sin que ocupe espacio aparte en la franja de filtros.
class FilterIconMenuButton<T> extends StatelessWidget {
  const FilterIconMenuButton({super.key, required this.icon, required this.tooltip, required this.items, required this.selected, required this.onChanged});

  final IconData icon;
  final String tooltip;
  final List<DropdownMenuItem<T?>> items;
  final T? selected;
  final ValueChanged<T?> onChanged;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final active = selected != null;
    return PopupMenuButton<T?>(
      tooltip: tooltip,
      onSelected: onChanged,
      itemBuilder: (_) => [for (final it in items) PopupMenuItem<T?>(value: it.value, child: HoverMenuItem(padding: const EdgeInsets.symmetric(horizontal: 4), child: it.child))],
      child: Container(
        width: 48,
        height: 48,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: active ? cs.primaryContainer : (isDark ? cs.surfaceContainerHighest : Colors.white),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: active ? cs.primary.withValues(alpha: .5) : cs.outlineVariant.withValues(alpha: .6)),
          boxShadow: const [BoxShadow(color: Color(0x0F000000), blurRadius: 3, offset: Offset(0, 1))],
        ),
        child: Icon(icon, size: 19, color: active ? cs.primary : cs.onSurfaceVariant),
      ),
    );
  }
}

/// Botón de la misma altura/borde que [FilterSelectBox], para acciones que no
/// son un desplegable (ej. "Transferir").
class FilterActionButton extends StatelessWidget {
  const FilterActionButton({super.key, required this.icon, required this.label, required this.onTap, this.tooltip});

  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final btn = InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: onTap,
      child: Container(
        height: 48,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        decoration: BoxDecoration(
          color: isDark ? colorScheme.surfaceContainerHighest : Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: colorScheme.outlineVariant.withValues(alpha: .6)),
          boxShadow: const [
            BoxShadow(color: Color(0x0F000000), blurRadius: 3, offset: Offset(0, 1)),
          ],
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 18, color: colorScheme.onSurfaceVariant),
          const SizedBox(width: 6),
          Text(label, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: colorScheme.onSurfaceVariant)),
        ]),
      ),
    );
    return tooltip == null ? btn : Tooltip(message: tooltip!, child: btn);
  }
}

/// El mismo fondo/borde/sombra de [FilterSelectBox], para el contenido de un botón que
/// abre un menú (ej. "Ordenar" o el selector de fechas) en vez de un DropdownButton.
class FilterChipShell extends StatelessWidget {
  const FilterChipShell({super.key, required this.icon, required this.label, this.active = false, this.trailing});
  final IconData icon;
  final String label;
  final bool active;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      height: 48,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        color: active ? cs.primaryContainer : (isDark ? cs.surfaceContainerHighest : Colors.white),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: active ? cs.primary.withValues(alpha: .5) : cs.outlineVariant.withValues(alpha: .6)),
        boxShadow: const [BoxShadow(color: Color(0x0F000000), blurRadius: 3, offset: Offset(0, 1))],
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 18, color: active ? cs.primary : cs.onSurfaceVariant),
        const SizedBox(width: 6),
        Text(label, style: TextStyle(fontSize: 13, fontWeight: active ? FontWeight.w700 : FontWeight.w600, color: active ? cs.primary : cs.onSurfaceVariant)),
        if (trailing != null) ...[const SizedBox(width: 6), trailing!],
      ]),
    );
  }
}

/// Un solo botón de rango de fechas (desde/hasta juntos), con atajos (Hoy, Ayer,
/// Últimos 7 días, Este mes) y "Elegir fechas…" con calendario de rango, igual que en Pedidos.
class DateRangeFilterButton extends StatelessWidget {
  const DateRangeFilterButton({super.key, required this.from, required this.to, required this.onChanged});
  final DateTime? from;
  final DateTime? to;
  final void Function(DateTime? from, DateTime? to) onChanged;

  String _label() {
    final f = DateFormat('dd/MM/yy');
    if (from != null && to != null) return '${f.format(from!)} – ${f.format(to!)}';
    if (from != null) return 'Desde ${f.format(from!)}';
    if (to != null) return 'Hasta ${f.format(to!)}';
    return 'Fechas';
  }

  Future<void> _pick(BuildContext context, String how) async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    DateTimeRange? r;
    switch (how) {
      case 'hoy':
        r = DateTimeRange(start: today, end: today);
      case 'ayer':
        final y = today.subtract(const Duration(days: 1));
        r = DateTimeRange(start: y, end: y);
      case '7':
        r = DateTimeRange(start: today.subtract(const Duration(days: 6)), end: today);
      case 'mes':
        r = DateTimeRange(start: DateTime(today.year, today.month, 1), end: today);
      default:
        r = await showDateRangePicker(
          context: context,
          firstDate: DateTime(2020),
          lastDate: today.add(const Duration(days: 365)),
          initialDateRange: (from != null && to != null) ? DateTimeRange(start: from!, end: to!) : null,
        );
    }
    if (r != null) onChanged(r.start, r.end);
  }

  @override
  Widget build(BuildContext context) {
    final active = from != null || to != null;
    final cs = Theme.of(context).colorScheme;
    return PopupMenuButton<String>(
      tooltip: 'Filtrar por fecha',
      onSelected: (how) => _pick(context, how),
      itemBuilder: (_) => [
        HoverMenuItem.popup('hoy', 'Hoy'),
        HoverMenuItem.popup('ayer', 'Ayer'),
        HoverMenuItem.popup('7', 'Últimos 7 días'),
        HoverMenuItem.popup('mes', 'Este mes'),
        HoverMenuItem.popup('rango', 'Elegir fechas…'),
      ],
      child: FilterChipShell(
        icon: Icons.calendar_month_outlined,
        label: _label(),
        active: active,
        trailing: active ? GestureDetector(onTap: () => onChanged(null, null), child: Icon(Icons.close_rounded, size: 16, color: cs.primary)) : null,
      ),
    );
  }
}
