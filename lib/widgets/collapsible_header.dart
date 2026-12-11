import 'package:flutter/material.dart';

/// Parte de arriba de una pantalla (buscador, filtros, resumen) que en celular se puede
/// recoger a una sola línea para ver más de la lista, y volver a expandir con un toque.
/// En pantallas anchas se muestra siempre completa.
class CollapsibleHeader extends StatefulWidget {
  final Widget child;

  /// Texto de la línea cuando está recogida (por ejemplo: "Todos · 12 pedidos").
  final String summary;

  /// Ancho a partir del cual ya no se recoge.
  final double breakpoint;
  const CollapsibleHeader({super.key, required this.child, required this.summary, this.breakpoint = 700});

  @override
  State<CollapsibleHeader> createState() => _CollapsibleHeaderState();
}

class _CollapsibleHeaderState extends State<CollapsibleHeader> {
  bool _collapsed = false;

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.of(context).size.width >= widget.breakpoint) return widget.child;
    final cs = Theme.of(context).colorScheme;
    if (_collapsed) {
      return InkWell(
        onTap: () => setState(() => _collapsed = false),
        child: Container(
          width: double.infinity,
          margin: const EdgeInsets.fromLTRB(16, 8, 16, 6),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(color: cs.primaryContainer.withAlpha(120), borderRadius: BorderRadius.circular(12)),
          child: Row(
            children: [
              Icon(Icons.tune_rounded, size: 18, color: cs.primary),
              const SizedBox(width: 8),
              Expanded(child: Text(widget.summary, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13))),
              const Icon(Icons.expand_more_rounded),
            ],
          ),
        ),
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        widget.child,
        InkWell(
          onTap: () => setState(() => _collapsed = true),
          child: SizedBox(
            width: double.infinity,
            height: 26,
            child: Icon(Icons.expand_less_rounded, size: 22, color: cs.onSurfaceVariant),
          ),
        ),
      ],
    );
  }
}
