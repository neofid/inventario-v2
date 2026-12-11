import 'package:flutter/material.dart';
import 'package:flutter/widgets.dart' show WidgetsBinding;
import 'package:shared_preferences/shared_preferences.dart';

/// Barra de paginación (misma de Inventario): flechas, "Página X de Y" y
/// "a–b de N · Ver K", que abre la hoja para elegir cuántos ver por página.
///
/// La cantidad por página que elige la persona se recuerda (por pantalla, según su etiqueta y opciones) y se restaura al volver a abrirla.
class PagerBar extends StatefulWidget {
  const PagerBar({
    super.key,
    required this.total,
    required this.pageSize,
    required this.page,
    required this.onPageSizeChanged,
    required this.onPageChanged,
    this.itemsLabel = 'Elementos',
    this.endInset = 0,
    this.sizes = const [10, 20, 50, 100],
    this.trailing,
  });

  final int total;
  final int pageSize;
  final int page;
  final ValueChanged<int> onPageSizeChanged;
  final ValueChanged<int> onPageChanged;
  final String itemsLabel;

  /// Algo que se muestra al extremo derecho de la barra (p. ej. la suma de lo filtrado).
  final Widget? trailing;

  /// Opciones de elementos por página.
  final List<int> sizes;

  /// Espacio libre a la derecha (para que un botón flotante no tape la flecha).
  final double endInset;

  /// Pantalla de celular (ancho < 700 px). Sirve en initState, donde aún no hay MediaQuery.
  static bool get isNarrow {
    final views = WidgetsBinding.instance.platformDispatcher.views;
    if (views.isEmpty) return false;
    final v = views.first;
    return v.physicalSize.width / v.devicePixelRatio < 700;
  }

  /// Elementos por página con los que abre una pantalla: en celular siempre 5, en escritorio [desktop].
  static int initialSize(int desktop) => isNarrow ? 5 : desktop;

  static int totalPagesFor(int total, int pageSize) => total == 0 ? 1 : (total / pageSize).ceil();

  /// Página válida (se corrige si el filtro dejó menos páginas).
  static int clampPage(int page, int total, int pageSize) => page.clamp(0, PagerBar.totalPagesFor(total, pageSize) - 1);

  @override
  State<PagerBar> createState() => _PagerBarState();
}

class _PagerBarState extends State<PagerBar> {
  int get total => widget.total;
  int get pageSize => widget.pageSize;
  int get page => widget.page;
  String get itemsLabel => widget.itemsLabel;
  double get endInset => widget.endInset;
  List<int> get sizes => widget.sizes;
  ValueChanged<int> get onPageSizeChanged => widget.onPageSizeChanged;
  ValueChanged<int> get onPageChanged => widget.onPageChanged;

  String get _prefKey => 'pager_size_${widget.itemsLabel}_${widget.sizes.join('-')}';

  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance().then((p) {
      final saved = p.getInt(_prefKey);
      if (!mounted || saved == null || saved == widget.pageSize) return;
      if (!{...widget.sizes, 5}.contains(saved)) return;
      widget.onPageSizeChanged(saved);
    }).catchError((_) {});
  }

  void _saveSize(int n) {
    SharedPreferences.getInstance().then((p) => p.setInt(_prefKey, n)).catchError((_) => false);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final totalPages = PagerBar.totalPagesFor(total, pageSize);
    final p = PagerBar.clampPage(page, total, pageSize);
    final start = total == 0 ? 0 : p * pageSize + 1;
    final end = ((p + 1) * pageSize).clamp(0, total);

    Widget roundArrow(IconData icon, VoidCallback? onTap) => InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(20),
          child: Container(
            width: 38,
            height: 38,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: cs.surface,
              border: Border.all(color: cs.outlineVariant),
            ),
            child: Icon(icon, size: 20, color: onTap == null ? cs.onSurfaceVariant.withAlpha(90) : cs.primary),
          ),
        );

    return Container(
      width: double.infinity,
      padding: EdgeInsets.fromLTRB(16, 10, 16 + endInset, 10),
      decoration: BoxDecoration(
        color: cs.surface,
        border: Border(top: BorderSide(color: cs.outlineVariant.withAlpha(120))),
      ),
      child: Stack(alignment: Alignment.center, children: [
      Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          roundArrow(Icons.chevron_left_rounded, p > 0 ? () => onPageChanged(p - 1) : null),
          const SizedBox(width: 16),
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Página ${p + 1} de $totalPages',
                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: cs.onSurface)),
              const SizedBox(height: 2),
              InkWell(
                onTap: () => _showSizeSheet(context),
                borderRadius: BorderRadius.circular(20),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('$start–$end de $total · Ver $pageSize',
                          style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
                      const SizedBox(width: 2),
                      Icon(Icons.keyboard_arrow_down_rounded, size: 14, color: cs.onSurfaceVariant),
                    ],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(width: 16),
          roundArrow(Icons.chevron_right_rounded, p < totalPages - 1 ? () => onPageChanged(p + 1) : null),
        ],
      ),
      if (widget.trailing != null) Align(alignment: Alignment.centerRight, child: widget.trailing),
      ]),
    );
  }

  void _showSizeSheet(BuildContext context) {
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('$itemsLabel por página', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
            const SizedBox(height: 12),
            for (final n in ({...sizes, if (MediaQuery.of(context).size.width < 700) 5}.toList()..sort()))
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text('$n'),
                trailing: pageSize == n ? Icon(Icons.check_circle_rounded, color: Theme.of(ctx).colorScheme.primary) : null,
                onTap: () {
                  _saveSize(n);
                  onPageSizeChanged(n);
                  Navigator.pop(ctx);
                },
              ),
          ],
        ),
      ),
    );
  }
}
