import 'package:flutter/material.dart';

/// Hoja inferior que se arrastra y se cierra bien: al deslizar hacia abajo
/// (aunque el contenido tenga scroll) la hoja baja y se cierra, tiene una
/// manija arriba y un botón X. Evita que el contenido "se quede pegado".
Future<T?> showDraggableSheet<T>(
  BuildContext context,
  Widget Function(ScrollController controller) builder,
) {
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    constraints: const BoxConstraints(maxWidth: 720),
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
    builder: (ctx) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.75,
      minChildSize: 0.35,
      maxChildSize: 0.95,
      builder: (ctx, controller) => Column(
        children: [
          const SizedBox(height: 8),
          Container(
            width: 44,
            height: 4,
            decoration: BoxDecoration(color: Theme.of(ctx).colorScheme.outlineVariant, borderRadius: BorderRadius.circular(2)),
          ),
          Align(
            alignment: Alignment.centerRight,
            child: IconButton(
              tooltip: 'Cerrar',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.close_rounded),
              onPressed: () => Navigator.of(ctx).pop(),
            ),
          ),
          Expanded(child: builder(controller)),
        ],
      ),
    ),
  );
}
